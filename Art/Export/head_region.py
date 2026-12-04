"""Measure head and ear targets in untrimmed cell coordinates, after compositing."""
import cv2
import numpy as np

M9_HEAD_STATES = {"idle", "notice", "work-intense", "drowsy-sit", "pouting", "landing"}


def stable_frames(state, name=None):
    slices = sorted((state.get("slices") or {}).values(), key=lambda part: part["startFrame"])
    if name == "rain-shelter":
        return range(16, state["frames"])
    if name == "cheer-jump":
        return range(state["landingHoldFrameIndex"], state["frames"])
    if "loopStartFrame" in state:
        start = state["loopStartFrame"]
        if type(start) is not int or not 0 <= start < state["frames"]:
            raise ValueError("Loop start outside the sheet")
        end = next((part["startFrame"] for part in slices if part["startFrame"] > start), state["frames"])
        return range(start, end)
    if "strollTurnStartFrame" in state:
        return range(state["strollTurnStartFrame"])
    clips = [s for s in slices if s.get("clip")]
    end = (clips[0]["startFrame"] or clips[0]["frames"]) if clips else state["frames"]
    return range(end)


def measure_head(samples, decoded, state, size, name=None):
    """Intersect painted material across time so a stationary pointer can stay put."""
    common = {}
    clipped = set()
    painted_frames = []
    other_material = np.zeros((size, size), dtype=bool)
    for index, (groups, head_alpha) in samples.items():
        x, y = index % state["columns"] * size, index // state["columns"] * size
        rgba = np.asarray(decoded.crop((x, y, x + size, y + size)))
        painted = (head_alpha >= 128) & (rgba[:, :, 3] >= 128)
        if name in M9_HEAD_STATES:
            # Keep the six published M9 target rectangles reproducible.
            other_material |= rgba[:, :, 3].astype(int) - head_alpha >= 128
        else:
            other_material |= (rgba[:, :, 3] >= 128) & (head_alpha < 128)
        painted_frames.append(painted)
        for part, vertices in groups.items():
            if len(vertices) < 3:
                raise ValueError(f"No weighted {part} surface on frame {index}")
            hull = cv2.convexHull(np.rint(vertices).astype(np.int32))
            if ((name == "edge-peek-left" and hull[:, 0, 0].min() < 0) or
                    (name == "edge-peek-right" and hull[:, 0, 0].max() >= size)):
                clipped.add(part)
            mask = cv2.fillConvexPoly(np.zeros_like(head_alpha), hull, 1).astype(bool) & painted
            common[part] = common.get(part, True) & mask

    face = common["head"]
    ys, xs = np.nonzero(face)
    if not xs.size:
        raise ValueError("No common face in the stable frames")
    cx = int(np.median(xs))
    # Across the central jaw, keep the limit above the lowest shared facial ink.
    jaw_columns = face[:, max(0, cx - 5):min(size, cx + 6)]
    if not jaw_columns.any(axis=0).all():
        raise ValueError("No common jawline across the central face")
    chin = min(np.flatnonzero(column)[-1] for column in jaw_columns.T) - 2
    cy = (int(ys.min()) + 2 * chin) // 3
    ears = common["earL"] | common["earR"]
    ey, ex = np.nonzero(ears)
    if not ex.size:
        raise ValueError("No common ear surface")
    # Cut the ellipse above the earliest visible sleeve, collar or prop on any frame.
    yy, xx = np.ogrid[:size, :size]
    rx = (xs.max() - xs.min()) * 0.49
    ry = max(chin - cy, cy - ys.min())
    best_area = 0
    for width in np.linspace(rx, rx * 0.58, 12):
        face_target = ((xx - cx) / width) ** 2 + ((yy - cy) / ry) ** 2 < 1
        collisions = np.nonzero(other_material & face_target)[0]
        limit = min(chin, collisions.min() - 1) if collisions.size else chin
        area = np.count_nonzero(face_target & (yy <= limit))
        if limit > cy + 2 and area > best_area:
            best_area, radius, max_y = area, width, limit
    if not best_area:
        raise ValueError("Head target is occluded in the stable frames")
    ear_left, ear_right, ear_top = ex.min(), ex.max() + 1, ey.max() + 1
    if name == "rain-shelter":
        # The canopy sits above the outer fringe. Keep the strip over both ears
        # on the clear side of the stem, measured across every steady pose.
        clear = ~other_material[:ear_top].any(axis=0)
        runs = np.flatnonzero(np.diff(np.r_[False, clear[ear_left:ear_right], False]))
        spans = [(ear_left + a, ear_left + b) for a, b in runs.reshape(-1, 2)]
        spans = [(a, b) for a, b in spans if all(common[key][:ear_top, a:b].any()
                                                  for key in ("earL", "earR"))]
        if not spans:
            raise ValueError("No clear ear strip beside the parasol")
        ear_left, ear_right = max(spans, key=lambda span: ears[:, span[0]:span[1]].sum())
    blocked = np.nonzero(other_material[:, ear_left:ear_right])[0]
    if blocked.size:
        ear_top = min(ear_top, blocked.min())
    region = dict(centerX=cx, centerY=cy, radiusX=radius, radiusY=ry, maxY=max_y,
                  earMinX=ear_left, earMaxX=ear_right, earMaxY=ear_top)
    accepted = (yy <= max_y) & (
        (((xx - cx) / radius) ** 2 + ((yy - cy) / ry) ** 2 < 1) |
        ((yy < ear_top) & (xx >= ear_left) & (xx < ear_right)))
    if (accepted & other_material).any():
        raise ValueError("A body or prop pixel falls inside the head region")
    # Probe a fixed 5 × 5 patch on the face and each visible ear.
    probes = {}
    for part, mask in common.items():
        mask = mask & accepted
        if part == "head":
            px, py = cx, cy
        else:
            mask &= (yy < ear_top) & (xx >= ear_left) & (xx < ear_right)
            depth = cv2.distanceTransform(np.pad(mask, 1).astype(np.uint8), cv2.DIST_L2, 5)[1:-1, 1:-1]
            py, px = np.unravel_index(depth.argmax(), depth.shape)
        if not (2 <= px < size - 2 and 2 <= py < size - 2 and
                mask[py-2:py+3, px-2:px+3].all()):
            if part != "head" and part in clipped:
                continue
            raise ValueError(f"No stable opaque 5 × 5 patch for {part}")
        probes[part] = [int(px), int(py)]
    counts = [sum(int(p[y-2:y+3, x-2:x+3].sum()) for x, y in probes.values())
              for p in painted_frames]
    samples_per_frame = len(probes) * 25
    if len(probes) < 2 or any(n != samples_per_frame for n in counts):
        raise ValueError("At least one decoded head or ear probe missed")
    region = {key: round(float(value) / size, 6) for key, value in region.items()}
    if not all(0 <= v <= 1 for v in region.values()):
        raise ValueError(f"Head region outside the cell: {region}")
    return region, dict(frames=list(samples), hits=counts, samplesPerFrame=samples_per_frame, probes=probes,
                        nonHeadPixels=0)
