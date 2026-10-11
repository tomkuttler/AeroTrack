#!/usr/bin/env python3
"""Apply the supplied Austrian profiles to the shared White airframes."""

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
from paint_eurowings import sample_rgba
from paint_lufthansa_city import lettering
from paint_swiss import ALLIANCE, wrap_u
from prepare_a319 import sample
from prepare_a380 import ROOT, RUNTIME, write_package
from prepare_b747_400 import encode_jpeg
from prepare_profile_paint_uvs import (
    BOTTOM, HALF_LENGTH, PANEL_HEIGHT, TOP, WIDTH, horizontal_stabilizer_faces, meshes,
)


REFERENCES = ROOT / "AssetSources/Airlines/Austrian"
RED = np.array([225, 13, 24])
GRAY = np.array([86, 94, 99])


@dataclass(frozen=True)
class Profile:
    roof: int
    window: int
    crown: float
    glazing: float
    title: tuple
    alliance: int
    flag: tuple
    slots: tuple
    tip: float
    group: tuple = ()
    reference: str = ""


PROFILES = {
    "A320-200": Profile(201, 249, 1.98, .72, (204, 212, 486, 264), 130, (932, 275),
                        (0,), 16.73, (842, 221, 95), reference="A320"),
    "A320neo": Profile(201, 249, 2.04, .67, (203, 211, 486, 263), 130, (950, 275),
                       tuple(range(66, 78)), 17.1, (861, 221, 95)),
    "A321": Profile(201, 254, 2.17, .71, (203, 207, 539, 266), 79, (1167, 230),
                    (0, 1, 2, 3, 12, 14, 15, 16), 18.02, (1097, 263, 94)),
    "B767-300": Profile(294, 362, 2.68, .68, (239, 301, 657, 382), 127, (1361, 344),
                        (9, 3), 23.47, reference="B767-300ER"),
    "B777-200ER": Profile(320, 409, 3.16, .38, (267, 337, 773, 433), 143, (1629, 385),
                          (0, 1, 2, 4), 28.9),
    "B787-9": Profile(359, 446, 3.10, .60, (334, 367, 902, 474), 153, (1981, 482),
                      (10, 25, 35, 51, 90), 27.97, (1812, 407, 208)),
    "E195-E2": Profile(175, 211, 1.86, .54, (218, 177, 505, 225), 130, (986, 198),
                       (0,), 16.45, reference="E195"),
}

OVERLAYS = {"B767-300", "B787-9"}
TIP_OVERLAYS = {
    "A320-200": (0,), "A321": (14,), "B767-300": (3, 9, 91), "B787-9": (1,),
}


def red_mask(image):
    r, g, b, alpha = image.astype(float).transpose(2, 0, 1)
    return np.rint(np.clip((np.minimum(r-g, r-b)-24)/115, 0, 1) * alpha).astype(np.uint8)


def wordmark(references, scratch):
    # Restore letters hidden behind windows by registering the same title
    # from the seven aircraft, whose window spacing and door gaps differ.
    masks = []
    for airframe, image in references.items():
        left, top, right, bottom = PROFILES[airframe].title
        mask = red_mask(image[top:bottom, left:right])
        png(scratch / "title.png", np.repeat(mask[..., None], 3, axis=2))
        data = subprocess.check_output(["magick", str(scratch / "title.png"), "-resize", "900x170!", "PNG24:-"])
        masks.append(read_png(data, 3)[:, :, 0])
    combined = np.sort(np.stack(masks), axis=0)[-2]
    png(scratch / "title.png", np.repeat(combined[..., None], 3, axis=2))
    data = subprocess.check_output(["magick", str(scratch / "title.png"), "-morphology", "Close", "Disk:2", "PNG24:-"])
    return read_png(data, 3)[:, :, 0]


def flags():
    image = np.zeros((40, 139, 4), dtype=np.uint8)
    image[:, :60] = (*RED, 255)
    image[13:27, :60] = (251, 251, 251, 255)
    image[:, 79:] = (27, 45, 113, 255)
    y, x = np.ogrid[:40, :139]
    for angle in np.arange(12)*np.pi/6:
        star = (x-108.5-12*np.cos(angle))**2 + (y-19.5-12*np.sin(angle))**2 < 1.6**2
        image[star] = (250, 202, 32, 255)
    return image


