#!/usr/bin/env python3
"""Paint the supplied Edelweiss profiles onto AeroTrack's four Airbus airframes."""

import argparse
from dataclasses import dataclass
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
from paint_austrian import fin_mapping
from paint_ita import append_decal, crop, projection
from paint_lufthansa_city import lettering
from prepare_a319 import sample
from prepare_a380 import ROOT, RUNTIME, write_package
from prepare_b747_400 import encode_jpeg, jpeg_pixels
from prepare_profile_paint_uvs import MARKER, PANEL_HEIGHT, WIDTH, horizontal_stabilizer_faces, meshes, plane


REFERENCES = ROOT / "AssetSources/Airlines/Edelweiss"
LIVERY = "edelweiss"
A340 = "A340-300"
A350 = "A350-900"
NEO = "A320neo"
PAPER = np.array([248, 248, 247])
GRAY = (93, 108, 118)
GOLD = np.array([247, 200, 30])


@dataclass(frozen=True)
class Profile:
    reference: str
    # Crown, glazing and belly heights on the side profile and on the mesh.
    ref_y: tuple[int, int, int]
    body_y: tuple[float, float, float]
    title: tuple[int, int, int, int]
    country: tuple[int, int, int, int]
    flag: tuple[int, int, int, int]
    group: tuple[int, int, int, int]
    red: tuple[int, int, int]
    blue: tuple[int, int, int]
    # Aft ribbon outline below the crown, as (row, leading x, trailing x).
    tail: tuple
    fin_end: int
    fin_ink: tuple[int, int]


PROFILES = {
    "A320-200": Profile("A320", (202, 250, 343), (1.98, .72, -2.02),
                        (291, 220, 732, 273), (294, 285, 360, 297), (929, 226, 945, 239),
                        (843, 263, 945, 284), (185, 25, 49), (38, 44, 106),
                        ((202, 874, 1186), (209, 943, 1192), (224, 991, 1181),
                         (239, 1027, 1119), (249, 1053, 1090), (254, 1073, 1073)),
                        226, (22, 226)),
    NEO: Profile(NEO, (207, 259, 353), (2.04, .67, -2.00),
                 (300, 225, 755, 280), (302, 293, 369, 305), (940, 233, 957, 245),
                 (852, 271, 957, 292), (187, 24, 46), (36, 44, 107),
                 ((207, 898, 1225), (214, 973, 1233), (229, 1025, 1223),
                  (244, 1058, 1162), (254, 1084, 1121), (260, 1125, 1125)),
                 232, (22, 232)),
    A340: Profile(A340, (291, 357, 483), (3.79, 1.61, -2.16),
                  (433, 298, 1408, 405), (433, 414, 611, 443), (1827, 344, 1846, 359),
                  (), (213, 48, 54), (0, 69, 144), (), 290, (36, 290)),
    A350: Profile(A350, (295, 375, 499), (4.84, 2.48, -1.22),
                  (438, 317, 1259, 417), (442, 425, 568, 442), (1700, 348, 1719, 363),
                  (1562, 393, 1719, 416), (188, 5, 46), (0, 26, 112),
                  ((295, 1673, 2134), (307, 1764, 2144), (327, 1830, 2141),
                   (347, 1881, 2100), (363, 1929, 2043), (371, 1986, 1990)),
                  344, (57, 344)),
}

# Points traced along the aft edge of the nose paint in each side profile.
# Interpolating these points carries the curve through doors and windows.
NOSE_EDGES = {
    "A320-200": ((202, 380), (206, 343), (214, 312), (226, 287), (238, 269),
                 (250, 255), (274, 232), (298, 207), (314, 185), (326, 162),
                 (334, 132), (343, 108)),
    NEO: ((207, 393), (211, 355), (219, 324), (231, 298), (243, 280), (259, 261),
          (283, 238), (307, 213), (323, 191), (335, 167), (343, 138), (353, 106)),
    A340: ((291, 454), (302, 431), (314, 411), (338, 378), (357, 351),
           (382, 329), (410, 299), (430, 276), (450, 249), (474, 205), (483, 181)),
    A350: ((295, 592), (303, 521), (315, 481), (331, 447), (351, 417), (375, 391),
           (399, 366), (423, 343), (447, 321), (467, 290), (483, 263), (499, 226)),
}


