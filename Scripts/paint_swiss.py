#!/usr/bin/env python3
"""Bake the supplied SWISS profiles into AeroTrack's ten shared White airframes."""

import argparse
from dataclasses import dataclass, replace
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
from paint_lufthansa_city import lettering
from prepare_a319 import sample
from prepare_a380 import ROOT, RUNTIME, write_package
from prepare_profile_paint_uvs import BOTTOM, HALF_LENGTH, PANEL_HEIGHT, TOP, WIDTH, meshes


REFERENCES = ROOT / "AssetSources/Airlines/Swiss"
RED = np.array([225, 0, 16])
GRAY = np.array([84, 88, 92])
ALLIANCE = ROOT / "Scripts/Artwork/lufthansa-city/alliance.png"


@dataclass(frozen=True)
class Profile:
    crown: float
    windows: float
    # Reference pixels after trimming transparent padding: roof, window row,
    # title crop, leading edges of the alliance and group badges.
    ref_y: tuple[int, int]
    title: tuple[int, int, int, int]
    badge_x: int
    group_x: int
    slots: tuple[int, ...]
    tip: tuple = ()  # Inner x limit, red band lower and upper y in meters
    reference: str = ""


PROFILES = {
    "A220-100": Profile(1.98, .86, (200, 243), (215, 217, 421, 268), 122, 751, (1, 6), (16.6, 1.43, 2.53)),
    "A220-300": Profile(1.98, .86, (200, 244), (215, 217, 421, 268), 122, 880, (1, 6), (15.2, 1.43, 2.53)),
    "A320-200": Profile(1.98, .72, (201, 252), (202, 222, 433, 281), 122, 840, (0,), reference="A320"),
    "A320neo": Profile(2.04, .67, (201, 252), (202, 222, 433, 281), 122, 843, tuple(range(66, 78)), (17.1, 1.33, 2.45)),
    "A321": Profile(2.17, .71, (201, 253), (202, 222, 433, 280), 123, 1072, (0, 1, 12, 15, 16)),
    "A321neo": Profile(2.17, .71, (201, 253), (202, 222, 433, 280), 123, 1072, (0, 5, 14, 16, 17, 18, 20), (17.6, 1.28, 2.39)),
    "A330-300": Profile(2.92, .78, (283, 352), (228, 310, 568, 391), 131, 1556, (0,), (28.1, 1.97, 2.88)),
    "A340-300": Profile(3.79, 1.61, (283, 352), (228, 310, 568, 391), 131, 1556, (0, 1), (29.0, 2.55, 3.58)),
    "A350-900": Profile(4.79, 2.48, (289, 372), (274, 322, 670, 411), 154, 1586, (0, 4, 9, 23, 24, 25), (29.4, 5.87, 7.12)),
    "B777-300ER": Profile(3.12, .37, (275, 351), (232, 311, 572, 383), 120, 1584, (0, 1, 2)),
}

# The neo sharklets have a gray leading edge that extends into the
# projected chord. Fit the cross to the visible red on both faces.
SHARKLET_CROSSES = {
    "A320neo": (4.10, .32),  # Center Z and cross width, in meters
    "A321neo": (5.12, .24),
}


@dataclass
class Layout:
    length: float
    tail: tuple
    marks: list
    tip: tuple = ()


def ink_mask(pixels):
    r, g, b, a = pixels.astype(float).transpose(2, 0, 1)
    return np.rint(np.clip((np.minimum(r - g, r - b) - 25) / 152, 0, 1) * a).astype(np.uint8)


def title_crop(image, profile):
    left, top, right, bottom = profile.title
    mask = ink_mask(image[top:bottom, left:right])
    y, x = np.nonzero(mask > 115)
    return mask[y.min():y.max()+1, x.min():x.max()+1], (left + x.min(), top + y.min(), left + x.max()+1, top + y.max()+1)


