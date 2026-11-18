#!/usr/bin/env python3
"""Fit the Turkish Airlines and Turkish Cargo references to the bundled aircraft."""

import argparse
from dataclasses import dataclass
from pathlib import Path
import subprocess
import tempfile

import numpy as np

from paint_a320 import read_png
from paint_austrian import decal_mesh, fin_mapping
from paint_condor import mark, side_marks
from paint_discover import rgba
from paint_ita import append_decal, projection, resize
from paint_sunexpress import turkish_flag, write_decals
from prepare_a319 import sample
from prepare_a380 import ROOT, RUNTIME
from prepare_e190 import shell_components
from prepare_profile_paint_uvs import meshes


ARTWORK = ROOT / "Scripts/Artwork/turkish-airlines"
ALLIANCE = ROOT / "Scripts/Artwork/lufthansa-city/alliance.png"
RED = (217, 14, 28)
BLUE = (17, 53, 108)
WHITE = (253, 250, 250)
INWARD_FIN_SLOTS = {"A350-900": (23, 24, 25), "B737-MAX-8": (19,)}


@dataclass(frozen=True)
class Wingtip:
    parts: tuple[int, ...]
    span: float
    floor: float
    emblem: float


@dataclass(frozen=True)
class Profile:
    # Fractions along the fuselage from the nose, measured in the reference.
    title_start: float
    title_width: float
    flag_gap: float
    title_y: float
    crown: float
    half_width: float
    tail_drop: float
    wingtip: Wingtip | None = None
    cargo: bool = False
    title_aspect: float = 1.0
    body_face_floor: float = .43


A330_TIP = Wingtip((0,), 29.42, 1.74, .44)
PROFILES = {
    "A319-100": Profile(.166, .348, .046, 1.34, 2.15, 2.22, .45, Wingtip((0,), 16.77, .05, .24)),
    "A320-200": Profile(.153, .331, .037, 1.42, 2.00, 2.10, .45, Wingtip((27,), 16.44, .01, .22),
                        title_aspect=.85, body_face_floor=.25),
    "A321": Profile(.135, .273, .033, 1.42, 2.20, 2.24, .45, Wingtip((15,), 18.06, .24, .23)),
    "A321neo": Profile(.141, .269, .035, 1.44, 2.18, 2.25, .48, Wingtip((17, 20), 17.91, .61, .47)),
    "A330-200": Profile(.149, .272, .044, 1.74, 2.95, 3.04, .62, A330_TIP),
    "A330-200F": Profile(.148, .239, .046, 1.49, 2.95, 3.04, .60, A330_TIP, cargo=True),
    "A330-300": Profile(.132, .256, .041, 1.70, 2.95, 3.04, .62, A330_TIP),
    "A350-900": Profile(.138, .234, .050, 3.28, 4.83, 3.20, .62, Wingtip((7,), 29.62, 5.29, .60)),
    "B737-800": Profile(.166, .260, .045, 1.18, 1.94, 1.99, .49, Wingtip((0,), 16.92, .57, .51)),
    "B737-900": Profile(.145, .242, .028, 1.17, 1.99, 2.04, .52, Wingtip((3,), 16.03, .55, .51)),
    "B737-MAX-8": Profile(.158, .254, .049, 1.14, 2.08, 2.11, .52,
                          Wingtip((12, 13, 20), 16.55, -.24, .49)),
    "B737-MAX-9": Profile(.145, .242, .076, 1.24, 2.05, 2.12, .52, Wingtip((8,), 16.06, -.25, .49)),
    "B777-300ER": Profile(.116, .226, .030, 1.40, 3.26, 3.45, .68),
    "B777F": Profile(.149, .223, .027, 1.54, 3.22, 3.45, .68, cargo=True),
    "B787-9": Profile(.139, .190, .032, 1.47, 3.14, 3.14, .74),
}


def trim_alpha(alpha):
    rows, columns = np.nonzero(alpha)
    return alpha[rows.min():rows.max() + 1, columns.min():columns.max() + 1]


