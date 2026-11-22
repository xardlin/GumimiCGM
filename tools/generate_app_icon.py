#!/usr/bin/env python3
"""Generate a clean 1024x1024 dark-mode CGM wave AppIcon PNG using stdlib only."""

from __future__ import annotations

import json
import math
import pathlib
import struct
import zlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
ASSET_DIR = ROOT / "Resources" / "Assets.xcassets"
ICONSET_DIR = ASSET_DIR / "AppIcon.appiconset"


def png_chunk(tag: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(tag + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)


def make_png_rgb(width: int, height: int, rgb_bytes: bytearray) -> bytes:
    stride = width * 3
    raw = bytearray((stride + 1) * height)
    for y in range(height):
        src = y * stride
        dst = y * (stride + 1)
        raw[dst] = 0  # filter type 0
        raw[dst + 1 : dst + 1 + stride] = rgb_bytes[src : src + stride]
    compressed = zlib.compress(bytes(raw), level=6)
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", ihdr)
        + png_chunk(b"IDAT", compressed)
        + png_chunk(b"IEND", b"")
    )


def clamp_byte(v: float) -> int:
    if v <= 0.0:
        return 0
    if v >= 255.0:
        return 255
    return int(v + 0.5)


def render_icon(size: int = 1024) -> bytearray:
    buf = bytearray(size * size * 3)
    inv_s = 1.0 / size

    # Precompute target wave y(x) for [0..size)
    # Past curve (x < 0.64): smooth glucose trajectory in emerald green
    # Future forecast curve (x >= 0.64): dashed cyan prediction
    wave_y = [0.0] * size
    for x in range(size):
        nx = x * inv_s
        ny = 0.56 - 0.14 * math.sin((nx - 0.18) * 5.2) - 0.05 * math.cos(nx * 10.5)
        if nx > 0.64:
            # Gentle settling trend into predicted steady center
            t = (nx - 0.64) / 0.36
            ny = ny * (1.0 - 0.35 * t) + 0.44 * (0.35 * t)
        wave_y[x] = ny * size

    dot_cx = 0.64 * size
    dot_cy = wave_y[int(dot_cx)]
    ring_cx = 0.50 * size
    ring_cy = 0.50 * size

    for y in range(size):
        ny = y * inv_s
        row_off = y * size * 3
        # Subtle target band [0.40 .. 0.66]
        in_band = 1.0 if (0.39 <= ny <= 0.67) else 0.0
        for x in range(size):
            nx = x * inv_s
            # Radial OLED navy gradient backdrop (#0B0F14 -> #142231 center)
            dx_c = nx - 0.5
            dy_c = ny - 0.48
            rad = math.sqrt(dx_c * dx_c + dy_c * dy_c)
            bg_boost = max(0.0, 1.0 - rad * 1.45)

            r = 11.0 + 16.0 * bg_boost
            g = 15.0 + 30.0 * bg_boost + (8.0 * in_band * max(0.0, 1.0 - abs(nx - 0.5) * 1.6))
            b = 21.0 + 44.0 * bg_boost + (10.0 * in_band * max(0.0, 1.0 - abs(nx - 0.5) * 1.6))

            # Soft outer circular horizon ring
            dist_ring = abs(math.hypot(x - ring_cx, y - ring_cy) - 0.39 * size)
            if dist_ring < 6.0:
                a_ring = max(0.0, 1.0 - dist_ring / 6.0) * 0.22
                r = r * (1.0 - a_ring) + 114.0 * a_ring
                g = g * (1.0 - a_ring) + 239.0 * a_ring
                b = b * (1.0 - a_ring) + 221.0 * a_ring

            # Distance to closest point on curve in local x-window +/-16px
            if 0.14 <= nx <= 0.86:
                wy = wave_y[x]
                dy_approx = abs(y - wy)
                if dy_approx < 60.0:
                    min_d = dy_approx
                    x_lo = max(int(0.14 * size), x - 18)
                    x_hi = min(int(0.86 * size), x + 18)
                    for sx in range(x_lo, x_hi + 1, 2):
                        d = math.hypot(x - sx, y - wave_y[sx])
                        if d < min_d:
                            min_d = d

                    if nx <= 0.64:
                        # Emerald past line (#2EE59D) + glow
                        glow = math.exp(-min_d * 0.09) * 0.38
                        line_a = max(0.0, min(1.0, (14.5 - min_d) * 0.32))
                        cr, cg, cb = 46.0, 229.0, 157.0
                    else:
                        # Cyan dashed forecast (#72EFDD) + subtle uncertainty halo
                        halo = max(0.0, (44.0 - min_d) / 44.0) * 0.14
                        dash = ((x + y) // 26) % 2 == 0
                        glow = halo + (math.exp(-min_d * 0.10) * 0.25 if dash else 0.0)
                        line_a = max(0.0, min(1.0, (11.5 - min_d) * 0.35)) if dash else 0.0
                        cr, cg, cb = 114.0, 239.0, 221.0

                    a = max(line_a, glow)
                    if a > 0.0:
                        r = r * (1.0 - a) + cr * a
                        g = g * (1.0 - a) + cg * a
                        b = b * (1.0 - a) + cb * a

            # Glowing white live sensor dot at x = 0.64
            dot_d = math.hypot(x - dot_cx, y - dot_cy)
            if dot_d < 56.0:
                if dot_d < 22.0:
                    a_dot = max(0.0, min(1.0, (22.0 - dot_d) * 0.45))
                    r = r * (1.0 - a_dot) + 255.0 * a_dot
                    g = g * (1.0 - a_dot) + 255.0 * a_dot
                    b = b * (1.0 - a_dot) + 255.0 * a_dot
                elif dot_d < 48.0:
                    a_halo = max(0.0, (48.0 - dot_d) / 26.0) * 0.50
                    r = r * (1.0 - a_halo) + 114.0 * a_halo
                    g = g * (1.0 - a_halo) + 239.0 * a_halo
                    b = b * (1.0 - a_halo) + 221.0 * a_halo

            idx = row_off + x * 3
            buf[idx] = clamp_byte(r)
            buf[idx + 1] = clamp_byte(g)
            buf[idx + 2] = clamp_byte(b)

    return buf


def main() -> int:
    ICONSET_DIR.mkdir(parents=True, exist_ok=True)
    (ASSET_DIR / "Contents.json").write_text(
        json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n",
        encoding="utf-8",
    )
    (ICONSET_DIR / "Contents.json").write_text(
        json.dumps(
            {
                "images": [
                    {
                        "filename": "icon_1024.png",
                        "idiom": "universal",
                        "platform": "ios",
                        "size": "1024x1024",
                    }
                ],
                "info": {"author": "xcode", "version": 1},
            },
            indent=2,
        )
        + "\n",
        encoding="utf-8",
    )
    rgb = render_icon(1024)
    png = make_png_rgb(1024, 1024, rgb)
    out_path = ICONSET_DIR / "icon_1024.png"
    out_path.write_bytes(png)
    print(f"Generated {out_path} ({len(png)} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
