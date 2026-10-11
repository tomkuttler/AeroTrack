#!/usr/bin/env python3
"""Prepare a shared A319-100 airframe and Lufthansa paint for AeroTrack."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from paint_a320 import png, read_png
from lufthansa_colors import NAVY
from prepare_a380 import GLB, ROOT, RUNTIME, write_package, write_texture
from prepare_open_source_a320 import align, merge_material_parts, simplify


SOURCE = ROOT / "AssetSources/Models/A319"
AIRFRAME = "A319-100.usdz"
LUFTHANSA_PAINT = Path("Liveries/A319-100/lufthansa")


def sample(mask, u, v):
    height, width = mask.shape
    x = np.rint(np.clip(u, 0, 1) * (width - 1)).astype(int)
    y = np.rint(np.clip(v, 0, 1) * (height - 1)).astype(int)
    inside = (u >= 0) & (u <= 1) & (v >= 0) & (v <= 1)
    return (mask[y, x] / 255 * inside)[:, None]


def uv_triangle_samples(mesh, width, height):
    """Yield covered atlas pixels and their interpolated positions per triangle."""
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
        yield py[inside], px[inside], weights @ mesh["p"][face]


def lufthansa_texture(source, meshes, folder, *, paint_doors=False):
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

    # The front and rear doors share UVs. Bake their paint separately and
    # bind it only to the rear door material when applying the Lufthansa livery.
    for part in ((2, 3) if paint_doors else (18, 20, 21, 22)):
        mesh = meshes[part]
        if paint_doors:
            mesh = dict(mesh, f=mesh["f"][mesh["p"][mesh["f"], 2].mean(axis=1) >= 0])
        for rows, columns, positions in uv_triangle_samples(mesh, width, height):
            x, y, z = positions.T
            color = base[rows, columns].astype(float)
            if part in (20, 21):
                color[:] = NAVY
                # The crane faces the nose on both sides of the tail.
                alpha = sample(crane, (z - 12.83) / 2.3, (6.4 - y) / 2.3)
                color += (248 - color) * alpha
                tail[rows, columns] = True
            else:
                # +Z points aft. The blue band's leading edge moves toward the
                # nose as it descends from the fin root to the belly.
                forward_edge = 7.8 + 0.82 * y
                aft_edge = 14.2 + 0.30 * y
                band_distance = np.minimum(z - forward_edge, aft_edge - z)
                rear = np.clip(band_distance * 80 + 0.5, 0, 1)[:, None]
                if paint_doors:
                    # Carry the stripe across the rear doors and retain the
                    # source texture's hardware and panel shading.
                    door_shading = np.clip(color.mean(axis=1, keepdims=True) / 225, 0, 1.18)
                    color += (NAVY * door_shading - color) * rear
                else:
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

    path = folder / ("painted-rear-doors.png" if paint_doors else "painted-airframe.png")
    png(path, painted)
    return path.read_bytes()


def split_rear_doors(mesh, original):
    # The forward and rear doors share UVs. Match the source door vertices and
    # give only the rear faces their own paint slot on the shared airframe.
    door_parts = [original[i] for i in (2, 3)]
    door_vertices = np.concatenate([np.column_stack([p["p"], p["uv"]]) for p in door_parts]).astype(np.float32)
    vertices = np.ascontiguousarray(np.column_stack([mesh["p"], mesh["uv"]]), dtype=np.float32)
    row_type = np.dtype((np.void, vertices.dtype.itemsize * vertices.shape[1]))
    is_door = np.isin(vertices.view(row_type).ravel(), door_vertices.view(row_type).ravel())
    rear_doors = (is_door & (mesh["p"][:, 2] > 0))[mesh["f"]].all(axis=1)
    if not rear_doors.any():
        raise ValueError("Could not find the A319 rear doors in the simplified mesh")

    parts = []
    for material, faces in enumerate((mesh["f"][~rear_doors], mesh["f"][rear_doors])):
        used, indices = np.unique(faces, return_inverse=True)
        parts.append(dict(material=material, f=indices.reshape(-1, 3),
                          p=mesh["p"][used], n=mesh["n"][used], uv=mesh["uv"][used]))
    return parts


def write_lufthansa_paint(source, original, folder):
    folder.mkdir(parents=True, exist_ok=True)
    textures = {"M0": "basecolor.png", "M1": "rear-doors-basecolor.png"}
    for slot, filename in textures.items():
        paint = lufthansa_texture(source, original, folder.parent, paint_doors=slot == "M1")
        write_texture(source, 0, folder / filename, normalize_png=True, max_texture_size=2048, override=paint)
    recipe = {slot: {"baseColor": filename} for slot, filename in textures.items()}
    (folder / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")


def convert(meshoptimizer):
    source = GLB(SOURCE / "A319.glb")
    original = source.meshes()
    pivot, scale = align(original, (0.17, 0.29), 33.84)
    meshes = merge_material_parts(original)
    simplify(meshes, meshoptimizer, preserve_livery=False)
    materials = source.doc["materials"]
    if len(meshes) != 1 or len(materials) != 1:
        raise ValueError("Expected one textured A319 mesh and material before splitting the rear doors")
    parts = split_rear_doors(meshes[0], original)
    # Both slots use the original paint and normal map until a livery is applied.
    materials.append(dict(materials[0]))
    points = np.concatenate([part["p"] for part in parts])

    with tempfile.TemporaryDirectory(prefix="aerotrack-a319-") as path:
        folder = Path(path)
        package = folder / AIRFRAME
        write_package(source, parts, package, normalize_png=True, max_texture_size=2048)
        write_lufthansa_paint(source, original, folder / LUFTHANSA_PAINT)
        shutil.copyfile(package, RUNTIME / AIRFRAME)
        shutil.copytree(folder / LUFTHANSA_PAINT, RUNTIME / LUFTHANSA_PAINT, dirs_exist_ok=True)

    return dict(source="A319.glb", sha256=hashlib.sha256(source.raw).hexdigest(),
                runtime=AIRFRAME, materialOverrides=dict(lufthansa=str(LUFTHANSA_PAINT / "materials.json")),
                sourceTriangles=sum(len(mesh["f"]) for mesh in original),
                triangles=sum(len(part["f"]) for part in parts), meshes=len(parts),
                sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(axis=0).tolist(), points.max(axis=0).tolist()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path)
    args = parser.parse_args()
    if not args.meshoptimizer.is_file():
        parser.error("--meshoptimizer must point to the installed simplifier module")
    manifest = convert(args.meshoptimizer)
    (SOURCE / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f'{AIRFRAME}: {manifest["sourceTriangles"]:,} → {manifest["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
