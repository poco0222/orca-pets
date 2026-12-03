"""Bake edited OpenBone artwork using the desktop manifest's actual sample times."""
import argparse
import base64
import io
import json
from pathlib import Path
import subprocess

import cv2
import numpy as np
from apng import APNG, PNG
from PIL import Image
from pillow_heif import from_pillow, open_heif

SCALE = 3
CELL = 384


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
    layer = Image.fromarray(pixels, "RGBa").convert("RGBA")
    canvas.alpha_composite(layer, tuple(low))


def export(project_path, manifest_path, destination, states=()):
    project = json.loads(project_path.read_text())
    manifest = json.loads(manifest_path.read_text())
    sheets = json.loads(subprocess.check_output([
        "node", str(Path(__file__).with_name("poses.mjs")), str(project_path), str(manifest_path), *states
    ]))
    if (project["width"], project["height"]) != (CELL, CELL):
        raise ValueError("Expected a 384 × 384 project.")
    textures = {}
    for image in project["images"]:
        data = base64.b64decode(image["src"].split(",", 1)[1])
        textures[image["id"]] = np.array(Image.open(io.BytesIO(data)).convert("RGBa"))
    origin = [project["originX"], project["originY"]]
    for name, frames in sheets.items():
        state = manifest["states"][name]
        if len(frames) != state["frames"] or len(frames) != 30:
            raise ValueError(f"Expected 30 cells for {name}.")
        sheet = Image.new("RGBA", (CELL * state["columns"], CELL * state["rows"]))
        for index, parts in enumerate(frames):
            canvas = Image.new("RGBA", (CELL * SCALE, CELL * SCALE))
            for part in parts:
                draw_mesh(canvas, part, textures[part["image"]], origin)
            cell = canvas.resize((CELL, CELL), Image.Resampling.LANCZOS)
            sheet.paste(cell, (index % state["columns"] * CELL, index // state["columns"] * CELL))
        path = destination / state["sheet"]
        path.parent.mkdir(parents=True, exist_ok=True)
        from_pillow(sheet).save(path, quality=-1, enc_params={"preset": "medium", "chroma": "444"})
        decoded = open_heif(path).to_pillow()
        if not np.array_equal(np.array(decoded.getchannel("A")), np.array(sheet.getchannel("A"))):
            raise ValueError(f"Alpha changed after encoding {name}.")
        if name == "idle":
            animation = APNG()
            for index, duration in enumerate(state["frameDurationsMs"]):
                x, y = index % state["columns"] * CELL, index // state["columns"] * CELL
                frame = decoded.crop((x, y, x + CELL, y + CELL))
                data = io.BytesIO()
                frame.save(data, format="PNG")
                animation.append(PNG.from_bytes(data.getvalue()), delay=duration, delay_den=1000,
                                 blend_op=0, depose_op=0)
            animation.save(str(destination / "miko-fox-animated.png"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--states", nargs="+", choices=("idle", "running", "waiting", "review", "failed"))
    args = parser.parse_args()
    export(args.project, args.manifest, args.output, args.states or ())
