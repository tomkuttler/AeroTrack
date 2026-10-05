#!/usr/bin/env python3
"""Prepare the shared A350-900 airframe and Lufthansa paint and decals."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from paint_a320 import png, read_png
from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts, simplify
from lufthansa_colors import LINEAR_P3, NAVY


SOURCE = ROOT / "AssetSources/OpenSource/A350"
AIRFRAME = "A350-900.usdz"
LUFTHANSA_LIVERY = Path("Liveries/A350-900/lufthansa")
FAN_MATERIAL = 15
FUSELAGE_PAINT_MATERIAL = 0
LUFTHANSA_PAINT_MATERIALS = {4, 23}
LUFTHANSA_TITLE_MATERIAL = 5
YELLOW_DOOR_PLACARD_MATERIAL = 6
TAIL_DECAL_MATERIAL = 26


def restore_materials(source, folder):
    """Restore the glass and tail crane and tune the white airframe paint."""
    doc = source.doc
    for material in doc["materials"]:
        material.setdefault("pbrMetallicRoughness", {})
    # The fuselage, wings, nacelles and stabilizers use white paint.
    # A dielectric finish keeps them bright under the map's diffuse lighting.
    for index in (0, 7, 9, 10, 11, 12, 16, 17, 25):
        doc["materials"][index]["pbrMetallicRoughness"].update(
            baseColorFactor=[1, 1, 1, 1], metallicFactor=0, roughnessFactor=0.42)
    for index in (1, 3):  # Cabin panes and cockpit glass
        doc["materials"][index]["pbrMetallicRoughness"].update(
            baseColorFactor=[0.045, 0.065, 0.085, 1], metallicFactor=0, roughnessFactor=0.28)

    # The tail decal plane already maps to the crane at the start of the
    # wordmark atlas. Reuse its alpha with white ink for the navy tail.
    view = doc["bufferViews"][doc["images"][0]["bufferView"]]
    start = view.get("byteOffset", 0)
    decal = read_png(bytes(source.binary[start:start + view["byteLength"]]), 4).copy()
    title = decal.copy()
    title[:, :, :3] = NAVY
    title_path = folder / "lufthansa-title.png"
    png(title_path, title)
    decal[:, :, :3] = 255
    path = folder / "tail-crane.png"
    png(path, decal)
    index = len(doc["images"])
    doc["images"].append({"mimeType": "image/png"})
    doc["textures"].append({"source": index, "sampler": 0})
    tail = doc["materials"][TAIL_DECAL_MATERIAL]
    tail["alphaMode"] = "BLEND"
    tail["pbrMetallicRoughness"]["baseColorTexture"] = {"index": len(doc["textures"]) - 1}
    return {0: title_path.read_bytes(), index: path.read_bytes()}


def convert(meshoptimizer):
    filename = "a350-900_lufthansa.glb"
    source = GLB(SOURCE / filename)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The source already points along -Z with +Y up.
    pivot, scale = align(meshes, (0.17, 0.32), 66.80, np.eye(3))
    for mesh in meshes:
        material = source.doc["materials"][mesh["material"]]
        if mesh["material"] == TAIL_DECAL_MATERIAL:
            # The exported decal uses the same left-facing UVs on both sides.
            # Flip U on the +X side so both cranes point toward the nose.
            right = mesh["p"][:, 0] > 0
            mesh["uv"][right, 0] = mesh["uv"][:, 0].max() - mesh["uv"][right, 0]
        elif "baseColorTexture" not in material.get("pbrMetallicRoughness", {}):
            mesh["uv"] = None
    meshes = merge_material_parts(meshes)
    # The two detailed fans account for most of the source polygons. Keep
    # the shell and layered cabin detail intact to avoid coplanar artifacts.
    fans = [mesh for mesh in meshes if mesh["material"] == FAN_MATERIAL]
    simplify(fans, meshoptimizer, preserve_livery=False, reduction=12)

    decal_materials = {LUFTHANSA_TITLE_MATERIAL, YELLOW_DOOR_PLACARD_MATERIAL, TAIL_DECAL_MATERIAL}
    decals = [mesh for mesh in meshes if mesh["material"] in decal_materials]
    airframe = [mesh for mesh in meshes if mesh["material"] not in decal_materials]
    with tempfile.TemporaryDirectory(prefix="aerotrack-a350-900-") as temporary:
        folder = Path(temporary)
        textures = restore_materials(source, folder)
        livery = folder / LUFTHANSA_LIVERY
        livery.mkdir(parents=True)
        decal_package = folder / "decals" / "decals.usdz"
        write_package(source, decals, decal_package, texture_overrides=textures)
        shutil.copyfile(decal_package, livery / decal_package.name)

        # Keep named paint slots on the white fuselage and tail so the livery
        # can restore the navy color and the original finish on each panel.
        materials = source.doc["materials"]
        white = materials[FUSELAGE_PAINT_MATERIAL]
        recipe = {}
        for index in sorted(LUFTHANSA_PAINT_MATERIALS):
            pbr = materials[index]["pbrMetallicRoughness"]
            recipe[f"M{index}"] = dict(baseColorLinearP3=LINEAR_P3,
                                       metalness=pbr["metallicFactor"], roughness=pbr["roughnessFactor"])
            materials[index] = white
        (livery / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")

        package = folder / AIRFRAME
        write_package(source, airframe, package, texture_overrides=textures)
        shutil.copyfile(package, RUNTIME / AIRFRAME)
        shutil.copytree(livery, RUNTIME / LUFTHANSA_LIVERY, dirs_exist_ok=True)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    return dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=AIRFRAME,
                materialOverrides=dict(lufthansa=str(LUFTHANSA_LIVERY / "materials.json")),
                liveryDecals=dict(lufthansa=str(LUFTHANSA_LIVERY / "decals.usdz")),
                sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in airframe),
                decalTriangles=sum(len(mesh["f"]) for mesh in decals), meshes=len(airframe),
                sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(0).tolist(), points.max(0).tolist()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path, help="Path to meshoptimizer/index.js")
    args = parser.parse_args()
    record = convert(args.meshoptimizer)
    (SOURCE / "manifest-a350-900.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{AIRFRAME}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles, '
          f'plus {record["decalTriangles"]:,} for the Lufthansa decals')


if __name__ == "__main__":
    main()
