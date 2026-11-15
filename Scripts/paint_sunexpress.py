#!/usr/bin/env python3
"""Reproduce the two supplied SunExpress Boeing 737 reference schemes."""

import json
from pathlib import Path
import shutil
import subprocess
import tempfile
from types import SimpleNamespace
import zipfile

import numpy as np

from paint_a320 import png, read_png
from paint_a321neo_lufthansa import bake
from paint_discover import rgba
from paint_eurowings import sample_rgba
from paint_ita import append_decal
from paint_lufthansa_city import lettering
from prepare_a380 import ROOT, RUNTIME, write_package
from prepare_b747_400 import encode_jpeg
from prepare_profile_paint_uvs import (
    B737_AIRFRAME, B737_PAINT_SLOTS, B737_TOP, MARKER, PANEL_HEIGHT, WIDTH, meshes, plane,
)


NG = "B737-800"
MAX = B737_AIRFRAME
BLUE = np.array([21, 64, 137])
BELLY = np.array([20, 49, 98])
ORANGE = np.array([243, 93, 33])
WHITE = np.array([231, 231, 231])


def turkish_flag():
    flag = b'''<svg xmlns="http://www.w3.org/2000/svg" width="180" height="120" viewBox="0 0 180 120">
      <path fill="#e30a17" d="M0 0h180v120H0z"/>
      <circle cx="60" cy="60" r="30" fill="#fff"/><circle cx="67.5" cy="60" r="24" fill="#e30a17"/>
      <path fill="#fff" d="m95 60 11.4-3.7v-11.5l7.2 9.2 11.3-3.4-6.9 9.4 6.9 9.4
                          -11.3-3.4-7.2 9.2v-11.5z"/>
    </svg>'''
    return read_png(subprocess.check_output(["rsvg-convert"], input=flag), 4)


def artwork():
    filename = ROOT / "Scripts/Artwork/sunexpress/sunexpress.svg"
    logo = read_png(subprocess.check_output(["rsvg-convert", "-w", "1200", str(filename)]), 4)
    return {
        "title": logo[66:245, 395:1198],
        "badge": logo[3:271, 3:271],
        "rays": logo[3:132, 3:271],
        "flag": turkish_flag(),
        "website": rgba(lettering("sunexpress.com", True), (255, 255, 255)),
    }


def tint(color, ink, coverage):
    color += (ink - color) * coverage[:, None]


def edge(distance):
    return np.clip(.5 + distance * 65, 0, 1)


def stamp(color, x, y, z, image, center_z, center_y, width, opacity, *, aspect=1, mirror=True):
    height = width * image.shape[0] / image.shape[1] * aspect
    lateral = np.where(x < 0, 1, -1) if mirror else 1
    ink, alpha = sample_rgba(image, .5 + lateral * (z - center_z) / width,
                            .5 - (y - center_y) / height)
    tint(color, ink, alpha[:, 0] * opacity)


def belly_coverage(y, z):
    waterline = np.interp(z, [-19.75, -16.7, -11.0, 7.5, 12.0, 14.0, 16.0, 20.0],
                         [-.51, -1.02, -1.25, -1.31, -1.06, -.70, -.21, 1.18])
    return edge(waterline - y)


def fuselage(color, x, y, z, art, opacity, *, max8):
    # The belly follows the underside of the nose, then runs below the doors.
    tint(color, BELLY, belly_coverage(y, z) * opacity)

    # The white fuselage ends in a rounded panel before the blue tailcone.
    round_end = 12.8 + 4.1 * np.sqrt(np.clip(1 - ((y + .15) / 2.15)**2, 0, 1))
    sweep = np.interp(z, [8, 11, 13.5, 15.4, 17.4, 19.6], [2.26, 2.53, 2.77, 2.88, 3.17, 3.45])
    fin_start = np.interp(z, [8, 11, 15, 19.6], [2.19, 2.14, 1.99, 1.70])
    aft = np.maximum(edge(z - round_end), edge(y - fin_start) * edge(z - 8))
    tint(color, BLUE, aft * edge(sweep - y) * opacity)

    # Two orange sweeps under the fan of rays, with a white break at the root.
    orange_width = np.interp(z, [8, 12, 14.8, 17, 19.6], [.10, .45, .34, .47, .58])
    divider = .13 * np.maximum(0, 1 - abs(z - 12) / 3.4)
    gap = edge(y - sweep - orange_width * .45) * edge(sweep + orange_width * .45 + divider - y)
    tint(color, ORANGE, aft * edge(y - sweep) * edge(sweep + orange_width - y) * (1 - gap) * opacity)

    # Mirror the titles so they read correctly on both sides. The tail sun is
    # centered on the same station on each side and clips at the swept edges.
    stamp(color, x, y, z, art["title"], -10.4 if max8 else -10.55, 1.13, 8.5,
          opacity * (abs(x) > .60), aspect=.62)
    stamp(color, x, y, z, art["badge"], -16.48, -.21, 1.32, opacity * (abs(x) > .68))
    stamp(color, x, y, z, art["flag"], 10.1 if max8 else 10.0, 1.11, .83, opacity * (abs(x) > 1.0))
    stamp(color, x, y, z, art["rays"], 16.98, 5.79, 6.85,
          opacity * (y > 3.65), mirror=False)