def shared_wordmark(images):
    # Windows cover different parts of the same logotype across the source
    # profiles. Register the silhouettes and combine their unobstructed ink.
    masks = []
    with tempfile.TemporaryDirectory(prefix="aerotrack-swiss-title-") as folder:
        source = Path(folder) / "mask.png"
        for airframe in ("A220-100", "A320neo", "A321neo", "A330-300", "A350-900", "B777-300ER"):
            mask, _ = title_crop(images[airframe], PROFILES[airframe])
            png(source, np.repeat(mask[:, :, None], 3, axis=2))
            data = subprocess.check_output(["magick", str(source), "-resize", "720x171!", "PNG24:-"])
            masks.append(read_png(data, 3)[:, :, 0])
        combined = np.sort(np.stack(masks), axis=0)[-2]
        png(source, np.repeat(combined[:, :, None], 3, axis=2))
        data = subprocess.check_output(["magick", str(source), "-morphology", "Close", "Disk:2", "PNG24:-"])
        combined = read_png(data, 3)[:, :, 0].copy()
        # SWISS has no enclosed letter counters. Fill the holes left by
        # unaligned windows, then let each model's own glazing show through.
        data = subprocess.check_output(
            ["magick", "png:-", "-threshold", "42%", "-bordercolor", "black", "-border", "1",
             "-fill", "#808080", "-draw", "color 0,0 floodfill", "-shave", "1x1", "PNG24:-"], input=data,
        )
        solid = read_png(data, 3)[:, :, 0]
        combined[solid == 0] = 255
    return combined


def chord(parts, elevation, lateral, aft):
    """Intersect fin/winglet triangles with a horizontal plane."""
    intersections = []
    for mesh in parts:
        triangles = mesh["p"][mesh["f"]]
        for i, j in ((0, 1), (1, 2), (2, 0)):
            a, b = triangles[:, i], triangles[:, j]
            crossing = (a[:, 1] - elevation) * (b[:, 1] - elevation) < 0
            a, b = a[crossing], b[crossing]
            p = a + (b - a) * ((elevation - a[:, 1]) / (b[:, 1] - a[:, 1]))[:, None]
            intersections.extend(p[lateral(p[:, 0]) & (p[:, 2] > aft), 2])
    if not intersections:
        raise ValueError(f"Could not find the paint surface at y={elevation:.2f} m")
    return np.array([min(intersections), max(intersections)])


def layout(airframe, profile, image, parts, wordmark, badges):
    points = np.concatenate([mesh["p"] for mesh in parts])
    length, fin_top = np.ptp(points[:, 2]), points[:, 1].max()
    width = image.shape[1]
    crown, window = profile.ref_y
    tail = ink_mask(image[:, round(.78*width):]) > 140
    tail[crown-6:] = False
    yy = np.flatnonzero(tail.sum(1) > 16)
    top, bottom = yy.min(), yy.max()
    # The reference cross is the white shape entirely enclosed by red.
    xs = np.arange(tail.shape[1])[None, :]
    left = np.argmax(tail, axis=1)
    right = tail.shape[1] - 1 - np.argmax(tail[:, ::-1], axis=1)
    white = image[:, round(.78*width):]
    cross = ((white[..., :3].min(2) > 215) & (white[..., 3] > 220)
             & (xs > left[:, None] + 2) & (xs < right[:, None] - 2))
    cross[:top+7] = cross[bottom-6:] = False
    y = np.flatnonzero(cross.sum(1) > 10)
    x = np.flatnonzero(cross.sum(0) > 12)
    cy = int(round((y.min() + y.max()) / 2))
    fraction = ((x.min() + x.max()) / 2 - left[cy]) / (right[cy] - left[cy])
    fit_y = (fin_top - profile.crown) / crown
    middle_y = fin_top - cy * fit_y
    fin_chord = chord(parts, middle_y, lambda x: abs(x) < 1.2, length*.22)
    middle_z = np.interp(fraction, [0, 1], fin_chord)
    size = min((y.max() - y.min() + 1)*fit_y, .8*np.ptp(fin_chord))
    tail_bounds = (fin_top-bottom*fit_y, fin_top-top*fit_y, middle_z, middle_y, size)

    _, (left, top, right, bottom) = title_crop(image, profile)
    px_to_z = lambda x: (x / width - .5) * length
    px_to_y = lambda y: profile.windows + (window - y) * (profile.crown - profile.windows) / (window - crown)
    title = (px_to_z(left), px_to_z(right), px_to_y(bottom), px_to_y(top))
    if airframe == "A321":
        title = (title[0], min(title[1], -10.72), title[2], title[3])
    badge_z = px_to_z(profile.badge_x)
    group_z = px_to_z(profile.group_x)
    win = profile.windows
    marks = [
        (wordmark, title, RED),
        (badges[0], (badge_z-.32, badge_z+.32, win-.38, win+.24), GRAY),
        (badges[1], (group_z, group_z+1.40, win+.57, win+.74), GRAY),
        (badges[2], (group_z, group_z+3.10, win+.26, win+.51), GRAY),
    ]
    if not profile.tip:
        return Layout(length, tail_bounds, marks)
    cutoff, bottom, top = profile.tip
    middle_y = (bottom+top)/2
    if airframe in SHARKLET_CROSSES:
        middle_z, size = SHARKLET_CROSSES[airframe]
    else:
        tip_chord = chord(parts, middle_y, lambda x: abs(x) > cutoff, 0)
        middle_z = float(tip_chord.mean())
        size = min(.60*(top-bottom), .53*np.ptp(tip_chord))
    tip = (cutoff, bottom, top, middle_z, middle_y, size)
    return Layout(length, tail_bounds, marks, tip)


