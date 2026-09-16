#!/usr/bin/env python3
"""Optimize the supplied A319 and bake a Lufthansa livery into its UV atlas."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

import numpy as np

from paint_a320 import png
from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts, simplify


SOURCE = ROOT / "AssetSources/OpenSource/A319"
NAVY = np.array([10, 29, 61])


def read_png(data, channels):
    width, height = struct.unpack_from(">II", data, 16)
    mode = "rgba" if channels == 4 else "rgb"
    raw = subprocess.run(["magick", "png:-", "-depth", "8", f"{mode}:-"],
                         input=data, stdout=subprocess.PIPE, check=True).stdout
    return np.frombuffer(raw, dtype=np.uint8).reshape(height, width, channels)


def sample(mask, u, v):
    height, width = mask.shape
    x = np.rint(np.clip(u, 0, 1) * (width - 1)).astype(int)
    y = np.rint(np.clip(v, 0, 1) * (height - 1)).astype(int)
    inside = (u >= 0) & (u <= 1) & (v >= 0) & (v <= 1)
    return (mask[y, x] / 255 * inside)[:, None]


def lufthansa_texture(source, meshes, folder):
    image = source.doc["images"][0]
    view = source.doc["bufferViews"][image["bufferView"]]
    start = view.get("byteOffset", 0)
    base = read_png(bytes(source.binary[start:start + view["byteLength"]]), 3)
    painted = base.copy()
    height, width, _ = base.shape
    covered = np.zeros((height, width), dtype=bool)
    tail = np.zeros_like(covered)
    crane = read_png((SOURCE / "artwork/crane.png").read_bytes(), 4)[:, :, 3]
    wordmark = read_png((SOURCE / "artwork/wordmark.png").read_bytes(), 4)[:, :, 3]

    # These parts are the tail cone, rudder, fin and exterior fuselage in A319.glb.
    for part in (18, 20, 21, 22):
        mesh = meshes[part]
        uv = mesh["uv"] * [width - 1, height - 1]
        for face in mesh["f"]:
            a, b, c = uv[face]
            edge1, edge2 = b - a, c - a
            determinant = edge1[0] * edge2[1] - edge1[1] * edge2[0]
            if abs(determinant) < 1e-8:
                continue
            left, top = np.maximum(np.floor(uv[face].min(axis=0)).astype(int), 0)
            right, bottom = np.minimum(np.ceil(uv[face].max(axis=0)).astype(int), [width - 1, height - 1])
            px, py = np.meshgrid(np.arange(left, right + 1), np.arange(top, bottom + 1))
            dx, dy = px - a[0], py - a[1]
            s = (dx * edge2[1] - dy * edge2[0]) / determinant
            t = (edge1[0] * dy - edge1[1] * dx) / determinant
            inside = (s >= -1e-6) & (t >= -1e-6) & (s + t <= 1.000001)
            weights = np.column_stack([1 - s[inside] - t[inside], s[inside], t[inside]])
            x, y, z = (weights @ mesh["p"][face]).T
            rows, columns = py[inside], px[inside]
            color = base[rows, columns].astype(float)
            if part in (20, 21):
                color[:] = NAVY
                # The crane faces the nose on both sides of the tail.
                alpha = sample(crane, (z - 12.83) / 2.3, (6.4 - y) / 2.3)
                color += (248 - color) * alpha
                tail[rows, columns] = True
            else:
                rear = np.clip((z - (13.2 - 1.4 * y)) * 80 + 0.5, 0, 1)[:, None]
                color += (NAVY - color) * rear
                if part == 22:
                    # The two sides need opposite horizontal directions for readable titles.
                    u = np.where(x < 0, (z + 10.8) / 6.1, (-z - 4.7) / 6.1)
                    alpha = sample(wordmark, u, (1.78 - y) / 0.91)
                    alpha *= (np.abs(x) > 0.85)[:, None]
                    color += (NAVY - color) * alpha
            painted[rows, columns] = color.astype(np.uint8)
            covered[rows, columns] = True

    # Extend the paint into the fin islands' margins for filtered UV samples.
    for _ in range(5):
        old = tail.copy()
        for axis, shift in ((0, 1), (0, -1), (1, 1), (1, -1)):
            fill = np.roll(old, shift, axis=axis) & ~covered
            painted[fill] = np.roll(painted, shift, axis=axis)[fill]
            covered[fill] = True
            tail[fill] = True

    path = folder / "lufthansa-basecolor.png"
    png(path, painted)
    return path.read_bytes()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path)
    args = parser.parse_args()
    if not args.meshoptimizer.is_file():
        parser.error("--meshoptimizer must point to the installed simplifier module")
    source = GLB(SOURCE / "A319.glb")
    original = source.meshes()
    pivot, scale = align(original, (0.17, 0.29), 33.84)
    meshes = merge_material_parts(original)
    simplify(meshes, args.meshoptimizer, preserve_livery=False)
    points = np.concatenate([mesh["p"] for mesh in meshes])

    records = []
    with tempfile.TemporaryDirectory(prefix="aerotrack-a319-") as path:
        folder = Path(path)
        paint = lufthansa_texture(source, original, folder)
        for variant, overrides in [("generic", None), ("lufthansa", {0: paint})]:
            package = folder / variant / f"OpenSource-A319-{variant}.usdz"
            write_package(source, meshes, package, normalize_png=True, max_texture_size=2048,
                          texture_overrides=overrides)
            shutil.copyfile(package, RUNTIME / package.name)
            records.append(dict(runtime=package.name, bytes=package.stat().st_size))

    manifest = dict(source="A319.glb", sha256=hashlib.sha256(source.raw).hexdigest(),
                    sourceTriangles=sum(len(mesh["f"]) for mesh in original),
                    triangles=sum(len(mesh["f"]) for mesh in meshes),
                    sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                    bounds=[points.min(axis=0).tolist(), points.max(axis=0).tolist()], variants=records)
    (SOURCE / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f'{manifest["sourceTriangles"]:,} → {manifest["triangles"]:,} triangles per variant')


if __name__ == "__main__":
    main()
