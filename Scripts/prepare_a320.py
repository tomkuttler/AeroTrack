#!/usr/bin/env python3
"""Prepare this Meshy geometry-only A320 GLB with NumPy and Apple's USD CLI tools.

This intentionally validates a narrow input contract instead of silently discarding
textures, UVs, transforms, multiple meshes, or compression in future exports.
Original downloads are never changed. See AssetSources/AI/A320/processed/README.md.
"""
import argparse
import hashlib
import json
import pathlib
import shutil
import struct
import subprocess
import numpy as np

ROOT = pathlib.Path(__file__).resolve().parents[1]


def read_geometry(path):
    raw = path.read_bytes()
    magic, version, length = struct.unpack_from('<III', raw)
    if magic != 0x46546C67 or version != 2 or length != len(raw):
        raise ValueError('Expected a complete GLB 2 file')
    json_size, json_type = struct.unpack_from('<II', raw, 12)
    if json_type != 0x4E4F534A:
        raise ValueError('Missing GLB JSON chunk')
    doc = json.loads(raw[20:20 + json_size])
    offset = 20 + json_size
    binary_size, binary_type = struct.unpack_from('<II', raw, offset)
    if binary_type != 0x004E4942:
        raise ValueError('Missing GLB binary chunk')
    binary = memoryview(raw)[offset + 8:offset + 8 + binary_size]
    if doc.get('extensionsRequired') or doc.get('textures') or doc.get('images') or doc.get('animations') or doc.get('skins'):
        raise ValueError('This importer only handles uncompressed, untextured static geometry')
    if doc.get('nodes') != [{'mesh': 0}] or len(doc['meshes']) != 1 or len(doc['meshes'][0]['primitives']) != 1:
        raise ValueError('Expected one identity-transform node with one mesh primitive')
    primitive = doc['meshes'][0]['primitives'][0]
    if primitive.get('mode', 4) != 4 or set(primitive['attributes']) != {'POSITION', 'NORMAL'}:
        raise ValueError('Expected triangle geometry with positions and normals only')

    def accessor(index, components, component_type, dtype):
        item = doc['accessors'][index]
        if item['componentType'] != component_type or item.get('sparse') or item.get('normalized'):
            raise ValueError('Unsupported accessor format')
        expected_type = 'VEC3' if components == 3 else 'SCALAR'
        if item['type'] != expected_type:
            raise ValueError('Unexpected accessor vector width')
        view = doc['bufferViews'][item['bufferView']]
        if view.get('buffer', 0) != 0:
            raise ValueError('Only the embedded GLB buffer is supported')
        start = view.get('byteOffset', 0) + item.get('byteOffset', 0)
        stride = view.get('byteStride', np.dtype(dtype).itemsize * components)
        result = np.ndarray((item['count'], components), dtype=dtype, buffer=binary,
                            offset=start, strides=(stride, np.dtype(dtype).itemsize)).copy()
        return result

    positions = accessor(primitive['attributes']['POSITION'], 3, 5126, '<f4')
    normals = accessor(primitive['attributes']['NORMAL'], 3, 5126, '<f4')
    indices_item = doc['accessors'][primitive['indices']]
    kind = indices_item['componentType']
    if kind not in (5123, 5125):
        raise ValueError('Expected unsigned 16/32-bit indices')
    indices = accessor(primitive['indices'], 1, kind, '<u2' if kind == 5123 else '<u4').reshape(-1, 3)
    if len(positions) != len(normals) or indices.max() >= len(positions) or not np.isfinite(positions).all() or not np.isfinite(normals).all():
        raise ValueError('Invalid geometry')
    return raw, positions.astype(np.float64), normals.astype(np.float64), indices


def cluster_lod(points, normals, triangles, cell):
    # Spatial clustering retains opposite-facing surfaces in distinct groups so
    # thin wing top/bottom surfaces are less likely to collapse together.
    axis = np.argmax(abs(normals), axis=1)
    normal_group = axis * 2 + (normals[np.arange(len(normals)), axis] > 0)
    keys = np.c_[np.floor(points / cell).astype(np.int32), normal_group]
    _, inverse = np.unique(keys, axis=0, return_inverse=True)
    count = inverse.max() + 1
    weights = np.bincount(inverse, minlength=count)
    p = np.stack([np.bincount(inverse, weights=points[:, i], minlength=count) / weights for i in range(3)], axis=1)
    n = np.stack([np.bincount(inverse, weights=normals[:, i], minlength=count) for i in range(3)], axis=1)
    n /= np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-12)
    faces = inverse[triangles]
    keep = (faces[:, 0] != faces[:, 1]) & (faces[:, 1] != faces[:, 2]) & (faces[:, 0] != faces[:, 2])
    faces = faces[keep]
    # Discard zero-area output triangles; compact unused vertices.
    area = np.linalg.norm(np.cross(p[faces[:, 1]] - p[faces[:, 0]], p[faces[:, 2]] - p[faces[:, 0]]), axis=1)
    faces = faces[area > 1e-10]
    used, remapped = np.unique(faces, return_inverse=True)
    return p[used], n[used], remapped.reshape(-1, 3)


