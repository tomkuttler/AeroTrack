#!/usr/bin/env python3
"""Derive the white 777-200ER from the bundled 777-300ER."""

from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile

import numpy as np

from paint_a320 import png, read_png
from prepare_a380 import RUNTIME
from prepare_profile_paint_uvs import meshes, vectors


SOURCE = RUNTIME / "B777-300ER.usdz"
OUTPUT = RUNTIME / "B777-200ER.usdz"
LENGTH = 63.73
SPAN = 60.93
WHEELBASE = 25.88


def clip_triangle(triangle, axis, boundary, keep_above):
    """Clip a triangle and interpolate its position, normal and UV together."""
    polygon = []
    for start, end in zip(np.roll(triangle, 1, axis=0), triangle):
        start_in = (start[axis] >= boundary) if keep_above else (start[axis] <= boundary)
        end_in = (end[axis] >= boundary) if keep_above else (end[axis] <= boundary)
        if start_in != end_in:
            weight = (boundary - start[axis]) / (end[axis] - start[axis])
            polygon.append(start + weight * (end - start))
        if end_in:
            polygon.append(end)
    return [np.array([polygon[0], polygon[i], polygon[i + 1]]) for i in range(1, len(polygon) - 1)]


def take_section(triangles, low, high):
    z = triangles[:, :, 2]
    lower, upper = z.min(1), z.max(1)
    whole = (lower >= low) & (upper <= high)
    crossing = (upper > low) & (lower < high) & ~whole
    clipped = []
    for triangle in triangles[crossing]:
        pieces = clip_triangle(triangle, 2, low, True)
        for piece in pieces:
            clipped.extend(clip_triangle(piece, 2, high, False))
    if not clipped:
        return triangles[whole].copy()
    return np.concatenate((triangles[whole], clipped))


def shorten(mesh, fore, aft):
    # Remove the two cabin plugs. Keep the texture scale at the cuts so
    # the windows, doors, cockpit and seams retain their original size.
    triangles = np.column_stack((mesh["p"], mesh["n"], mesh["uv"]))[mesh["f"]]
    recenter = (fore[1] - fore[0] - (aft[1] - aft[0])) / 2
    sections = []
    for low, high, shift in [
        (-np.inf, fore[0], fore[1] - fore[0]),
        (fore[1], aft[0], 0),
        (aft[1], np.inf, aft[0] - aft[1]),
    ]:
        section = take_section(triangles, low, high)
        section[:, :, 2] += shift - recenter
        sections.append(section)

    vertices, indices = np.unique(np.round(np.concatenate(sections).reshape(-1, 8), 7),
                                  axis=0, return_inverse=True)
    p, n, uv = vertices[:, :3], vertices[:, 3:6], vertices[:, 6:]
    n /= np.linalg.norm(n, axis=1, keepdims=True)
    return dict(p=p, n=n, uv=uv, f=indices.reshape(-1, 3))


def reshape_wingtips(mesh, source_tip):
    # Taper the adjustment from the outboard wing. Bring the tip forward
    # to remove the distinctive aft sweep of the 300ER extension.
    x = mesh["p"][:, 0].copy()
    start = 25.0
    width = source_tip - start
    t = np.clip((abs(x) - start) / width, 0, 1)
    shrink = source_tip - SPAN / 2
    rake = 2.25
    mesh["p"][:, 0] -= np.sign(x) * shrink * t**2
    mesh["p"][:, 2] -= rake * t**2
    normals = mesh["n"]
    slope = 2 * t / width
    normals[:, 0] = (normals[:, 0] + np.sign(x) * rake * slope * normals[:, 2]) / (1 - shrink * slope)
    normals /= np.linalg.norm(normals, axis=1, keepdims=True)


def replace_geometry(block, mesh):
    p, f = mesh["p"], mesh["f"]
    attributes = {
        "points": vectors(p),
        "extent": vectors([p.min(0), p.max(0)]),
        "normals": vectors(mesh["n"]),
        "faceVertexCounts": ", ".join(["3"] * len(f)),
        "faceVertexIndices": ", ".join(map(str, f.ravel())),
    }
    if mesh["uv"] is not None:
        attributes["primvars:st"] = vectors(mesh["uv"])
    for name, value in attributes.items():
        pattern = r"(\b" + re.escape(name) + r" = \[)[^\]]*(\])"
        block, replaced = re.subn(pattern, lambda match: match[1] + value + match[2], block)
        if replaced != 1:
            raise ValueError(f"Expected one {name} array")
    return block