def edge(distance):
    return np.clip(distance * 95 + .5, 0, 1)


def flag(z, y, bottom, top, center_z, center_y, size):
    coverage = edge(np.minimum(y-bottom, top-y))
    dz, dy = abs(z-center_z), abs(y-center_y)
    cross = np.maximum(edge(np.minimum(size/2-dz, size/6-dy)),
                       edge(np.minimum(size/6-dz, size/2-dy)))
    return RED + (251-RED)*cross[:, None], coverage


def paint(positions, base, design, *, overlay=False, winglet_only=False, tail_width=1.55):
    x, y, z = positions.T
    color = base[:, :3].astype(float)
    brightness = color.mean(1)
    opacity = np.zeros(len(color))
    paintable = np.clip((brightness-95)/100, 0, 1)
    shade = np.clip(brightness/240, .4, 1.08)

    def blend(indices, ink, alpha):
        if overlay:
            color[indices] = ink
        else:
            alpha = alpha * paintable[indices]
            color[indices] += (ink-color[indices]) * alpha[:, None]
        opacity[indices] = np.maximum(opacity[indices], alpha)

    if not winglet_only:
        bottom, top, cz, cy, size = design.tail
        tail = np.flatnonzero((abs(x)<tail_width) & (z>design.length*.26) & (y>=bottom-.012) & (y<=top+.012))
        if tail.size:
            ink, alpha = flag(z[tail], y[tail], bottom, top, cz, cy, size)
            blend(tail, ink*shade[tail, None], alpha)

        for mask, (left, right, bottom, top), ink in design.marks:
            use = np.flatnonzero((abs(x)>.55) & (abs(x)<5) & (z>=left) & (z<=right) & (y>=bottom) & (y<=top))
            if use.size:
                u = (z[use]-left)/(right-left)
                u = np.where(x[use]<0, u, 1-u)
                alpha = sample(mask, u, (top-y[use])/(top-bottom)).ravel()
                blend(use, ink, alpha)

    if design.tip:
        cutoff, bottom, top, cz, cy, size = design.tip
        use = np.flatnonzero((abs(x)>cutoff) & (abs(z-cz)<2.6) & (y>=bottom-.012) & (y<=top+.012))
        if use.size:
            ink, alpha = flag(z[use], y[use], bottom, top, cz, cy, size)
            blend(use, ink*shade[use, None], alpha)
    rgb = np.rint(np.clip(color, 0, 255)).astype(np.uint8)
    alpha = np.rint(opacity*255).astype(np.uint8)[:, None] if overlay else base[:, 3:]
    return np.hstack((rgb, alpha))


