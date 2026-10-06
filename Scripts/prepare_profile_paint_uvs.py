"""Add reusable, independent side-profile UVs without changing mesh triangles.

The A220 and 737 MAX 8 source UVs share parts of the two sides. The
A320neo's white paint slots use a single swatch. Keep the existing material
names and give the paint slots a full-height profile atlas.
Uses only the bundled USDZ; safe to run again on an already prepared asset.
"""

from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile

import numpy as np

from paint_a320 import png, read_png

WIDTH, PANEL_HEIGHT = 4096, 1280
HALF_LENGTH, BOTTOM, TOP = 21.0, -4.0, 9.0
B737_AIRFRAME = 'B737-MAX-8'
B737_PAINT_SLOTS = (12, 19)
B737_TOP = 10.0
MARKER = 'custom string paintUVLayout = "side-profile-v1"'
STABILIZER_MARKER = 'custom string stabilizerPaintUVLayout = "unpainted-v1"'


def array(block, name, width, dtype=float):
    match = re.search(r'\b' + re.escape(name) + r' = \[([^\]]*)\]', block)
    if match is None:
        return None
    return np.fromstring(match[1].replace('(', '').replace(')', ''), sep=',', dtype=dtype).reshape(-1, width)


def meshes(text):
    for match in re.finditer(r'    def Mesh "([^"]+)"[\s\S]*?(?=\n    def Mesh |\n}\s*$)', text):
        block = match[0]
        yield match, dict(name=match[1], material=int(re.search(r'material:binding = <[^>]+/M(\d+)>', block)[1]),
                         p=array(block, 'points', 3), n=array(block, 'normals', 3),
                         f=array(block, 'faceVertexIndices', 3, int), uv=array(block, 'primvars:st', 2))


def vectors(values):
    return ', '.join('(' + ', '.join(f'{v:.8g}' for v in row) + ')' for row in values)


def plane(side, *, top=TOP):
    z = np.linspace(-HALF_LENGTH, HALF_LENGTH, WIDTH)
    if side > 0:
        z = z[::-1]
    y = np.linspace(top, BOTTOM, PANEL_HEIGHT)
    zz, yy = np.meshgrid(z, y)
    return np.column_stack((np.full(zz.size, side * 1.9), yy.ravel(), zz.ravel()))


def profile_uv(points, side, *, top=TOP):
    _, y, z = points.T
    u = (z / HALF_LENGTH + 1) / 2
    if side > 0:
        u = 1 - u
    # USD V is bottom-origin, while the PNG's first panel is the port side.
    v = 1 - ((top - y) / (top - BOTTOM) + (side > 0)) / 2
    return np.column_stack((u, v))


def horizontal_stabilizer_faces(mesh):
    """Find the separate stabilizer/elevator shells, including their roots.

    Position welding reconnects UV and normal seams for classification only.
    A lateral cutoff alone would also paint the inboard part of these wings.
    """
    points, inverse = np.unique(np.round(mesh['p'], 4), axis=0, return_inverse=True)
    faces = inverse[mesh['f']]
    parent = np.arange(len(points))

    def root(index):
        while parent[index] != index:
            parent[index] = parent[parent[index]]
            index = parent[index]
        return index

    for face in faces:
        first = root(face[0])
        for vertex in face[1:]:
            other = root(vertex)
            if first != other:
                parent[other] = first
    components = np.array([root(index) for index in range(len(points))])
    selected = []
    for component in np.unique(components):
        part = points[components == component]
        low, high = part.min(0), part.max(0)
        if (low[2] > 11 and low[1] > .2 and high[1] < 1.8
                and (low[0] > .65 or high[0] < -.65)
                and np.ptp(part[:, 0]) > 3):
            selected.append(component)
    return np.isin(components[faces[:, 0]], selected)


def remap(block, mesh, airframe):
    # Expand triangle vertices so a centerline vertex can use either profile.
    indices = mesh['f'].ravel()
    p, n = mesh['p'][indices], mesh['n'][indices]
    sides = np.repeat(np.where(mesh['p'][mesh['f'], 0].mean(1) < 0, -1, 1), 3)
    uv = np.empty((len(p), 2))
    top = B737_TOP if airframe == B737_AIRFRAME else TOP
    for side in (-1, 1):
        mask = sides == side
        uv[mask] = profile_uv(p[mask], side, top=top)
    if airframe == B737_AIRFRAME:
        # The fuselage material also covers the wings. Keep those faces
        # on the blank swatch so aft markings stay on the fuselage.
        outer = np.abs(mesh['p'][mesh['f'], 0].mean(1)) > 2.05
        uv[np.repeat(outer, 3)] = (0.01, 0.01)
    if airframe == 'A320neo' or mesh['material'] == 6:
        # Wings, nacelles and landing gear share some of the shell's slots.
        centers = mesh['p'][mesh['f']].mean(1)
        body = (abs(centers[:, 0]) < 2.16) & (centers[:, 1] > -2.05)
        if airframe == 'A320neo':
            body &= ~horizontal_stabilizer_faces(mesh)
        tip = 17.1 if airframe == 'A320neo' else 15.2
        winglet = (abs(centers[:, 0]) > tip) & (centers[:, 1] > 0.4)
        # Reserve empty space above the nose for a winglet crane panel.
        mask = np.repeat(winglet, 3)
        virtual = p[mask].copy()
        tip_z, tip_y = (3.7, 1.6) if airframe == 'A320neo' else (5.1, 1.8)
        virtual[:, 2] = -19.4 + virtual[:, 2] - tip_z
        virtual[:, 1] = 5.55 + virtual[:, 1] - tip_y
        for side in (-1, 1):
            use = sides[mask] == side
            uv[np.flatnonzero(mask)[use]] = profile_uv(virtual[use], side)
        uv[np.repeat(~(body | winglet), 3)] = (0.01, 0.01)
    # Weld equal channels again; only the centerline and region boundaries
    # need extra vertices. Geometry stays compact and triangle counts stay fixed.
    vertices, remapped = np.unique(np.column_stack((p, n, uv)).astype(np.float32), axis=0, return_inverse=True)
    p, n, uv = vertices[:, :3], vertices[:, 3:6], vertices[:, 6:]
    for name, values in (('points', p), ('normals', n), ('primvars:st', uv)):
        replacement = vectors(values)
        pattern = r'(\b' + re.escape(name) + r' = \[)[^\]]*(\])'
        if re.search(pattern, block):
            block = re.sub(pattern, lambda m: m[1] + replacement + m[2], block)
        else:
            block = block.rsplit('}', 1)[0] + f'        texCoord2f[] primvars:st = [{replacement}] (interpolation = "vertex")\n    }}\n'
    block = re.sub(r'(faceVertexIndices = \[)[^\]]*\]',
                   lambda m: m[1] + ', '.join(map(str, remapped)) + ']', block)
    return block


