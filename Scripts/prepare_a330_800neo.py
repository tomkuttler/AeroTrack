#!/usr/bin/env python3
"""Derive the white A330-800neo from AeroTrack's bundled A330-900neo."""

from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile

import numpy as np

from paint_a320 import png, read_png
from prepare_a330_200 import shorten_texture_strip
from prepare_a380 import RUNTIME
from prepare_b777_200er import replace_geometry, take_section
from prepare_profile_paint_uvs import meshes


SOURCE = RUNTIME / "A330-900neo.usdz"
AIRFRAME = "A330-800neo.usdz"
LENGTH = 58.36
SPAN = 64.0
HEIGHT = 17.39
WHEELBASE = 22.18
BODY_MATERIAL = 2
FIN_CROWN = 3.0

# The forward cabin shares a UV island between both sides, with mirrored
# horizontal coordinates about texel 575. The aft strip uses one direction.
FORE_RATE = 30.78
FORE_ORIGIN = 1008.3
FORE_LEFT, FORE_RIGHT = 365, 545
FORE_BAND = ((FORE_LEFT - FORE_ORIGIN) / FORE_RATE, (FORE_RIGHT - FORE_ORIGIN) / FORE_RATE)
AFT_BAND = (11.05, 16.30)
AFT_LEFT, AFT_RIGHT = 558, 714
CABIN_ATLAS_TOP = 832


def wheelbase(points):
    wheels = points[points[:, 1] < -4.2]
    nose = wheels[(abs(wheels[:, 0]) < 1) & (wheels[:, 2] < -23), 2]
    main = wheels[(abs(wheels[:, 0]) > 5) & (abs(wheels[:, 2]) < 3), 2]
    return ((main.min() + main.max()) - (nose.min() + nose.max())) / 2


def compress_shell(triangles, forward, aft, fin_scale):
    vertices, indices = np.unique(np.round(triangles.reshape(-1, 8), 7),
                                  axis=0, return_inverse=True)
    p, n, uv = vertices[:, :3], vertices[:, 3:6], vertices[:, 6:]
    z = p[:, 2].copy()
    fore_fraction = np.interp(z, FORE_BAND, [1, 0])
    aft_fraction = np.interp(z, AFT_BAND, [0, 1])
    p[:, 2] += forward * fore_fraction - aft * aft_fraction
    fin = (z > AFT_BAND[1]) & (p[:, 1] > FIN_CROWN)
    p[fin, 1] = FIN_CROWN + (p[fin, 1] - FIN_CROWN) * fin_scale
    n[fin, 1] /= fin_scale
    return dict(p=p, n=n, uv=uv, f=indices.reshape(-1, 3))


def reshape_body(mesh, forward, aft, fin_scale):
    # Subdivide the fuselage at the deformation boundaries. The shortened
    # forward section needs its own paint because other faces share its UVs.
    triangles = np.column_stack((mesh["p"], mesh["n"], mesh["uv"]))[mesh["f"]]
    planes = (-np.inf, *FORE_BAND, *AFT_BAND, np.inf)
    nose, cabin, center, rear_cabin, tail = [take_section(triangles, low, high)
                                            for low, high in zip(planes, planes[1:])]
    body = compress_shell(np.concatenate((nose, center, rear_cabin, tail)), forward, aft, fin_scale)
    cabin = compress_shell(cabin, forward, aft, fin_scale)
    if cabin["uv"][:, 1].max() > (1024 - CABIN_ATLAS_TOP) / 1024:
        raise ValueError("Forward cabin UVs must fit in the cropped atlas")
    cabin["uv"][:, 1] *= 1024 / (1024 - CABIN_ATLAS_TOP)
    return body, cabin


def resize_span_and_center(mesh, center_shift, source_half_span):
    p, n = mesh["p"], mesh["n"]
    p[:, 2] -= center_shift
    # Taper the small span correction from the outer wing, away from the
    # fuselage, wing roots and engines.
    x = p[:, 0].copy()
    inner_station = 20.0
    outer_width = source_half_span - inner_station
    t = np.clip((abs(x) - inner_station) / outer_width, 0, 1)
    change = SPAN / 2 - source_half_span
    p[:, 0] += np.sign(x) * change * t**2
    n[:, 0] /= 1 + 2 * change * t / outer_width
    n /= np.linalg.norm(n, axis=1, keepdims=True)


