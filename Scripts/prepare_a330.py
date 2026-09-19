#!/usr/bin/env python3
"""Convert the supplied A330-300 and create an unbranded paint variant."""

import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np

from paint_a320 import png
from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts


SOURCE = ROOT / "AssetSources/OpenSource/A330"


def white_atlas(source, folder):
    """Retouch the inspected 1K atlas while retaining its mechanical details."""
    image = source.doc["images"][0]
    view = source.doc["bufferViews"][image["bufferView"]]
    start = view.get("byteOffset", 0)
    rgba = subprocess.run(["magick", "png:-", "-depth", "8", "rgba:-"],
                          input=source.binary[start:start + view["byteLength"]],
                          stdout=subprocess.PIPE, check=True).stdout
    pixels = np.frombuffer(rgba, dtype=np.uint8).reshape(1024, 1024, 4)
    painted = pixels[:, :, :3].copy()

    # Replace the titles with clean paint from the same rows. The cabin
    # windows lie just outside these strips and use their original texels.
    for top, bottom in ((14, 44), (238, 268)):
        painted[top:bottom, 485:667] = pixels[top:bottom, 748:930, :3]
    for left, top, right, bottom, blank_x in (
        (386, 59, 406, 77, 408), (386, 207, 406, 225, 408),  # Nose cranes
        (413, 41, 429, 55, 431), (413, 225, 429, 239, 431),  # Alliance emblems
        (469, 44, 477, 54, 479), (725, 44, 733, 54, 734),  # Door placards
        (485, 58, 533, 72, 550), (485, 210, 533, 224, 550),  # Aircraft names
        (286, 802, 333, 814, 342), (286, 948, 333, 961, 342),  # Registration and flag
    ):
        painted[top:bottom, left:right] = pixels[top:bottom, blank_x:blank_x + 1, :3]

    y, x = np.indices((1024, 1024))
    red = pixels[:, :, 0].astype(int)
    blue = pixels[:, :, 2].astype(int) - red
    # The two fin islands are separate from the fuselage. Cover the crane
    # circles along with the blue paint and keep a subtle rudder seam.
    for top, bottom, left, right, logo_x, logo_y, hinge in (
        (190, 388, 113, 369, 212, 302, (139, 242)),
        (441, 639, 149, 404, 306, 553, (368, 259)),
    ):
        region = (y >= top) & (y < bottom) & (x >= left) & (x < right)
        crane = (x - logo_x) ** 2 + (y - logo_y) ** 2 <= 45 ** 2
        distance = x - np.interp(y, [top, bottom], hinge)
        shade = np.rint(235 - 12 * (y - top) / (bottom - top) - 17 * np.exp(-distance ** 2 / 1.6))
        mask = region & (((blue > 8) & (red < 95)) | crane)
        painted[mask] = shade[mask, None]

    # Extend the existing white side's lighting across the navy aft stripe.
    # Keep the dark stabilizer root and put the rear door seam back on top.
    for top, bottom, root_y, door_top in ((739, 873, 778, 763), (890, 1023, 980, 957)):
        region = (y >= top) & (y < bottom) & (x >= 327) & (x < 630)
        root = (((x - 560) / 39) ** 2 + ((y - root_y) / 24) ** 2 < 1) & (blue <= 5)
        door = (x >= 399) & (x <= 426) & (y >= door_top) & (y <= door_top + 43)
        # Sample white paint clear of the cabin window row. Include the
        # desaturated antialiasing pixels at the boundary of the old stripe.
        white = np.percentile(pixels[:, 210:273, :3], 88, axis=1)
        window_row = np.abs(np.arange(1024) - (789 if top == 739 else 973)) <= 6
        white[window_row] = np.mean(white[np.flatnonzero(window_row)[[0, -1]] + [-1, 1]], axis=0)
        mask = region & (((blue > 3) & (red < 190)) | door) & ~root
        painted[mask] = white[y[mask]]
        outline = door & ((x <= 400) | (x >= 425) | (y <= door_top + 1) | (y >= door_top + 42))
        painted[outline] = (white[y[outline]] * 0.78).astype(np.uint8)

    path = folder / "white-basecolor.png"
    png(path, painted)
    return path.read_bytes()


def main():
    filename = "A330_lufthansa.glb"
    runtime = "OpenSource-A330-lufthansa.usdz"
    source = GLB(SOURCE / filename)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # Each source part carries the full vertex table at its own translation.
    # Strip unreferenced vertices before computing the airframe bounds.
    for mesh in meshes:
        used, indices = np.unique(mesh["f"], return_inverse=True)
        mesh.update(p=mesh["p"][used], n=mesh["n"][used], uv=mesh["uv"][used],
                    f=indices.reshape(-1, 3))
    pivot, scale = align(meshes, (0.20, 0.34), 63.66, np.eye(3))
    meshes = merge_material_parts(meshes)
    # The supplied base-color atlas is fully opaque. Use the opaque draw path
    # so SceneKit writes depth for the fuselage, engines and wings.
    source.doc["materials"][0]["alphaMode"] = "OPAQUE"
    with tempfile.TemporaryDirectory(prefix="aerotrack-a330-") as folder:
        package = Path(folder) / runtime
        write_package(source, meshes, package, normalize_png=True)
        shutil.copyfile(package, RUNTIME / runtime)
        white_runtime = "OpenSource-A330-white.usdz"
        white_package = Path(folder) / "white" / white_runtime
        write_package(source, meshes, white_package, normalize_png=True,
                      texture_overrides={0: white_atlas(source, Path(folder))})
        shutil.copyfile(white_package, RUNTIME / white_runtime)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    record = dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=runtime,
                  whiteRuntime=white_runtime,
                  sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                  meshes=len(meshes), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                  bounds=[points.min(axis=0).tolist(), points.max(axis=0).tolist()])
    (SOURCE / "manifest.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{runtime} and {white_runtime}: {record["triangles"]:,} triangles each')


if __name__ == "__main__":
    main()
