#!/usr/bin/env python3
"""Paint the supplied Discover Airlines profiles onto the bundled Airbus models."""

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
from paint_brussels import flag_images
from paint_ita import append_decal, projection, resize
from paint_lufthansa_city import lettering
from prepare_a319 import sample
from prepare_a380 import ROOT, RUNTIME, write_package
from prepare_e190 import shell_components
from prepare_profile_paint_uvs import meshes


REFERENCES = ROOT / "AssetSources/Airlines/Discover"
LIVERY = "discover"
WIDEBODY = "A330-300"
GRAY = (98, 114, 123)
YELLOW = (255, 202, 15)


@dataclass(frozen=True)
class Profile:
    # Crown, glazing, and belly positions in the side view and runtime mesh.
    reference_y: tuple[int, int, int]
    model_y: tuple[float, float, float]
    half_width: float
    title: tuple[int, int, int, int]
    dot: tuple[int, int, int, int]
    flags: tuple[int, int, int, int]
    group: tuple[int, int, int, int]
    # Front and rear paint edges on the reference belly.
    tail_at_belly: tuple[int, int]
    bands: tuple[tuple[int, tuple[int, int, int]], ...]


PROFILES = {
    "A320-200": Profile(
        (201, 250, 342), (1.98, .72, -2.02), 2.32,
        (204, 214, 509, 273), (510, 256, 526, 273), (855, 226, 893, 239),
        (804, 263, 924, 287), (905, 1122),
        ((201, (24, 74, 132)), (222, (42, 90, 150)), (247, (13, 63, 120)), (263, (4, 39, 88)))),
    WIDEBODY: Profile(
        (283, 350, 474), (2.92, .78, -2.91), 3.08,
        (242, 299, 674, 382), (669, 360, 691, 382), (1514, 322, 1553, 334),
        (1462, 363, 1623, 392), (1605, 1931),
        ((283, (24, 74, 132)), (301, (75, 112, 173)), (337, (8, 63, 120)), (365, (3, 37, 82)))),
}


def trace_title():
    # Trace the reference letters through the parts obscured by the glazing
    # and exit doors. The title has a separate yellow punctuation mark.
    d = ("M 44,0 H 61 V 80 H 44 V 75 C 38,80 33,82 24,82 "
         "C 9,82 0,69 0,51 C 0,33 10,21 25,21 C 34,21 39,23 44,28 Z "
         "M 17,51 C 17,60 22,66 30,66 C 39,66 44,60 44,51 "
         "C 44,42 39,36 30,36 C 22,36 17,42 17,51 Z")
    s = ("M 53,18 H 36 C 35,13 31,12 27,12 C 21,12 18,14 18,17 "
         "C 18,21 25,22 33,24 C 47,26 55,31 55,42 C 55,54 45,62 27,62 "
         "C 10,62 1,54 0,43 H 17 C 19,48 22,49 29,49 C 35,49 38,47 38,44 "
         "C 38,40 31,39 23,37 C 10,35 2,30 2,19 C 2,7 12,0 27,0 C 42,0 52,6 53,18 Z")
    c = ("M 57,23 H 40 C 38,17 35,15 28,15 C 20,15 17,22 17,31 "
         "C 17,40 21,47 28,47 C 35,47 39,44 40,39 H 57 "
         "C 55,52 44,62 28,62 C 10,62 0,50 0,31 C 0,12 11,0 28,0 C 45,0 55,9 57,23 Z")
    o = ("M 30,0 C 49,0 60,12 60,31 C 60,50 49,62 30,62 C 11,62 0,50 0,31 "
         "C 0,12 11,0 30,0 Z M 30,15 C 22,15 17,21 17,31 C 17,41 22,47 30,47 "
         "C 38,47 43,41 43,31 C 43,21 38,15 30,15 Z")
    e = ("M 29,0 C 47,0 58,13 58,31 V 36 H 17 C 19,44 23,48 31,48 "
         "C 39,48 42,45 44,41 H 57 C 54,54 44,62 30,62 C 12,62 0,50 0,31 "
         "C 0,13 11,0 29,0 Z M 17,25 H 41 C 40,18 36,13 29,13 C 22,13 19,18 17,25 Z")
    r = "M 0,2 H 16 V 9 C 21,3 27,0 36,0 V 17 C 23,15 17,21 17,33 V 60 H 0 Z"
    glyphs = [
        (0, 0, d), (69, 22, "M 0,0 H 17 V 58 H 0 Z"), (91, 20, s), (149, 20, c),
        (210, 20, o), (270, 20, "M 0,2 H 18 L 31,42 L 44,2 H 63 L 41,60 H 22 Z"),
        (332, 20, e), (394, 20, r),
    ]
    draw = "scale 4,4 fill white fill-rule evenodd " + " ".join(
        f"push graphic-context translate {x},{y} path '{path}' pop graphic-context"
        for x, y, path in glyphs)
    data = subprocess.check_output(["magick", "-size", "1724x332", "xc:black", "-draw", draw, "PNG24:-"])
    return read_png(data, 3)[:, :, 0]