def atlas_for_profiles(airframe, profile, design, archive, parts, output):
    if airframe == "A320neo":
        base = np.full((PANEL_HEIGHT*2, WIDTH, 3), 255, dtype=np.uint8)
        # Profile preparation reserves a virtual winglet panel above the nose.
        winglet_z, winglet_y = 23.1, 3.95
    else:
        base = read_png(archive.read("0/texture-0.png"), 3)
        winglet_z, winglet_y = (24.5 if airframe == "A220-300" else 24.01), 3.75
    z = np.linspace(-HALF_LENGTH, HALF_LENGTH, WIDTH)
    y = np.linspace(TOP, BOTTOM, PANEL_HEIGHT)
    span = max(abs(mesh["p"][:, 0]).max() for mesh in parts)
    _, lower, upper, cz, _, _ = design.tip
    painted = base.copy()
    body = replace(design, tip=())
    for index, side in enumerate((-1, 1)):
        rows = slice(index*PANEL_HEIGHT, (index+1)*PANEL_HEIGHT)
        zz, yy = np.meshgrid(z[::(-side)], y)
        # Work only where the corresponding mark can contribute.
        boxes = [bounds for _, bounds, _ in body.marks]
        boxes.append((design.length*.26, HALF_LENGTH, body.tail[0]-.012, body.tail[1]+.012))
        for a, b, c, d in boxes:
            region = (zz>=a) & (zz<=b) & (yy>=c) & (yy<=d)
            p = np.column_stack((np.full(region.sum(), 1.1*side), yy[region], zz[region]))
            painted[rows][region] = paint(p, base[rows][region], body)
        tip_z, tip_y = zz+winglet_z, yy-winglet_y
        region = (abs(tip_z-cz)<2.6) & (tip_y>=lower-.012) & (tip_y<=upper+.012)
        p = np.column_stack((np.full(region.sum(), span*side), tip_y[region], tip_z[region]))
        painted[rows][region] = paint(p, base[rows][region], design, winglet_only=True)
    png(output / "basecolor.png", painted)
    used = {mesh["material"] for mesh in parts}
    return {f"M{slot}": {"baseColor": "basecolor.png"} for slot in profile.slots if slot in used}


def wrap_u(mesh):
    """Replicate faces into the first UV tile for the 777's repeat sampler."""
    p, uv = mesh["p"][mesh["f"]], mesh["uv"][mesh["f"]]
    positions, coordinates = [], []
    for tile in range(int(np.floor(uv[..., 0].min())), int(np.floor(uv[..., 0].max()))+1):
        selected = (uv[..., 0].max(1)>tile) & (uv[..., 0].min(1)<tile+1)
        positions.append(p[selected].reshape(-1, 3))
        coordinates.append(uv[selected].reshape(-1, 2)-[tile, 0])
    p, uv = np.concatenate(positions), np.concatenate(coordinates)
    return dict(p=p, uv=uv, f=np.arange(len(p)).reshape(-1, 3))


