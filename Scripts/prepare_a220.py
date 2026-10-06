#!/usr/bin/env python3
"""Build a plain white A220-300 from the supplied mesh."""

import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from paint_a320 import png
from prepare_a319 import read_png
from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts


SOURCE = ROOT / "AssetSources/Models/A220"
LENGTH_METERS = 38.70
PAINT_HEIGHT_METERS = 4.0
COCKPIT_ATLAS_BOUNDS = (600, 3660, 1980, 4010)


def cabin_paint(z, y, doors, windows):
    """Draw the glazing and door seams on a white side-elevation atlas."""
    pixels = np.full((len(y), len(z), 3), 255, dtype=np.uint8)

    def rounded_rectangle(center_z, center_y, w, h, radius, color):
        rows = np.flatnonzero(np.abs(y - center_y) < h / 2 + 0.02)
        columns = np.flatnonzero(np.abs(z - center_z) < w / 2 + 0.02)
        dy = y[rows, None] - center_y
        dx = z[None, columns] - center_z
        distance = np.hypot(np.maximum(np.abs(dx) - w / 2 + radius, 0),
                            np.maximum(np.abs(dy) - h / 2 + radius, 0)) - radius
        opacity = np.clip(0.5 - distance / 0.028, 0, 1)[..., None]
        region = np.ix_(rows, columns)
        pixels[region] = np.rint(pixels[region] * (1 - opacity) + np.asarray(color) * opacity)

    for station, elevation, w, h in doors:
        rounded_rectangle(station, elevation, w, h, 0.12, (146, 152, 157))
        rounded_rectangle(station, elevation, w - 0.075, h - 0.075, 0.09, (251, 251, 251))

    for station, elevation in windows:
        rounded_rectangle(station, elevation, 0.30, 0.40, 0.12, (133, 153, 160))
        rounded_rectangle(station, elevation, 0.24, 0.34, 0.09, (48, 70, 81))
    return pixels


def fuselage_texture(path):
    width, height = 2048, 256
    z = ((np.arange(width) + 0.5) / width - 0.5) * LENGTH_METERS
    y = (0.5 - (np.arange(height) + 0.5) / height) * PAINT_HEIGHT_METERS
    doors = ((-14.2, 0.27, 0.93, 1.74), (-2.93, 0.76, 0.65, 1.04), (10.58, 0.25, 0.92, 1.72))
    stations = np.r_[np.linspace(-13.10, -4.44, 17), -3.77, -2.93, np.linspace(-1.84, 9.54, 22)]
    elevations = np.interp(stations, [-13.1, -4.44, 9.54], [0.89, 0.84, 0.80])
    png(path, cabin_paint(z, y, doors, zip(stations, elevations)))
    return path.read_bytes()


def cockpit_texture(source, path):
    """Transfer only the four glass panes from the original 4K atlas."""
    image = next(image for image in source.doc["images"] if image["name"] == "A220_Base_Color.png")
    view = source.doc["bufferViews"][image["bufferView"]]
    start = view.get("byteOffset", 0)
    atlas = read_png(source.binary[start:start + view["byteLength"]], 3)
    x0, y0, x1, y1 = COCKPIT_ATLAS_BOUNDS
    paint = np.full((y1 - y0, x1 - x0, 3), 255, dtype=np.uint8)

    # The UV islands sit near other artwork. Isolate the blue-green glass
    # within each pane's bounds, leaving white padding and mullions.
    for left, top, right, bottom in ((634, 3764, 723, 3859), (670, 3836, 770, 3972),
                                     (1807, 3787, 1908, 3923), (1857, 3715, 1947, 3811)):
        glass = atlas[top:bottom, left:right].astype(float)
        red, green, blue = np.moveaxis(glass, -1, 0)
        coverage = np.clip((np.minimum(green, blue) - red - 8) / 11, 0, 1)[..., None]
        tinted = 255 + (glass * 0.82 - 255) * coverage
        paint[top - y0:bottom - y0, left - x0:right - x0] = np.rint(tinted).astype(np.uint8)

    png(path, paint)
    return path.read_bytes(), np.array([atlas.shape[1], atlas.shape[0]])


