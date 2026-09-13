#!/usr/bin/env python3
"""Prepare the downloaded A320-200 and A320neo as SceneKit-ready USDZs."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package


SOURCE = ROOT / "AssetSources/OpenSource/A320"
SIMPLIFY = """
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const { MeshoptSimplifier } = await import(pathToFileURL(process.argv[1]));
await MeshoptSimplifier.ready;
const parts = JSON.parse(readFileSync(0, 'utf8'));
const result = parts.map(({ positions, attributes, stride, indices, target }) => {
    const textured = stride === 5;
    const weights = textured ? [0.3, 0.3, 0.3, 0.5, 0.5] : [0.3, 0.3, 0.3];
    const flags = ['ErrorAbsolute', textured ? 'LockBorder' : 'Permissive'];
    // The windows and livery are geometry layered on the fuselage and fin.
    // Lock their region so independently simplified surfaces cannot cover them.
    const locks = new Uint8Array(positions.length / 3);
    for (let i = 0; i < locks.length; i++) {
        if (Math.abs(positions[3 * i]) < 2.25 && positions[3 * i + 1] > -0.60) {
            locks[i] = 1;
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


def align(meshes, barrel_range):
    points = np.concatenate([mesh["p"] for mesh in meshes])
    lower, upper = points.min(axis=0), points.max(axis=0)
    pivot = (lower + upper) / 2
    length = upper[2] - lower[2]
    from_nose = (upper[2] - points[:, 2]) / length
    barrel = points[(np.abs(points[:, 0] - pivot[0]) < length * 0.015)
                    & (from_nose > barrel_range[0]) & (from_nose < barrel_range[1])]
    pivot[1] = (barrel[:, 1].min() + barrel[:, 1].max()) / 2
    scale = 37.57 / length
    rotation = np.array([-1, 1, -1])  # Both sources have the nose +Z.
    for mesh in meshes:
        mesh["p"] = (mesh["p"] - pivot) * rotation * scale
        mesh["n"] *= rotation
    return pivot, scale


def merge_material_parts(meshes):
    """Weld identical vertices per material, retaining UV and normal seams."""
    groups = {}
    for mesh in meshes:
        groups.setdefault(mesh["material"], []).append(mesh)

    merged = []
    for material, parts in sorted(groups.items()):
        vertices, faces = [], []
        offset = 0
        for part in parts:
            channels = [part["p"], part["n"]]
            if part["uv"] is not None:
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
                           uv=vertices[:, 6:] if vertices.shape[1] == 8 else None,
                           f=faces[area > 1e-10]))
    return merged


def simplify(meshes, meshoptimizer):
    candidates = [mesh for mesh in meshes if len(mesh["f"]) > 200]
    requests = []
    for mesh in candidates:
        attributes = mesh["n"]
        if mesh["uv"] is not None:
            attributes = np.column_stack([attributes, mesh["uv"]])
        requests.append(dict(positions=mesh["p"].ravel().tolist(),
                             attributes=attributes.ravel().tolist(), stride=attributes.shape[1],
                             indices=mesh["f"].ravel().tolist(), target=3 * max(120, len(mesh["f"]) // 6)))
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


def convert(filename, runtime, barrel_range, meshoptimizer=None):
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
        write_package(source, visible, package, normalize_png=True)
        shutil.copyfile(package, RUNTIME / runtime)

    points = np.concatenate([mesh["p"] for mesh in visible])
    return dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(),
                attribution=source.doc["asset"]["extras"], runtime=runtime,
                sourceTriangles=source_triangles, omittedLineSegments=source.omitted_lines,
                omittedTransparentTriangles=omitted_triangles,
                triangles=sum(len(mesh["f"]) for mesh in visible), meshes=len(visible),
                sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(axis=0).tolist(), points.max(axis=0).tolist()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path,
                        help="Path to meshoptimizer's meshopt_simplifier.js")
    args = parser.parse_args()
    if not args.meshoptimizer.is_file():
        parser.error("--meshoptimizer must point to the installed simplifier module")
    records = [
        convert("A320.glb", "OpenSource-A320-white.usdz", (0.06, 0.12)),
        convert("A320_lufthansa.glb", "OpenSource-A320neo-lufthansa.usdz", (0.18, 0.25), args.meshoptimizer),
    ]
    (SOURCE / "manifest.json").write_text(json.dumps(records, indent=2) + "\n")
    for record in records:
        print(f'{record["runtime"]}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
