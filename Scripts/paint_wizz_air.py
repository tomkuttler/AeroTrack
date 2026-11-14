#!/usr/bin/env python3
"""Fit the standard Wizz Air paint from the four supplied Airbus photographs."""

import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from types import SimpleNamespace
import zipfile

import numpy as np

from paint_a320 import png, read_png
from paint_a321neo_lufthansa import bake
from paint_austrian import decal_mesh
from paint_condor import PROFILES as CONDOR_PROFILES, SHARED_UV_SLOTS, clip_at_z, exterior, mark, side_marks
from paint_discover import rgba
from paint_eurowings import sample_rgba
from paint_ita import append_decal, resize
from paint_lufthansa_city import lettering
from paint_sunexpress import write_decals
from prepare_a380 import ROOT, RUNTIME
from prepare_profile_paint_uvs import BOTTOM, HALF_LENGTH, MARKER, PANEL_HEIGHT, TOP, WIDTH, meshes


PINK = np.array([214, 5, 130])
BLUE = np.array([29, 34, 151])
PINK_SLOPE = .92
BLUE_SLOPE = 1.48
PROFILE_ATLAS = "A320neo"


@dataclass(frozen=True)
class Engine:
    mesh: str
    axis_x: float
    axis_y: float
    radius: float
    front: float
    back: float
    reversed_mesh: str | None = None


@dataclass(frozen=True)
class Profile:
    length: float
    pink: float
    blue: float
    title_z: float
    website_z: float
    flag_z: float
    tip_span: float
    tip_part: str
    engine: Engine


PROFILES = {
    "A320-200": Profile(37.57, -5.0, 7.3, -10.0, 5.2, 11.85, 16.91, "Part27",
                        Engine("Part16", 5.53, -2.02, 1.11, -6.79, -4.01)),
    "A320neo": Profile(37.57, -4.55, 8.22, -9.90, 5.40, 12.26, 17.30, "Part19",
                       Engine("Part8", 5.85, -2.14, 1.24, -7.18, -4.05, "Part5")),
    "A321": Profile(44.51, -3.92, 11.0, -12.56, 8.25, 15.62, 18.18, "Part15",
                    Engine("Part15", 6.62, -1.95, 1.08, -5.92, -2.96)),
    "A321neo": Profile(44.51, -3.00, 11.77, -12.05, 9.40, 16.02, 18.15, "Part20",
                       Engine("Part17", 6.60, -2.06, 1.26, -6.30, -2.88)),
}


def artwork():
    wordmark = ROOT / "Scripts/Artwork/wizz-air/wizz-air.svg"
    image = read_png(subprocess.check_output(["rsvg-convert", "-w", "1040", str(wordmark)]), 4)
    rows, columns = np.nonzero(image[..., 3])
    title = image[rows.min():rows.max()+1, columns.min():columns.max()+1]
    title = resize(title, title.shape[1], round(title.shape[0] * .92))
    flag = np.broadcast_to(np.array([(206, 41, 57, 255), (250, 250, 250, 255), (71, 112, 80, 255)])[:, None],
                           (3, 6, 4)).astype(np.uint8)
    website = rgba(lettering("wizzair.com", True), (255, 255, 255))
    return title, website, flag


def marks(airframe, profile, art):
    title, website, flag = art
    result = [
        mark(profile.title_z, .55, 5.65 if airframe.startswith("A320") else 5.94, title),
        mark(profile.website_z, 1.30, 5.28, website),
        mark(profile.flag_z, 1.19, .45, flag),
    ]
    if airframe.endswith("neo"):
        aircraft = "A320neo" if airframe == PROFILE_ATLAS else "A321neo"
        label = rgba(lettering(f"AIRBUS {aircraft}", True), (255, 255, 255))
        result.append(mark(profile.website_z + .88, -.21, 1.55, label))
    return result


def edge(distance):
    return np.clip(.5 + distance * 65, 0, 1)


def tinted(base, ink, coverage):
    brightness = base[:, :3].mean(1)
    opacity = np.clip((brightness - 95) / 118, 0, 1) * coverage
    shade = np.clip(brightness / 238, .62, 1.08)
    rgb = base[:, :3] * (1 - opacity[:, None]) + ink * (shade * opacity)[:, None]
    return np.column_stack((rgb.clip(0, 255).round(), base[:, 3:])).astype(np.uint8)


