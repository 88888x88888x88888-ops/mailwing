#!/usr/bin/env python3
"""Generate MailWing Telemetry Sigil icons for Windows (.ico) and Android/Flutter (.png)."""

import math
import os
import struct
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def clamp(v: float, lo: float, hi: float) -> float:
    return lo if v < lo else (hi if v > hi else v)


def smoothstep(e0: float, e1: float, x: float) -> float:
    t = clamp((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def lerp(a: float, b: float, t: float) -> float:
    t = clamp(t, 0.0, 1.0)
    return a + (b - a) * t


def blend(bg, fg):
    fa = fg[3]
    if fa <= 0.0001:
        return bg
    ba = bg[3]
    a = fa + ba * (1.0 - fa)
    if a <= 0.0001:
        return (0.0, 0.0, 0.0, 0.0)
    inv = 1.0 / a
    bf = ba * (1.0 - fa)
    return (
        (fg[0] * fa + bg[0] * bf) * inv,
        (fg[1] * fa + bg[1] * bf) * inv,
        (fg[2] * fa + bg[2] * bf) * inv,
        a,
    )


def sd_rbox(px: float, py: float, cx: float, cy: float, hx: float, hy: float, rad: float) -> float:
    qx = abs(px - cx) - (hx - rad)
    qy = abs(py - cy) - (hy - rad)
    return math.hypot(max(qx, 0.0), max(qy, 0.0)) + min(max(qx, qy), 0.0) - rad


def sd_seg(px: float, py: float, ax: float, ay: float, bx: float, by: float) -> float:
    pax = px - ax
    pay = py - ay
    bax = bx - ax
    bay = by - ay
    denom = max(bax * bax + bay * bay, 0.0001)
    h = clamp((pax * bax + pay * bay) / denom, 0.0, 1.0)
    return math.hypot(pax - bax * h, pay - bay * h)


def eval_pixel(px: float, py: float, aa: float):
    col = (0.0, 0.0, 0.0, 0.0)

    # Dark glass squircle backdrop (#05070D -> #0D111A)
    d_sq = sd_rbox(px, py, 16.0, 16.0, 14.6, 14.6, 6.8)
    cov_sq = smoothstep(aa, -aa, d_sq)
    if cov_sq > 0.001:
        ty = clamp((py - 1.4) / 29.2, 0.0, 1.0)
        bg_r = lerp(14.0, 5.0, ty)
        bg_g = lerp(20.0, 8.0, ty)
        bg_b = lerp(34.0, 15.0, ty)

        # Dual-accent nebula glow inside squircle
        d_tl = math.hypot(px - 9.0, py - 9.5)
        glow_tl = clamp(1.0 - d_tl / 17.5, 0.0, 1.0) ** 2 * 0.24
        bg_r = lerp(bg_r, 0.0, glow_tl)
        bg_g = lerp(bg_g, 240.0, glow_tl)
        bg_b = lerp(bg_b, 255.0, glow_tl)

        d_br = math.hypot(px - 23.5, py - 21.5)
        glow_br = clamp(1.0 - d_br / 16.5, 0.0, 1.0) ** 2 * 0.22
        bg_r = lerp(bg_r, 139.0, glow_br)
        bg_g = lerp(bg_g, 92.0, glow_br)
        bg_b = lerp(bg_b, 246.0, glow_br)

        col = (bg_r, bg_g, bg_b, cov_sq)

        # Crisp glass rim highlight
        if d_sq > -1.35:
            rim_cov = smoothstep(-1.15, -0.35, d_sq) * cov_sq
            col = blend(col, (255.0, 255.0, 255.0, rim_cov * lerp(0.32, 0.08, ty)))

        # Subtle 4-corner Telemetry HUD ticks
        tick_d = min(
            sd_seg(px, py, 5.2, 5.2, 7.2, 5.2),
            sd_seg(px, py, 5.2, 5.2, 5.2, 7.2),
            sd_seg(px, py, 26.8, 5.2, 24.8, 5.2),
            sd_seg(px, py, 26.8, 5.2, 26.8, 7.2),
            sd_seg(px, py, 5.2, 26.8, 7.2, 26.8),
            sd_seg(px, py, 5.2, 26.8, 5.2, 24.8),
            sd_seg(px, py, 26.8, 26.8, 24.8, 26.8),
            sd_seg(px, py, 26.8, 26.8, 26.8, 24.8),
        ) - 0.35
        cov_tick = smoothstep(aa, -aa, tick_d) * cov_sq
        if cov_tick > 0.001:
            col = blend(col, (180.0, 200.0, 230.0, cov_tick * 0.26))

    # Layer 1 (Indigo -> Magenta): Envelope frame
    d_env = abs(sd_rbox(px, py, 16.0, 17.5, 9.2, 6.2, 1.8)) - 0.95
    env_glow = smoothstep(3.2, 0.0, max(d_env, 0.0)) * 0.24
    if env_glow > 0.001 and cov_sq > 0.001:
        col = blend(col, (139.0, 92.0, 246.0, env_glow * cov_sq))
    cov_env = smoothstep(aa, -aa, d_env)
    if cov_env > 0.001:
        tx = clamp((px - 6.8) / 18.4, 0.0, 1.0)
        col = blend(col, (lerp(139.0, 217.0, tx), lerp(92.0, 70.0, tx), lerp(246.0, 239.0, tx), cov_env))

    # Layer 2 (Cyan #00F0FF): Dynamic sweeping wing / envelope chevron
    d_wing = min(
        sd_seg(px, py, 7.6, 12.6, 16.0, 18.4) - 1.1,
        sd_seg(px, py, 16.0, 18.4, 26.2, 9.4) - 1.15,
        sd_seg(px, py, 19.2, 15.6, 25.0, 14.0) - 0.85,
    )
    wing_glow = smoothstep(3.0, 0.0, max(d_wing, 0.0)) * 0.30
    if wing_glow > 0.001 and cov_sq > 0.001:
        col = blend(col, (0.0, 240.0, 255.0, wing_glow * cov_sq))
    cov_wing = smoothstep(aa, -aa, d_wing)
    if cov_wing > 0.001:
        tw = clamp((px - 7.6) / 18.6, 0.0, 1.0)
        col = blend(col, (lerp(56.0, 0.0, tw), lerp(230.0, 244.0, tw), 255.0, cov_wing))

    # Layer 3 (Emerald #00FF88): AI Sparkle / Telemetry Star dot at top-left
    d_ai = math.hypot(px - 10.6, py - 9.2) - 1.25
    ai_glow = smoothstep(2.8, 0.0, max(d_ai, 0.0)) * 0.30
    if ai_glow > 0.001 and cov_sq > 0.001:
        col = blend(col, (0.0, 255.0, 136.0, ai_glow * cov_sq))
    cov_ai = smoothstep(aa, -aa, d_ai)
    if cov_ai > 0.001:
        col = blend(col, (0.0, 255.0, 156.0, cov_ai))

    return col


def render_rgba(size: int) -> bytes:
    out = bytearray(size * size * 4)
    scale = 32.0 / size
    aa = max(scale * 0.9, 0.14)
    ss = 3 if size <= 48 else (2 if size <= 96 else 1)
    inv_ss2 = 1.0 / (ss * ss)
    idx = 0
    for y in range(size):
        for x in range(size):
            if ss == 1:
                r, g, b, a = eval_pixel((x + 0.5) * scale, (y + 0.5) * scale, aa)
            else:
                ar = ag = ab = aa_sum = 0.0
                for sy in range(ss):
                    py = (y + (sy + 0.5) / ss) * scale
                    for sx in range(ss):
                        px = (x + (sx + 0.5) / ss) * scale
                        c = eval_pixel(px, py, aa)
                        ar += c[0] * c[3]
                        ag += c[1] * c[3]
                        ab += c[2] * c[3]
                        aa_sum += c[3]
                a = aa_sum * inv_ss2
                if a > 0.0001:
                    r = ar / aa_sum
                    g = ag / aa_sum
                    b = ab / aa_sum
                else:
                    r = g = b = 0.0
            out[idx] = int(clamp(round(r), 0, 255))
            out[idx + 1] = int(clamp(round(g), 0, 255))
            out[idx + 2] = int(clamp(round(b), 0, 255))
            out[idx + 3] = int(clamp(round(a * 255.0), 0, 255))
            idx += 4
    return bytes(out)


def encode_png(size: int, rgba: bytes) -> bytes:
    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    raw = bytearray()
    stride = size * 4
    for y in range(size):
        raw.append(0)
        raw.extend(rgba[y * stride : (y + 1) * stride])

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
        + chunk(b"IEND", b"")
    )


def encode_ico(sizes=(16, 32, 48, 256)) -> bytes:
    images = []
    for sz in sizes:
        rgba = render_rgba(sz)
        png = encode_png(sz, rgba)
        images.append((sz, png))

    header = struct.pack("<HHH", 0, 1, len(images))
    dir_entries = bytearray()
    offset = 6 + 16 * len(images)
    payload = bytearray()
    for sz, png in images:
        dim = 0 if sz >= 256 else sz
        dir_entries.extend(
            struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(png), offset)
        )
        payload.extend(png)
        offset += len(png)
    return header + bytes(dir_entries) + bytes(payload)


