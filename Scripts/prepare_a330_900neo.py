#!/usr/bin/env python3
"""Convert the supplied STARLUX A330-900neo to AeroTrack's white base airframe."""

from pathlib import Path
import shutil
import tempfile

import numpy as np

from paint_a320 import png, read_png
from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align


SOURCE = ROOT / "AssetSources/Models/A330/A330-900neo.glb"
AIRFRAME = "A330-900neo.usdz"
WHITE = 240


def white_atlas(source, folder):
    image = source.doc["images"][0]
    view = source.doc["bufferViews"][image["bufferView"]]
    start = view.get("byteOffset", 0)
    pixels = read_png(bytes(source.binary[start:start + view["byteLength"]]), 3)
    if pixels.shape != (1024, 1024, 3):
        raise ValueError("Expected the inspected 1024-pixel STARLUX atlas")
    painted = pixels.copy()
    y, x = np.indices(pixels.shape[:2])
    red, green, blue = pixels.astype(np.int16).transpose(2, 0, 1)

    # Isolate the diffuse paint colors and their antialiased edges. Keep the
    # window blue, neutral panel shading, fan and exhaust artwork, and tires.
    cockpit = (x < 108) & (y >= 835)
    spinner = (x >= 110) & (x < 187) & (y >= 437) & (y < 518)
    fans = (x >= 800) & (x < 924) & (y >= 795)
    navy = ((y >= 294) & (blue - red >= 7) & (blue - red <= 30)
            & (np.abs(7 * (green - red) - 3 * (blue - red)) <= 9))
    # A flat navy strip crosses the unused edge of the exhaust island.
    flat_navy = (red == 36) & (green == 48) & (blue == 64)
    painted[(navy & ~(cockpit | spinner | fans)) | flat_navy] = WHITE

    fin = (x >= 396) & (x < 916) & (y < 354)
    stabilizers = (x >= 330) & (x < 554) & (y >= 337) & (y < 374)
    fuselage = ((y >= 544) & (y < 654) & (x < 459)
                | (y >= 728) & (y < 752) & (x < 739)
                | (y >= 833) & (y < 924) & (x >= 108) & (x < 826) & (~fans | (y >= 914)))
    gold = (red - blue >= 3) & (10 * (green - blue) >= 3 * (red - blue))
    painted[(fin & (red > blue)) | ((stabilizers | fuselage) & gold)] = WHITE

    # The forward fuselage title overlaps the cabin windows and a door. Tile
    # an unobstructed window at each original center and copy the clean door.
    painted[932:994, 355:798] = WHITE
    window = pixels[947:961, 248:257]
    for center in (366, 383, 399, 416, 432, 449, 465, 482, 497, 514,
                   620, 637, 653, 670, 686, 702, 719, 736, 768, 784):
        painted[947:961, center - 4:center + 5] = window
    painted[920:995, 554:605] = pixels[915:990, 179:230]

    path = folder / "white-basecolor.png"
    png(path, painted)
    return path.read_bytes()


def main():
    source = GLB(SOURCE)
    meshes = source.meshes()
    # Rotate the -X nose to -Z and center vertically on the forward cabin ring.
    rotation = np.array([[0, 0, -1], [0, 1, 0], [1, 0, 0]])
    align(meshes, (0.155, 0.175), 63.69, rotation)
    with tempfile.TemporaryDirectory(prefix="aerotrack-a330-900neo-") as directory:
        folder = Path(directory)
        package = folder / AIRFRAME
        write_package(source, meshes, package, texture_overrides={0: white_atlas(source, folder)})
        shutil.copyfile(package, RUNTIME / AIRFRAME)
    print(f"{AIRFRAME}: {sum(len(mesh['f']) for mesh in meshes):,} triangles")


if __name__ == "__main__":
    main()