def body_paint(profile, points, base):
    _, y, z = points.T
    pink = edge(z - profile.pink - PINK_SLOPE * y)
    blue = edge(z - profile.blue - BLUE_SLOPE * y)
    # The tail cap follows the second diagonal from the reference photographs.
    # It divides the fin from its forward edge to the top of the rudder.
    fin = (y > 2.35) & (z > profile.length * .27)
    tail_slash = 5.9 + .66 * (z - (profile.length / 2 - 2.85))
    blue = np.where(fin, edge(tail_slash - y), blue)
    pink = np.where(fin, 1, pink)
    ink = PINK + (BLUE - PINK) * blue[:, None]
    return tinted(base, ink, pink)


def add_marks(points, pixels, artwork, opacity):
    x, y, z = points.T
    rgb = pixels[:, :3].astype(float)
    for (left, top, right, bottom), image in artwork:
        use = (z >= left) & (z <= right) & (-y >= top) & (-y <= bottom)
        u = (z[use] - left) / (right - left)
        u = np.where(x[use] < 0, u, 1 - u)
        ink, alpha = sample_rgba(image, u, (-y[use] - top) / (bottom - top))
        rgb[use] += (ink - rgb[use]) * alpha * opacity[use, None]
    return np.column_stack((rgb.round(), pixels[:, 3:])).astype(np.uint8)


def paint_profile(profile, text, parts, artwork, output):
    if MARKER not in text:
        raise ValueError(f"{PROFILE_ATLAS} requires side-profile paint UVs")
    z = np.linspace(-HALF_LENGTH, HALF_LENGTH, WIDTH)
    y = np.linspace(TOP, BOTTOM, PANEL_HEIGHT)
    panels = []
    for side in (-1, 1):
        zz, yy = np.meshgrid(z[::(-side)], y)
        panel = np.full((PANEL_HEIGHT, WIDTH, 3), 255, dtype=np.uint8)
        # Only the two artwork regions and the fin use this texture.
        use = ((zz > profile.pink + PINK_SLOPE * yy - .05) |
               ((zz > profile.title_z - 3.05) & (zz < profile.title_z + 3.05) & (abs(yy - .55) < 1.5)))
        points = np.column_stack((np.full(use.sum(), side), yy[use], zz[use]))
        panel[use] = add_marks(points, body_paint(profile, points, panel[use]), artwork, np.ones(use.sum()))
        # The profile layout stores these winglets in a virtual panel above the nose.
        panel[(zz > -21) & (zz < -17.8) & (yy > 4.40) & (yy < 7.1)] = PINK
        panels.append(panel)
    atlas = np.concatenate(panels)
    swatch_x = round((WIDTH-1)*.01)
    swatch_y = round((len(atlas)-1)*.99)
    atlas[swatch_y-8:swatch_y+9, swatch_x-8:swatch_x+9] = 255
    png(output / "basecolor.png", atlas)
    used = {mesh["material"] for mesh in parts}
    return {f"M{slot}": {"baseColor": "basecolor.png"} for slot in CONDOR_PROFILES[PROFILE_ATLAS].body_slots if slot in used}


def clip_diagonal(triangles, station, slope, sign):
    """Keep the original texture coordinates when a paint boundary cuts a face."""
    clipped = triangles.copy()
    clipped[..., 2] -= slope * clipped[..., 1]
    distances = (clipped[..., 2] - station) * sign
    full = distances.min(1) >= 0
    result = [clipped[full]]
    for triangle in clipped[~full & (distances.max(1) > 0)]:
        polygon = clip_at_z(triangle, station, sign)
        if len(polygon) >= 3:
            result.append(polygon[[[0, index, index + 1] for index in range(1, len(polygon) - 1)]])
    result = np.concatenate(result)
    result[..., 2] += slope * result[..., 1]
    return result


