"""Bake edited OpenBone artwork using the desktop manifest's actual sample times."""
import argparse
import base64
import io
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

import cv2
import numpy as np
from apng import APNG, PNG
from grip import grip_offsets
from head_region import M9_HEAD_STATES, measure_head, stable_frames
from PIL import Image
from pillow_heif import from_pillow, open_heif
from pillow_heif.constants import HeifChannel, HeifChroma, HeifColorspace, HeifCompressionFormat
from pillow_heif.misc import CtxEncode

SCALE = 3
CELL = 384
HEAD_STATES = M9_HEAD_STATES | {"rain-shelter", "cheer-jump", "tail-grooming", "sneak-snack",
                                "edge-peek-left", "edge-peek-right", "tiptoe-left", "tiptoe-right"}
HEAD_INK = dict.fromkeys(("head", "expr", "eyes", "mouth"), (255, 0, 0))
HEAD_INK.update(earL=(0, 255, 0), earR=(0, 0, 255))


def save_legacy_colors(sheet, path, state, idle_entry=None):
    """Match the M7 scalar BT.601 rounding, including exact half-luma ties."""
    pixels = np.asarray(sheet)
    red, green, blue = np.moveaxis(pixels[:, :, :3].astype(np.float32), -1, 0)
    kr, kb = np.float32(.299), np.float32(.114)
    kg = np.float32(1) - kr - kb
    y = red * kr + green * kg + blue * kb
    if idle_entry is not None:
        # This join matches the M9 idle sheet's two fused multiply-adds.
        x0, y0 = idle_entry % state["columns"] * CELL, idle_entry // state["columns"] * CELL
        cell = np.s_[y0:y0 + CELL, x0:x0 + CELL]
        rg = (red[cell].astype(np.float64) * kr + green[cell] * kg).astype(np.float32)
        y[cell] = blue[cell].astype(np.float64) * kb + rg
    cb = red * (-kr / (1 - kb) / 2) + green * (-kg / (1 - kb) / 2) + blue * .5 + 128
    cr = red * .5 + green * (-kg / (1 - kr) / 2) + blue * (-kb / (1 - kr) / 2) + 128
    encoder = CtxEncode(HeifCompressionFormat.HEVC, quality=-1, chroma=444, enc_params={"preset": "medium"})
    image = encoder.ctx_write.create_image(sheet.size, HeifColorspace.YCBCR, HeifChroma.CHROMA_444, 0)
    for channel, plane in ((HeifChannel.CHANNEL_Y, y), (HeifChannel.CHANNEL_CB, cb),
                           (HeifChannel.CHANNEL_CR, cr)):
        data = np.clip(plane + .5, 0, 255).astype(np.uint8).tobytes()
        image.add_plane_l(sheet.size, 8, 8, data, 0, channel)
    image.add_plane_l(sheet.size, 8, 8, pixels[:, :, 3].tobytes(), 0, HeifChannel.CHANNEL_ALPHA)
    image.set_nclx_profile(1, 13, 6, 1)
    image.encode(encoder.ctx_write, True, True, 1, 13, 6, 1, 1)
    encoder.save(path)