def longest_run(row):
    indices = np.flatnonzero(row)
    return max(np.split(indices, np.flatnonzero(np.diff(indices)>5)+1), key=len)


class Paint:
    def __init__(self, airframe, image, parts, title):
        self.airframe = airframe
        self.profile = p = PROFILES[airframe]
        self.title = title
        points = np.concatenate([mesh["p"][mesh["f"].ravel()] for mesh in parts])
        self.nose, self.tail = float(points[:, 2].min()), float(points[:, 2].max())
        self.length = self.tail-self.nose
        self.fin_top = float(points[:, 1].max())
        self.fin_root = p.model_y[0]+.07
        self.fin_y, self.fin_left, self.fin_right = fin_mapping(parts, self.fin_root, self.fin_top, self.length)

        roof = p.reference_y[0]
        opaque = image[..., 3]>160
        end = np.flatnonzero(opaque.any(0))[-1]+1
        self.scale = end/self.length
        reference = image[:roof+1, round(end*.74):end]
        r, g, b, a = reference.astype(int).transpose(2, 0, 1)
        colored = (((b-r>33)&(b>73)) | ((r>185)&(g>135)&(b<133))) & (a>185)
        limits = []
        for y, row in enumerate(colored):
            run = longest_run(row)
            if len(run)>8:
                limits.append((y, run[0], run[-1]))
        self.ref_y, self.ref_left, self.ref_right = np.asarray(limits).T
        # Filter a few pixels of the illustrator's rudder seams. Retain the
        # blue bands, the circle, and the yellow cap from the supplied art.
        height, width = reference.shape[:2]
        filtered = subprocess.check_output([
            "magick", "-size", f"{width}x{height}", "-depth", "8", "rgba:-", "-alpha", "off",
            "-statistic", "Median", "5x5", "PNG24:-",
        ], input=reference.tobytes())
        self.fin_art = read_png(filtered, 3)
        self.root_front = (self.fin_left[0]-self.nose)*self.scale
        self.root_rear = (self.fin_right[0]-self.nose)*self.scale

    def profile_xy(self, y, z):
        p = self.profile
        return (z-self.nose)*self.scale, np.interp(y, p.model_y[::-1], p.reference_y[::-1])

    def fin_color(self, y, z):
        roof = self.profile.reference_y[0]
        sy = np.clip((self.fin_top-y)/(self.fin_top-self.fin_root), 0, 1)*roof
        left = np.interp(y, self.fin_y, self.fin_left)
        right = np.interp(y, self.fin_y, self.fin_right)
        fraction = np.clip((z-left)/np.maximum(right-left, .03), 0, 1)
        # Inset the sample slightly to stay inside the reference silhouette.
        lo = np.interp(sy, self.ref_y, self.ref_left)
        hi = np.interp(sy, self.ref_y, self.ref_right)
        sx = lo+2+fraction*np.maximum(hi-lo-4, 0)
        return self.fin_art[np.rint(sy).astype(int), np.rint(sx).astype(int)]

    def skin(self, _, positions, base, __):
        p = self.profile
        x, y, z = positions.T
        sx, sy = self.profile_xy(y, z)
        color = base.astype(float)
        brightness = color.mean(1)
        paintable = np.clip((brightness-75)/113, 0, 1)
        shade = np.clip(brightness/237, .50, 1.06)
        shell = (abs(x)<p.half_width)&(y>p.model_y[-1]-.20)
        fin = shell & (z>self.length*.235) & (abs(x)<1.25) & (y>=self.fin_root)
        color[fin] = self.fin_color(y[fin], z[fin])*shade[fin, None]

        # Carry a straight diagonal from the runtime fin to the point traced
        # on the belly. This avoids a kink at the differently shaped root.
        roof, _, belly = p.reference_y
        factor = np.clip((sy-roof)/(belly-roof), 0, 1)
        forward = np.interp(factor, (0, 1), (self.root_front, p.tail_at_belly[0]))
        trailing = np.interp(factor, (0, 1), (self.root_rear, p.tail_at_belly[1]))
        distance = np.minimum(sx-forward, trailing-sx)/self.scale
        blend = np.clip(.5+distance*35, 0, 1)*paintable*(shell&~fin)
        rows, ink = zip(*p.bands)
        tint = np.column_stack([np.interp(sy, rows, channel) for channel in np.asarray(ink).T])
        color += (tint*shade[:, None]-color)*blend[:, None]

        left, top, right, bottom = p.title
        chosen = np.flatnonzero(shell&(abs(x)>.53)&(sx>=left)&(sx<=right)&(sy>=top)&(sy<=bottom))
        u = (sx[chosen]-left)/(right-left)
        v = (sy[chosen]-top)/(bottom-top)
        u = np.where(x[chosen]>0, 1-u, u)
        alpha = sample(self.title, u, v).ravel()*paintable[chosen]
        blue = np.column_stack([np.interp(v, [0, .41, 1], shades) for shades in (
            (49, 89, 24), (121, 145, 109), (179, 194, 158),
        )])
        color[chosen] += (blue-color[chosen])*alpha[:, None]

        left, top, right, bottom = p.dot
        # The dot is punctuation and follows the word on both physical sides.
        title_left, _, title_right, _ = p.title
        dot_x = np.where(x>0, title_left+title_right-sx, sx)
        dx = (dot_x-(left+right)/2)/((right-left)/2)
        dy = (sy-(top+bottom)/2)/((bottom-top)/2)
        dot = np.clip((1-np.hypot(dx, dy))*7+.5, 0, 1)
        color += (YELLOW-color)*(dot*shell*(abs(x)>.53)*paintable)[:, None]
        return np.rint(color).clip(0, 255).astype(np.uint8)