def shared_skin(decals, parts, base, profile):
    # These atlas slots share pixels with wings or other unpainted geometry.
    # Reuse the donor UVs on just the exterior faces inside each color field.
    for color in (PINK, BLUE):
        blue = color is BLUE
        overlaid = []
        for mesh in parts:
            uv = mesh["uv"] * [1, -1] + [0, 1]
            vertices = np.column_stack((mesh["p"], mesh["n"], uv))[mesh["f"]]
            triangles = clip_diagonal(vertices, profile.blue, BLUE_SLOPE, 1 if blue else -1)
            if not blue:
                triangles = clip_diagonal(triangles, profile.pink, PINK_SLOPE, 1) if len(triangles) else triangles
            if len(triangles):
                normals = triangles[..., 3:6]
                overlaid.append(decal_mesh(triangles[..., :3] - .009 * normals, normals,
                                           triangles[..., 6:].reshape(-1, 2), len(decals)))
        if overlaid:
            pixels = base.reshape(-1, 4)
            image = tinted(pixels, color, np.ones(len(pixels))).reshape(base.shape)
            decals.append((image, overlaid))


def paint_original_uvs(airframe, profile, shell, archive, text, artwork, decals, output):
    materials = {int(slot): block for slot, block in re.findall(
        r'        def Material "M(\d+)"([\s\S]*?)(?=\n        def Material |\n    }\n)', text)}
    recipe = {}
    for slot in CONDOR_PROFILES[airframe].body_slots:
        selected = [mesh for mesh in shell if mesh["material"] == slot and mesh["uv"] is not None]
        if not selected:
            continue
        path = re.search(r'def Shader "BaseColor"[\s\S]*?inputs:file = @([^@]+)@', materials[slot])
        if path is None:
            continue
        base = read_png(archive.read(path[1]), 4)
        # The A321's mid-cabin shell also reuses part of the aft cabin UVs.
        if slot in SHARED_UV_SLOTS.get(airframe, ()) or (airframe == "A321" and slot == 13):
            shared_skin(decals, selected, base, profile)
            continue

        def paint(_, points, base, art):
            shaded = body_paint(profile, points, base)
            if airframe == "A320-200":
                # The windows and door edges live in this aircraft's atlas.
                opacity = np.clip((base[:, :3].mean(1) - 119) / 95, 0, 1)
                return add_marks(points, shaded, art, opacity)
            return shaded

        baking = [dict(mesh, uv=mesh["uv"] * [1, -1] + [0, 1]) for mesh in selected]
        pixels = bake(slot, base, baking, artwork, paint=paint)
        if not np.array_equal(pixels, base):
            filename = f"paint-{slot}.png"
            png(output / filename, pixels)
            recipe[f"M{slot}"] = {"baseColor": filename}
    return recipe


def front_to_back_decal(decals, parts, panel, bounds, select):
    left, top, right, bottom = bounds

    def uv(points):
        _, y, z = points.transpose(2, 0, 1)
        return np.stack(((z - left) / (right - left), (-y - top) / (bottom - top)), axis=-1)

    return append_decal(decals, parts, panel, uv, select)


def engine_decals(decals, parts, spec, website=None, *, color=PINK):
    engine = [mesh for mesh in parts if mesh["name"] == spec.mesh]
    # One A320neo cowl section has inward normals in the donor. Offset the
    # painted surface toward the outside of the nacelle on both sections.
    engine.extend(dict(mesh, n=-mesh["n"]) for mesh in parts if mesh["name"] == spec.reversed_mesh)
    left, right = spec.front - .48, spec.back + .48
    top, bottom = -spec.axis_y - spec.radius - .25, -spec.axis_y + spec.radius + .25
    z, y = np.meshgrid(np.linspace(left, right, 512), np.linspace(-top, -bottom, 384))
    coverage = np.minimum(edge(z - spec.front), edge(spec.back - z))
    bounds = (left, top, right, bottom)
    paint = rgba(np.rint(coverage * 255).astype(np.uint8), color)

    def cowl(_, points, normals):
        x, y, _ = points.mean(1).T
        nx, ny, _ = normals.mean(1).T
        dx, dy = abs(x) - spec.axis_x, y - spec.axis_y
        radius = np.hypot(dx, dy)
        outward = nx * np.sign(x) * dx + ny * dy
        return ((radius > spec.radius * .69) & (radius < spec.radius * 1.29) &
                (abs(x) > 3.1) & (y < spec.axis_y + spec.radius + .21) & (outward > radius * .24))

    if not front_to_back_decal(decals, engine, paint, bounds, cowl):
        raise ValueError(f"No nacelle faces on {spec.mesh}")
    if website is None:
        return

    def outside(mesh, points, normals, side):
        return cowl(mesh, points, normals) & (points[:, :, 0].mean(1) * side > spec.axis_x + .48)

    title = mark((spec.front + spec.back) / 2, spec.axis_y + .02, (spec.back - spec.front) * .81, website)
    # Separate the lettering slightly from the paint decal.
    offset = [dict(mesh, p=mesh["p"] + .004 * mesh["n"]) for mesh in engine]
    side_marks(decals, offset, [title], outside)