def red_coverage(image):
    r, g, b = image[..., :3].astype(float).transpose(2, 0, 1)
    return np.clip((np.minimum(r-g, r-b)-19)/77, 0, 1)


def longest_run(mask, gap):
    columns = np.flatnonzero(mask)
    runs = np.split(columns, np.flatnonzero(np.diff(columns)>gap)+1)
    return max(runs, key=len)


def alpha_art(alpha, color):
    return np.dstack((np.broadcast_to(color, alpha.shape+(3,)), alpha)).astype(np.uint8)


def wordmark():
    # Trace the type from the A320 profile in its title crop coordinates.
    # The letters continue through the portions obscured by glazing and wings.
    e = ("M 22,0 C 36,0 44,8 44,22 L 44,26 L 14,26 C 15,31 20,33 26,33 "
         "C 31,33 35,32 39,29 L 43,37 C 38,41 31,42 23,42 "
         "C 9,42 0,34 0,21 C 0,8 9,0 22,0 Z "
         "M 14,18 C 15,13 18,10 23,10 C 27,10 30,13 31,18 Z")
    d = ("M 34,0 H 52 V 51 H 35 V 46 C 32,50 26,52 21,52 "
         "C 8,52 0,44 0,31 C 0,19 8,11 21,11 C 26,11 31,12 34,16 Z "
         "M 16,31 C 16,35 20,38 25,38 C 30,38 34,35 34,31 "
         "C 34,26 30,23 25,23 C 20,23 16,26 16,31 Z")
    s = ("M 0,34 L 11,28 C 16,31 20,32 26,32 C 30,32 31,29 26,28 "
         "L 13,26 C 4,24 0,19 0,13 C 0,5 8,0 21,0 "
         "C 31,0 39,3 43,8 L 33,14 C 28,11 25,10 20,10 "
         "C 15,10 14,13 19,14 L 31,17 C 39,19 44,23 44,29 "
         "C 44,37 35,42 22,42 C 13,42 5,39 0,34 Z")
    glyphs = [(x, 11, e) for x in (1, 112, 267)]
    glyphs += [(55, 0, d), (168, 0, "M 0,0 H 20 V 52 H 0 Z"),
               (195, 14, "M 0,0 H 19 L 26,10 L 35,0 L 44,10 L 52,0 H 70 L 45,38 L 35,23 L 25,38 Z"),
               (322, 0, "M 0,0 H 21 V 10 H 0 Z M 0,14 H 21 V 52 H 0 Z"),
               (350, 11, s), (397, 11, s)]
    draw = "scale 4,4 fill white fill-rule evenodd " + " ".join(
        f"push graphic-context translate {x},{y} path '{outline}' pop graphic-context"
        for x, y, outline in glyphs)
    data = subprocess.check_output([
        "magick", "-size", "1764x212", "xc:black", "-draw", draw, "PNG24:-",
    ])
    return read_png(data, 3)[:, :, 0]


def swiss_flag():
    flag = np.full((24, 36, 3), (222, 25, 36), dtype=np.uint8)
    flag[5:19, 16:20] = PAPER
    flag[10:14, 11:25] = PAPER
    return np.dstack((flag, np.full(flag.shape[:2], 255, dtype=np.uint8)))


def legacy_flower():
    # The compact badge on the A340's forward door and winglets has five
    # white petals and a yellow center, without the fin's blue outline.
    y, x = np.ogrid[-24:25, -24:25]
    petals = np.zeros((49, 49))
    for angle in np.arange(5)*2*np.pi/5-np.pi/2:
        along = x*np.cos(angle)+y*np.sin(angle)
        across = -x*np.sin(angle)+y*np.cos(angle)
        distance = np.hypot((along-10)/12, across/6)
        petals = np.maximum(petals, np.clip((1-distance)*7+.5, 0, 1))
    center = np.clip(5.5-np.hypot(x, y), 0, 1)
    color = PAPER+(GOLD-PAPER)*center[..., None]
    return np.dstack((np.rint(color), np.rint(np.maximum(petals, center)*255))).astype(np.uint8)