def fin_mapping(parts, start, stop, length):
    triangles = np.concatenate([mesh["p"][mesh["f"]] for mesh in parts])
    center = triangles.mean(1)
    triangles = triangles[(abs(center[:, 0]) < 1.25) & (center[:, 2] > length*.25)
                          & (triangles[:, :, 1].max(1) > start)]
    elevations = np.linspace(start, stop-.003, 160)
    chords = []
    for height in elevations:
        intersections = []
        for i, j in ((0, 1), (1, 2), (2, 0)):
            a, b = triangles[:, i], triangles[:, j]
            cut = (a[:, 1]-height)*(b[:, 1]-height) < 0
            a, b = a[cut], b[cut]
            intersections.extend(a[:, 2] + (b[:, 2]-a[:, 2])*(height-a[:, 1])/(b[:, 1]-a[:, 1]))
        if intersections:
            chords.append((height, min(intersections), max(intersections)))
    if not chords:
        raise ValueError("No vertical fin found")
    return np.asarray(chords).T


def fin_stripe(ink, left, right, roof):
    # Fit the broad straight color breaks. The arrow is a separate red
    # island, and the pictured stabilizer can obscure the lower red field.
    boundaries = []
    for top, bottom, upper in ((.30, .55, True), (.78, .955, False)):
        samples = []
        for y in range(round(roof*top), round(roof*bottom)):
            a, b = int(left[y]), int(right[y])
            red = np.flatnonzero(ink[y, a:b+1] > 178)
            runs = np.split(red, np.flatnonzero(np.diff(red)>6)+1)
            run = max(runs, key=len)
            if not .14*(b-a) < len(run) < .88*(b-a):
                continue
            if upper and run[-1] > .88*(b-a):
                samples.append((a+run[0], y))
            if not upper and run[0] < .18*(b-a):
                samples.append((a+run[-1], y))
        x, y = np.asarray(samples).T
        boundaries.append(np.polyfit(x, y, 1))
    return boundaries


