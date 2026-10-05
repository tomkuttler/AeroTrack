#!/usr/bin/env python3
"""Prepare the shared 787-9 Dreamliner airframe and Lufthansa livery."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts, simplify
from lufthansa_colors import LINEAR_P3


SOURCE = ROOT / "AssetSources/OpenSource/B787"
AIRFRAME = "B787-9.usdz"
LUFTHANSA_LIVERY = Path("Liveries/B787-9/lufthansa")
LENGTH_METERS = 62.80
WHITE_PAINT_MATERIAL = 25
WELCOME_DECAL_MATERIAL = 49


def split_livery(source, meshes):
    """Assign liveried shell faces white slots and separate the welcome decal."""
    materials = source.doc["materials"]
    white = materials[WHITE_PAINT_MATERIAL]
    white_slots = {}
    recipe = {}

    def white_slot_for(original):
        if original not in white_slots:
            pbr = materials[original]["pbrMetallicRoughness"]
            red, green, blue, alpha = pbr.get("baseColorFactor", [1, 1, 1, 1])
            if "baseColorTexture" in pbr or alpha != 1:
                raise ValueError(f"787-9 material M{original} needs more than a solid color override")
            slot = len(materials)
            materials.append(white)
            white_slots[original] = slot
            color = LINEAR_P3 if original == 34 else [red, green, blue]
            recipe[f"M{slot}"] = {"baseColorLinearP3": color}
        return white_slots[original]

    airframe = []
    decals = []
    for mesh in meshes:
        material = mesh["material"]
        if material == WELCOME_DECAL_MATERIAL:
            decals.append(mesh)
            continue
        if material in {34, 46, 47, 50, 53}:  # Navy paint, titles, crane, flags and emblems
            airframe.append(dict(mesh, material=white_slot_for(material)))
            continue
        if material in {14, 23, 29, 37, 54, 57}:
            x, y, z = mesh["p"][mesh["f"]].mean(axis=1).T
            if material in {14, 29, 57}:  # Nose emblems share colors with mechanical details
                markings = (np.abs(x) > 1.75) & (y > 0.28) & (y < 0.91) & (z > -27.20) & (z < -26.55)
            else:  # Placard backing and registration flags
                placard = (np.abs(x) > 2.3) & (y > 0.2) & (y < 1.1) & (z < -12) & (z > -26)
                flag = (np.abs(x) > 2.7) & (y > -0.4) & (y < 0.1) & (z > 14) & (z < 15.2)
                markings = placard | flag
            if not markings.any():
                airframe.append(mesh)
                continue
            for faces, paint in ((mesh["f"][~markings], material), (mesh["f"][markings], white_slot_for(material))):
                if len(faces):
                    used, indices = np.unique(faces, return_inverse=True)
                    airframe.append(dict(mesh, material=paint, p=mesh["p"][used], n=mesh["n"][used],
                                         uv=mesh["uv"][used] if mesh["uv"] is not None else None,
                                         f=indices.reshape(-1, 3)))
            continue
        airframe.append(mesh)
    return airframe, decals, recipe


def convert(meshoptimizer):
    filename = "lufthansa_boeing_787-9_dreamliner.glb"
    source = GLB(SOURCE / filename)
    meshes = source.meshes(skip_lines=True)
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The source has +Y up and its nose points along +Z.
    pivot, scale = align(meshes, (0.26, 0.34), LENGTH_METERS, np.diag([-1, 1, -1]))
    meshes = merge_material_parts(meshes)

    # Reduce the CAD parts below and away from the cabin, where geometry
    # carries the titles, windows, doors and paint seams.
    details = [mesh for mesh in meshes if mesh["material"] in {1, 7, 14, 17, 18, 22}]
    simplify(details, meshoptimizer, preserve_livery=False, reduction=5)
    meshes = [mesh for mesh in meshes if len(mesh["f"])]
    airframe, decals, recipe = split_livery(source, meshes)

    with tempfile.TemporaryDirectory(prefix="aerotrack-b787-") as temporary:
        folder = Path(temporary)
        package = folder / AIRFRAME
        write_package(source, airframe, package, normalize_png=True)
        decal_package = folder / "decals" / "decals.usdz"
        write_package(source, decals, decal_package, normalize_png=True)

        livery = folder / LUFTHANSA_LIVERY
        livery.mkdir(parents=True)
        shutil.copyfile(decal_package, livery / decal_package.name)
        (livery / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
        shutil.copyfile(package, RUNTIME / AIRFRAME)
        shutil.copytree(livery, RUNTIME / LUFTHANSA_LIVERY, dirs_exist_ok=True)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    return dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=AIRFRAME,
                materialOverrides=dict(lufthansa=str(LUFTHANSA_LIVERY / "materials.json")),
                liveryDecals=dict(lufthansa=str(LUFTHANSA_LIVERY / "decals.usdz")),
                sourceTriangles=source_triangles, omittedLineSegments=source.omitted_lines,
                triangles=sum(len(mesh["f"]) for mesh in airframe),
                decalTriangles=sum(len(mesh["f"]) for mesh in decals), meshes=len(airframe),
                sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(0).tolist(), points.max(0).tolist()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path, help="Path to meshoptimizer/index.js")
    args = parser.parse_args()
    record = convert(args.meshoptimizer)
    (SOURCE / "manifest.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{AIRFRAME}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles, '
          f'plus {record["decalTriangles"]:,} for the Lufthansa decals')


if __name__ == "__main__":
    main()