def main():
    os.makedirs(os.path.join(ROOT, "assets"), exist_ok=True)
    os.makedirs(os.path.join(ROOT, "windows", "runner", "resources"), exist_ok=True)

    # Master PNG (256px crisp for Flutter UI)
    png256 = encode_png(256, render_rgba(256))
    with open(os.path.join(ROOT, "assets", "app_icon.png"), "wb") as f:
        f.write(png256)

    # Multi-size Windows ICO (16, 32, 48, 256)
    ico = encode_ico((16, 32, 48, 256))
    with open(
        os.path.join(ROOT, "windows", "runner", "resources", "app_icon.ico"), "wb"
    ) as f:
        f.write(ico)

    # Android mipmap launcher icons
    android_sizes = {
        "mipmap-mdpi": 48,
        "mipmap-hdpi": 72,
        "mipmap-xhdpi": 96,
        "mipmap-xxhdpi": 144,
        "mipmap-xxxhdpi": 192,
    }
    res_dir = os.path.join(ROOT, "android", "app", "src", "main", "res")
    for folder, sz in android_sizes.items():
        target_dir = os.path.join(res_dir, folder)
        os.makedirs(target_dir, exist_ok=True)
        with open(os.path.join(target_dir, "ic_launcher.png"), "wb") as f:
            f.write(encode_png(sz, render_rgba(sz)))

    print("Generated MailWing Telemetry Sigil icons for Windows and Android.")


if __name__ == "__main__":
    main()
