#!/usr/bin/env python3
"""Convert the supplied Delta A321neo GLB to AeroTrack's white base USDZ."""

from copy import deepcopy
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from paint_a32x_white import A321_WHITE_ROUGHNESS, read_atlas, replace_navy, save_atlas
from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts


SOURCE = ROOT / "AssetSources/OpenSource/A321"
FILENAME = "A321neo.glb"
SOURCE_URL = "https://sketchfab.com/3d-models/airbus-a321neo-delta-airlines-a217b16402584c8a9e97790991293132"
AIRFRAME = "A321neo.usdz"
LENGTH_METERS = 44.51
NOSE_DECAL = 4
AFT_FUSELAGE = 1
PAINT_MATERIALS = (0, 1, 5, 14, 15, 16, 17, 18)


def white_atlases(source, folder):
    white = (244, 244, 244)
    fuselage_navy = (0, 57, 116)
    outer_navy = (0, 61, 120)
    overrides = {}
    for index in (0, 5, 7, 10, 12, 14, 16):
        pixels = read_atlas(source, index)
        if index in (0, 12):
            # Aft fuselage belly, registration and flag, clear of the door.
            replace_navy(pixels[:520], fuselage_navy, white)
            pixels[644:682, 516:678, :3] = white
        elif index in (5, 7):
            # Forward fuselage belly, Delta titles and alliance emblems.
            replace_navy(pixels[:375], fuselage_navy, white)
            pixels[608:690, 450:839, :3] = white
            pixels[594:637, 278:330, :3] = white
        elif index == 10:
            # The center barrel shares its atlas with the gear bay.
            replace_navy(pixels[:470], fuselage_navy, (245, 245, 245))
        elif index == 14:
            # Painted islands in the wing atlas, clear of the machinery.
            for left, top, right, bottom in (
                (1980, 0, 2048, 75),
                (770, 875, 1520, 1310),
                (1685, 915, 2048, 1185),
            ):
                replace_navy(pixels[top:bottom, left:right], outer_navy, white)
        else:
            # The fin shares its atlas with stabilizers and a wheel hub.
            tail_white = (247, 247, 247)
            replace_navy(pixels[700:], outer_navy, tail_white)
            pixels[700:923, :271, :3] = tail_white
            pixels[700:923, 729:990, :3] = tail_white
            pixels[979:1010, 62:121, :3] = tail_white
            pixels[979:1010, 879:944, :3] = tail_white
        overrides[index] = save_atlas(folder, index, pixels)
    return overrides


def aligned_meshes(source):
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # Omit the lettering layer on the nose gear doors.
    meshes = [mesh for mesh in meshes if mesh["material"] != NOSE_DECAL]
    # The flattened source is Y-up with the nose along +X.
    rotation = np.array([[0, 0, 1], [0, 1, 0], [-1, 0, 0]])
    pivot, scale = align(meshes, (0.16, 0.25), LENGTH_METERS, rotation)
    return meshes, source_triangles, pivot, scale


def dorsal_antenna_faces(mesh):
    x, y, z = mesh["p"][mesh["f"]].mean(axis=1).T
    return (np.abs(x) < 0.65) & (y > 2.1) & (z > 9) & (z < 11.6)


def separate_dorsal_antenna(source, meshes):
    # The antenna uses a white swatch shared with the aft fuselage. Give it
    # a separate binding so a livery can repaint the fuselage on its own.
    materials = source.doc["materials"]
    antenna_material = len(materials)
    materials.append(deepcopy(materials[AFT_FUSELAGE]))
    parts = []
    for mesh in meshes:
        if mesh["material"] != AFT_FUSELAGE:
            parts.append(mesh)
            continue
        antenna = dorsal_antenna_faces(mesh)
        for material, faces in ((AFT_FUSELAGE, mesh["f"][~antenna]),
                                (antenna_material, mesh["f"][antenna])):
            if len(faces):
                used, indices = np.unique(faces, return_inverse=True)
                parts.append(dict(material=material, f=indices.reshape(-1, 3),
                                  p=mesh["p"][used], n=mesh["n"][used], uv=mesh["uv"][used]))
    return parts


def convert():
    source = GLB(SOURCE / FILENAME)
    meshes, source_triangles, pivot, scale = aligned_meshes(source)

    for index in PAINT_MATERIALS:
        material = source.doc["materials"][index]
        material.pop("emissiveTexture", None)
        material.pop("emissiveFactor", None)
        material["pbrMetallicRoughness"]["roughnessFactor"] = A321_WHITE_ROUGHNESS

    meshes = merge_material_parts(separate_dorsal_antenna(source, meshes))
    with tempfile.TemporaryDirectory(prefix="aerotrack-a321neo-") as folder:
        package = Path(folder) / AIRFRAME
        atlases = white_atlases(source, package.parent)
        write_package(source, meshes, package, normalize_png=True, max_texture_size=1024,
                      texture_overrides=atlases)
        shutil.copyfile(package, RUNTIME / AIRFRAME)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    return dict(source=FILENAME, sha256=hashlib.sha256(source.raw).hexdigest(),
                sourceURL=SOURCE_URL, runtime=AIRFRAME,
                sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                meshes=len(meshes), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(axis=0).tolist(), points.max(axis=0).tolist()])


if __name__ == "__main__":
    record = convert()
    (SOURCE / "manifest-neo.json").write_text(json.dumps([record], indent=2) + "\n")
    print(f'{AIRFRAME}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')