def nacelle(color, y, z, opacity, *, max8):
    # The stripe wraps around the cowling, leaving the intake lip and the
    # exhaust metal to the corresponding materials on the white model.
    stripe = (-.94 if max8 else -1.04) - .055 * (z + 4)
    tint(color, BLUE, edge(stripe - y) * opacity)
    tint(color, ORANGE, edge(y - stripe) * edge(stripe + .16 - y) * opacity)


def winglet(color, y, z, opacity, *, max8):
    # Each wingtip cap has a narrow white stripe between two orange bands.
    cap = y + .09 * (z - 4.4)
    tip = 2.25 if max8 else 2.32
    tint(color, BLUE, opacity)
    tint(color, ORANGE, np.maximum(edge(cap - tip), edge(-.18 - y) if max8 else 0) * opacity)
    tint(color, WHITE, edge(cap - tip - .12) * edge(tip + .19 - cap) * opacity)


def ng_paint(_, points, base, art):
    x, y, z = points.T
    span = abs(x)
    color = base[:, :3].astype(float)
    brightness = color.mean(1)
    # The original atlas supplies windows, door seams and panel shading.
    opacity = np.clip((brightness - 95) / 121, 0, 1)
    body = (span < 1.91) & ~((z > 13.9) & (span > .68) & (y > .79) & (y < 1.97))
    fuselage(color, x, y, z, art, opacity * body, max8=False)
    engine = (span > 3.74) & (span < 6.25) & (y < -.58) & (z > -5.91) & (z < -2.0)
    nacelle(color, y, z, opacity * engine, max8=False)
    tip = (span > 16.25) & (y > .59 + .23 * (span - 16.25))
    winglet(color, y, z, opacity * tip, max8=False)
    return np.column_stack((color.round(), base[:, 3:])).astype(np.uint8)


def ng_atlas(package, parts, art, output):
    with zipfile.ZipFile(package) as archive:
        jpeg = archive.read("0/texture-0.jpg")
    base = read_png(subprocess.check_output(["magick", "jpeg:-", "PNG32:-"], input=jpeg), 4)
    original = [dict(mesh, uv=mesh["uv"] * [1, -1] + [0, 1]) for mesh in parts]
    painted = bake(0, base, original, art, paint=ng_paint)
    (output / "basecolor.jpg").write_bytes(encode_jpeg(painted[..., :3].copy()))
    return {"M0": {"baseColor": "basecolor.jpg"}}


def max_atlas(text, art, output):
    if MARKER not in text:
        raise ValueError(f"{MAX} requires side-profile paint UVs")
    panels = []
    for side in (-1, 1):
        x, y, z = plane(side, top=B737_TOP).T
        rgb = np.broadcast_to(WHITE, (x.size, 3)).astype(np.float32)
        fuselage(rgb, x, y, z, art, np.ones(x.size), max8=True)
        panels.append(rgb.round().astype(np.uint8).reshape(PANEL_HEIGHT, WIDTH, 3))
    atlas = np.concatenate(panels)
    # The MAX wing and stabilizer faces use this neutral atlas swatch.
    atlas[-36:-14, 30:54] = WHITE
    png(output / "basecolor.png", atlas)
    return {f"M{slot}": {"baseColor": "basecolor.png"} for slot in B737_PAINT_SLOTS}


def detail_decal(decals, parts, z_range, y_range, paint, select, side, coverage=None):
    z0, z1 = z_range
    y0, y1 = y_range
    z, y = np.meshgrid(np.linspace(z0, z1, 512), np.linspace(y1, y0, 320))
    rgb = np.broadcast_to(WHITE, (z.size, 3)).astype(float)
    paint(rgb, y.ravel(), z.ravel(), np.ones(z.size))
    image = np.full((320, 512, 4), 255, dtype=np.uint8)
    image[..., :3] = rgb.round().astype(np.uint8).reshape(320, 512, 3)
    if coverage is not None:
        image[..., 3] = (coverage(y, z) * 255).round().astype(np.uint8)

    def uv(points):
        _, y, z = points.transpose(2, 0, 1)
        return np.stack(((z - z0) / (z1 - z0), (y1 - y) / (y1 - y0)), axis=-1)

    def visible(mesh, points, normals):
        return (points[:, :, 0].mean(1) * side > 0) & select(mesh, points)

    if not append_decal(decals, parts, image, uv, visible):
        raise ValueError(f"No {MAX} detail decal faces on side {side}")


