#!/usr/bin/env python3
"""Build a plain white A220-300 from the supplied mesh."""

import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from paint_a320 import png
from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts


SOURCE = ROOT / "AssetSources/OpenSource/A220"
LENGTH_METERS = 38.70
PAINT_HEIGHT_METERS = 4.0


def fuselage_texture(path):
    """Draw the glazing and door seams on a new white side-elevation atlas."""
    width, height = 2048, 256
    z = ((np.arange(width) + 0.5) / width - 0.5) * LENGTH_METERS
    y = (0.5 - (np.arange(height) + 0.5) / height) * PAINT_HEIGHT_METERS
    pixels = np.full((height, width, 3), 255, dtype=np.uint8)

    def rounded_rectangle(center_z, center_y, w, h, radius, color, shear=0):
        rows = np.flatnonzero(np.abs(y - center_y) < h / 2 + 0.02)
        columns = np.flatnonzero(np.abs(z - center_z) < w / 2 + abs(shear) * h / 2 + 0.03)
        dy = y[rows, None] - center_y
        dx = z[None, columns] - center_z - shear * dy
        distance = np.hypot(np.maximum(np.abs(dx) - w / 2 + radius, 0),
                            np.maximum(np.abs(dy) - h / 2 + radius, 0)) - radius
        opacity = np.clip(0.5 - distance / 0.028, 0, 1)[..., None]
        region = np.ix_(rows, columns)
        pixels[region] = np.rint(pixels[region] * (1 - opacity) + np.asarray(color) * opacity)

    for station, elevation, w, h in ((-14.2, 0.27, 0.93, 1.74),
                                      (-2.93, 0.76, 0.65, 1.04),
                                      (10.58, 0.25, 0.92, 1.72)):
        rounded_rectangle(station, elevation, w, h, 0.12, (146, 152, 157))
        rounded_rectangle(station, elevation, w - 0.075, h - 0.075, 0.09, (251, 251, 251))

    cabin_stations = np.r_[np.linspace(-13.10, -4.44, 17), -3.77, -2.93,
                           np.linspace(-1.84, 9.54, 22)]
    for station in cabin_stations:
        elevation = np.interp(station, [-13.1, -4.44, 9.54], [0.89, 0.84, 0.80])
        rounded_rectangle(station, elevation, 0.30, 0.40, 0.12, (133, 153, 160))
        rounded_rectangle(station, elevation, 0.24, 0.34, 0.09, (48, 70, 81))

    for station, elevation, w, h in ((-17.80, 0.62, 0.48, 0.38),
                                      (-17.31, 0.72, 0.43, 0.39),
                                      (-16.85, 0.79, 0.43, 0.33)):
        rounded_rectangle(station, elevation, w, h, 0.07, (44, 66, 78), shear=0.65)

    png(path, pixels)
    return path.read_bytes()


def main():
    filename = "A220.glb"
    runtime = "OpenSource-A220-300-white.usdz"
    source = GLB(SOURCE / filename)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The original nose points along +Z. Rotate it to -Z with +Y up.
    pivot, scale = align(meshes, (0.26, 0.40), LENGTH_METERS, np.diag([-1, 1, -1]))

    # Replace all embedded source textures with the new fuselage atlas.
    materials = []
    for name, color, metal, roughness in (
        ("White paint", [1, 1, 1], 0, 0.42),
        ("Fuselage paint and glazing", [1, 1, 1], 0, 0.42),
        ("Tires", [0.035, 0.038, 0.04], 0, 0.72),
        ("Engine fans", [0.075, 0.085, 0.090], 0.25, 0.47),
        ("Machined metal", [0.52, 0.55, 0.57], 0.48, 0.33),
    ):
        materials.append(dict(name=name, doubleSided=True, pbrMetallicRoughness=dict(
            baseColorFactor=[*color, 1], metallicFactor=metal, roughnessFactor=roughness)))
    materials[1]["pbrMetallicRoughness"]["baseColorTexture"] = {"index": 0}
    source.doc.update(materials=materials, images=[{"mimeType": "image/png"}],
                      textures=[{"source": 0, "sampler": 0}],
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
    meshes = merge_material_parts(meshes)

    with tempfile.TemporaryDirectory(prefix="aerotrack-a220-") as temporary:
        folder = Path(temporary)
        package = folder / runtime
        write_package(source, meshes, package,
                      texture_overrides={0: fuselage_texture(folder / "white.png")})
        shutil.copyfile(package, RUNTIME / runtime)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    record = dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=runtime,
                  sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                  meshes=len(meshes), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                  bounds=[points.min(0).tolist(), points.max(0).tolist()])
    (SOURCE / "manifest.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{runtime}: {source_triangles:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