def repaint(path, forward, aft):
    pixels = read_png(path.read_bytes(), 3)
    if pixels.shape != (1024, 1024, 3):
        raise ValueError("Expected the bundled A330-900neo's 1K paint atlas")
    painted = pixels.copy()
    # Remove the same cabin length from each mirrored side without changing
    # the size of the surviving windows or moving the doors on the atlas.
    mirror = 1150
    fore_seam = 389
    fore_texels = forward * FORE_RATE
    side_rows = slice(918, 1016)
    shorten_texture_strip(painted, pixels, side_rows, FORE_LEFT, FORE_RIGHT, fore_seam, fore_texels)
    shorten_texture_strip(painted, pixels, side_rows, mirror - FORE_RIGHT, mirror - FORE_LEFT,
                          mirror - fore_seam - fore_texels, fore_texels)
    png(path.with_name("texture-1.png"), painted[CABIN_ATLAS_TOP:])

    painted = pixels.copy()
    aft_texels = aft * (AFT_RIGHT - AFT_LEFT) / (AFT_BAND[1] - AFT_BAND[0])
    shorten_texture_strip(painted, pixels, slice(717, 834), AFT_LEFT, AFT_RIGHT, 571.5, aft_texels)
    png(path, painted)


def main():
    with tempfile.TemporaryDirectory(prefix="aerotrack-a338-") as temporary:
        folder = Path(temporary)
        with zipfile.ZipFile(SOURCE) as archive:
            archive.extractall(folder)
            root = folder / archive.namelist()[0]
        ascii_path = folder / "aircraft.usda"
        subprocess.run(["usdcat", str(root), "-o", str(ascii_path)], check=True)
        text = ascii_path.read_text()
        parts = list(meshes(text))
        points = np.concatenate([mesh["p"] for _, mesh in parts])
        body = next(mesh for _, mesh in parts if mesh["material"] == BODY_MATERIAL)
        forward = wheelbase(body["p"]) - WHEELBASE
        aft = np.ptp(points[:, 2]) - LENGTH - forward
        source_half_span = np.ptp(points[:, 0]) / 2
        center_shift = (forward - aft) / 2
        fin_scale = 1 + (HEIGHT - np.ptp(points[:, 1])) / (points[:, 1].max() - FIN_CROWN)
        triangle_count = 0
        for match, mesh in reversed(parts):
            cabin_block = ""
            if mesh["material"] == BODY_MATERIAL:
                mesh, cabin = reshape_body(mesh, forward, aft, fin_scale)
                resize_span_and_center(cabin, center_shift, source_half_span)
                cabin_block = ("\n" + replace_geometry(match[0], cabin)
                               .replace('"Part2"', '"Part3"').replace("/Materials/M2>", "/Materials/M3>"))
                triangle_count += len(cabin["f"])
            resize_span_and_center(mesh, center_shift, source_half_span)
            text = text[:match.start()] + replace_geometry(match[0], mesh) + cabin_block + text[match.end():]
            triangle_count += len(mesh["f"])
        # The cabin uses M2's finish and a small, independently repainted atlas.
        material = re.search(r'        def Material "M2"\n        \{[\s\S]*?\n        \}', text)
        cabin_material = (material[0].replace('"M2"', '"M3"').replace("/M2/", "/M3/")
                          .replace("texture-0.png", "texture-1.png"))
        text = text[:material.end()] + "\n\n" + cabin_material + text[material.end():]
        repaint(folder / "0/texture-0.png", forward, aft)
        ascii_path.write_text(text)

        package = folder / AIRFRAME
        subprocess.run(["usdcat", str(ascii_path), "-o", str(root)], check=True)
        subprocess.run(["usdzip", AIRFRAME, "--asset", root.name], cwd=folder, check=True)
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, RUNTIME / AIRFRAME)
    print(f"{AIRFRAME}: {LENGTH:.2f} m length, {SPAN:.2f} m span, {triangle_count:,} triangles")


if __name__ == "__main__":
    main()
