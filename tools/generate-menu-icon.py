# SPDX-License-Identifier: GPL-2.0-only
"""Render transparent native-size AeroGrid menu emblems for both themes.

Uses macOS sips and the approved SVG: teal for light themes, panel green for dark.
"""
import re
import struct
import subprocess
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SIZES = {"320x240": 36, "480x272": 45, "800x480": 62}


def asset_name(size, light=False, editing=False):
    return f"aerogrid-mark-{'edit-' if editing else ''}{'light-' if light else ''}{size}.png"


def gear_svg():
    """The editor's cog path, cropped to its own bounds."""
    source = (ROOT / "src/WIDGETS/AeroGrid/assets/editor-configure.svg").read_text()
    path = re.search(r'<path [^>]*d="([^"]+)"', source)[1]
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="2 2 20 20">'
            f'<path fill-rule="evenodd" clip-rule="evenodd" fill="#000000" d="{path}"/></svg>')


def with_gear(artwork, gear):
    """Put the gear in the free bottom-right corner, inset from the edges and clear of the mark."""
    size, side = len(artwork), len(gear)
    left = top = size - side - round(size * 0.06)
    gap = max(1, size // 30)
    rows = [list(row) for row in artwork]
    for y in range(size):
        for x in range(size):
            near = any(
                0 <= y - top + dy < side and 0 <= x - left + dx < side
                and gear[y - top + dy][x - left + dx][3] > 0
                for dy in range(-gap, gap + 1) for dx in range(-gap, gap + 1))
            if near:
                rows[y][x] = (*rows[y][x][:3], 0)
    for y in range(side):
        for x in range(side):
            alpha = gear[y][x][3]
            if alpha:
                rows[top + y][left + x] = (*rows[top + y][left + x][:3], alpha)
    drop_specks(rows, size * size // 100)
    return rows


def drop_specks(rows, smallest):
    """Clear fragments the gear's cut-out leaves behind."""
    height, width, seen = len(rows), len(rows[0]), set()
    for y in range(height):
        for x in range(width):
            if (y, x) in seen or not rows[y][x][3]:
                continue
            seen.add((y, x))
            part, pending = [], [(y, x)]
            while pending:
                cy, cx = pending.pop()
                part.append((cy, cx))
                for ny in range(cy - 1, cy + 2):
                    for nx in range(cx - 1, cx + 2):
                        if 0 <= ny < height and 0 <= nx < width and (ny, nx) not in seen and rows[ny][nx][3]:
                            seen.add((ny, nx))
                            pending.append((ny, nx))
            if len(part) < smallest:
                for cy, cx in part:
                    rows[cy][cx] = (*rows[cy][cx][:3], 0)


def emblem_color(light=False):
    if light:
        return (0x0F, 0x6B, 0x78)
    palette = ROOT / "src/WIDGETS/AeroGrid/themes/modern-dark.yml"
    match = re.search(r"^  green: 0x([0-9A-Fa-f]{6})$", palette.read_text(), re.MULTILINE)
    if not match:
        raise ValueError(f"Missing panel green in {palette}")
    return tuple(int(match[1][index:index + 2], 16) for index in (0, 2, 4))


def read_png(path):
    """Read the non-interlaced RGB/RGBA PNGs produced by sips and EdgeTX."""
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    offset, compressed = 8, bytearray()
    while offset < len(data):
        length = struct.unpack_from(">I", data, offset)[0]
        kind, payload = data[offset + 4:offset + 8], data[offset + 8:offset + 8 + length]
        if kind == b"IHDR":
            width, height, depth, color, compression, filtering, interlace = struct.unpack(">IIBBBBB", payload)
            assert depth == 8 and color in (2, 6) and (compression, filtering, interlace) == (0, 0, 0)
        elif kind == b"IDAT":
            compressed.extend(payload)
        offset += length + 12
    channels = 3 if color == 2 else 4
    raw, rows, previous = zlib.decompress(compressed), [], bytearray(width * channels)
    stride = width * channels
    for y in range(height):
        method = raw[y * (stride + 1)]
        row = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for x in range(stride):
            left = row[x - channels] if x >= channels else 0
            above, corner = previous[x], previous[x - channels] if x >= channels else 0
            if method == 4:
                p = left + above - corner
                distances = (abs(p - left), abs(p - above), abs(p - corner))
                prediction = (left, above, corner)[distances.index(min(distances))]
            else:
                assert method in (0, 1, 2, 3)
                prediction = (0, left, above, (left + above) // 2)[method]
            row[x] = (row[x] + prediction) & 255
        rows.append([tuple(row[x:x + channels]) for x in range(0, stride, channels)])
        previous = row
    return rows


def write_png(path, rows):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    width, height = len(rows[0]), len(rows)
    raw = b"".join(b"\0" + bytes(component for pixel in row for component in pixel) for row in rows)
    path.write_bytes(b"\x89PNG\r\n\x1a\n"
                     + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def generate():
    output = ROOT / "build/native-logo"
    output.mkdir(parents=True, exist_ok=True)
    assets = ROOT / "src/WIDGETS/AeroGrid/assets"
    colors = {light: emblem_color(light) for light in (False, True)}
    gear_source = output / "gear.svg"
    gear_source.write_text(gear_svg())
    for size in SIZES.values():
        rendered = output / f"mark-{size}.png"
        subprocess.run(["sips", "-s", "format", "png", "-z", str(size), str(size),
                        str(assets / "aerogrid.svg"), "--out", str(rendered)], check=True,
                       stdout=subprocess.DEVNULL)
        artwork = read_png(rendered)
        if len(artwork[0][0]) != 4:
            raise ValueError(f"Menu emblem must have transparent RGBA pixels: {rendered}")
        side = round(size * 0.42)
        gear_png = output / f"gear-{side}.png"
        subprocess.run(["sips", "-s", "format", "png", "-z", str(side), str(side),
                        str(gear_source), "--out", str(gear_png)], check=True,
                       stdout=subprocess.DEVNULL)
        editing = with_gear(artwork, read_png(gear_png))
        for light, color in colors.items():
            write_png(assets / asset_name(size, light),
                      [[(*color, pixel[3]) for pixel in row] for row in artwork])
            write_png(assets / asset_name(size, light, True),
                      [[(*color, pixel[3]) for pixel in row] for row in editing])


if __name__ == "__main__":
    generate()