class Paint:
    def __init__(self, airframe, profile, image, parts, artwork):
        self.profile = profile
        self.airframe = airframe
        points = np.concatenate([mesh["p"] for mesh in parts])
        self.length = float(np.ptp(points[:, 2]))
        self.fin_top = float(points[:, 1].max())
        self.width = image.shape[1]
        self.fin_bottom = profile.crown + .16
        self.chord_y, self.chord_left, self.chord_right = fin_mapping(parts, self.fin_bottom, self.fin_top, self.length)
        self.fin_ink = red_mask(image[:profile.roof+1, round(self.width*.72):])
        silhouette = image[:profile.roof+1, round(self.width*.72):, 3] > 145
        rows = np.flatnonzero(silhouette.any(1))
        self.ref_left = np.interp(np.arange(len(silhouette)), rows, silhouette[rows].argmax(1))
        self.ref_right = np.interp(np.arange(len(silhouette)), rows,
                                   silhouette.shape[1]-1-silhouette[rows, ::-1].argmax(1))
        self.stripe = fin_stripe(self.fin_ink, self.ref_left, self.ref_right, profile.roof)
        red = red_mask(image)
        ys = np.arange(profile.roof+12, profile.roof+round(image.shape[0]*.17))
        xs = np.array([np.flatnonzero(red[y, round(self.width*.72):] > 172)[0] for y in ys])
        self.band = np.polyfit(ys, xs+round(self.width*.72), 1)

        title, alliance, flag, member, group = artwork
        left, top, right, bottom = profile.title
        fx, fy = profile.flag
        factor = self.width/1275
        self.marks = [
            (title, (left, top, right, bottom), RED),
            (alliance, (profile.alliance-9*factor, profile.window-12*factor,
                        profile.alliance+8*factor, profile.window+5*factor), GRAY),
            (flag, (fx-26*factor, fy-5*factor, fx+7.5*factor, fy+5*factor), None),
        ]
        if profile.group:
            gx, gy, wide = profile.group
            self.marks.extend([
                (member, (gx, gy, gx+wide*.39, gy+6.5*factor), GRAY),
                (group, (gx, gy+9*factor, gx+wide, gy+17*factor), GRAY),
            ])

    def body_y(self, y):
        p = self.profile
        return p.window + (p.glazing-y)*(p.window-p.roof)/(p.crown-p.glazing)

    def color(self, positions, base, *, overlay=False, title_only=False, virtual_tip=False, paint_tips=False):
        x, y, z = positions.T
        color = base[:, :3].astype(float)
        brightness = color.mean(1)
        coverage = np.zeros(len(positions))
        opacity = np.ones(len(positions)) if overlay else np.clip((brightness-98)/104, 0, 1)
        shade = np.ones(len(positions)) if overlay else np.clip(brightness/239, .58, 1.05)

        def apply(indices, ink, alpha):
            alpha = alpha*opacity[indices]
            color[indices] += (ink-color[indices])*alpha[:, None]
            coverage[indices] = np.maximum(coverage[indices], alpha)

        ref_y = self.body_y(y)
        ref_x = (z/self.length+.5)*self.width
        aft = (z > self.length*.21) & (abs(x)<min(3.45, self.length*.064)) & (not title_only)
        body = np.flatnonzero(aft & (y < self.fin_bottom))
        edge = (ref_x[body]-np.polyval(self.band, ref_y[body]))*self.length/self.width
        apply(body, RED*shade[body, None], np.clip(edge*82+.5, 0, 1))

        fin = np.flatnonzero(aft & (abs(x)<1.25) & (y>=self.fin_bottom))
        if fin.size:
            yy = np.clip((self.fin_top-y[fin])/(self.fin_top-self.fin_bottom), 0, 1)*self.profile.roof
            left, right = [np.interp(y[fin], self.chord_y, bound) for bound in (self.chord_left, self.chord_right)]
            fraction = np.clip((z[fin]-left)/np.maximum(right-left, .04), 0, 1)
            a, b = [np.interp(yy, np.arange(len(bound)), bound) for bound in (self.ref_left, self.ref_right)]
            rr = np.rint(yy).astype(int)
            xx = a+1+fraction*np.maximum(b-a-2, 0)
            cc = np.rint(xx).astype(int).clip(0, self.fin_ink.shape[1]-1)
            upper, lower = [np.polyval(boundary, xx) for boundary in self.stripe]
            edge = np.maximum(upper-yy, yy-lower)
            alpha = np.maximum(np.clip(edge*.85+.5, 0, 1),
                               self.fin_ink[rr, cc]/255*(edge < -2))
            apply(fin, RED*shade[fin, None], alpha)

        lateral = (abs(x) > .55) & (abs(x) < min(3.55, self.length*.065))
        marks = self.marks
        if self.airframe == "A321":
            marks = marks[:1] if title_only else marks[1:]
        for image, (left, top, right, bottom), ink in marks:
            candidates = np.flatnonzero(lateral & (ref_x>=left) & (ref_x<=right) & (ref_y>=top) & (ref_y<=bottom))
            u = (ref_x[candidates]-left)/(right-left)
            u = np.where(x[candidates]<0, u, 1-u)
            v = (ref_y[candidates]-top)/(bottom-top)
            if ink is None:
                colors, alpha = sample_rgba(image, u, v)
            else:
                colors, alpha = ink, sample(image, u, v)
            apply(candidates, colors, alpha.ravel())

        if virtual_tip:
            # The A320neo's profile atlas reserves this panel above the nose.
            tip = np.flatnonzero((z<-17.8)&(z>-21)&(y>4.40)&(y<7.1))
            apply(tip, RED, np.ones(len(tip)))
        if paint_tips:
            tip = np.flatnonzero(abs(x) > self.profile.tip-.01)
            apply(tip, RED*shade[tip, None], np.clip((abs(x[tip])-self.profile.tip)*85+.5, 0, 1))
        alpha = np.rint(coverage*255)[:, None] if overlay else base[:, 3:]
        return np.hstack((np.rint(color), alpha)).clip(0, 255).astype(np.uint8)