def write_usd(path, points, normals, triangles):
    def vectors(values):
        return ', '.join('(' + ', '.join(f'{float(x):.8g}' for x in row) + ')' for row in values)
    material = '''
    def Material "NeutralPaint" {
        token outputs:surface.connect = </Aircraft/NeutralPaint/Shader.outputs:surface>
        def Shader "Shader" {
            uniform token info:id = "UsdPreviewSurface"
            color3f inputs:diffuseColor = (0.78, 0.83, 0.88)
            float inputs:metallic = 0.15
            float inputs:roughness = 0.5
            token outputs:surface
        }
    }
'''
    text = '''#usda 1.0
(
    defaultPrim = "Aircraft"
    upAxis = "Y"
    metersPerUnit = 1
)
def Xform "Aircraft" (
    kind = "component"
) {
    def Mesh "Airframe" (
        prepend apiSchemas = ["MaterialBindingAPI"]
    ) {
        uniform token subdivisionScheme = "none"
        uniform token orientation = "rightHanded"
        rel material:binding = </Aircraft/NeutralPaint>
'''
    text += '        int[] faceVertexCounts = [' + ', '.join(['3'] * len(triangles)) + ']\n'
    text += '        int[] faceVertexIndices = [' + ', '.join(map(str, triangles.ravel())) + ']\n'
    text += '        point3f[] points = [' + vectors(points) + ']\n'
    text += '        normal3f[] normals = [' + vectors(normals) + '] ( interpolation = "vertex" )\n'
    text += '        float3[] extent = [' + vectors([points.min(0), points.max(0)]) + ']\n'
    text += '    }\n' + material + '}\n'
    path.write_text(text)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=pathlib.Path)
    args = parser.parse_args()
    source = args.source.resolve()
    processed = ROOT / 'AssetSources/AI/A320/processed'
    runtime = ROOT / 'AssetSources/AI/Runtime'
    processed.mkdir(parents=True, exist_ok=True)
    runtime.mkdir(parents=True, exist_ok=True)
    raw, points, normals, faces = read_geometry(source)
    source_bounds = [points.min(0).tolist(), points.max(0).tolist()]
    # This verified Meshy export is +Y up, nose -X, right wing -Z.
    # Estimate fuselage vertical center from forward barrel, excluding wings/tail.
    barrel = points[(points[:, 0] > -.65) & (points[:, 0] < -.35) & (abs(points[:, 2]) < .06)]
    if len(barrel) < 100:
        raise ValueError('Source no longer matches the inspected A320 orientation')
    center = (points.min(0) + points.max(0)) / 2
    center[1] = (barrel[:, 1].min() + barrel[:, 1].max()) / 2
    scale = 37.57 / np.ptp(points[:, 0])
    points -= center
    points = np.stack((-points[:, 2], points[:, 1], points[:, 0]), axis=1) * scale
    normals = np.stack((-normals[:, 2], normals[:, 1], normals[:, 0]), axis=1)
    normals /= np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1e-12)
    manifest = dict(source=source.name, sha256=hashlib.sha256(raw).hexdigest(), sourceBounds=source_bounds,
                    sourcePivot=center.tolist(), metersPerSourceUnit=scale,
                    axes='X right wing / Y up / -Z nose', lengthMeters=37.57,
                    spanMeters=float(np.ptp(points[:, 0])), hasTextures=False, hasUVs=False, lods=[])
    for name, cell in [('A320', None), ('A320-medium', .125), ('A320-low', .25)]:
        p, n, f = (points, normals, faces) if cell is None else cluster_lod(points, normals, faces, cell)
        ascii_path = processed / (name + '.usda')
        crate_path = processed / (name + '.usdc')
        output = runtime / (name + '.usdz')
        write_usd(ascii_path, p, n, f)
        subprocess.run(['usdcat', str(ascii_path), '-o', str(crate_path)], check=True)
        # Apple's packager can leave temporary sibling directories. Keep those
        # in processed/, outside the app's resource tree.
        package_path = processed / (name + '.usdz')
        subprocess.run(['usdzip', str(package_path), '--asset', str(crate_path)], check=True)
        shutil.copyfile(package_path, output)
        item = dict(asset=output.name, vertices=len(p), triangles=len(f), bytes=output.stat().st_size,
                    bounds=[p.min(0).tolist(), p.max(0).tolist()], clusteringCellMeters=cell)
        manifest['lods'].append(item)
        print(json.dumps(item))
    (processed / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')


if __name__ == '__main__':
    main()