def prepare(package, airframe):
    package = Path(package).resolve()
    with tempfile.TemporaryDirectory(prefix='aerotrack-profile-uvs-') as temporary:
        folder = Path(temporary)
        with zipfile.ZipFile(package) as archive:
            archive.extractall(folder)
            root = archive.namelist()[0]
        ascii_path = folder / 'profile.usda'
        subprocess.run(['usdcat', str(folder / root), '-o', str(ascii_path)], check=True)
        text = ascii_path.read_text()
        prepared = MARKER in text
        if prepared and (airframe != 'A320neo' or STABILIZER_MARKER in text):
            return
        if not prepared:
            text = text.replace('    def Scope "Materials"', '    ' + MARKER + '\n    def Scope "Materials"', 1)
        if airframe == 'A320neo':
            text = text.replace('    def Scope "Materials"', '    ' + STABILIZER_MARKER + '\n    def Scope "Materials"', 1)
        targets = {'A220-300': (1,), 'A320neo': range(66, 78), B737_AIRFRAME: B737_PAINT_SLOTS}[airframe]
        for match, mesh in reversed(list(meshes(text))):
            if mesh['material'] in targets:
                text = text[:match.start()] + remap(match[0], mesh, airframe) + text[match.end():]
        if airframe == 'A220-300':
            # The rudder and winglets originally share untextured M0 with
            # wings and nacelles. Give only those faces their own paint slot.
            match, mesh = next((match, m) for match, m in meshes(text) if m['material'] == 0)
            center = mesh['p'][mesh['f']].mean(1)
            fin = (abs(center[:, 0]) < .8) & (center[:, 1] > 1.6) & (center[:, 2] > 12)
            tip = (abs(center[:, 0]) > 15.2) & (center[:, 1] > .4)
            selected = fin | tip
            if not selected.any():
                raise ValueError('A220 rudder/winglet faces were not found')
            original = re.sub(r'(faceVertexIndices = \[)[^\]]*\]',
                              lambda m: m[1] + ', '.join(map(str, mesh['f'][~selected].ravel())) + ']', match[0])
            original = re.sub(r'(faceVertexCounts = \[)[^\]]*\]',
                              lambda m: m[1] + ', '.join(['3'] * (~selected).sum()) + ']', original)
            part = dict(mesh, material=6, f=mesh['f'][selected])
            extra = match[0].replace('"Part0"', '"ProfilePaint"').replace('/M0>', '/M6>')
            extra = re.sub(r'(faceVertexCounts = \[)[^\]]*\]',
                           lambda m: m[1] + ', '.join(['3'] * selected.sum()) + ']', extra)
            extra = remap(extra, part, airframe)
            text = text[:match.start()] + original + extra + text[match.end():]
            material = re.search(r'        def Material "M1"[\s\S]*?(?=        def Material "M2")', text)[0]
            text = text.replace('        def Material "M2"', material.replace('M1', 'M6') + '        def Material "M2"', 1)
        # All selected slots share the same white profile. The A220's cockpit
        # remains on its original atlas; cabin glazing and seams are resampled.
        if airframe == 'A220-300':
            atlas = read_png((folder / '0/texture-0.png').read_bytes(), 3)
            profiles = []
            for side in (-1, 1):
                _, y, z = plane(side).T
                column = np.rint(np.clip(z / 38.70 + .5, 0, 1) * (atlas.shape[1] - 1)).astype(int)
                row = np.rint(np.clip(.5 - y / 4, 0, 1) * (atlas.shape[0] - 1)).astype(int)
                profiles.append(atlas[row, column].reshape(PANEL_HEIGHT, WIDTH, 3))
            png(folder / '0/texture-0.png', np.concatenate(profiles))
        elif airframe == 'A320neo':
            texture_name = re.search(r'def Material "M68"[\s\S]*?inputs:file = @([^@]+)@', text)[1]
            pixels = np.full((PANEL_HEIGHT * 2, WIDTH, 3), 255, dtype=np.uint8)
            png(folder / texture_name, pixels)
        ascii_path.write_text(text)
        subprocess.run(['usdcat', str(ascii_path), '-o', str(folder / root)], check=True)
        output = folder / 'prepared.usdz'
        subprocess.run(['usdzip', str(output), '--asset', str(folder / root)], check=True)
        subprocess.run(['usdchecker', '--arkit', str(output)], check=True)
        shutil.copyfile(output, package)


if __name__ == '__main__':
    import sys
    prepare(Path(sys.argv[1]), sys.argv[2])
