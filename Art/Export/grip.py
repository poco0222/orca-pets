"""Register a grabbed point in the neutral pose to the same painted surface in each cell."""
import base64
import numpy as np


def grip_offsets(frames, neutral_index, textures, origin):
    # Normalized screen locations shared with PetContentView. At 128 pt the grid is 5⅓ pt.
    axis = np.linspace(0, 384, 25)
    grid = np.stack(np.meshgrid(axis, axis), axis=-1).reshape(-1, 2)
    samples = np.zeros((len(frames), len(grid), 2))
    visible = np.zeros(len(grid), dtype=bool)
    by_slot = [{item["slot"]: item for item in frame} for frame in frames]
    for item in frames[neutral_index]:
        image = textures[item["image"]]
        positions = np.array([frame[item["slot"]]["xy"] for frame in by_slot]).reshape(len(frames), -1, 2) * [1, -1] + origin
        uv = np.array(item["uv"]).reshape(-1, 2) * [image.shape[1], image.shape[0]]
        for tri in np.array(item["triangles"]).reshape(-1, 3):
            a, b, c = positions[neutral_index, tri]
            matrix = np.stack([b-a, c-a], axis=-1)
            if abs(np.linalg.det(matrix)) < 1e-7:
                continue
            basis = (grid-a) @ np.linalg.inv(matrix).T
            weights = np.column_stack([1-basis.sum(axis=1), basis])
            ids = np.flatnonzero((weights >= -1e-6).all(axis=1))
            if not len(ids):
                continue
            texels = (weights[ids] @ uv[tri]).astype(int)
            x, y = np.clip(texels, [0, 0], [image.shape[1]-1, image.shape[0]-1]).T
            ids = ids[image[y, x, 3] > 96]
            # Draw order chooses the visible material at overlapping sleeves, skirt and tail.
            samples[:, ids] = np.einsum('ij,fjk->fik', weights[ids], positions[:, tri]) - grid[ids]
            visible[ids] = True
    # Extend edge values into empty areas to avoid pulling a grip towards zero at the silhouette.
    anchors = np.flatnonzero(visible)
    nearest = np.linalg.norm(grid[:, None] - grid[anchors], axis=-1).argmin(axis=1)
    data = np.rint(samples[:, anchors[nearest]])
    return [base64.b64encode(frame.astype("<i2").tobytes()).decode() for frame in data]