def artwork():
    def raster(filename):
        return read_png(subprocess.check_output(
            ["rsvg-convert", "-w", "1600", str(ARTWORK / filename)],
        ), 4)

    passenger = raster("turkish-airlines.svg")
    cargo = raster("turkish-cargo.svg")
    title = trim_alpha(passenger[:, passenger.shape[0] + 8:, 3])
    # The source Cargo lockup stacks the same two words carried in one line
    # on the aircraft. Join their alpha masks at the matching cap height.
    words = cargo[:, cargo.shape[0] + 10:, 3]
    gaps = np.flatnonzero(~words.any(1))
    middle = gaps[np.argmin(abs(gaps - len(words) / 2))]
    first, second = trim_alpha(words[:middle]), trim_alpha(words[middle:])
    cargo_title = np.zeros((max(len(first), len(second)), first.shape[1] + second.shape[1] + 60), dtype=np.uint8)
    cargo_title[-len(first):, :first.shape[1]] = first
    cargo_title[-len(second):, -second.shape[1]:] = second
    badge = passenger[:, :passenger.shape[0]]
    whiteness = np.clip((badge[..., 1].astype(float) - 12) / 240, 0, 1)
    emblem = np.rint(whiteness * badge[..., 3]).astype(np.uint8)
    # The same projection runs nose to tail on both sides, with the bird
    # facing the nose as on the reference fins.
    alliance = read_png(ALLIANCE.read_bytes(), 4)[..., 3]
    alliance = rgba(trim_alpha(alliance[:round(len(alliance) * .78)]), (89, 92, 96))
    return rgba(title, BLUE), rgba(cargo_title, BLUE), emblem[:, ::-1].copy(), turkish_flag(), alliance


def fuselage_marks(decals, parts, profile, nose, length, art, *, alliance_badge):
    passenger, cargo, _, flag, alliance = art
    title = cargo if profile.cargo else passenger
    if profile.title_aspect != 1.0:
        title = resize(title, title.shape[1], round(title.shape[0] * profile.title_aspect))
    title_center = nose + (profile.title_start + profile.title_width / 2) * length
    flag_center = nose + (profile.title_start + profile.title_width + profile.flag_gap) * length
    widebody = profile.half_width > 2.8
    marks = [mark(title_center, profile.title_y, profile.title_width * length, title),
             mark(flag_center, profile.title_y, .76 if widebody else .50, flag)]
    if alliance_badge:
        station, width = (4.39, .53) if widebody else (3.77, .41)
        marks.append(mark(nose + station, profile.title_y - (.89 if widebody else .73), width, alliance))

    def skin(_, points, __, side):
        x = points[..., 0]
        return (side * x.mean(1) > profile.half_width * profile.body_face_floor) & (abs(x).max(1) < profile.half_width + .10)

    side_marks(decals, parts, marks, skin)


def tail_shells(parts, length, minimum_z):
    for mesh in parts:
        points = mesh["p"]
        if points[:, 2].max() < minimum_z:
            continue
        excluded = np.zeros(len(points), dtype=bool)
        if abs(points[:, 0]).max() > 2.5:
            for component in shell_components(mesh):
                shell = points[component]
                lateral = shell[:, 0]
                # Exclude complete stabilizers and elevators, including
                # their roots where they intersect the tail paint.
                if (shell[:, 2].min() > length * .21 and np.ptp(lateral) > 1.25
                        and (lateral.min() > .15 or lateral.max() < -.15)
                        and abs(lateral).max() > 2.5):
                    excluded[component] = True
        faces = mesh["f"]
        use = (points[faces, 2].max(1) > minimum_z) & ~excluded[faces].any(1)
        if use.any():
            yield dict(mesh, f=faces[use])


def fit_badge(chords, center_y, diameter):
    heights, leading, trailing = chords
    # Fit the round logo inside the swept fin, allowing for the narrower
    # chord above its center and a margin at the rudder and leading edge.
    for radius in np.linspace(diameter / 2, diameter / 4, 36):
        ys = center_y + radius * np.linspace(-1, 1, 101)
        half_width = np.sqrt(np.maximum(radius**2 - (ys - center_y)**2, 0))
        left = (np.interp(ys, heights, leading) + half_width).max()
        right = (np.interp(ys, heights, trailing) - half_width).min()
        if right - left > .12:
            return (left + right) / 2, radius
    raise ValueError("The tail badge does not fit the fin")


def painted_panel(z, y, alpha, badge, center_z, center_y, radius):
    u = .5 + (z - center_z) / (radius * 2)
    v = .5 - (y - center_y) / (radius * 2)
    logo = sample(badge, u.ravel(), v.ravel()).reshape(z.shape)
    color = np.rint(np.array(RED) + (np.array(WHITE) - RED) * logo[..., None]).astype(np.uint8)
    return np.dstack((color, alpha))