def rgb_atlas(data, airframe):
    if airframe == WIDEBODY:
        # More texels across the diagonal and the lettering on the shared atlas.
        data = subprocess.check_output(["magick", "png:-", "-resize", "2048x2048!", "PNG24:-"], input=data)
    return read_png(data, 3)


def exterior_meshes(parts, airframe):
    if airframe != WIDEBODY:
        return [mesh for mesh in parts if mesh["name"] in ("Part0", "Part10")]
    shell = next(mesh for mesh in parts if mesh["material"] == 0)
    # The widebody has its two horizontal stabilizers in the single paint
    # mesh. Classify their complete shells to keep the inboard roots white.
    stabilizers = np.zeros(len(shell["p"]), dtype=bool)
    for indices in shell_components(shell):
        vertices = shell["p"][indices]
        if len(indices)>8 and vertices[:, 2].min()>22 and np.ptp(vertices[:, 0])>4.5:
            stabilizers[indices] = True
    return [dict(shell, f=shell["f"][~stabilizers[shell["f"]].all(1)])]


def rgba(alpha, color):
    return np.dstack((np.broadcast_to(color, alpha.shape+(3,)), alpha)).astype(np.uint8)


def flags():
    _, eu = flag_images()
    german = np.repeat(np.array([(21, 21, 24), (222, 25, 26), (255, 201, 36)], dtype=np.uint8), 12, axis=0)
    german = np.repeat(german[:, None], 54, axis=1)
    pixels = np.zeros((36, 120, 4), dtype=np.uint8)
    pixels[:, :54, :3] = german
    pixels[:, 66:, :3] = eu
    pixels[:, :54, 3] = pixels[:, 66:, 3] = 255
    return pixels