def draw_mesh(canvas, item, texture, origin):
    vertices = np.array(item["xy"]).reshape(-1, 2) * [1, -1] + origin
    vertices = vertices * SCALE - 0.5
    uv = np.array(item["uv"]).reshape(-1, 2) * [texture.shape[1], texture.shape[0]] - 0.5
    low = np.maximum(0, np.floor(vertices.min(0)).astype(int))
    high = np.minimum(CELL * SCALE - 1, np.ceil(vertices.max(0)).astype(int))
    width, height = high - low + 1
    if width <= 0 or height <= 0:
        return
    # Map the triangles into one UV surface first. Sampling each triangle as a
    # separate antialiased polygon would draw hairline seams across the sleeves.
    uv_map = np.full((height, width, 2), -5, dtype=np.float32)
    for ids in np.array(item["triangles"]).reshape(-1, 3):
        triangle = vertices[ids] - low
        left, top = np.maximum(0, np.floor(triangle.min(0)).astype(int))
        right, bottom = np.minimum([width - 1, height - 1], np.ceil(triangle.max(0)).astype(int))
        if right < left or bottom < top:
            continue
        ab, ac = triangle[1:] - triangle[0]
        determinant = ab[0] * ac[1] - ab[1] * ac[0]
        if abs(determinant) < 1e-6:
            continue
        py, px = np.ogrid[top:bottom+1, left:right+1]
        dx, dy = px - triangle[0, 0], py - triangle[0, 1]
        u = (dx * ac[1] - dy * ac[0]) / determinant
        v = (ab[0] * dy - ab[1] * dx) / determinant
        inside = (u >= -1e-6) & (v >= -1e-6) & (u + v <= 1 + 1e-6)
        a, b, c = uv[ids]
        tile = uv_map[top:bottom+1, left:right+1]
        tile[inside] = a + u[inside, None] * (b-a) + v[inside, None] * (c-a)
    pixels = cv2.remap(texture, uv_map, None, cv2.INTER_LINEAR, borderMode=cv2.BORDER_CONSTANT)
    layer = Image.frombytes("RGBa", (width, height), pixels.tobytes()).convert("RGBA")
    canvas.alpha_composite(layer, tuple(low))
    return layer, tuple(low)


def fit_layered_ears(samples, ear_ink, sheet, state):
    # A high ribbon can cut off the lower, far ear when both ears share one hit rectangle.
    # Keep the widest clear span that still contains a common 5 × 5 patch on each ear.
    kernel = np.ones((5, 5), np.uint8)
    cores = [cv2.erode(ink.astype(np.uint8), kernel) for ink in ear_ink.values()]
    if not all(core.any() for core in cores):
        return  # The regular material and probe checks report an unmeasurable pose.
    depth = max(np.nonzero(core)[0].min() for core in cores) + 3
    blocked = np.zeros(CELL, dtype=bool)
    for index, (_, mask) in samples.items():
        x, y = index % state["columns"] * CELL, index // state["columns"] * CELL
        alpha = np.asarray(sheet.crop((x, y, x + CELL, y + depth)).getchannel("A"))
        blocked |= ((alpha >= 128) & (mask[:depth] < 128)).any(axis=0)
    spans = np.flatnonzero(np.diff(np.r_[False, ~blocked, False])).reshape(-1, 2)
    valid = [(a, b) for a, b in spans if b - a >= 5 and
             all(core[:depth-2, a+2:b-2].any() for core in cores)]
    if not valid:
        return
    left, right = max(valid, key=lambda span: span[1] - span[0])
    for points, _ in samples.values():
        for group in ear_ink:
            surface = cv2.fillConvexPoly(np.zeros((CELL, CELL), np.uint8), points[group], 1)
            surface[:, :left] = surface[:, right:] = 0
            points[group] = cv2.convexHull(cv2.findNonZero(surface)).reshape(-1, 2)