def split_cockpit(mesh, atlas_size):
    """Keep the original UVs on nose faces and project the cabin separately."""
    x0, y0, x1, y1 = COCKPIT_ATLAS_BOUNDS
    nose = mesh["p"][mesh["f"], 2].min(axis=1) < -16.0
    uv = (mesh["uv"] * atlas_size - [x0, y0]) / [x1 - x0, y1 - y0]
    used, faces = np.unique(mesh["f"][nose], return_inverse=True)
    cockpit = dict(mesh, p=mesh["p"][used], n=mesh["n"][used], uv=uv[used],
                   f=faces.reshape(-1, 3), material=5)
    used, faces = np.unique(mesh["f"][~nose], return_inverse=True)
    mesh.update(p=mesh["p"][used], n=mesh["n"][used], f=faces.reshape(-1, 3))
    return cockpit


def main():
    filename = "A220.glb"
    runtime = "A220-300.usdz"
    source = GLB(SOURCE / filename)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The original nose points along +Z. Rotate it to -Z with +Y up.
    pivot, scale = align(meshes, (0.26, 0.40), LENGTH_METERS, np.diag([-1, 1, -1]))
    with tempfile.TemporaryDirectory(prefix="aerotrack-a220-") as temporary:
        folder = Path(temporary)
        cockpit, atlas_size = cockpit_texture(source, folder / "cockpit.png")
        meshes = build_package(source, meshes, folder / runtime, cockpit, atlas_size)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    record = dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=runtime,
                  sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                  meshes=len(meshes), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                  bounds=[points.min(0).tolist(), points.max(0).tolist()])
    (SOURCE / "manifest.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{runtime}: {source_triangles:,} → {record["triangles"]:,} triangles')


def build_package(source, meshes, package, cockpit, atlas_size):
    nose = split_cockpit(meshes[0], atlas_size)
    # Only the unbranded cabin and cockpit atlases enter the runtime package.
    materials = []
    for name, color, metal, roughness in (
        ("White paint", [1, 1, 1], 0, 0.42),
        ("Fuselage paint and glazing", [1, 1, 1], 0, 0.42),
        ("Tires", [0.035, 0.038, 0.04], 0, 0.72),
        ("Engine fans", [0.075, 0.085, 0.090], 0.25, 0.47),
        ("Machined metal", [0.52, 0.55, 0.57], 0.48, 0.33),
        ("Nose paint and cockpit glazing", [1, 1, 1], 0, 0.42),
    ):
        materials.append(dict(name=name, doubleSided=True, pbrMetallicRoughness=dict(
            baseColorFactor=[*color, 1], metallicFactor=metal, roughnessFactor=roughness)))
    materials[1]["pbrMetallicRoughness"]["baseColorTexture"] = {"index": 0}
    materials[5]["pbrMetallicRoughness"]["baseColorTexture"] = {"index": 1}
    source.doc.update(materials=materials, images=[{"mimeType": "image/png"} for _ in range(2)],
                      textures=[{"source": index, "sampler": 0} for index in range(2)],
                      samplers=[{"wrapS": 33071, "wrapT": 33071}])
    for index, mesh in enumerate(meshes):
        mesh["uv"] = None
        if index == 0:  # Fuselage and fixed fin
            _, y, z = mesh["p"].T
            mesh["uv"] = np.column_stack((z / LENGTH_METERS + 0.5, 0.5 - y / PAINT_HEIGHT_METERS))
            mesh["material"] = 1
        elif index in (8, 9, 10):
            mesh["material"] = 2
        elif index in (18, 19):
            mesh["material"] = 3
        elif index in (7, 15, 16):
            mesh["material"] = 4
    meshes = merge_material_parts([*meshes, nose])
    write_package(source, meshes, package,
                  texture_overrides={0: fuselage_texture(package.parent / "white.png"), 1: cockpit})
    from prepare_profile_paint_uvs import prepare
    prepare(package, "A220-300")
    shutil.copyfile(package, RUNTIME / package.name)
    return meshes


if __name__ == "__main__":
    main()