def remove_center_doors(folder):
    # The overwing door is on both sides of material M0. Replace it with
    # adjacent window rows in all three maps, in normalized atlas coordinates.
    for filename in ("texture-0.jpg", "texture-1.png", "texture-2.png"):
        path = folder / "0" / filename
        data = subprocess.check_output(["magick", str(path), "-depth", "8", "PNG24:-"])
        pixels = read_png(data, 3).copy()
        height, width = pixels.shape[:2]
        for left, top, right, bottom, offset in [
            (269, 549, 362, 648, -120),
            (149, 674, 247, 772, 120),
        ]:
            x0, x1, dx = [round(x * width / 800) for x in (left, right, offset)]
            y0, y1 = [round(y * height / 800) for y in (top, bottom)]
            original = pixels[y0:y1, x0:x1]
            replacement = pixels[y0:y1, x0 + dx:x1 + dx]
            x_edge = np.minimum(np.arange(x1 - x0), np.arange(x1 - x0)[::-1])
            y_edge = np.minimum(np.arange(y1 - y0), np.arange(y1 - y0)[::-1])
            blend = np.minimum(x_edge[None, :], y_edge[:, None]).clip(0, 5)[:, :, None] / 5
            original[:] = np.rint(original * (1 - blend) + replacement * blend)
        if path.suffix == ".jpg":
            subprocess.run(["magick", "-size", f"{width}x{height}", "-depth", "8", "rgb:-",
                            "-colorspace", "sRGB", "-type", "TrueColor", "-sampling-factor", "4:4:4",
                            "-quality", "93", str(path)], input=pixels.tobytes(), check=True)
        else:
            png(path, pixels)


def main():
    with tempfile.TemporaryDirectory(prefix="aerotrack-b772-") as temporary:
        folder = Path(temporary)
        with zipfile.ZipFile(SOURCE) as archive:
            archive.extractall(folder)
            root = folder / archive.namelist()[0]
        ascii_path = folder / "aircraft.usda"
        subprocess.run(["usdcat", str(root), "-o", str(ascii_path)], check=True)
        text = ascii_path.read_text()
        parts = list(meshes(text))
        if len(parts) != 6:
            raise ValueError("Expected the bundled six-part 777-300ER")
        points = np.concatenate([mesh["p"] for _, mesh in parts])
        gear = parts[5][1]["p"]
        wheel_z = gear[gear[:, 1] < -5.5, 2]
        nose_wheels, main_wheels = wheel_z[wheel_z < -10], wheel_z[wheel_z > -10]
        base = ((main_wheels.min() + main_wheels.max()) - (nose_wheels.min() + nose_wheels.max())) / 2
        fore_length = base - WHEELBASE
        aft_length = np.ptp(points[:, 2]) - LENGTH - fore_length
        fore = (-18.95, -18.95 + fore_length)
        aft = (12.54, 12.54 + aft_length)
        source_tip = abs(points[:, 0]).max()
        triangle_count = 0
        for match, mesh in reversed(parts):
            material = mesh["material"]
            mesh = shorten(mesh, fore, aft)
            if material == 4:
                reshape_wingtips(mesh, source_tip)
            triangle_count += len(mesh["f"])
            text = text[:match.start()] + replace_geometry(match[0], mesh) + text[match.end():]
        remove_center_doors(folder)
        ascii_path.write_text(text)

        package = folder / OUTPUT.name
        subprocess.run(["usdcat", str(ascii_path), "-o", str(root)], check=True)
        subprocess.run(["usdzip", package.name, "--asset", root.name], cwd=folder, check=True)
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, OUTPUT)
    print(f"{OUTPUT.name}: {LENGTH:.2f} m length, {SPAN:.2f} m span, {triangle_count:,} triangles")


if __name__ == "__main__":
    main()
