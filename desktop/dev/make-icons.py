#!/usr/bin/env python3
"""Draws the Rift logo (icon.svg: two broken rings around a dot) as PNGs for the desktop app.

    python3 dev/make-icons.py      # writes build/icon.png and assets/tray*.png

No dependencies: the shapes are circles and arcs, so each pixel is shaded from its distance to
them (supersampled for anti-aliasing).
"""
import math
import os
import struct
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

# Logo geometry in icon.svg's inner 37.64-unit box, centre (18.82, 18.82).
C = 18.82
INNER_R, OUTER_R, STROKE = 11.125, 17.8, 2.0
CORE_R, CORE_STROKE = 4.45, 1.0
DOT_R = 1.632
# Gaps (degrees, y pointing down): the inner ring opens lower-right, the outer one upper-left,
# and a dot sits in each gap.
INNER_GAP = (5.0, 85.0)
OUTER_GAP = (200.0, 250.0)
INNER_DOT = (C + INNER_R * math.cos(math.radians(45)), C + INNER_R * math.sin(math.radians(45)))
OUTER_DOT = (C + OUTER_R * math.cos(math.radians(225)), C + OUTER_R * math.sin(math.radians(225)))

PURPLE = (0x6E, 0x72, 0xBD)
LIGHT = (0xE2, 0xD5, 0xEB)
BG = (0x1B, 0x12, 0x27)


def in_gap(angle, gap):
    a = angle % 360
    return gap[0] < a < gap[1]


def arc_hit(x, y, r, gap):
    """Inside a stroked arc with round caps."""
    dx, dy = x - C, y - C
    d = math.hypot(dx, dy)
    ang = math.degrees(math.atan2(dy, dx))
    if not in_gap(ang, gap):
        return abs(d - r) <= STROKE / 2
    for end in gap:
        ex, ey = C + r * math.cos(math.radians(end)), C + r * math.sin(math.radians(end))
        if math.hypot(x - ex, y - ey) <= STROKE / 2:
            return True
    return False


def sample(x, y):
    """Colour at logo coordinates (x, y), or None for transparent."""
    d = math.hypot(x - C, y - C)
    if d <= CORE_R - CORE_STROKE / 2:
        return LIGHT
    if d <= CORE_R + CORE_STROKE / 2:
        return PURPLE
    for (px, py) in (INNER_DOT, OUTER_DOT):
        if math.hypot(x - px, y - py) <= DOT_R:
            return LIGHT
    if arc_hit(x, y, INNER_R, INNER_GAP) or arc_hit(x, y, OUTER_R, OUTER_GAP):
        return PURPLE
    return None


def render(size, *, mono=None, background=False, alpha=1.0, pad=0.06, ss=3):
    """RGBA rows. `mono` draws everything in one colour (tray template images)."""
    box = 37.64
    inner = size * (1 - 2 * pad)
    scale = box / inner
    off = size * pad
    rows = []
    for py in range(size):
        row = bytearray()
        for px in range(size):
            acc = [0.0, 0.0, 0.0, 0.0]
            for sy in range(ss):
                for sx in range(ss):
                    x = (px + (sx + 0.5) / ss - off) * scale
                    y = (py + (sy + 0.5) / ss - off) * scale
                    col = sample(x, y)
                    if col is None:
                        if background and in_rounded_square(px + (sx + 0.5) / ss, py + (sy + 0.5) / ss, size):
                            col = BG
                        else:
                            continue
                    if mono is not None:
                        col = mono
                    acc[0] += col[0]
                    acc[1] += col[1]
                    acc[2] += col[2]
                    acc[3] += 1
            n = ss * ss
            a = acc[3] / n
            if acc[3]:
                row += bytes((int(acc[0] / acc[3]), int(acc[1] / acc[3]), int(acc[2] / acc[3]), int(255 * a * alpha)))
            else:
                row += b"\0\0\0\0"
        rows.append(bytes(row))
    return rows


def in_rounded_square(x, y, size):
    r = size * 0.22
    m = size * 0.0
    lo, hi = m + r, size - m - r
    cx = min(max(x, lo), hi)
    cy = min(max(y, lo), hi)
    return math.hypot(x - cx, y - cy) <= r


def write_png(path, rows):
    size_h = len(rows)
    size_w = len(rows[0]) // 4
    raw = b"".join(b"\0" + r for r in rows)

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size_w, size_h, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(png)
    print("wrote", os.path.relpath(path, ROOT))


def with_dot(rows, colour):
    """Adds a status dot in the bottom-right corner (Windows/Linux tray)."""
    size = len(rows)
    r = size * 0.2
    cx = cy = size - r - 0.5
    out = []
    for py, row in enumerate(rows):
        row = bytearray(row)
        for px in range(size):
            d = math.hypot(px + 0.5 - cx, py + 0.5 - cy)
            if d <= r + 1.2:
                i = px * 4
                if d <= r:
                    row[i:i + 4] = bytes((*colour, 255))
                else:
                    row[i:i + 4] = bytes((0x1B, 0x12, 0x27, 255))
        out.append(bytes(row))
    return out


if __name__ == "__main__":
    write_png(os.path.join(ROOT, "build", "icon.png"), render(1024, background=True, pad=0.2, ss=2))
    assets = os.path.join(ROOT, "assets")
    # macOS menu bar: black template images (the system tints them); @2x for Retina.
    for suffix, size in (("", 18), ("@2x", 36)):
        write_png(os.path.join(assets, f"trayTemplate{suffix}.png"), render(size, mono=(0, 0, 0), pad=0.02))
        write_png(os.path.join(assets, f"trayStoppedTemplate{suffix}.png"), render(size, mono=(0, 0, 0), pad=0.02, alpha=0.35))
    # Windows/Linux tray: the coloured logo with a status dot.
    base = render(32, background=True, pad=0.1)
    write_png(os.path.join(assets, "tray-running.png"), with_dot(base, (0x3F, 0xB9, 0x50)))
    write_png(os.path.join(assets, "tray-stopped.png"), with_dot(base, (0x8B, 0x8B, 0x8B)))
    write_png(os.path.join(assets, "tray-attention.png"), with_dot(base, (0xE5, 0x9E, 0x2B)))
    write_png(os.path.join(assets, "icon-256.png"), render(256, background=True, pad=0.2))
