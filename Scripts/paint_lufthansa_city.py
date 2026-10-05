#!/usr/bin/env python3
"""Paint three generic Lufthansa City liveries from the supplied side profiles.

See LIVERIES.md for references, artwork provenance and rebuild commands.
Only the bundled White USDZs and tracked artwork are needed.
"""

import json
from pathlib import Path
import subprocess
import tempfile
import zipfile

import numpy as np

from paint_a320 import png, read_png
from prepare_a319 import sample
from prepare_profile_paint_uvs import prepare, meshes, plane, WIDTH, PANEL_HEIGHT, horizontal_stabilizer_faces
from paint_a321neo_lufthansa import bake

ROOT = Path(__file__).resolve().parents[1]
ARTWORK = ROOT / 'Scripts/Artwork/lufthansa-city'
RUNTIME = ROOT / 'AeroTrack/Runtime'
NAVY = np.array([24., 30., 91.])
CITY_BLUE = np.array([111., 141., 183.])


def lettering(label, bold=False):
    data = subprocess.run(['magick', '-background', 'none', '-fill', 'white',
                           '-font', '/System/Library/Fonts/Supplemental/Arial Bold.ttf' if bold else '/System/Library/Fonts/HelveticaNeue.ttc',
                           '-weight', '700' if bold else '500', '-pointsize', '160',
                           f'label:{label}', '-trim', '+repage', 'PNG32:-'],
                          stdout=subprocess.PIPE, check=True).stdout
    return read_png(data, 4)[:, :, 3]


def artwork():
    result = {name: read_png((ARTWORK / f'{name}.png').read_bytes(), 4)[:, :, 3]
              for name in ('wordmark', 'crane', 'alliance')}
    result.update(city=lettering('City', True), group=lettering('LUFTHANSA GROUP', True),
                  member=lettering('Member of'))
    return result


def blend(color, mask, ink):
    color += (ink - color) * mask


def stamp(color, art, name, p, bounds, ink=NAVY, *, nose_facing=False):
    x, y, z = p.T
    left, right, bottom, top = bounds
    u = (z - left) / (right - left)
    if not nose_facing:
        u = np.where(x < 0, u, 1 - u)
    alpha = sample(art[name], u, (top - y) / (top - bottom))
    blend(color, alpha, ink)


def flags(color, p, station, elevation):
    x, y, z = p.T
    # Keep the physical order used by the reference on each side.
    horizontal = np.where(x < 0, z - station, station + 1.1 - z)
    valid = (y > elevation) & (y < elevation + .29)
    german = valid & (horizontal >= 0) & (horizontal < .5)
    for bottom, top, ink in ((0, .097, (250, 197, 30)), (.097, .194, (207, 35, 43)),
                             (.194, .29, (20, 20, 23))):
        color[german & (y >= elevation + bottom) & (y < elevation + top)] = ink
    eu = valid & (horizontal > .62) & (horizontal < 1.12)
    color[eu] = (28, 48, 121)
    for angle in np.arange(12) * np.pi / 6:
        distance = (horizontal - .87 - .105 * np.cos(angle)) ** 2 + (y - elevation - .145 - .105 * np.sin(angle)) ** 2
        color[eu & (distance < .014 ** 2)] = (255, 209, 35)


SPECS = {
    'A319': dict(title=(-10.8, -2.65, .86, 1.76), type=(-10.8, -8.95, -.39, -.20),
                 crane=(-14.3, -13.7, -.55, .05), alliance=(-13.1, -12.68, .35, .85),
                 tail=(12.40, 15.30, 3.25, 6.15), edge=8.0, slope=1.02,
                 flag=(6.0, -.30), group=(5.7, 8.65, 1.15, 1.43), member=(5.7, 6.8, 1.49, 1.65)),
    'A320neo': dict(title=(-12.9, -3.95, .96, 1.84), type=(-12.9, -11.0, -.27, -.08),
                    crane=(-16.1, -15.48, -.66, -.04), alliance=(-15.04, -14.58, .49, .96),
                    tail=(14.05, 17.10, 2.80, 5.85), edge=8.5, slope=.90,
                    flag=(7.4, -.24), group=(6.9, 9.75, 1.19, 1.46), member=(6.9, 8.0, 1.52, 1.68)),
    'A220-300': dict(title=(-13.05, -5.18, 1.13, 1.91), type=(-13.05, -11.35, -.02, .15),
                    crane=(-16.82, -16.23, -.47, .12), alliance=(-15.66, -15.2, .55, 1.01),
                    # Center the ring within the swept fin, clear of the trailing edge.
                    tail=(14.705, 17.555, 3.625, 6.475), edge=10.48, slope=.94,
                    flag=(8.25, -.06)),
}