class Paint:
    def __init__(self, airframe, image, parts, title, labels):
        self.airframe = airframe
        self.profile = p = PROFILES[airframe]
        self.red = np.asarray(p.red)
        self.blue = np.asarray(p.blue)
        points = np.concatenate([mesh["p"][mesh["f"].ravel()] for mesh in parts])
        self.nose, self.tail = points[:, 2].min(), points[:, 2].max()
        self.length = self.tail-self.nose
        self.fin_top = points[:, 1].max()
        self.fin_root = p.body_y[0]+.05
        self.fin_y, self.fin_left, self.fin_right = fin_mapping(parts, self.fin_root, self.fin_top, self.length)

        opaque = image[..., 3] > 160
        occupied = np.flatnonzero(opaque.any(0))
        self.ref_nose = occupied[0]
        self.scale = (occupied[-1]-self.ref_nose)/self.length
        self.nose_y, self.nose_edge = np.asarray(NOSE_EDGES[airframe]).T

        # Fit the artwork through the actual fin chord. Near the root the
        # stabilizer crosses the reference, so use the traced ribbon edges.
        offset = round(occupied[-1]*.74)
        outline = opaque[:p.ref_y[0]-5, offset:occupied[-1]+1]
        outline_edges = []
        for y, row in enumerate(outline):
            span = longest_run(row, 3)
            if len(span)>8:
                outline_edges.append((y, offset+span[0], offset+span[-1]))
        self.tail_rows, self.ref_left, self.ref_right = np.asarray(outline_edges).T
        # The outline and yellow center delimit the flower. Use their span
        # to filter out the stabilizer and other light parts near the artwork.
        first, last = p.fin_ink
        tail = image[:last+1, offset:occupied[-1]+1].astype(float)
        r, g, b, alpha = tail.transpose(2, 0, 1)
        petal_ink = (((b-r>30)&(r<119)) | ((g-b>71)&(r-b>112))) & (alpha>145)
        petal_ink[:first] = False
        self.flower_edges = np.full((last+1, 2), (np.inf, -np.inf))
        for y in range(first, last+1):
            drawn = np.flatnonzero(petal_ink[max(0, y-4):y+5].any(0))
            if len(drawn)>2:
                self.flower_edges[y] = offset+drawn[0]-6, offset+drawn[-1]+6
        self.image = image
        self.flower = legacy_flower() if airframe == A340 else None

        country, member, group = labels
        if airframe == A340:
            label = crop(image, p.country)
            country = np.rint(red_coverage(label)*label[..., 3]).astype(np.uint8)
        self.marks = [
            (p.title, alpha_art(title, self.blue), True),
            (p.country, alpha_art(country, self.red if self.flower is not None else GRAY), True),
            (p.flag, swiss_flag(), False),
        ]
        if p.group:
            left, top, right, bottom = p.group
            self.marks.extend([
                ((right-(right-left)*.40, top, right, top+(bottom-top)*.38), alpha_art(member, GRAY), True),
                ((left, top+(bottom-top)*.49, right, bottom), alpha_art(group, GRAY), True),
            ])
        if self.flower is not None:
            self.marks.append(((190, 332, 214, 358), self.flower, False))

    def profile_xy(self, y, z):
        p = self.profile
        v = np.interp(y, p.body_y[::-1], p.ref_y[::-1])
        return self.ref_nose+(z-self.nose)*self.scale, v

    def body_red(self, ref_x, ref_y):
        inner = np.interp(ref_y, self.nose_y, self.nose_edge)
        opacity = np.clip(.5+(inner-ref_x)*.8, 0, 1)
        if self.profile.tail:
            y, front, rear = np.asarray(self.profile.tail).T
            distance = np.minimum(ref_x-np.interp(ref_y, y, front), np.interp(ref_y, y, rear)-ref_x)
            ribbon = np.clip(.5+distance*.8, 0, 1)
            ribbon *= np.clip((y[-1]-ref_y)*.8+.5, 0, 1)
            opacity = np.maximum(opacity, ribbon)
        return opacity

    def fin_color(self, y, z):
        p = self.profile
        rows = np.clip((self.fin_top-y)/(self.fin_top-self.fin_root), 0, 1)*p.fin_end
        lo = np.interp(y, self.fin_y, self.fin_left)
        hi = np.interp(y, self.fin_y, self.fin_right)
        across = np.clip((z-lo)/np.maximum(hi-lo, .035), 0, 1)
        ref_left = np.interp(rows, self.tail_rows, self.ref_left)
        ref_right = np.interp(rows, self.tail_rows, self.ref_right)
        if p.tail:
            trace_y, front, rear = np.asarray(p.tail).T
            ref_left = np.interp(rows, [*self.tail_rows, *trace_y], [*self.ref_left, *front])
            ref_right = np.interp(rows, [*self.tail_rows, *trace_y], [*self.ref_right, *rear])
        cols = ref_left+1.6+across*np.maximum(ref_right-ref_left-3.2, 0)
        pixel_rows = np.rint(rows).astype(int)
        artwork = self.image[pixel_rows, np.rint(cols).astype(int), :3].astype(float)
        r, g, b = artwork.T
        # Recover the logo's four inks without baking the reference's
        # lighting and panel markings into the base color.
        white = np.clip((np.minimum(np.minimum(r, g), b)-140)/56, 0, 1)
        blue = np.clip((b-r-14)/49, 0, 1)*np.clip((161-r)/108, 0, 1)
        gold = np.clip((g-b-30)/74, 0, 1)*np.clip((r-b-35)/112, 0, 1)
        limits = self.flower_edges[pixel_rows.clip(0, len(self.flower_edges)-1)]
        valid = (cols>=limits[:, 0])&(cols<=limits[:, 1])
        color = self.red+(PAPER-self.red)*(white*valid)[:, None]
        color += (self.blue-color)*(blue*valid)[:, None]
        color += (GOLD-color)*(gold*valid)[:, None]
        return color

    def marks_on(self, color, alpha, ref_x, ref_y, right, surface, paintable, overlay):
        for (left, top, end, bottom), image, text in self.marks:
            use = np.flatnonzero(surface & (ref_x>=left) & (ref_x<=end) & (ref_y>=top) & (ref_y<=bottom))
            u = (ref_x[use]-left)/(end-left)
            if text:
                u = np.where(right[use], 1-u, u)
            v = (ref_y[use]-top)/(bottom-top)
            iy = np.rint(v*(image.shape[0]-1)).astype(int)
            ix = np.rint(u*(image.shape[1]-1)).astype(int)
            ink = image[iy, ix]
            amount = ink[:, 3]/255*paintable[use]
            alpha[use] = amount+alpha[use]*(1-amount)
            if overlay:
                amount = np.divide(amount, alpha[use], out=np.zeros_like(amount), where=alpha[use]>0)
            color[use] += (ink[:, :3]-color[use])*amount[:, None]

    def body_panel(self, positions, base, *, overlay=False, include_fin=True):
        x, y, z = positions.T
        ref_x, ref_y = self.profile_xy(y, z)
        color = base.astype(float)
        brightness = color.mean(1)
        paintable = np.ones(len(x)) if overlay else np.clip((brightness-82)/113, 0, 1)
        shade = np.ones(len(x)) if overlay else np.clip(brightness/239, .50, 1.05)
        body = (z>=self.nose-.15)&(z<=self.tail+.15)
        if self.airframe == NEO:
            # The shared neo atlas keeps the winglets in a virtual panel.
            body &= (y<=self.fin_root) | (z>10)
        width = 3.24 if self.airframe in (A340, A350) else 2.38
        body &= abs(x)<width
        fin = body & (z>self.length*.27) & (y>self.fin_root)
        if self.airframe != NEO:
            fin &= abs(x)<1.25
        red = self.body_red(ref_x, ref_y)
        alpha = red*paintable*(body & ~fin)
        if overlay:
            color[:] = self.red
        else:
            color += (self.red*shade[:, None]-color)*alpha[:, None]
        if include_fin and fin.any():
            color[fin] = self.fin_color(y[fin], z[fin])*shade[fin, None]
        surface = body & (abs(x)>.42) & ~fin
        self.marks_on(color, alpha, ref_x, ref_y, x>0, surface, paintable, overlay)
        pixels = np.rint(color).clip(0, 255).astype(np.uint8)
        if overlay:
            return np.column_stack((pixels, np.rint(alpha*255).astype(np.uint8)))
        return pixels

    def skin(self, slot, positions, base, _):
        if self.airframe == A340 and slot == 0:
            x, y, z = positions.T
            use = abs(x)>29.24
            color = base.astype(float)
            shade = np.clip(color[use].mean(1)/239, .52, 1.05)
            color[use] = self.red*shade[:, None]
            u = (z[use]-8.64)/.78
            v = (3.39-y[use])/.73
            mask = sample(self.flower[..., 3], u, v)
            color[use] += (PAPER*shade[:, None]-color[use])*mask
            return np.rint(color).clip(0, 255).astype(np.uint8)
        return self.body_panel(positions, base)