def profile_texture(design, parts, output):
    z = np.linspace(-HALF_LENGTH, HALF_LENGTH, WIDTH)
    y = np.linspace(TOP, BOTTOM, PANEL_HEIGHT)
    panels = []
    for side in (-1, 1):
        zz, yy = np.meshgrid(z[::(-side)], y)
        panel = np.full((PANEL_HEIGHT, WIDTH, 4), 255, dtype=np.uint8)
        area = ((zz < -2) | (zz > design.length*.11))
        points = np.column_stack((np.full(area.sum(), 1.2*side), yy[area], zz[area]))
        panel[area] = design.color(points, panel[area], virtual_tip=True)
        panels.append(panel[:, :, :3])
    atlas = np.concatenate(panels)
    # Faces that do not use the side projections share this white swatch.
    swatch_x = round((WIDTH-1)*.01)
    swatch_y = round((len(atlas)-1)*.99)
    atlas[swatch_y-7:swatch_y+8, swatch_x-7:swatch_x+8] = 255
    png(output / "basecolor.png", atlas)
    used = {mesh["material"] for mesh in parts}
    return {f"M{slot}": {"baseColor": "basecolor.png"} for slot in design.profile.slots if slot in used}


def bake_textures(design, parts, text, archive, output):
    materials = {int(slot): block for slot, block in re.findall(
        r'        def Material "M(\d+)"([\s\S]*?)(?=\n        def Material |\n    }\n)', text)}
    recipe = {}
    for slot in design.profile.slots:
        path = re.search(r'def Shader "BaseColor"[\s\S]*?inputs:file = @([^@]+)@', materials[slot])
        if path is None:
            continue
        data = archive.read(path[1])
        jpeg = path[1].endswith(".jpg")
        if jpeg:
            data = subprocess.check_output(["magick", "jpeg:-", "PNG32:-"], input=data)
        base = read_png(data, 4)
        candidates = []
        for mesh in parts:
            if mesh["material"] != slot or mesh["uv"] is None:
                continue
            if design.airframe == "A320-200" and mesh["name"] not in ("Part0", "Part10"):
                continue
            mesh = dict(mesh, uv=mesh["uv"]*[1, -1]+[0, 1])
            if np.ptp(mesh["p"][:, 0]) > 5:
                mesh["f"] = mesh["f"][~horizontal_stabilizer_faces(mesh)]
            if design.airframe == "B777-200ER":
                mesh = wrap_u(mesh)
            candidates.append(mesh)
        painted = bake(slot, base, candidates, None, paint=lambda _, p, b, a: design.color(
            p, b, paint_tips=design.airframe in ("B777-200ER", "E195-E2")))
        if not np.array_equal(painted, base):
            filename = f"paint-{slot}.{'jpg' if jpeg else 'png'}"
            if jpeg:
                (output / filename).write_bytes(encode_jpeg(painted[:, :, :3]))
            else:
                png(output / filename, painted)
            recipe[f"M{slot}"] = {"baseColor": filename}
    return recipe