def write_decals(design, exterior, folder, output):
    p = design.profile
    member = rgba(lettering("Member of"), GRAY)
    group = rgba(lettering("LUFTHANSA GROUP", True), GRAY)
    left, top, right, bottom = p.group
    marks = [
        (p.flags, flags(), False),
        ((left, top, left+(right-left)*.35, top+(bottom-top)*.35), member, True),
        ((left, top+(bottom-top)*.48, right, bottom), group, True),
    ]
    left = min(box[0] for box, _, _ in marks)-3
    top = min(box[1] for box, _, _ in marks)-3
    right = max(box[2] for box, _, _ in marks)+3
    bottom = max(box[3] for box, _, _ in marks)+3
    bounds = left, top, right, bottom
    scale = 4
    width, height = round((right-left)*scale), round((bottom-top)*scale)
    decals = []
    for side in (-1, 1):
        panel = np.zeros((height, width, 4), dtype=np.uint8)
        for (x0, y0, x1, y1), image, text in marks:
            x0, x1 = round((x0-left)*scale), round((x1-left)*scale)
            y0, y1 = round((y0-top)*scale), round((y1-top)*scale)
            mark = resize(image, x1-x0, y1-y0)
            if side>0 and text:
                mark = mark[:, ::-1]
            panel[y0:y1, x0:x1] = mark

        def uv(points):
            _, y, z = points.transpose(2, 0, 1)
            return projection(np.stack(design.profile_xy(y, z), axis=-1), bounds)

        def surface(_, points, normals):
            x = points[:, :, 0].mean(1)
            return (x*side>.55)&(abs(x)<p.half_width)&(normals[:, :, 0].mean(1)*side>.24)

        if not append_decal(decals, exterior, panel, uv, surface):
            raise ValueError(f"{design.airframe}: no airline marking decal faces on side {side}")

    textures = {}
    for index, (image, _) in enumerate(decals):
        file = folder/f"artwork-{index}.png"
        png(file, image)
        textures[index] = file.read_bytes()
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
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="Default: repaint both airframes")
    args = parser.parse_args()
    if unknown := set(args.airframes)-PROFILES.keys():
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")
    title = trace_title()
    for airframe in args.airframes or PROFILES:
        with tempfile.TemporaryDirectory(prefix="aerotrack-discover-") as temporary:
            folder = Path(temporary)
            package = RUNTIME/f"{airframe}.usdz"
            usd = folder/f"{airframe}.usda"
            subprocess.run(["usdcat", str(package), "-o", str(usd)], check=True)
            parts = [mesh for _, mesh in meshes(usd.read_text())]
            image = read_png((REFERENCES/f"{airframe}.png").read_bytes(), 4)
            design = Paint(airframe, image, parts, title)
            exterior = exterior_meshes(parts, airframe)
            paint_meshes = [dict(mesh, uv=mesh["uv"]*[1, -1]+[0, 1]) for mesh in exterior]
            with zipfile.ZipFile(package) as archive:
                base = rgb_atlas(archive.read("0/texture-0.png"), airframe)
            texture = bake(0, base, paint_meshes, None, paint=design.skin)
            output = RUNTIME/"Liveries"/airframe/LIVERY
            output.mkdir(parents=True, exist_ok=True)
            png(output/"paint-0.png", texture)
            write_decals(design, exterior, folder, output)
            (output/"materials.json").write_text(json.dumps({"M0": {"baseColor": "paint-0.png"}}, indent=2)+"\n")
            print(f"{airframe}: wrote Discover paint and decals", flush=True)


if __name__ == "__main__":
    main()