def write_textures(design, parts, archive, text, output):
    airframe = design.airframe
    if airframe == NEO:
        if MARKER not in text:
            raise ValueError(f"{airframe} must have side-profile paint UVs")
        panels = []
        for side in (-1, 1):
            positions = plane(side)
            painted = np.full((len(positions), 3), 255, dtype=np.uint8)
            _, y, z = positions.T
            used = ((z<3.5) & (y<2.17)) | (z>4.6)
            painted[used] = design.body_panel(positions[used], painted[used])
            panels.append(painted.reshape(PANEL_HEIGHT, WIDTH, 3))
        png(output/"profile.png", np.concatenate(panels))
        used = {mesh["material"] for mesh in parts}
        return {f"M{slot}": {"baseColor": "profile.png"} for slot in range(66, 78) if slot in used}

    recipe = {}
    if airframe == A340:
        base = jpeg_pixels(archive.read("0/texture-0.jpg"), 2048)
        names = {"Part0", "Part1"}
    else:
        base = read_png(archive.read("0/texture-0.png"), 3)
        names = {"Part0", "Part10"}
    for slot in sorted({mesh["material"] for mesh in parts if mesh["name"] in names}):
        selected = []
        for mesh in parts:
            if mesh["name"] in names and mesh["material"] == slot:
                faces = mesh["f"][~horizontal_stabilizer_faces(mesh)]
                selected.append(dict(mesh, f=faces, uv=mesh["uv"]*[1, -1]+[0, 1]))
        pixels = bake(slot, base, selected, None, paint=design.skin)
        if airframe == A340:
            filename = f"paint-{slot}.jpg"
            (output/filename).write_bytes(encode_jpeg(pixels))
        else:
            filename = f"paint-{slot}.png"
            png(output/filename, pixels)
        recipe[f"M{slot}"] = {"baseColor": filename}
    return recipe