def decal_mesh(points, normals, uv, material):
    geometric = np.cross(points[:, 1]-points[:, 0], points[:, 2]-points[:, 0])
    reverse = (geometric*normals.mean(1)).sum(1)<0
    indices = np.arange(points.size//3).reshape(-1, 3)
    indices[reverse] = indices[reverse][:, [0, 2, 1]]
    vertices, index = np.unique(np.column_stack(((points+.013*normals).reshape(-1, 3),
                                                normals.reshape(-1, 3), uv)).astype(np.float32),
                                axis=0, return_inverse=True)
    faces = index[indices]
    _, unique = np.unique(np.sort(faces, axis=1), axis=0, return_index=True)
    return dict(p=vertices[:, :3], n=vertices[:, 3:6], uv=vertices[:, 6:],
                f=faces[np.sort(unique)], material=material)


def decal_coverage(uv, alpha_sum):
    # Keep triangles close enough to sample paint, including filtered edges.
    height, width = np.array(alpha_sum.shape)-1
    pixels = uv.reshape(-1, 3, 2)*[width-1, height-1]
    low = np.floor(pixels.min(1)-2).astype(int).clip(0, [width, height])
    high = np.ceil(pixels.max(1)+3).astype(int).clip(0, [width, height])
    left, top = low.T
    right, bottom = high.T
    area = alpha_sum[bottom, right]-alpha_sum[bottom, left]-alpha_sum[top, right]+alpha_sum[top, left]
    return area > 0


def write_decals(design, parts, folder, output):
    airframe = design.airframe
    title_only = airframe == "A321"
    fuselage = airframe in OVERLAYS or title_only
    tip_slots = TIP_OVERLAYS.get(airframe, ())
    half = design.length/2+.20
    top, bottom = design.fin_top+.15, -3.85
    decals, textures = [], []
    if fuselage:
        z = np.linspace(-half, half, 4096)
        y = np.linspace(top, bottom, 1100)
        panels = []
        for side in (-1, 1):
            zz, yy = np.meshgrid(z[::(-side)], y)
            panel = np.zeros((len(y), len(z), 4), dtype=np.uint8)
            area = (zz<-1)|(zz>design.length*.18)|(yy<1.65)
            p = np.column_stack((np.full(area.sum(), 1.15*side), yy[area], zz[area]))
            panel[area] = design.color(p, np.full((len(p), 4), 255, dtype=np.uint8),
                                       overlay=True, title_only=title_only)
            panels.append(panel)
        textures.append(np.concatenate(panels))
        coverage = np.cumsum(np.cumsum(textures[0][:, :, 3]>0, axis=0, dtype=np.int32),
                             axis=1, dtype=np.int32)
        alpha_sum = np.pad(coverage, ((1, 0), (1, 0)))
    if tip_slots:
        texture = np.zeros((8, 64, 4), dtype=np.uint8)
        texture[:, :, :3] = RED
        texture[:, 32:, 3] = 255
        textures.append(texture)

    for mesh in parts:
        slot = mesh["material"]
        p = mesh["p"][mesh["f"]]
        n = mesh["n"][mesh["f"]]
        center = p.mean(1)
        l, h = p.min(1), p.max(1)
        x, y, z = center.T
        # On the A321, M13 supplies part of the exterior skin where the
        # forward door layout changes. Its textured windows stay as authored.
        if fuselage and (slot in design.profile.slots or (title_only and slot == 13)):
            selected = np.zeros(len(p), dtype=bool)
            marks = design.marks[:1] if title_only else design.marks
            for _, (a, b, c, d), _ in marks:
                za, zb = (np.array([a, c])/design.width-.5)*design.length
                ytop, ybottom = design.profile.glazing+(design.profile.window-np.array([b, d]))*(
                    design.profile.crown-design.profile.glazing)/(design.profile.window-design.profile.roof)
                selected |= (h[:, 2]>=za)&(l[:, 2]<=zb)&(h[:, 1]>=ybottom)&(l[:, 1]<=ytop)&(abs(x)>.65)
            band_start = (np.polyval(design.band, design.body_y(h[:, 1]))/design.width-.5)*design.length
            aft = ((h[:, 2]>band_start-.04)|(h[:, 1]>=design.fin_bottom)) & (z>design.length*.21)
            aft &= (abs(x)<min(3.45, design.length*.064)) & (not title_only)
            if np.ptp(mesh["p"][:, 0]) > 5:
                aft &= ~horizontal_stabilizer_faces(mesh)
            if airframe == "B767-300" and slot == 3:
                selected = aft & (y>design.fin_bottom)
            else:
                selected |= aft
            if selected.any():
                xyz, normals = p[selected], n[selected].copy()
                side = center[selected, 0]>0
                radial = center[selected].copy()
                radial[:, 2] = 0
                fin = radial[:, 1]>design.fin_bottom
                if airframe == "B787-9":
                    # Its double-sided rudder extends into the fuselage.
                    # Offset each side laterally, including the low faces.
                    fin |= ((abs(radial[:, 0])<.75)&(radial[:, 1]>2)
                            &(center[selected, 2]>design.length*.31)
                            &(abs(normals.mean(1)[:, 0])>.7))
                radial[fin, 1] = 0
                normals[(normals.mean(1)*radial).sum(1)<0] *= -1
                u = (xyz[:, :, 2]/half+1)/2
                v = ((top-xyz[:, :, 1])/(top-bottom)+side[:, None])/2
                uv = np.column_stack((np.where(side[:, None], 1-u, u).ravel(), v.ravel()))
                painted = decal_coverage(uv, alpha_sum)
                if painted.any():
                    decals.append(decal_mesh(xyz[painted], normals[painted],
                                             uv.reshape(-1, 3, 2)[painted].reshape(-1, 2), 0))
        if slot in tip_slots:
            tip = (abs(x)>design.profile.tip-.30) & (abs(p[:, :, 0]).max(1)>design.profile.tip-.02)
            if airframe == "A320-200":
                tip &= mesh["name"] == "Part27"
            if airframe == "A321":
                tip &= (z>2.1)&(y>.08)
            if tip.any():
                xyz, normals = p[tip], n[tip]
                u = ((abs(xyz[:, :, 0])-design.profile.tip)*2 + .5).ravel()
                uv = np.column_stack((u, np.full(len(u), .5)))
                decals.append(decal_mesh(xyz, normals, uv, int(fuselage)))
    if not decals:
        return 0

    bindings = []
    data = {}
    for index, pixels in enumerate(textures):
        texture = folder / f"decal-{index}.png"
        png(texture, pixels)
        data[index] = texture.read_bytes()
        bindings.append(dict(alphaMode="BLEND", pbrMetallicRoughness=dict(
            baseColorTexture={"index": index}, metallicFactor=0, roughnessFactor=.53)))
    source = SimpleNamespace(doc=dict(materials=bindings,
                                     textures=[dict(source=i, sampler=0) for i in data],
                                     images=[dict(mimeType="image/png") for i in data],
                                     samplers=[dict(wrapS=33071, wrapT=33071)]))
    package = folder / "decals.usdz"
    write_package(source, decals, package, texture_overrides=data)
    shutil.copyfile(package, output / package.name)
    return sum(len(mesh["f"]) for mesh in decals)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="Default: repaint all seven airframes")
    args = parser.parse_args()
    if unknown := set(args.airframes)-PROFILES.keys():
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")
    references = {airframe: read_png(subprocess.check_output(
        ["magick", str(REFERENCES / f"{profile.reference or airframe}.png"), "-trim", "+repage", "PNG32:-"]), 4)
        for airframe, profile in PROFILES.items()}
    with tempfile.TemporaryDirectory(prefix="aerotrack-austrian-") as temporary:
        folder = Path(temporary)
        art = (wordmark(references, folder), read_png(ALLIANCE.read_bytes(), 4)[:, :, 3],
               flags(), lettering("Member of"), lettering("LUFTHANSA GROUP", True))
        for airframe in args.airframes or PROFILES:
            package = RUNTIME / f"{airframe}.usdz"
            path = folder / f"{airframe}.usda"
            subprocess.run(["usdcat", str(package), "-o", str(path)], check=True)
            text = path.read_text()
            parts = [mesh for _, mesh in meshes(text)]
            design = Paint(airframe, PROFILES[airframe], references[airframe], parts, art)
            output = RUNTIME / "Liveries" / airframe / "austrian"
            output.mkdir(parents=True, exist_ok=True)
            recipe = {}
            if airframe == "A320neo":
                recipe = profile_texture(design, parts, output)
            elif airframe not in OVERLAYS:
                with zipfile.ZipFile(package) as archive:
                    recipe = bake_textures(design, parts, text, archive, output)
            decals = write_decals(design, parts, folder, output) if airframe in TIP_OVERLAYS else 0
            if not recipe and not decals:
                raise ValueError(f"No paint surfaces found for {airframe}")
            (output / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
            print(f"{airframe}: {len(recipe)} material overrides, {decals:,} decal triangles", flush=True)


if __name__ == "__main__":
    main()