def ng_details(parts, art):
    # The original atlas shares the engine texture between the two sides.
    # Fit the website separately to each nacelle so neither reads backwards.
    decals = []
    title = art["website"]
    # Leave transparent margins for the clamped UVs outside the lettering.
    image = np.pad(title, ((20, 20), (50, 50), (0, 0)))
    width = 2.94 * image.shape[1] / title.shape[1]
    height = width * image.shape[0] / image.shape[1]
    for side in (-1, 1):
        def uv(points):
            _, y, z = points.transpose(2, 0, 1)
            return np.stack((.5 - side * (z + 4.11) / width, .5 - (y + 1.53) / height), axis=-1)

        def visible(mesh, points, normals):
            return (points[:, :, 0].mean(1) * side > 4.9) & (normals[:, :, 0].mean(1) * side > .4)

        if not append_decal(decals, parts, image, uv, visible):
            raise ValueError(f"No {NG} engine title faces on side {side}")
    return decals


def max_details(parts, art):
    decals = []
    for side in (-1, 1):
        def paint_nacelle(rgb, y, z, opacity):
            nacelle(rgb, y, z, opacity, max8=True)
            stamp(rgb, np.full(z.size, side), y, z, art["website"], -4.53, -1.52, 2.74, opacity)

        def engine(mesh, points):
            x, y, z = points.mean(1).T
            nacelle_span = (abs(x) > 3.76) & (abs(x) < 6.15)
            return (mesh["material"] == 0) & nacelle_span & (y < -.51) & (z > -6.18) & (z < -2.0)

        def tip(mesh, points):
            x, y, z = points.mean(1).T
            upper = (mesh["material"] in (12, 20)) & (abs(x) > 16.43) & (y > .49)
            lower = (mesh["material"] == 13) & (abs(x) > 16.62) & (y < .49)
            return upper | lower

        def belly(mesh, points):
            x, y, z = points.mean(1).T
            fairing = (mesh["material"] in (0, 20)) & (abs(x) < 2.07) & (z > -7.5) & (z < 7)
            panel = (mesh["material"] == 25) & (abs(x) < 1.95)
            door = (mesh["material"] == 0) & (abs(x) < .8) & (z < -15.0) & (y > -2.34)
            return (y < -.58) & (fairing | panel | door)

        detail_decal(decals, parts, (-6.85, -1.45), (-3.15, -.32), paint_nacelle, engine, side)
        detail_decal(decals, parts, (2.9, 6.1), (-.8, 2.91),
                     lambda rgb, y, z, opacity: winglet(rgb, y, z, opacity, max8=True), tip, side)
        detail_decal(decals, parts, (-19.6, 12.3), (-2.4, -.52),
                     lambda rgb, y, z, opacity: tint(rgb, BELLY, opacity), belly, side, belly_coverage)
    return decals


def write_decals(decals, folder, output):
    textures = {}
    for index, (image, _) in enumerate(decals):
        filename = folder / f"detail-{index}.png"
        png(filename, image)
        textures[index] = filename.read_bytes()
    source = SimpleNamespace(doc=dict(
        materials=[dict(alphaMode="OPAQUE" if np.all(image[..., 3] == 255) else "BLEND",
                        pbrMetallicRoughness=dict(baseColorTexture={"index": index},
                                                metallicFactor=0, roughnessFactor=.48))
                   for index, (image, _) in enumerate(decals)],
        textures=[dict(source=index, sampler=0) for index in textures],
        images=[dict(mimeType="image/png") for _ in textures],
        samplers=[dict(wrapS=33071, wrapT=33071)],
    ))
    package = folder / "decals.usdz"
    write_package(source, [mesh for _, group in decals for mesh in group], package, texture_overrides=textures)
    subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
    shutil.copyfile(package, output / package.name)


def main():
    art = artwork()
    for airframe in (NG, MAX):
        with tempfile.TemporaryDirectory(prefix="aerotrack-sunexpress-") as temporary:
            folder = Path(temporary)
            package = RUNTIME / f"{airframe}.usdz"
            usd = folder / f"{airframe}.usda"
            subprocess.run(["usdcat", str(package), "-o", str(usd)], check=True)
            text = usd.read_text()
            parts = [mesh for _, mesh in meshes(text)]
            output = folder / "sunexpress"
            output.mkdir()
            if airframe == NG:
                recipe = ng_atlas(package, parts, art, output)
                decals = ng_details(parts, art)
            else:
                recipe = max_atlas(text, art, output)
                decals = max_details(parts, art)
            write_decals(decals, folder, output)
            (output / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
            shutil.copytree(output, RUNTIME / "Liveries" / airframe / "sunexpress", dirs_exist_ok=True)
            print(f"{airframe}: wrote {len(recipe)} paint overrides", flush=True)


if __name__ == "__main__":
    main()