def write_a350_decals(design, parts, folder, output):
    decals = []
    left, right = design.nose-.35, design.tail+.40
    top, bottom = design.fin_root+.25, -1.72
    zz, yy = np.meshgrid(np.linspace(left, right, 2660), np.linspace(top, bottom, 350))
    bounds = (left, -top, right, -bottom)
    body = [mesh for mesh in parts if mesh["material"] in (0, 4)]

    def uv(points):
        _, y, z = points.transpose(2, 0, 1)
        return projection(np.stack((z, -y), axis=-1), bounds)

    for side in (-1, 1):
        # Include triangles crossing the centerline on one side. The nose
        # ribbon is evaluated in the same coordinates on both panels.
        xyz = np.column_stack((np.full(zz.size, side*1.55), yy.ravel(), zz.ravel()))
        white = np.full((len(xyz), 3), 255, dtype=np.uint8)
        image = design.body_panel(xyz, white, overlay=True, include_fin=False).reshape(*zz.shape, 4)

        def surface(_, points, normals):
            x, y, z = points.mean(1).T
            chosen = x<0 if side<0 else x>=0
            return chosen & (abs(x)<3.24) & ((z<4) | (z>13))

        if not append_decal(decals, body, image, uv, surface):
            raise ValueError(f"{A350}: no fuselage decal faces on side {side}")

    left, bottom = 19.8, 3.25
    top = design.fin_top+.3
    bounds = (left, -top, right, -bottom)
    zz, yy = np.meshgrid(np.linspace(left, right, 760), np.linspace(top, bottom, 540))
    colors = design.fin_color(yy.ravel(), zz.ravel()).reshape(*zz.shape, 3)
    image = np.dstack((np.rint(colors).clip(0, 255), np.full(zz.shape, 255))).astype(np.uint8)
    # The donor stores inward normals on the fin's layered shell.
    fins = [dict(mesh, n=-mesh["n"]) for mesh in parts if mesh["material"] in (23, 24, 25)]

    def fin_surface(_, points, normals):
        x, y, z = points.mean(1).T
        return (abs(x)<.9)&(z>20.4)&(y>3.25)

    if not append_decal(decals, fins, image, uv, fin_surface):
        raise ValueError(f"{A350}: no fin decal faces")

    textures = {}
    for index, (image, _) in enumerate(decals):
        path = folder/f"artwork-{index}.png"
        png(path, image)
        textures[index] = path.read_bytes()
    source = SimpleNamespace(doc=dict(
        materials=[dict(alphaMode="BLEND", pbrMetallicRoughness=dict(
            baseColorTexture={"index": index}, metallicFactor=0, roughnessFactor=.48)) for index in textures],
        textures=[dict(source=index, sampler=0) for index in textures],
        images=[dict(mimeType="image/png") for _ in textures],
        samplers=[dict(wrapS=33071, wrapT=33071)],
    ))
    package = folder/"decals.usdz"
    write_package(source, [mesh for _, group in decals for mesh in group], package, texture_overrides=textures)
    shutil.copyfile(package, output/package.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="Default: repaint all four")
    args = parser.parse_args()
    if unknown := set(args.airframes)-PROFILES.keys():
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")
    images = {airframe: read_png((REFERENCES/f"{p.reference}.png").read_bytes(), 4)
              for airframe, p in PROFILES.items()}
    title = wordmark()
    labels = (lettering("Switzerland", True), lettering("Member of"), lettering("LUFTHANSA GROUP", True))
    for airframe in args.airframes or PROFILES:
        with tempfile.TemporaryDirectory(prefix="aerotrack-edelweiss-") as temporary:
            folder = Path(temporary)
            package = RUNTIME/f"{airframe}.usdz"
            stage = folder/f"{airframe}.usda"
            subprocess.run(["usdcat", str(package), "-o", str(stage)], check=True)
            text = stage.read_text()
            parts = [mesh for _, mesh in meshes(text)]
            design = Paint(airframe, images[airframe], parts, title, labels)
            output = RUNTIME/"Liveries"/airframe/LIVERY
            output.mkdir(parents=True, exist_ok=True)
            if airframe == A350:
                recipe = {}
                write_a350_decals(design, parts, folder, output)
            else:
                with zipfile.ZipFile(package) as archive:
                    recipe = write_textures(design, parts, archive, text, output)
            (output/"materials.json").write_text(json.dumps(recipe, indent=2)+"\n")
            print(f"{airframe}: wrote Edelweiss paint", flush=True)


if __name__ == "__main__":
    main()