def paint(airframe, p, base, art, *, doors=False):
    spec = SPECS[airframe]
    color = base[:, :3].astype(float)
    x, y, z = p.T
    fin = (y > 2.05) & (z > 9) & (abs(x) < 2.2)
    if airframe == 'A220-300':
        fin |= (y > 1.6) & (z > 16) & (abs(x) < 2.2)
    band = (abs(x) < 2.2) & (z > spec['edge'] + spec['slope'] * y) & (z < (17.5 if airframe == 'A220-300' else 15.0) + .27 * y)
    # Keep glazing, hinges and seams legible when the band crosses them.
    shade = np.clip(color.mean(1, keepdims=True) / 248, .25, 1.03)
    blend(color, (band | fin)[:, None], NAVY * shade)
    stamp(color, art, 'crane', p, spec['tail'], np.array([250., 250., 250.]), nose_facing=True)
    if not doors:
        side = abs(x) > .65
        indices = np.flatnonzero(side)
        c, q = color[side].copy(), p[side]
        left, right, bottom, top = spec['title']
        # The reference's Lufthansa/City title is roughly 69% / 31% wide.
        split = left + (right - left) * .69
        for side_sign in (-1, 1):
            use = q[:, 0] * side_sign > 0
            portion, points = c[use].copy(), q[use]
            if side_sign < 0:
                word, city = (left, split - .12, bottom, top), (split, right, bottom - .14, top)
            else:
                word, city = (right - (split - left) + .12, right, bottom, top), (left, right - (split - left), bottom - .14, top)
            stamp(portion, art, 'wordmark', points, word)
            stamp(portion, art, 'city', points, city, CITY_BLUE)
            c[use] = portion
        stamp(c, art, 'type', q, spec['type'])
        stamp(c, art, 'crane', q, spec['crane'], nose_facing=True)
        stamp(c, art, 'alliance', q, spec['alliance'], np.array([66., 69., 72.]))
        flags(c, q, *spec['flag'])
        if 'group' in spec:
            stamp(c, art, 'group', q, spec['group'], np.array([107., 119., 123.]))
            stamp(c, art, 'member', q, spec['member'], np.array([107., 119., 123.]))
        color[indices] = c
    # Reserved winglet panel in the full-height profile UV layout.
    if airframe != 'A319':
        stamp(color, art, 'crane', p, (-19.7, -19.1, 5.25, 5.85), nose_facing=True)
    return np.c_[np.rint(np.clip(color, 0, 255)).astype(np.uint8), base[:, 3:]]


def main():
    for airframe in SPECS:
        output = RUNTIME / 'Liveries' / airframe / 'lufthansa-city'
        output.mkdir(parents=True, exist_ok=True)
        package = RUNTIME / f'{airframe}.usdz'
        if airframe != 'A319':
            prepare(package, airframe)
        art = artwork()
        art['type'] = lettering('Airbus ' + {'A319': 'A319-100', 'A320neo': 'A320neo', 'A220-300': 'A220-300'}[airframe], True)
        with tempfile.TemporaryDirectory(prefix='aerotrack-city-paint-') as temporary:
            folder = Path(temporary)
            ascii_path = folder / 'aircraft.usda'
            subprocess.run(['usdcat', str(package), '-o', str(ascii_path)], check=True)
            text = ascii_path.read_text()
            with zipfile.ZipFile(package) as archive:
                if airframe == 'A319':
                    base = read_png(archive.read('0/texture-0.png'), 4).copy()
                    # Remove source-aircraft identifiers and duplicate type
                    # labels from the White atlas before adding our lettering.
                    for left, top, right, bottom in (
                        (100, 1462, 150, 1502), (103, 1990, 149, 2031),
                        (492, 1730, 546, 1771), (493, 1791, 550, 1838),
                        (1798, 1494, 1882, 1531), (1797, 970, 1882, 1007),
                        (1540, 1018, 1727, 1043), (1540, 1540, 1727, 1570),
                        (550, 1085, 683, 1115), (550, 1611, 683, 1641),
                        (200, 600, 244, 623), (200, 758, 244, 786),
                        (1490, 708, 1534, 730), (1635, 620, 1720, 700),
                        (1760, 570, 1850, 658),
                    ):
                        base[top:bottom, left:right, :3] = (235, 235, 235)
                    wing = base[255:405, 1370:1670, :3]
                    wing[wing.mean(axis=2) < 160] = (209, 209, 209)
                    recipe = {}
                    for material, filename in ((0, 'basecolor.png'), (1, 'rear-doors-basecolor.png')):
                        parts = [m for _, m in meshes(text) if m['material'] == material]
                        # The shared parser returns USD's bottom-origin V.
                        for mesh in parts:
                            mesh['uv'][:, 1] = 1 - mesh['uv'][:, 1]
                            # Preserve the White stabilizer/elevator islands,
                            # including roots that overlap the fuselage band.
                            mesh['f'] = mesh['f'][~horizontal_stabilizer_faces(mesh)]
                        painter = lambda _, p, b, a: paint(airframe, p, b, a, doors=material == 1)
                        png(output / filename, bake(0, base, parts, art, paint=painter))
                        recipe[f'M{material}'] = {'baseColor': filename}
                else:
                    if airframe == 'A220-300':
                        base = read_png(archive.read('0/texture-0.png'), 3)
                        slots = ['M1', 'M6']
                    else:
                        base = np.full((PANEL_HEIGHT * 2, WIDTH, 3), 255, dtype=np.uint8)
                        slots = [f'M{i}' for i in range(66, 78)]
                    panels = []
                    for index, side in enumerate((-1, 1)):
                        pixels = base[index * PANEL_HEIGHT:(index + 1) * PANEL_HEIGHT]
                        panels.append(paint(airframe, plane(side), pixels.reshape(-1, 3), art).reshape(PANEL_HEIGHT, WIDTH, 3))
                    png(output / 'basecolor.png', np.concatenate(panels))
                    recipe = {slot: {'baseColor': 'basecolor.png'} for slot in slots}
            (output / 'materials.json').write_text(json.dumps(recipe, indent=2) + '\n')
        print(f'{airframe}: {output.relative_to(ROOT)}')


if __name__ == '__main__':
    main()
