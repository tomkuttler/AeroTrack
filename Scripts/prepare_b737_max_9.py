#!/usr/bin/env python3
"""Derive the white 737 MAX 9 from AeroTrack's bundled 737-8200."""

from dataclasses import dataclass
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

import numpy as np

from prepare_a380 import RUNTIME
from prepare_b777_200er import replace_geometry, take_section
from prepare_profile_paint_uvs import meshes


SOURCE = RUNTIME / "B737-8200.usdz"
AIRFRAME = "B737-MAX-9.usdz"
LENGTH = 42.11
SPAN = 35.92
# Boeing's overwing exits move aft by about 1.57 m relative to the nose.
FORWARD_EXTENSION = 1.57
FUSELAGE = 1
CABIN_WINDOWS = 4
SECTION_CENTER = np.array([0, .05])
SHELL_CROWN = 2.05


@dataclass(frozen=True)
class CabinInsert:
    # The cuts fall between windows to keep the original glazing and bezels intact.
    start: float
    end: float
    extension: float


def section_edges(skin, station):
    """Intersect the outer fuselage with a plane between cabin windows."""
    z = skin[..., 2]
    cross = (z.min(1) < station) & (station < z.max(1))
    triangles = skin[cross]
    following = np.roll(triangles, -1, axis=1)
    a, b = triangles[..., 2] - station, following[..., 2] - station
    use = (a < 0) != (b < 0)
    start, end = triangles[use], following[use]
    weight = (station - start[:, 2]) / (end[:, 2] - start[:, 2])
    points = start[:, :2] + (end[:, :2] - start[:, :2]) * weight[:, None]
    edges = points.reshape(-1, 2, 2)
    # Antennas can cross the aft plane above the skin. Their shapes are
    # independent of the fuselage contour used to fit the cabin insert.
    return edges[edges[..., 1].max(1) < SHELL_CROWN] - SECTION_CENTER


def section_radii(edges, angles):
    """Find the exterior radius at each angle around a fuselage section."""
    start = edges[:, 0]
    vector = edges[:, 1] - start
    direction = np.column_stack((np.cos(angles), np.sin(angles)))[:, None, :]
    denominator = direction[..., 0] * vector[:, 1] - direction[..., 1] * vector[:, 0]
    with np.errstate(divide="ignore", invalid="ignore"):
        distance = (start[:, 0]*vector[:, 1] - start[:, 1]*vector[:, 0]) / denominator
        fraction = (start[:, 0]*direction[..., 1] - start[:, 1]*direction[..., 0]) / denominator
    hits = (distance > 0) & (fraction >= -1e-7) & (fraction <= 1 + 1e-7)
    radii = np.where(hits, distance, 0).max(1)
    if (radii == 0).any():
        raise ValueError("The donor fuselage section is open")
    return radii


def fit_insert(triangles, insert, radial_fit):
    p = triangles[..., :3]
    n = triangles[..., 3:6]
    progress = np.clip((p[..., 2] - insert.start) / (insert.end - insert.start), 0, 1)
    # The copied strip begins on the original cut. Its far end must match
    # that same contour when it meets the translated continuation.
    angle = np.arctan2(p[..., 1] - SECTION_CENTER[1], p[..., 0] - SECTION_CENTER[0])
    angles, correction = radial_fit
    scale = 1 + progress**2 * (np.interp(angle, angles, correction) - 1)
    p[..., :2] = SECTION_CENTER + (p[..., :2] - SECTION_CENTER) * scale[..., None]
    n[..., :2] /= scale[..., None]
    p[..., 2] = insert.start + progress * insert.extension
    n[..., 2] *= (insert.end - insert.start) / insert.extension


def extend(mesh, inserts, radial_fits, recenter, span_scale):
    channels = [mesh["p"], mesh["n"]]
    if mesh["uv"] is not None:
        channels.append(mesh["uv"])
    triangles = np.column_stack(channels)[mesh["f"]]
    forward, aft = inserts
    sections = []
    for low, high, offset in (
        (-np.inf, forward.start, 0),
        (forward.start, aft.start, forward.extension),
        (aft.start, np.inf, forward.extension + aft.extension),
    ):
        section = take_section(triangles, low, high)
        section[..., 2] += offset
        sections.append(section)

    if mesh["material"] in (FUSELAGE, CABIN_WINDOWS):
        offset = 0
        for insert, radial_fit in zip(inserts, radial_fits, strict=True):
            cabin = take_section(triangles, insert.start, insert.end)
            if mesh["material"] == FUSELAGE:
                # Only carry the cabin skin into the extension. Keep the
                # original antennas and external fittings on their sections.
                cabin = cabin[cabin[..., 1].max(1) < SHELL_CROWN]
            fit_insert(cabin, insert, radial_fit)
            cabin[..., 2] += offset
            sections.append(cabin)
            offset += insert.extension

    vertices, faces = np.unique(np.round(np.concatenate(sections).reshape(-1, triangles.shape[-1]), 7),
                                axis=0, return_inverse=True)
    p, n = vertices[:, :3], vertices[:, 3:6]
    p[:, 2] -= recenter
    p[:, 0] *= span_scale
    n[:, 0] /= span_scale
    n /= np.linalg.norm(n, axis=1, keepdims=True)
    return dict(p=p, n=n, uv=vertices[:, 6:] if mesh["uv"] is not None else None, f=faces.reshape(-1, 3))


def main():
    with tempfile.TemporaryDirectory(prefix="aerotrack-b39m-") as directory:
        folder = Path(directory)
        with zipfile.ZipFile(SOURCE) as archive:
            archive.extractall(folder)
            root = folder / archive.namelist()[0]
        ascii_path = folder / "aircraft.usda"
        subprocess.run(["usdcat", str(root), "-o", str(ascii_path)], check=True)
        text = ascii_path.read_text()
        parts = list(meshes(text))
        points = np.concatenate([mesh["p"] for _, mesh in parts])
        aft_extension = LENGTH - np.ptp(points[:, 2]) - FORWARD_EXTENSION
        inserts = (CabinInsert(-10.27, -8.69, FORWARD_EXTENSION),
                   CabinInsert(6.055, 7.055, aft_extension))
        recenter = (points[:, 2].min() + points[:, 2].max() + FORWARD_EXTENSION + aft_extension) / 2
        span_scale = SPAN / np.ptp(points[:, 0])
        skin = next(mesh for _, mesh in parts if mesh["material"] == FUSELAGE)
        triangles = skin["p"][skin["f"]]
        angles = np.linspace(-np.pi, np.pi, 721)
        radial_fits = []
        for insert in inserts:
            start = section_radii(section_edges(triangles, insert.start), angles)
            end = section_radii(section_edges(triangles, insert.end), angles)
            radial_fits.append((angles, start / end))

        triangle_count = 0
        for match, mesh in reversed(parts):
            model = extend(mesh, inserts, radial_fits, recenter, span_scale)
            text = text[:match.start()] + replace_geometry(match[0], model) + text[match.end():]
            triangle_count += len(model["f"])
        ascii_path.write_text(text)

        package = folder / AIRFRAME
        subprocess.run(["usdcat", str(ascii_path), "-o", str(root)], check=True)
        subprocess.run(["usdzip", AIRFRAME, "--asset", root.name], cwd=folder, check=True)
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, RUNTIME / AIRFRAME)
    print(f"{AIRFRAME}: {triangle_count:,} triangles, {LENGTH:.2f} m long, {SPAN:.2f} m span")


if __name__ == "__main__":
    main()