def bake(project_path, manifest_path, destination, states):
    project = json.loads(project_path.read_text())
    manifest = json.loads(manifest_path.read_text())
    motion_project = any(clip["id"] == "dragged" for clip in project["animations"])
    pickup_states = [name for name in ("running-left", "running-right", "tiptoe-left", "tiptoe-right")
                     if name in manifest["states"]]
    update_grip = motion_project and (not states or "dragged" in states or
                                      any(s in states for s in pickup_states))
    sample_states = list(states)
    if update_grip and sample_states:
        sample_states = list(dict.fromkeys([*states, "dragged", *pickup_states]))
    sheets = json.loads(subprocess.check_output([
        "node", str(Path(__file__).with_name("poses.mjs")), str(project_path), str(manifest_path), *sample_states
    ]))
    if (project["width"], project["height"]) != (CELL, CELL) or (
            manifest["frameWidth"], manifest["frameHeight"]) != (CELL, CELL):
        raise ValueError("Expected a 384 × 384 project.")
    textures = {}
    for image in project["images"]:
        data = base64.b64decode(image["src"].split(",", 1)[1])
        textures[image["id"]] = np.array(Image.open(io.BytesIO(data)).convert("RGBa"))
    origin = [project["originX"], project["originY"]]
    layered_head = {"earL", "earR"} <= {slot["id"] for slot in project["skeleton"]["slots"]}
    if update_grip:
        setup = sheets.pop("setupPose")
        drag = manifest["states"]["dragged"]
        neutral = sheets["dragged"][drag["dragNeutralFrame"]]
        drag["dragGripOffsets"] = grip_offsets(sheets["dragged"], drag["dragNeutralFrame"], textures, origin)
        # Register the first pickup too, including grabs on a shoe halfway through its stride.
        sources = {"idle": [setup], **{n: sheets[n] for n in pickup_states}}
        drag.setdefault("dragPickupOffsets", {}).update({
            name: [grip_offsets([source, neutral], 0, textures, origin)[1] for source in poses]
            for name, poses in sources.items()
        })
    for name in states or sheets:
        if name not in sheets:
            raise ValueError(f"No editable clip for {name} in {project_path.name}.")
        frames = sheets[name]
        state = manifest["states"][name]
        if len(frames) != state["frames"] or not 1 <= len(frames) <= state["columns"] * state["rows"]:
            raise ValueError(f"Invalid number of cells for {name}.")
        measure = "headHitRegion" in state or (manifest["version"] >= 4 and (layered_head or name in HEAD_STATES))
        inspect = stable_frames(state, name) if measure else ()
        if measure and layered_head and name == "running":
            inspect = range(state["workEntryStartFrame"])
        if measure and layered_head and name == "jumping":
            inspect = range(state["landingHoldFrameIndex"], state["frames"])
        if measure and layered_head and name == "startled":
            inspect = range(1)
        samples = {}
        ear_ink = {}
        sheet = Image.new("RGBA", (CELL * state["columns"], CELL * state["rows"]))
        for index, parts in enumerate(frames):
            canvas = Image.new("RGBA", (CELL * SCALE, CELL * SCALE))
            head_mask = None
            points = {}
            for part in parts:
                rendered = draw_mesh(canvas, part, textures[part["image"]], origin)
                if index not in inspect or rendered is None:
                    continue
                layer, xy = rendered
                if layered_head and part["slot"] in HEAD_INK:
                    points.update(part.get("headPoints", {}))
                    if head_mask is None:
                        head_mask = Image.new("RGB", canvas.size)
                    head_mask.paste(HEAD_INK[part["slot"]], (*xy, xy[0] + layer.width, xy[1] + layer.height),
                                    layer.getchannel("A"))
                elif part["slot"] == "head":
                    points = part["headPoints"]
                    head_mask = Image.new("L", canvas.size)
                    head_mask.paste(layer.getchannel("A"), xy)
                elif head_mask is not None and part["slot"] not in ("eyes", "mouth"):
                    head_mask.paste(0, (*xy, xy[0] + layer.width, xy[1] + layer.height), layer.getchannel("A"))
            if index in inspect:
                if head_mask is None:
                    raise ValueError(f"Missing head slot in {name}[{index}]")
                mask = np.array(head_mask.resize((CELL, CELL), Image.Resampling.LANCZOS))
                if layered_head:
                    # An ear's rectangular attachment extends behind the bangs. Use only visible ink
                    # within its deformed geometry when measuring the two independent ear targets.
                    for channel, group in enumerate(("head", "earL", "earR")):
                        hull = cv2.convexHull(np.rint(points[group]).astype(np.int32))
                        surface = cv2.fillConvexPoly(np.zeros((CELL, CELL), np.uint8), hull, 1)
                        visible = cv2.findNonZero(surface & (mask[:, :, channel] >= 128))
                        if visible is None:
                            raise ValueError(f"No visible {group} in {name}[{index}]")
                        points[group] = cv2.convexHull(visible).reshape(-1, 2)
                        if group != "head":
                            ink = (surface != 0) & (mask[:, :, channel] >= 128)
                            ear_ink[group] = ear_ink.get(group, True) & ink
                    mask = mask.sum(axis=2).clip(0, 255).astype(np.uint8)
                samples[index] = points, mask
            cell = canvas.resize((CELL, CELL), Image.Resampling.LANCZOS)
            sheet.paste(cell, (index % state["columns"] * CELL, index // state["columns"] * CELL))
        relative = state["sheet"]
        if (not relative.strip() or relative.startswith(("/", "~")) or "\\" in relative or
                "\0" in relative or ".." in Path(relative).parts):
            raise ValueError(f"Unsafe sheet path for {name}: {relative!r}")
        path = destination / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        yawn = (state.get("slices") or {}).get("yawn")
        if name == "rain-shelter" or (name == "sleeping" and yawn and not layered_head):
            save_legacy_colors(sheet, path, state, yawn["startFrame"] if yawn else None)
        else:
            from_pillow(sheet).save(path, quality=-1, chroma=444, enc_params={"preset": "medium"},
                                    color_primaries=1, transfer_characteristics=13, matrix_coefficients=6,
                                    full_range_flag=1, save_nclx_profile=True)
        encoded = open_heif(path)
        if encoded.info.get("chroma") != 444 or encoded.size != sheet.size:
            raise ValueError(f"Wrong encoded chroma or sheet dimensions for {name}.")
        decoded = encoded.to_pillow()
        if not np.array_equal(np.array(decoded.getchannel("A")), np.array(sheet.getchannel("A"))):
            raise ValueError(f"Alpha changed after encoding {name}.")
        print(f"{name}: {len(frames)} cells, {decoded.width} x {decoded.height}, 4:4:4, 0 alpha differences", flush=True)
        if samples:
            if ear_ink:
                fit_layered_ears(samples, ear_ink, decoded, state)
            state["headHitRegion"], report = measure_head(samples, decoded, state, CELL, name)
            if layered_head:
                # The fitted ellipse uses integer sample indices. AppKit probes pixel centers.
                region = state["headHitRegion"]
                for axis in ("centerX", "centerY"):
                    region[axis] = round((round(region[axis] * CELL) + 0.5) / CELL, 6)
            print(json.dumps(dict(state=name, headHitRegion=state["headHitRegion"], **report)), flush=True)
        if name == "idle":
            animation = APNG()
            for index, duration in enumerate(state["frameDurationsMs"][:30]):
                x, y = index % state["columns"] * CELL, index // state["columns"] * CELL
                frame = decoded.crop((x, y, x + CELL, y + CELL))
                data = io.BytesIO()
                frame.save(data, format="PNG")
                animation.append(PNG.from_bytes(data.getvalue()), delay=duration, delay_den=1000,
                                 blend_op=0, depose_op=0)
            animation.save(str(destination / "miko-fox-animated.png"))
    if update_grip or any("headHitRegion" in manifest["states"][n] for n in (states or sheets)):
        (destination / manifest_path.name).write_text(
            json.dumps(manifest, indent=2, ensure_ascii=False, separators=(",", " : "), sort_keys=True) + "\n"
        )


def export(project_path, manifest_path, destination, states=()):
    destination.mkdir(parents=True, exist_ok=True)
    # A failed slice or alpha check must not replace a working asset pack.
    with TemporaryDirectory(dir=destination) as scratch:
        staging = Path(scratch)
        bake(project_path, manifest_path, staging, states)
        files = sorted((p for p in staging.rglob("*") if p.is_file()),
                       key=lambda p: p.name == manifest_path.name)
        outputs = [(p, destination / p.relative_to(staging)) for p in files]
        for _, output in outputs:
            if destination.resolve() not in output.resolve().parents:
                raise ValueError(f"Output escapes the asset directory: {output}")
        for source, output in outputs:
            output.parent.mkdir(parents=True, exist_ok=True)
            source.replace(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--states", nargs="+", metavar="STATE", help="Export only these clips from the project.")
    args = parser.parse_args()
    export(args.project, args.manifest, args.output, args.states or ())
