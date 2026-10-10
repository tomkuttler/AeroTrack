#!/usr/bin/env python3
"""Derive the white A330-200 from AeroTrack's bundled A330-300."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

import numpy as np

from paint_a320 import png, read_png
from prepare_a380 import RUNTIME
from prepare_b777_200er import replace_geometry, take_section
from prepare_profile_paint_uvs import meshes


SOURCE = RUNTIME / "A330-300.usdz"
AIRFRAME = "A330-200.usdz"
LENGTH = 58.82
SPAN = 60.30
FORWARD_SHORTENING = 25.38 - 22.18
FIN_EXTENSION = 17.39 - 16.79

# The nose and tail occupy separate horizontal strips on the original 1K
# texture, both at 21.30 texels per meter. These are their U intercepts at Z=0.
TEXELS_PER_METER = 21.30
FORWARD_ATLAS = (1009.16, 543, 693)
AFT_ATLAS = (15.10, 238, 356)


def cabin_band(atlas):
    origin, left, right = atlas
    return (left - origin) / TEXELS_PER_METER, (right - origin) / TEXELS_PER_METER


def reshape(mesh, aft_shortening):
    fore_start, fore_end = cabin_band(FORWARD_ATLAS)
    aft_start, aft_end = cabin_band(AFT_ATLAS)
    triangles = np.column_stack((mesh["p"], mesh["n"], mesh["uv"]))[mesh["f"]]
    # Split faces at the deformation boundaries. The compressed strips join
    # continuously and the wings, engines, nose and tail translate intact.
    planes = (-np.inf, fore_start, fore_end, aft_start, aft_end, np.inf)
    sections = [take_section(triangles, low, high) for low, high in zip(planes, planes[1:])]
    vertices, indices = np.unique(np.round(np.concatenate(sections).reshape(-1, 8), 7),
                                  axis=0, return_inverse=True)
    p, n, uv = vertices[:, :3], vertices[:, 3:6], vertices[:, 6:]
    z = p[:, 2].copy()
    fore = np.clip((fore_end - z) / (fore_end - fore_start), 0, 1)
    aft = np.clip((z - aft_start) / (aft_end - aft_start), 0, 1)
    p[:, 2] += FORWARD_SHORTENING * fore - aft_shortening * aft
    p[:, 2] -= (p[:, 2].max() + p[:, 2].min()) / 2

    # Raise the upper fin around the tail's crown while keeping its root and
    # the horizontal stabilizers attached at the original stations.
    crown = 2.94
    fin = (z > 18.60) & (p[:, 1] > crown)
    fin_scale = 1 + FIN_EXTENSION / (p[:, 1].max() - crown)
    p[fin, 1] = crown + (p[fin, 1] - crown) * fin_scale
    n[fin, 1] /= fin_scale

    span_scale = SPAN / np.ptp(p[:, 0])
    p[:, 0] *= span_scale
    n[:, 0] /= span_scale
    n /= np.linalg.norm(n, axis=1, keepdims=True)
    return dict(p=p, n=n, uv=uv, f=indices.reshape(-1, 3))


def shorten_texture_strip(painted, pixels, rows, left, right, seam, removed):
    # Skip the removed windows between two light gaps, then spread the
    # surviving artwork over the compressed band's original UV interval.
    source_x = left + np.arange(right - left) * (1 - removed / (right - left))
    source_x[source_x >= seam] += removed
    column = source_x.astype(int)
    fraction = (source_x - column)[None, :, None]
    painted[rows, left:right] = np.rint(pixels[rows, column] * (1 - fraction)
                                        + pixels[rows, column + 1] * fraction)


def repaint(path, aft_shortening):
    pixels = read_png(path.read_bytes(), 3)
    if pixels.shape != (1024, 1024, 3):
        raise ValueError("Expected the bundled A330-300's 1K paint atlas")
    painted = pixels.copy()
    _, fore_left, fore_right = FORWARD_ATLAS
    _, aft_left, aft_right = AFT_ATLAS
    for rows in (slice(0, 136), slice(145, 281)):
        shorten_texture_strip(painted, pixels, rows, fore_left, fore_right, 596.5,
                              FORWARD_SHORTENING * TEXELS_PER_METER)
    shorten_texture_strip(painted, pixels, slice(742, 1024), aft_left, aft_right, 299.5,
                          aft_shortening * TEXELS_PER_METER)
    # Match the stabilizer fairings to the adjacent white paint while
    # retaining a darker line where each stabilizer enters the fuselage.
    for top, bottom, hinge in ((754, 806, 777), (953, 1005, 985)):
        fairing = painted[top:bottom, 522:600]
        adjacent = np.median(pixels[top:bottom, 505:520], axis=1, keepdims=True)
        distance = (np.arange(top, bottom)[:, None, None] - hinge) / 2.5
        blend = 0.78 - 0.48 * np.exp(-distance**2)
        fairing[:] = np.rint(fairing + blend * np.maximum(adjacent - fairing, 0))
    png(path, painted)


def main():
    with tempfile.TemporaryDirectory(prefix="aerotrack-a332-") as temporary:
        folder = Path(temporary)
        with zipfile.ZipFile(SOURCE) as archive:
            archive.extractall(folder)
            root = folder / archive.namelist()[0]
        ascii_path = folder / "aircraft.usda"
        subprocess.run(["usdcat", str(root), "-o", str(ascii_path)], check=True)
        text = ascii_path.read_text()
        [(match, source)] = meshes(text)
        aft_shortening = np.ptp(source["p"][:, 2]) - LENGTH - FORWARD_SHORTENING
        model = reshape(source, aft_shortening)
        repaint(folder / "0/texture-0.png", aft_shortening)
        ascii_path.write_text(text[:match.start()] + replace_geometry(match[0], model) + text[match.end():])

        package = folder / AIRFRAME
        subprocess.run(["usdcat", str(ascii_path), "-o", str(root)], check=True)
        subprocess.run(["usdzip", AIRFRAME, "--asset", root.name], cwd=folder, check=True)
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, RUNTIME / AIRFRAME)
    print(f"{AIRFRAME}: {LENGTH:.2f} m length, {SPAN:.2f} m span, {len(model['f']):,} triangles")


if __name__ == "__main__":
    main()