def tail_paint(decals, parts, profile, nose, tail, fin_top, badge, inward_slots):
    length = tail - nose
    height = fin_top - profile.crown
    chords = fin_mapping(parts, profile.crown + .12, fin_top, length)
    center_y = profile.crown + height * .37
    center_z, radius = fit_badge(chords, center_y, height * .67)
    root = chords[1][0] - .38
    bounds = (root - .55, -fin_top - .16, tail + .20, -profile.crown + profile.tail_drop + .20)
    left, top, right, bottom = bounds
    z, y = np.meshgrid(np.linspace(left, right, 1152), np.linspace(-top, -bottom, 640))
    fraction = np.clip((z - root) / (tail - root), 0, 1)
    # Follow the dorsal fillet down onto the upper tailcone, as in the photos.
    paintline = profile.crown - profile.tail_drop * fraction**1.25
    distance = np.minimum(z - root + .53 * (y - profile.crown), y - paintline)
    alpha = np.rint(np.clip(.5 + distance * 49, 0, 1) * 255).astype(np.uint8)
    panel = painted_panel(z, y, alpha, badge, center_z, center_y, radius)

    def uv(points):
        return projection(points[..., [2, 1]] * [1, -1], bounds)

    def skin(_, points, __):
        x = points[..., 0]
        return (abs(x).max(1) < profile.half_width) & (points[..., 1].max(1) > profile.crown - profile.tail_drop)

    # These donor fins store inward normals. Reverse them on the decal faces
    # so the paint sits on the exterior surface.
    shells = [dict(mesh, n=-mesh["n"]) if mesh["material"] in inward_slots else mesh
              for mesh in tail_shells(parts, length, left)]
    if not append_decal(decals, shells, panel, uv, skin):
        raise ValueError("No exterior tail paint faces")


def wingtip_paint(decals, parts, tip, badge):
    points, normals = [], []
    for mesh in parts:
        if int(mesh["name"].removeprefix("Part")) not in tip.parts:
            continue
        xyz = mesh["p"][mesh["f"]]
        x, y, _ = xyz.mean(1).T
        visible = (abs(x) > tip.span) & (y > tip.floor)
        points.extend(xyz[visible])
        normals.extend(mesh["n"][mesh["f"][visible]])
    if not points:
        raise ValueError("No exterior wingtip paint faces")
    points, normals = np.asarray(points), np.asarray(normals)
    left, right = points[..., 2].min() - .02, points[..., 2].max() + .02
    bottom, top = points[..., 1].min() - .02, points[..., 1].max() + .02
    z, y = np.meshgrid(np.linspace(left, right, 320), np.linspace(top, bottom, 320))
    center_y = bottom + .62 * (top - bottom)
    # Center the small mark on the local winglet chord, above the root bend.
    band = points.reshape(-1, 3)
    local = band[abs(band[:, 1] - center_y) < max(.16, tip.emblem * .65)]
    center_z = np.median((local if len(local) else band)[:, 2])
    panel = painted_panel(z, y, np.full(z.shape, 255, dtype=np.uint8), badge,
                          center_z, center_y, tip.emblem / 2)
    uv = projection(points[..., [2, 1]].reshape(-1, 2) * [1, -1], (left, -top, right, -bottom))
    decals.append((panel, [decal_mesh(points, normals, uv, len(decals))]))


def paint(airframe, profile, art):
    livery = "turkish-cargo" if profile.cargo else "turkish-airlines"
    output = RUNTIME / "Liveries" / airframe / livery
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="aerotrack-thy-") as workdir:
        folder = Path(workdir)
        source = RUNTIME / f"{airframe}.usdz"
        usd = folder / "base.usda"
        subprocess.run(["usdcat", str(source), "-o", str(usd)], check=True)
        parts = [mesh for _, mesh in meshes(usd.read_text())]
        points = np.concatenate([mesh["p"] for mesh in parts])
        nose, tail = points[:, 2].min(), points[:, 2].max()
        decals = []
        fuselage_marks(decals, parts, profile, nose, tail - nose, art, alliance_badge=airframe != "B777F")
        tail_paint(decals, parts, profile, nose, tail, points[:, 1].max(), art[2], INWARD_FIN_SLOTS.get(airframe, ()))
        if profile.wingtip is not None:
            wingtip_paint(decals, parts, profile.wingtip, art[2])
        write_decals(decals, folder, output)
    (output / "materials.json").write_text("{}\n")
    print(f"{airframe}: wrote {livery}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="Default: all 15 reference airframes")
    arguments = parser.parse_args()
    if unknown := set(arguments.airframes) - PROFILES.keys():
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")
    art = artwork()
    for airframe in arguments.airframes or PROFILES:
        paint(airframe, PROFILES[airframe], art)


if __name__ == "__main__":
    main()
