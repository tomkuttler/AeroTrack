#!/usr/bin/env python3
"""Prepare the A320-200 and A320neo airframes and Lufthansa liveries for SceneKit."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package, write_texture
from paint_a320 import png
from paint_a32x_white import a320_white_atlas
from lufthansa_colors import LINEAR_P3, normalize_texture


SOURCE = ROOT / "AssetSources/Models/A320"
SIMPLIFY = """
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const { MeshoptSimplifier } = await import(pathToFileURL(process.argv[1]));
await MeshoptSimplifier.ready;
const parts = JSON.parse(readFileSync(0, 'utf8'));
const result = parts.map(({ positions, attributes, stride, indices, target, preserve_livery }) => {
    const textured = stride === 5;
    const weights = textured ? [0.3, 0.3, 0.3, 0.5, 0.5] : [0.3, 0.3, 0.3];
    const flags = ['ErrorAbsolute', textured ? 'LockBorder' : 'Permissive'];
    // The windows and livery are geometry layered on the fuselage and fin.
    // Lock their region so independently simplified surfaces cannot cover them.
    const locks = preserve_livery ? new Uint8Array(positions.length / 3) : null;
    if (locks) {
        for (let i = 0; i < locks.length; i++) {
            if (Math.abs(positions[3 * i]) < 2.25 && positions[3 * i + 1] > -0.60) {
                locks[i] = 1;
            }
        }
    }
    const [faces] = MeshoptSimplifier.simplifyWithAttributes(
        Uint32Array.from(indices), Float32Array.from(positions), 3,
        Float32Array.from(attributes), stride, weights, locks,
        target, 0.035, flags
    );
    return Array.from(faces);
});
process.stdout.write(JSON.stringify(result));
"""


def align(meshes, barrel_range, length_meters=37.57, rotation=None):
    if rotation is None:
        rotation = np.diag([-1, 1, -1])  # Both A320 sources have the nose +Z.
    for mesh in meshes:
        mesh["p"] = mesh["p"] @ rotation.T
        mesh["n"] = mesh["n"] @ rotation.T
    points = np.concatenate([mesh["p"] for mesh in meshes])
    lower, upper = points.min(axis=0), points.max(axis=0)
    pivot = (lower + upper) / 2
    length = upper[2] - lower[2]
    from_nose = (points[:, 2] - lower[2]) / length
    barrel = points[(np.abs(points[:, 0] - pivot[0]) < length * 0.015)
                    & (from_nose > barrel_range[0]) & (from_nose < barrel_range[1])]
    pivot[1] = (barrel[:, 1].min() + barrel[:, 1].max()) / 2
    scale = length_meters / length
    for mesh in meshes:
        mesh["p"] = (mesh["p"] - pivot) * scale
    return pivot @ rotation, scale


def merge_material_parts(meshes):
    """Weld identical vertices per material, retaining UV and normal seams."""
    groups = {}
    for mesh in meshes:
        groups.setdefault((mesh["material"], mesh["uv"] is not None), []).append(mesh)

    merged = []
    for (material, textured), parts in sorted(groups.items()):
        vertices, faces = [], []
        offset = 0
        for part in parts:
            channels = [part["p"], part["n"]]
            if textured:
                channels.append(part["uv"])
            vertices.append(np.column_stack(channels).astype(np.float32))
            faces.append(part["f"].astype(np.int64) + offset)
            offset += len(part["p"])
        vertices, remap = np.unique(np.concatenate(vertices), axis=0, return_inverse=True)
        faces = remap[np.concatenate(faces)]
        points = vertices[:, :3]
        area = np.linalg.norm(np.cross(points[faces[:, 1]] - points[faces[:, 0]],
                                       points[faces[:, 2]] - points[faces[:, 0]]), axis=1)
        merged.append(dict(material=material, p=points, n=vertices[:, 3:6],
                           uv=vertices[:, 6:] if textured else None,
                           f=faces[area > 1e-10]))
    return merged


def simplify(meshes, meshoptimizer, *, preserve_livery=True, reduction=6):
    candidates = [mesh for mesh in meshes if len(mesh["f"]) > 200]
    requests = []
    for mesh in candidates:
        attributes = mesh["n"]
        if mesh["uv"] is not None:
            attributes = np.column_stack([attributes, mesh["uv"]])
        requests.append(dict(positions=mesh["p"].ravel().tolist(),
                             attributes=attributes.ravel().tolist(), stride=attributes.shape[1],
                             indices=mesh["f"].ravel().tolist(), target=3 * max(120, len(mesh["f"]) // reduction),
                             preserve_livery=preserve_livery))
    result = subprocess.run(
        ["node", "--input-type=module", "-e", SIMPLIFY, str(meshoptimizer.resolve())],
        input=json.dumps(requests), stdout=subprocess.PIPE, text=True, check=True,
    )
    for mesh, indices in zip(candidates, json.loads(result.stdout), strict=True):
        mesh["f"] = np.asarray(indices, dtype=np.int64).reshape(-1, 3)

    for mesh in meshes:
        used, indices = np.unique(mesh["f"], return_inverse=True)
        mesh["f"] = indices.reshape(-1, 3)
        for key in ("p", "n", "uv"):
            if mesh[key] is not None:
                mesh[key] = mesh[key][used]


def is_invisible(material):
    pbr = material["pbrMetallicRoughness"]
    return material.get("alphaMode") == "BLEND" and pbr.get("baseColorFactor", [1, 1, 1, 1])[3] == 0


def generic_neo_paint(source, meshes, folder):
    """Build white material slots that can restore the source's Lufthansa colors."""
    # The source models the livery as colored faces in the shell.
    paint_materials = {10, 25, 27}
    doc = source.doc
    materials = doc["materials"]
    white_material = dict(name="White paint", pbrMetallicRoughness=dict(
        baseColorTexture={"index": len(doc["textures"])}, metallicFactor=0, roughnessFactor=0.6,
    ))
    white_slots = {}
    lufthansa = {}

    def white_slot_for(original):
        if original not in white_slots:
            pbr = materials[original]["pbrMetallicRoughness"]
            red, green, blue, alpha = pbr.get("baseColorFactor", [1, 1, 1, 1])
            if "baseColorTexture" in pbr or alpha != 1:
                raise ValueError(f"A320neo material M{original} needs more than a solid color override")
            slot = len(materials)
            materials.append(white_material)
            white_slots[original] = slot
            color = LINEAR_P3 if original == 25 else [red, green, blue]
            lufthansa[f"M{slot}"] = {"baseColorLinearP3": color}
        return white_slots[original]

    white_parts = []
    for mesh in meshes:
        material = mesh["material"]
        if material in paint_materials:
            mesh["material"] = white_slot_for(material)
            mesh["uv"] = np.full((len(mesh["p"]), 2), 0.5, dtype=np.float32)
            # Remove the embossed shading around the title. Match the local
            # barrel normals across the letters and their surrounding panels.
            x, y, z = mesh["p"].T
            title_area = ((abs(x) > 1.1) & (abs(x) < 1.86) &
                          (y > 0.86) & (y < 1.66) & (z > -13.0) & (z < -7.2))
            radial = np.column_stack([x[title_area], y[title_area] - 0.11,
                                      np.zeros(title_area.sum())])
            mesh["n"][title_area] = radial / np.linalg.norm(radial, axis=1, keepdims=True)
        elif material in {7, 9, 11, 12, 26, 46, 56, 57, 61, 62}:
            x, y, z = mesh["p"][mesh["f"]].mean(axis=1).T
            registration = ((abs(x) > 1.84) & (abs(x) < 1.99) &
                            (y > -0.26) & (y < 0.11) & (z > 5.75) & (z < 8.58) &
                            (material in {7, 11, 46, 56, 57, 62}))
            # The alliance emblem and its lettering use several gray materials.
            star_alliance = ((abs(x) > 1.39) & (abs(x) < 1.70) &
                             (y > 0.49) & (y < 0.92) & (z > -15.08) & (z < -14.65) &
                             (material in {9, 12, 26, 61}))
            door_rectangle = ((material == 56) & (x < -1.73) &
                              (y > 0.42) & (y < 0.82) & (z > -13.30) & (z < -13.04))
            markings = registration | star_alliance | door_rectangle
            if markings.any():
                white_parts.append(dict(mesh, f=mesh["f"][markings], material=white_slot_for(material),
                                        uv=np.full((len(mesh["p"]), 2), 0.5, dtype=np.float32)))
                mesh["f"] = mesh["f"][~markings]
                used, faces = np.unique(mesh["f"], return_inverse=True)
                mesh.update(p=mesh["p"][used], n=mesh["n"][used], f=faces.reshape(-1, 3))
    doc["textures"].append(dict(source=len(doc["images"]), sampler=0))
    image_index = len(doc["images"])
    doc["images"].append(dict(doc["images"][0]))
    swatch = folder / "white-paint.png"
    folder.mkdir(parents=True, exist_ok=True)
    png(swatch, np.full((8, 8, 3), 255, dtype=np.uint8))
    # Compact the split decal parts without changing the shell's topology.
    for part in white_parts:
        used, faces = np.unique(part["f"], return_inverse=True)
        part.update(p=part["p"][used], n=part["n"][used], uv=part["uv"][used], f=faces.reshape(-1, 3))
    parts = [mesh for mesh in [*meshes, *white_parts] if len(mesh["f"])]
    return parts, {image_index: swatch.read_bytes()}, lufthansa


