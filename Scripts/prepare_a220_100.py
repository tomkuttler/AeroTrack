#!/usr/bin/env python3
"""Derive the A220-100 runtime model from the bundled A220-300."""

from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile

import numpy as np

from paint_a320 import png
from prepare_a220 import LENGTH_METERS as A220_300_LENGTH, cabin_paint
from prepare_a380 import RUNTIME
from prepare_profile_paint_uvs import (
    BOTTOM, HALF_LENGTH, MARKER, PANEL_HEIGHT, TOP, WIDTH, meshes, vectors,
)


AIRFRAME = "A220-100.usdz"
LENGTH = 35.0
SPAN = 35.1
WHEELBASE = 13.11


def ramp(z, start, end):
    t = np.clip((z - start) / (end - start), 0, 1)
    return t * t * (3 - 2 * t), 6 * t * (1 - t) / (end - start)


def reshape(mesh, forward, source_tip):
    p, normals = mesh["p"], mesh["n"]
    x, _, z = p.T.copy()
    aft = A220_300_LENGTH - LENGTH - forward
    # Shorten the cabin outside the wing region. The nose, tail, and
    # each landing gear assembly translate as complete parts.
    fore_ramp, fore_slope = ramp(z, -13.8, -8.1)
    aft_ramp, aft_slope = ramp(z, 6.7, 10.7)
    offset_z = forward * (1 - fore_ramp) - aft * aft_ramp - (forward - aft) / 2
    p[:, 2] += offset_z
    normals[:, 2] /= 1 - forward * fore_slope - aft * aft_slope

    # Reach the published span by extending the wing outside the nacelles.
    # This keeps the engine mounts and wing roots at their original size.
    root = 6.6
    outer_span = source_tip - root
    t = np.clip((abs(x) - root) / outer_span, 0, 1)
    extension = SPAN / 2 - source_tip
    p[:, 0] += np.sign(x) * extension * t**2
    normals[:, 0] /= 1 + 2 * extension * t / outer_span
    normals /= np.linalg.norm(normals, axis=1, keepdims=True)

    if mesh["material"] in (1, 6):
        # Reposition the side-profile UVs in meters. Keep the separate
        # cockpit and winglet artwork coordinates from the original.
        profile = abs(x) < 3
        uv = mesh["uv"]
        direction = np.where(uv[profile, 1] > .5, 1, -1)
        uv[profile, 0] += direction * offset_z[profile] / (2 * HALF_LENGTH)


def replace_geometry(block, mesh):
    points = mesh["p"]
    attributes = {
        "points": points,
        "normals": mesh["n"],
        "extent": np.array([points.min(0), points.max(0)]),
    }
    if mesh["material"] in (1, 6):
        attributes["primvars:st"] = mesh["uv"]
    for name, values in attributes.items():
        pattern = r"(\b" + re.escape(name) + r" = \[)[^\]]*(\])"
        block, replacements = re.subn(pattern, lambda m: m[1] + vectors(values) + m[2], block)
        if replacements != 1:
            raise ValueError(f"{mesh['name']} is missing its {name} array")
    return block


def cabin_atlas(path, forward):
    center_shift = forward - (A220_300_LENGTH - LENGTH) / 2
    exit_station = -2.93 - center_shift
    stations = np.r_[np.linspace(-11.25, exit_station - .80, 13), exit_station,
                     np.linspace(exit_station + 1.08, 7.69, 19)]
    windows = list(zip(stations, np.interp(stations, [-11.25, exit_station, 7.69], [.89, .84, .80])))
    z = np.linspace(-HALF_LENGTH, HALF_LENGTH, WIDTH)
    y = np.linspace(TOP, BOTTOM, PANEL_HEIGHT)
    port = ((-12.35, .32, .83, 1.90), (exit_station, .76, .59, 1.08), (8.73, .28, .83, 1.82))
    starboard = ((-12.35, .12, .83, 1.52), port[1], (8.73, .12, .83, 1.52))
    png(path, np.concatenate([cabin_paint(z, y, port, windows), cabin_paint(z[::-1], y, starboard, windows)]))


def main():
    with tempfile.TemporaryDirectory(prefix="aerotrack-bcs1-") as temporary:
        folder = Path(temporary)
        with zipfile.ZipFile(RUNTIME / "A220-300.usdz") as archive:
            archive.extractall(folder)
            root = folder / archive.namelist()[0]
        ascii_path = folder / "aircraft.usda"
        subprocess.run(["usdcat", str(root), "-o", str(ascii_path)], check=True)
        text = ascii_path.read_text()
        if MARKER not in text:
            raise ValueError("The base A220-300 must have side-profile paint UVs")
        parts = list(meshes(text))
        wheels = next(mesh["p"][:, 2] for _, mesh in parts if mesh["material"] == 2)
        nose, main_gear = wheels[wheels < -10], wheels[wheels > -5]
        forward = ((main_gear.min() + main_gear.max()) - (nose.min() + nose.max())) / 2 - WHEELBASE
        source_tip = max(abs(mesh["p"][:, 0]).max() for _, mesh in parts)
        for match, mesh in reversed(parts):
            reshape(mesh, forward, source_tip)
            text = text[:match.start()] + replace_geometry(match[0], mesh) + text[match.end():]
        cabin_atlas(folder / "0/texture-0.png", forward)
        ascii_path.write_text(text)

        package = folder / AIRFRAME
        subprocess.run(["usdcat", str(ascii_path), "-o", str(root)], check=True)
        subprocess.run(["usdzip", AIRFRAME, "--asset", root.name], cwd=folder, check=True)
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, RUNTIME / AIRFRAME)
    print(f"{AIRFRAME}: {LENGTH:.2f} m length, {SPAN:.2f} m span")


if __name__ == "__main__":
    main()
