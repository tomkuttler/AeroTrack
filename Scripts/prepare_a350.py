#!/usr/bin/env python3
"""Prepare the shared A350-1000 airframe and Lufthansa paint for AeroTrack."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from paint_a320 import png
from prepare_a319 import NAVY, read_png, sample, uv_triangle_samples
from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts, simplify


SOURCE = ROOT / "AssetSources/OpenSource/A350"
AIRFRAME = "A350-1000.usdz"
LUFTHANSA_PAINT = Path("Liveries/A350-1000/lufthansa")
LENGTH_METERS = 73.78
TEXTURE = "A350_1000_XWB_Texture_0.png"
ARTWORK = ROOT / "AssetSources/OpenSource/A319/artwork"
TAIL_LOGO_CENTER_Y = 7.0
TAIL_LOGO_CENTER_Z = 31.95
TAIL_LOGO_DIAMETER = 3.85


def lufthansa_paint(atlas, meshes, path):
    """Bake the standard Lufthansa paint into the original A350 UV islands."""
    base = read_png(atlas, 3)
    height, width, _ = base.shape
    painted = base.copy()
    covered = np.zeros((height, width), dtype=bool)
    changed = np.zeros_like(covered)
    crane = read_png((ARTWORK / "crane.png").read_bytes(), 4)[:, :, 3]
    wordmark = read_png((ARTWORK / "wordmark.png").read_bytes(), 4)[:, :, 3]

    # The shell and both textured fin parts have distinct UV islands.
    for part in (8, 4, 7):
        for rows, columns, positions in uv_triangle_samples(meshes[part], width, height):
            x, y, z = positions.T
            color = base[rows, columns].astype(float)
            # The stripe's leading edge advances toward the nose as it
            # descends. Keep the white tailcone beyond the second edge.
            front = 23.55 + 0.83 * np.minimum(y, 2.7)
            back = 31.9 + 0.31 * y
            stripe = np.minimum(z - front, back - z) if part == 8 else z - front
            alpha = np.clip(stripe * 60 + 0.5, 0, 1)[:, None]
            # Carry panel and door details through the navy paint.
            luminance = color.mean(axis=1, keepdims=True) / 255
            blue = NAVY * (0.78 + 0.22 * luminance) + 24 * (1 - luminance)
            color += (blue - color) * alpha

            # Opposite UV islands need opposite horizontal directions in
            # world space so both titles read correctly and cranes face forward.
            if part == 8:
                side = (np.abs(x) > 0.85)[:, None]
                title_u = np.where(x < 0, (z + 28.65) / 7.35, (-z - 21.30) / 7.35)
                title = sample(wordmark, title_u, (2.32 - y) / 1.22) * side
                nose_u = np.where(x < 0, (z + 33.88) / 0.80, (-z - 33.08) / 0.80)
                nose = sample(crane, nose_u, (0.02 - y) / 0.80) * side
                color += (NAVY - color) * np.maximum(title, nose)
            else:
                # Center the ring vertically on the fin and between its swept
                # edges, rather than placing it down against the tail root.
                half = TAIL_LOGO_DIAMETER / 2
                tail_u = 0.5 + np.where(x < 0, z - TAIL_LOGO_CENTER_Z,
                                       TAIL_LOGO_CENTER_Z - z) / TAIL_LOGO_DIAMETER
                tail = sample(crane, tail_u, (TAIL_LOGO_CENTER_Y + half - y) / TAIL_LOGO_DIAMETER)
                color += (248 - color) * tail
            result = np.rint(color).astype(np.uint8)
            # Tiny nose triangles overlap the fuselage's UVs. An unpainted
            # triangle must not erase lettering already baked into that atlas.
            modified = np.any(result != base[rows, columns], axis=1)
            painted[rows[modified], columns[modified]] = result[modified]
            covered[rows, columns] = True
            changed[rows[modified], columns[modified]] = True

    # Extend changed texels into the UV margins for filtered samples.
    for _ in range(4):
        previous = changed.copy()
        for axis, shift in ((0, 1), (0, -1), (1, 1), (1, -1)):
            fill = np.roll(previous, shift, axis=axis) & ~covered
            painted[fill] = np.roll(painted, shift, axis=axis)[fill]
            covered[fill] = True
            changed[fill] = True
    png(path, painted)


def convert(meshoptimizer):
    filename = "A350-1000.glb"
    source = GLB(SOURCE / filename)
    atlas = (SOURCE / TEXTURE).read_bytes()
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)

    # Remove the source scene's display yaw, then turn its +X nose to -Z.
    scene_root = source.doc["scenes"][source.doc.get("scene", 0)]["nodes"][0]
    display_rotation = np.asarray(source.doc["nodes"][scene_root]["matrix"]).reshape(4, 4).T[:3, :3]
    nose_forward = np.array([[0, 0, 1], [0, 1, 0], [-1, 0, 0]])
    pivot, scale = align(meshes, (0.16, 0.32), LENGTH_METERS, nose_forward @ display_rotation.T)
    original = meshes

    # The separate atlas maps to the source's first material. Retain its
    # original UVs through simplification and keep the other two solid colors.
    doc = source.doc
    doc["images"] = [{"mimeType": "image/png"}]
    doc["textures"] = [{"source": 0, "sampler": 0}]
    doc["samplers"] = [{"wrapS": 33071, "wrapT": 33071}]
    doc["materials"][0]["pbrMetallicRoughness"]["baseColorTexture"] = {"index": 0}
    for material in doc["materials"][:2]:
        material["pbrMetallicRoughness"].update(metallicFactor=0.0, roughnessFactor=0.45)
    for mesh in meshes:
        if mesh["material"] != 0:
            mesh["uv"] = None
    meshes = merge_material_parts(meshes)
    simplify(meshes, meshoptimizer, preserve_livery=False, reduction=6)

    with tempfile.TemporaryDirectory(prefix="aerotrack-a350-") as folder:
        folder = Path(folder)
        package = folder / AIRFRAME
        write_package(source, meshes, package, texture_overrides={0: atlas})
        livery = folder / LUFTHANSA_PAINT
        livery.mkdir(parents=True)
        lufthansa_paint(atlas, original, livery / "basecolor.png")
        recipe = {"M0": {"baseColor": "basecolor.png"}}
        (livery / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
        shutil.copyfile(package, RUNTIME / AIRFRAME)
        shutil.copytree(livery, RUNTIME / LUFTHANSA_PAINT, dirs_exist_ok=True)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    return dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=AIRFRAME,
                texture=TEXTURE, textureSHA256=hashlib.sha256(atlas).hexdigest(),
                materialOverrides=dict(lufthansa=str(LUFTHANSA_PAINT / "materials.json")),
                sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                meshes=len(meshes), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(0).tolist(), points.max(0).tolist()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path, help="Path to meshoptimizer/index.js")
    args = parser.parse_args()
    record = convert(args.meshoptimizer)
    (SOURCE / "manifest.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{AIRFRAME}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
