#!/usr/bin/env python3
"""Prepare the shared A321 airframe and its Lufthansa livery for AeroTrack."""

import argparse
from copy import deepcopy
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package, write_texture
from prepare_open_source_a320 import align, merge_material_parts, simplify
from paint_a32x_white import A321_PAINT_MATERIALS, A321_WHITE_ROUGHNESS, a321_white_atlases
from lufthansa_colors import normalize_texture


SOURCE = ROOT / "AssetSources/OpenSource/A321"
LENGTH_METERS = 44.51
FILENAME = "A321_lufthansa.glb"
SOURCE_URL = "https://sketchfab.com/3d-models/210bc8e4dfa64bf3a7872692550aedaa"
AIRFRAME = "A321.usdz"
LUFTHANSA_PAINT = Path("Liveries/A321/lufthansa")


def write_lufthansa_paint(source, folder, repainted_images):
    folder.mkdir(parents=True, exist_ok=True)
    textures = {}
    for index in repainted_images:
        filename = f"texture-{index}.png"
        write_texture(source, index, folder / filename, normalize_png=True, max_texture_size=1024)
        normalize_texture(folder / filename, "A321", index)
        textures[index] = filename

    overrides = {}
    for index in A321_PAINT_MATERIALS:
        material = source.doc["materials"][index]
        pbr = material["pbrMetallicRoughness"]
        diffuse = pbr["baseColorTexture"]
        image = source.doc["textures"][diffuse["index"]]["source"]
        paint = dict(roughness=pbr["roughnessFactor"])
        if image in textures:
            paint["baseColor"] = textures[image]
        if "emissiveTexture" in material:
            if material["emissiveTexture"] != diffuse or material.get("emissiveFactor") != [1, 1, 1]:
                raise ValueError(f"A321 material M{index} needs a separate emission override")
            paint["emissionUsesBaseColor"] = True
        overrides[f"M{index}"] = paint
    (folder / "materials.json").write_text(json.dumps(overrides, indent=2) + "\n")


def write_white_airframe(source, meshes, package, atlases, *, max_texture_size=None):
    original_materials = source.doc["materials"]
    source.doc["materials"] = deepcopy(original_materials)
    try:
        for index in A321_PAINT_MATERIALS:
            material = source.doc["materials"][index]
            material.pop("emissiveTexture", None)
            material.pop("emissiveFactor", None)
            material["pbrMetallicRoughness"]["roughnessFactor"] = A321_WHITE_ROUGHNESS
        write_package(source, meshes, package, normalize_png=True, max_texture_size=max_texture_size,
                      texture_overrides=atlases)
    finally:
        source.doc["materials"] = original_materials


def convert(meshoptimizer, reference_directory):
    source = GLB(SOURCE / FILENAME)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The source is Y-up with the nose pointing along +X.
    rotation = np.array([[0, 0, 1], [0, 1, 0], [-1, 0, 0]])
    pivot, scale = align(meshes, (0.16, 0.25), LENGTH_METERS, rotation)
    with tempfile.TemporaryDirectory(prefix="aerotrack-a321-") as folder:
        package = Path(folder) / AIRFRAME
        atlases = a321_white_atlases(source, package.parent)
        if reference_directory is not None:
            write_package(source, meshes, reference_directory / "lufthansa/A321-lufthansa.usdz",
                          normalize_png=True)
            write_white_airframe(source, meshes, reference_directory / "white/A321-white.usdz", atlases)
        meshes = merge_material_parts(meshes)
        simplify(meshes, meshoptimizer, preserve_livery=False, reduction=2)
        meshes = [mesh for mesh in meshes if len(mesh["f"])]
        write_white_airframe(source, meshes, package, atlases, max_texture_size=1024)
        write_lufthansa_paint(source, Path(folder) / LUFTHANSA_PAINT, atlases)
        shutil.copyfile(package, RUNTIME / AIRFRAME)
        shutil.copytree(Path(folder) / LUFTHANSA_PAINT, RUNTIME / LUFTHANSA_PAINT, dirs_exist_ok=True)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    return dict(source=FILENAME, sha256=hashlib.sha256(source.raw).hexdigest(),
                sourceURL=SOURCE_URL, runtime=AIRFRAME,
                materialOverrides=dict(lufthansa=str(LUFTHANSA_PAINT / "materials.json")),
                sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                meshes=len(meshes), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(axis=0).tolist(), points.max(axis=0).tolist()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path,
                        help="Path to meshoptimizer's meshopt_simplifier.js")
    parser.add_argument("--reference-directory", type=Path,
                        help="Optional directory for full-detail USDZs for visual comparison")
    args = parser.parse_args()
    if not args.meshoptimizer.is_file():
        parser.error("--meshoptimizer must point to the installed simplifier module")
    record = convert(args.meshoptimizer, args.reference_directory)
    (SOURCE / "manifest.json").write_text(json.dumps([record], indent=2) + "\n")
    print(f'{AIRFRAME}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