def convert(filename, runtime, barrel_range, meshoptimizer=None, *, display_name, livery_folder, neo=False,
            max_texture_size=None):
    source = GLB(SOURCE / filename)
    meshes = source.meshes(skip_lines=True)
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    materials = source.doc["materials"]
    visible = [mesh for mesh in meshes if not is_invisible(materials[mesh["material"]])]
    omitted_triangles = source_triangles - sum(len(mesh["f"]) for mesh in visible)
    pivot, scale = align(visible, barrel_range)
    if meshoptimizer is not None:
        visible = merge_material_parts(visible)
        simplify(visible, meshoptimizer)
        visible = [mesh for mesh in visible if len(mesh["f"])]

    with tempfile.TemporaryDirectory(prefix="aerotrack-a320-") as folder:
        package = Path(folder) / runtime
        livery = package.parent / livery_folder
        livery.mkdir(parents=True)
        if neo:
            visible, overrides, recipe = generic_neo_paint(source, visible, package.parent)
        else:
            overrides = a320_white_atlas(source, package.parent)
            write_texture(source, 0, livery / "basecolor.png", normalize_png=True,
                          max_texture_size=max_texture_size)
            normalize_texture(livery / "basecolor.png", "A320-200")
            recipe = {"M0": {"baseColor": "basecolor.png"}}
        write_package(source, visible, package, normalize_png=True, max_texture_size=max_texture_size,
                      texture_overrides=overrides)
        if neo:
            from prepare_profile_paint_uvs import prepare
            prepare(package, "A320neo")
        (livery / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
        shutil.copyfile(package, RUNTIME / runtime)
        shutil.copytree(livery, RUNTIME / livery_folder, dirs_exist_ok=True)

    points = np.concatenate([mesh["p"] for mesh in visible])
    return dict(source=filename, displayName=display_name, sha256=hashlib.sha256(source.raw).hexdigest(),
                attribution=source.doc["asset"].get("extras"), runtime=runtime,
                sourceTriangles=source_triangles, omittedLineSegments=source.omitted_lines,
                omittedTransparentTriangles=omitted_triangles,
                triangles=sum(len(mesh["f"]) for mesh in visible), meshes=len(visible),
                sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(axis=0).tolist(), points.max(axis=0).tolist()],
                materialOverrides={"lufthansa": str(Path(livery_folder) / "materials.json")})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path,
                        help="Path to meshoptimizer's meshopt_simplifier.js")
    args = parser.parse_args()
    if not args.meshoptimizer.is_file():
        parser.error("--meshoptimizer must point to the installed simplifier module")
    records = [
        convert("A320_lufthansa.glb", "A320-200.usdz", (0.18, 0.28),
                display_name="A320-200 · White", livery_folder="Liveries/A320-200/lufthansa",
                max_texture_size=2048),
        convert("A320neo_lufthansa.glb", "A320neo.usdz", (0.18, 0.25),
                args.meshoptimizer, display_name="A320neo · White",
                livery_folder="Liveries/A320neo/lufthansa", neo=True),
    ]
    (SOURCE / "manifest.json").write_text(json.dumps(records, indent=2) + "\n")
    for record in records:
        print(f'{record["runtime"]}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