def tip_decals(decals, parts, profile, *, color=PINK):
    tip_names = ("Part17", "Part20") if profile.tip_part == "Part20" else (profile.tip_part,)
    image = rgba(np.full((16, 16), 255, dtype=np.uint8), color)
    for mesh in parts:
        if mesh["name"] not in tip_names:
            continue
        faces = mesh["f"]
        xyz = mesh["p"][faces]
        center = xyz.mean(1)
        use = abs(center[:, 0]) > profile.tip_span
        if mesh["name"] == "Part15":
            # The A321's small tip fence shares this mesh with the wing skin.
            use &= (center[:, 2] > 3.16) & (center[:, 1] > .27)
        if mesh["name"] in ("Part17", "Part19"):
            use &= center[:, 1] > .70
        if use.any():
            decals.append((image, [decal_mesh(xyz[use], mesh["n"][faces][use],
                                              np.full((use.sum() * 3, 2), .5), len(decals))]))


def profile_belly(decals, parts, profile):
    # The white A320neo stores parts of the belly on the neutral UV swatch.
    z, y = np.meshgrid(np.linspace(-8.0, 20.0, 1152), np.linspace(-.5, -2.85, 192))
    points = np.column_stack((np.zeros(z.size), y.ravel(), z.ravel()))
    base = np.full((z.size, 3), 255, dtype=np.uint8)
    color = body_paint(profile, points, base).reshape(*z.shape, 3)
    opacity = edge(z - profile.pink - PINK_SLOPE * y)
    panel = np.dstack((color, np.rint(opacity * 255).astype(np.uint8)))
    belly = []
    for mesh in parts:
        if mesh["name"] not in ("Part8", "Part21", "Part22"):
            continue
        faces = mesh["f"]
        x, y, z = mesh["p"][faces].mean(1).T
        use = (abs(x) < 2.20) & (y < -1.22) & (z > -7.7) & (z < 13.0)
        if mesh["uv"] is not None:
            use &= np.isclose(mesh["uv"][faces], .01).all(axis=(1, 2))
        if use.any():
            belly.append(dict(mesh, f=faces[use]))
    front_to_back_decal(decals, belly, panel, (-8.0, .5, 20.0, 2.85),
                        lambda _mesh, points, _normals: np.ones(len(points), dtype=bool))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="Default: rebuild all four")
    args = parser.parse_args()
    if unknown := set(args.airframes) - PROFILES.keys():
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")
    art = artwork()
    for airframe in args.airframes or PROFILES:
        profile = PROFILES[airframe]
        body_marks = marks(airframe, profile, art)
        with tempfile.TemporaryDirectory(prefix="aerotrack-wizz-air-") as temporary:
            folder = Path(temporary)
            package = RUNTIME / f"{airframe}.usdz"
            usd = folder / f"{airframe}.usda"
            subprocess.run(["usdcat", str(package), "-o", str(usd)], check=True)
            text = usd.read_text()
            parts = [mesh for _, mesh in meshes(text)]
            skin = exterior(SimpleNamespace(airframe=airframe, profile=CONDOR_PROFILES[airframe]), parts)
            output = folder / "wizz-air"
            output.mkdir()
            decals = []
            if airframe == PROFILE_ATLAS:
                recipe = paint_profile(profile, text, parts, body_marks, output)
                profile_belly(decals, parts, profile)
            else:
                with zipfile.ZipFile(package) as archive:
                    recipe = paint_original_uvs(airframe, profile, skin, archive, text, body_marks, decals, output)
                if airframe.startswith("A321"):
                    side_marks(decals, skin, body_marks,
                               lambda _mesh, points, _normals, side: points[:, :, 0].mean(1) * side > .64)
            tip_decals(decals, parts, profile)
            engine_decals(decals, parts, profile.engine, art[1])
            write_decals(decals, folder, output)
            (output / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
            shutil.copytree(output, RUNTIME / "Liveries" / airframe / "wizz-air", dirs_exist_ok=True)
            print(f"{airframe}: wrote {len(recipe)} paint overrides and decals", flush=True)


if __name__ == "__main__":
    main()
