#!/usr/bin/env python3
"""Derive the white first-generation E190 from the bundled E195-E2."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

import numpy as np

from prepare_a330_200 import shorten_texture_strip
from prepare_a380 import RUNTIME
from prepare_b747_400 import encode_jpeg, jpeg_pixels
from prepare_b777_200er import replace_geometry, take_section
from prepare_profile_paint_uvs import meshes


SOURCE = RUNTIME / "E195-E2.usdz"
AIRFRAME = "E190.usdz"
LENGTH = 36.24
SPAN = 28.72
TAIL_SPAN = 12.08
FORWARD_SHORTENING = 2.15
AFT_SHORTENING = 2.10

# Both side strips run tail to nose in this 1080-pixel reference view.
ATLAS_ORIGIN = 189.25
TEXELS_PER_METER = 9.60
FORWARD_PAINT = (268, 319, 278.5, FORWARD_SHORTENING)
AFT_PAINT = (91, 152, 117.7, AFT_SHORTENING)
TAIL_START = 12.0


def cabin_band(paint):
    left, right, _, _ = paint
    return (ATLAS_ORIGIN - right) / TEXELS_PER_METER, (ATLAS_ORIGIN - left) / TEXELS_PER_METER


def shell_components(mesh):
    # Weld by position for classification while preserving the source's UV
    # and normal seams in the exported mesh.
    points = mesh["p"]
    welded, vertices = np.unique(np.round(points, 4), axis=0, return_inverse=True)
    parents = np.arange(len(welded))

    def root(vertex):
        while parents[vertex] != vertex:
            parents[vertex] = parents[parents[vertex]]
            vertex = parents[vertex]
        return vertex

    for a, b, c in vertices[mesh["f"]]:
        parents[root(b)] = root(a)
        parents[root(c)] = root(a)
    labels = np.array([root(vertex) for vertex in vertices])
    for label in np.unique(labels):
        yield np.flatnonzero(labels == label)


def resize_engines(mesh):
    p, n = mesh["p"], mesh["n"]
    dome = np.zeros(len(p), dtype=bool)
    for indices in shell_components(mesh):
        points = p[indices]
        low, high = points.min(0), points.max(0)
        side = np.sign((low[0] + high[0]) / 2)
        near_engine = np.min(abs(points[:, 0])) > 3.8 and np.max(abs(points[:, 0])) < 6.8
        if near_engine and low[2] < -3.0 and high[2] < -1.1 and high[1] < 0:
            # The pylons stay deep enough to enter the wing as the nacelles
            # move inboard. The nacelles and fan pieces share one transform.
            pylon = high[2] > -2.0
            scale = np.array([.86, 1, .91] if pylon else [.78, .78, .88])
            pivot = np.array([side * 5.35, -1.8, -7.48])
            target = np.array([side * 4.52, -1.80 if pylon else -1.62, -6.57])
            p[indices] = target + (points - pivot) * scale
            n[indices] /= scale
        if low[1] > 1.5 and high[1] > 2.0 and low[2] > -1 and high[2] < 3:
            dome[indices] = True
    mesh["f"] = mesh["f"][~dome[mesh["f"]].all(1)]


def reshape_wings(mesh):
    p, n = mesh["p"], mesh["n"]
    x, _, z = p.T.copy()
    wing = (abs(x) > 6.75) & (z < 8)
    ix = np.flatnonzero(wing)
    spanwise = abs(x[ix])
    direction = np.sign(x[ix])
    source_span = spanwise.max()
    root, bend = 6.75, 15.40
    inner_width = bend - root
    tip_width = source_span - bend
    inner = np.clip((spanwise - root) / inner_width, 0, 1)
    tip = np.clip((spanwise - bend) / tip_width, 0, 1)
    winglet = spanwise > bend
    # Embraer's drawing places the winglet root at 13.80 m from center.
    # Turn the donor's raked tip upward and reduce the sweep above the bend.
    new_root = 13.80
    rise, sweep_reduction = 1.12, 0.82
    p[ix, 0] = direction * (root + (new_root - root) * inner + (SPAN / 2 - new_root) * tip)
    p[ix, 1] += rise * tip
    p[ix, 2] += 0.9 * inner - sweep_reduction * tip
    dx = np.where(winglet, (SPAN / 2 - new_root) / tip_width, (new_root - root) / inner_width)
    dy = np.where(winglet, rise / tip_width, 0)
    dz = np.where(winglet, -sweep_reduction / tip_width, 0.9 / inner_width)
    n[ix, 0] = (n[ix, 0] - direction * (dy * n[ix, 1] + dz * n[ix, 2])) / dx

    stabilizer = (z > 14) & (abs(x) > 1.5)
    stretch = (TAIL_SPAN / 2 - 1.5) / (abs(x[stabilizer]).max() - 1.5)
    p[stabilizer, 0] = np.sign(x[stabilizer]) * (1.5 + (abs(x[stabilizer]) - 1.5) * stretch)
    n[stabilizer, 0] /= stretch


def shorten_shell(mesh, forward_paint, aft_paint, tail_end, tail_shortening):
    fore_start, fore_end = cabin_band(forward_paint)
    aft_start, aft_end = cabin_band(aft_paint)
    planes = (-np.inf, fore_start, fore_end, aft_start, aft_end, TAIL_START, np.inf)
    # Only the fuselage reaches these cabin stations. Split spanning faces so
    # the paint follows the shortened cylinders cleanly at the boundaries.
    triangles = np.column_stack((mesh["p"], mesh["n"], mesh["uv"]))[mesh["f"]]
    segments = [take_section(triangles, low, high) for low, high in zip(planes, planes[1:])]
    vertices, indices = np.unique(np.round(np.concatenate(segments).reshape(-1, 8), 7),
                                  axis=0, return_inverse=True)
    p, n, uv = vertices[:, :3], vertices[:, 3:6], vertices[:, 6:]
    z = p[:, 2].copy()
    p[:, 2] += (forward_paint[3] * np.interp(z, (fore_start, fore_end), (1, 0))
                - aft_paint[3] * np.interp(z, (aft_start, aft_end), (0, 1))
                - tail_shortening * np.interp(z, (TAIL_START, tail_end), (0, 1)))
    n[z > TAIL_START, 2] /= 1 - tail_shortening / (tail_end - TAIL_START)
    return dict(p=p, n=n, uv=uv, f=indices.reshape(-1, 3))


def repaint(path, forward_paint, aft_paint):
    size = 2048
    panels = ((961, 987, 974), (1041, 1067, 1054))
    source = jpeg_pixels(path.read_bytes(), size)
    painted = source.copy()

    def px(value):
        return round(value * size / 1080)

    for top, bottom, window in panels:
        # Replace the extra E2 overwing exit with a cabin window from the
        # adjacent row. The other hatch stays at its original wing station.
        source[px(top):px(bottom), px(230):px(239)] = source[
            px(top):px(bottom), px(246):px(246) + px(239) - px(230)]
        strip = source[px(window - 7):px(window + 6), px(87):px(323)]
        glass = np.clip((222 - strip.mean(2)) / 55, 0, 1)[..., None] * .72
        strip[:] = np.rint(strip * (1 - glass) + np.array([52, 61, 68]) * glass)
        rows = slice(px(top), px(bottom))
        painted[rows] = source[rows]
        for left, right, seam, shortening in (forward_paint, aft_paint):
            if seam is None:
                continue
            shorten_texture_strip(painted, source, rows, px(left), px(right), px(seam),
                                  shortening * TEXELS_PER_METER * size / 1080)

    # Reuse the existing fan and inlet UVs. Neutralize the green swatch on
    # the donor's inlet rim to give it a bare-metal finish.
    inlet = painted[px(916):px(997), px(785):px(853)]
    gray = np.rint(inlet.mean(2, keepdims=True))
    inlet[:] = gray
    path.write_bytes(encode_jpeg(painted))


def convert(airframe, length, forward_paint, aft_paint):
    forward_shortening, aft_shortening = forward_paint[3], aft_paint[3]
    with tempfile.TemporaryDirectory(prefix="aerotrack-ejet-") as temporary:
        folder = Path(temporary)
        with zipfile.ZipFile(SOURCE) as archive:
            archive.extractall(folder)
            root = folder / archive.namelist()[0]
        ascii_path = folder / "aircraft.usda"
        subprocess.run(["usdcat", str(root), "-o", str(ascii_path)], check=True)
        text = ascii_path.read_text()
        parts = list(meshes(text))
        exterior = next(mesh for _, mesh in parts if mesh["material"] == 0)
        tail_end = exterior["p"][:, 2].max()
        tail_cut = np.ptp(exterior["p"][:, 2]) - length - forward_shortening - aft_shortening
        center = (exterior["p"][:, 2].min() + forward_shortening + tail_end - aft_shortening - tail_cut) / 2
        count = 0
        for match, mesh in reversed(parts):
            if mesh["material"] == 0:
                resize_engines(mesh)
                reshape_wings(mesh)
                mesh = shorten_shell(mesh, forward_paint, aft_paint, tail_end, tail_cut)
            else:
                mesh["p"][:, 2] += forward_shortening
            mesh["p"][:, 2] -= center
            mesh["n"] /= np.linalg.norm(mesh["n"], axis=1, keepdims=True)
            a, b, c = mesh["p"][mesh["f"]].transpose(1, 0, 2)
            has_area = np.linalg.norm(np.cross(b - a, c - a), axis=1) > 2e-8
            mesh["f"] = mesh["f"][has_area]
            text = text[:match.start()] + replace_geometry(match[0], mesh) + text[match.end():]
            count += len(mesh["f"])
        repaint(folder / "0/texture-0.jpg", forward_paint, aft_paint)
        ascii_path.write_text(text)
        package = folder / airframe
        subprocess.run(["usdcat", str(ascii_path), "-o", str(root)], check=True)
        subprocess.run(["usdzip", airframe, "--asset", root.name], cwd=folder, check=True)
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, RUNTIME / airframe)
    print(f"{airframe}: {length:.2f} m length, {SPAN:.2f} m span, {count:,} triangles")


if __name__ == "__main__":
    convert(AIRFRAME, LENGTH, FORWARD_PAINT, AFT_PAINT)