def bake_atlases(airframe, profile, design, archive, parts, text, output):
    materials = dict((int(slot), block) for slot, block in re.findall(
        r'        def Material "M(\d+)"([\s\S]*?)(?=\n        def Material |\n    }\n)', text))
    recipe = {}
    for slot in profile.slots:
        block = materials[slot]
        path = re.search(r'def Shader "BaseColor"[\s\S]*?inputs:file = @([^@]+)@', block)
        is_jpeg = path is not None and path[1].endswith(".jpg")
        if path:
            image = archive.read(path[1])
            if is_jpeg:
                image = subprocess.check_output(["magick", "jpeg:-", "PNG32:-"], input=image)
            base = read_png(image, 4)
        else:
            # The outer A321neo sharklet uses a solid linear gray.
            base = np.full((1024, 1024, 4), (206, 206, 206, 255), dtype=np.uint8)
        candidates = []
        for mesh in parts:
            if mesh["material"] != slot or mesh["uv"] is None:
                continue
            if airframe == "A320-200" and mesh["name"] not in ("Part0", "Part10"):
                continue
            mesh = dict(mesh, uv=mesh["uv"] * [1, -1] + [0, 1])
            if airframe == "B777-300ER":
                mesh = wrap_u(mesh)
            candidates.append(mesh)
        pixels = bake(slot, base, candidates, None, paint=lambda _, p, b, a: paint(p, b, design))
        if not np.array_equal(pixels, base):
            filename = f"paint-{slot}.{'jpg' if is_jpeg else 'png'}"
            if is_jpeg:
                height, width = pixels.shape[:2]
                subprocess.run(["magick", "-size", f"{width}x{height}", "-depth", "8", "rgb:-",
                                "-colorspace", "sRGB", "-type", "TrueColor", "-sampling-factor", "4:4:4",
                                "-quality", "95", str(output / filename)],
                               input=pixels[:, :, :3].tobytes(), check=True)
            else:
                png(output / filename, pixels)
            recipe[f"M{slot}"] = {"baseColor": filename}
    return recipe


def decals_a350(parts, design, output):
    """Apply UV-projected decals to the A350's solid paint geometry."""
    material = dict(alphaMode="BLEND", pbrMetallicRoughness=dict(
        baseColorTexture={"index": 0}, metallicFactor=0, roughnessFactor=.42))
    package_source = SimpleNamespace(doc=dict(
        materials=[material, dict(material, pbrMetallicRoughness=dict(material["pbrMetallicRoughness"],
                                                                       baseColorTexture={"index": 1}))],
        textures=[{"source": i, "sampler": 0} for i in range(2)],
        images=[{"mimeType": "image/png"} for _ in range(2)],
        samplers=[{"wrapS": 33071, "wrapT": 33071}],
    ))
    side_design = replace(design, tip=())
    half_len, bottom, top = 34.5, -2.5, 14.
    z = np.linspace(-half_len, half_len, 3072)
    y = np.linspace(top, bottom, 920)
    panels = []
    for side in (-1, 1):
        zz, yy = np.meshgrid(z[::(-side)], y)
        p = np.column_stack((np.full(zz.size, side*1.1), yy.ravel(), zz.ravel()))
        rgba = paint(p, np.full((len(p), 3), 240, dtype=np.uint8), side_design, overlay=True)
        panels.append(rgba.reshape(len(y), len(z), 4))
    cutoff, lo, hi, cz, _, _ = design.tip
    wing_z = np.linspace(cz-2.75, cz+2.75, 512)
    wing_y = np.linspace(hi+.25, lo-.25, 512)
    zz, yy = np.meshgrid(wing_z, wing_y)
    p = np.column_stack((np.full(zz.size, cutoff+1), yy.ravel(), zz.ravel()))
    wing = paint(p, np.full((len(p), 3), 240, dtype=np.uint8), design, overlay=True, winglet_only=True)

    decal_parts = []
    tail_bottom, tail_top = design.tail[:2]
    for mesh in parts:
        slot = mesh["material"]
        if slot not in (0, 4, 9, 23, 24, 25):
            continue
        p = mesh["p"][mesh["f"]]
        l, h = p.min(1), p.max(1)
        center = p.mean(1)
        selected = np.zeros(len(p), dtype=bool)
        if slot in (0, 4):
            for _, (a, b, c, d), _ in design.marks:
                selected |= (h[:, 2]>=a) & (l[:, 2]<=b) & (h[:, 1]>=c) & (l[:, 1]<=d)
            selected &= abs(center[:, 0])>.6
        if slot in (23, 24, 25):
            selected |= (abs(center[:, 0])<1.2) & (h[:, 1]>tail_bottom) & (l[:, 1]<tail_top)
        if slot == 9:
            selected = (abs(center[:, 0])>cutoff) & (h[:, 1]>lo) & (l[:, 1]<hi)
        if not selected.any():
            continue
        faces = mesh["f"][selected].copy()
        # The donor's fuselage and winglets have inward winding. On its
        # multilayer fin the winding faces out and the stored normals face in.
        normal_sign = -1 if slot in (23, 24, 25) else 1
        triangles = mesh["p"][faces]
        normals = mesh["n"][faces].mean(1) * normal_sign
        geometric = np.cross(triangles[:, 1] - triangles[:, 0], triangles[:, 2] - triangles[:, 0])
        inward = (geometric * normals).sum(1) < 0
        faces[inward] = faces[inward][:, [0, 2, 1]]
        p = mesh["p"][faces].reshape(-1, 3)
        n = mesh["n"][faces].reshape(-1, 3) * normal_sign
        x, y, z = p.T
        if slot == 9:
            uv = np.column_stack(((z-wing_z[0])/(wing_z[-1]-wing_z[0]),
                                  (wing_y[0]-y)/(wing_y[0]-wing_y[-1])))
        else:
            sides = np.repeat(center[selected, 0]>0, 3)
            u = (z/half_len+1)/2
            uv = np.column_stack((np.where(sides, 1-u, u),
                                  ((top-y)/(top-bottom) + sides)/2))
        vertices, indices = np.unique(np.column_stack((p+.012*n, n, uv)).astype(np.float32),
                                      axis=0, return_inverse=True)
        decal_parts.append(dict(p=vertices[:, :3], n=vertices[:, 3:6], uv=vertices[:, 6:],
                                f=indices.reshape(-1, 3), material=int(slot == 9)))

    with tempfile.TemporaryDirectory(prefix="aerotrack-swiss-a350-") as temporary:
        folder = Path(temporary)
        png(folder / "side.png", np.concatenate(panels))
        png(folder / "tip.png", wing.reshape(512, 512, 4))
        package = folder / "decals.usdz"
        write_package(package_source, decal_parts, package,
                      texture_overrides={0: (folder/"side.png").read_bytes(), 1: (folder/"tip.png").read_bytes()})
        shutil.copyfile(package, output / package.name)
    return {}, sum(len(mesh["f"]) for mesh in decal_parts)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="By default repaint all ten")
    args = parser.parse_args()
    airframes = args.airframes or PROFILES
    if unknown := set(airframes) - PROFILES.keys():
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")
    images = {airframe: read_png(subprocess.check_output(
        ["magick", str(REFERENCES / f"{profile.reference or airframe}.png"), "-trim", "+repage", "PNG32:-"]), 4)
              for airframe, profile in PROFILES.items()}
    wordmark = shared_wordmark(images)
    badges = (read_png(ALLIANCE.read_bytes(), 4)[:, :, 3], lettering("Member of"), lettering("LUFTHANSA GROUP", True))
    with tempfile.TemporaryDirectory(prefix="aerotrack-swiss-") as temporary:
        for airframe in airframes:
            profile = PROFILES[airframe]
            package = RUNTIME / f"{airframe}.usdz"
            path = Path(temporary) / f"{airframe}.usda"
            subprocess.run(["usdcat", str(package), "-o", str(path)], check=True)
            text = path.read_text()
            parts = [mesh for _, mesh in meshes(text)]
            design = layout(airframe, profile, images[airframe], parts, wordmark, badges)
            output = RUNTIME / "Liveries" / airframe / "swiss"
            output.mkdir(parents=True, exist_ok=True)
            decals = 0
            with zipfile.ZipFile(package) as archive:
                if airframe.startswith("A220") or airframe == "A320neo":
                    recipe = atlas_for_profiles(airframe, profile, design, archive, parts, output)
                elif airframe == "A350-900":
                    recipe, decals = decals_a350(parts, design, output)
                else:
                    recipe = bake_atlases(airframe, profile, design, archive, parts, text, output)
            if not recipe and not decals:
                raise ValueError(f"{airframe} has no paint overrides or decals")
            (output / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
            print(f"{airframe}: {len(recipe)} paint slots, {decals} decal triangles", flush=True)


if __name__ == "__main__":
    main()
