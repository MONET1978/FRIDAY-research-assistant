#!/usr/bin/env python3
"""Generates FRIDAY's app icon: a dark glass orb made of warm amber/red luminous points.

Only requires Pillow + numpy. Output: Resources/AppIcon.icns and Design/AppIcon-1024.png.
Run from anywhere: python3 Scripts/make_icon.py
"""
import math
import os
import random
import shutil
import subprocess
import tempfile

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIZE = 1024
CORNER = 226
INSET = 60

BODY = (8, 5, 6)
POINT = (255, 194, 122)
HIGHLIGHT = (255, 244, 226)
GLOW = (255, 90, 54)


def rounded_mask(size, inset, radius):
    mask = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(mask)
    d.rounded_rectangle((inset, inset, size - inset, size - inset), radius=radius, fill=255)
    return mask


def make_background():
    y = np.linspace(0, 1, SIZE)[:, None]
    top = np.array([26, 15, 13], dtype=np.float32)
    bottom = np.array([5, 3, 4], dtype=np.float32)
    grad = top[None, None, :] * (1 - y[..., None]) + bottom[None, None, :] * y[..., None]
    grad = np.repeat(grad, SIZE, axis=1)
    img = Image.fromarray(grad.astype(np.uint8), "RGB").convert("RGB")
    # Soft coloured bloom in the top-left corner.
    bloom = Image.new("RGB", (SIZE, SIZE), (0, 0, 0))
    bd = ImageDraw.Draw(bloom)
    bd.ellipse((-260, -320, 620, 560), fill=(58, 26, 18))
    bd.ellipse((560, 700, 1300, 1420), fill=(36, 14, 12))
    bloom = bloom.filter(ImageFilter.GaussianBlur(150))
    img = Image.fromarray(np.clip(np.asarray(img).astype(np.int16) + (np.asarray(bloom) * 0.75).astype(np.int16), 0, 255).astype(np.uint8))
    return img


def make_body(cx, cy, radius):
    """Solid dark-glass sphere with soft specular + rim light, RGBA."""
    yy, xx = np.mgrid[0:SIZE, 0:SIZE].astype(np.float32)
    dx = (xx - cx) / radius
    dy = (yy - cy) / radius
    rr = np.sqrt(dx * dx + dy * dy)
    inside = rr <= 1.0
    z = np.sqrt(np.clip(1.0 - rr * rr, 0.0, 1.0))
    aa = np.clip((1.0 - rr) * radius * 0.85, 0.0, 1.0)
    # Lambert + Blinn highlight from upper-left.
    lx, ly, lz = -0.42, -0.56, 0.72
    ln = math.sqrt(lx * lx + ly * ly + lz * lz)
    lx, ly, lz = lx / ln, ly / ln, lz / ln
    diff = np.clip(dx * lx + dy * ly + z * lz, 0.0, 1.0)
    # Half vector with view (0,0,1).
    hx, hy, hz = lx, ly, lz + 1.0
    hn = np.sqrt(hx * hx + hy * hy + hz * hz)
    spec = np.clip(dx * hx / hn + dy * hy / hn + z * hz / hn, 0.0, 1.0) ** 40
    rim = (1.0 - z) ** 2.6
    col = np.zeros((SIZE, SIZE, 3), dtype=np.float32)
    body = np.array(BODY, dtype=np.float32)
    point = np.array(POINT, dtype=np.float32)
    glow = np.array(GLOW, dtype=np.float32)
    col += body[None, None, :]
    col += point[None, None, :] * (diff[..., None] * 0.045)
    col += np.array(HIGHLIGHT, dtype=np.float32)[None, None, :] * (spec[..., None] * 0.55)
    col += glow[None, None, :] * (rim[..., None] * 0.42)
    # Faint inner core haze at the bottom right.
    core = np.exp(-((dx - 0.12) ** 2 + (dy - 0.18) ** 2) * 5.0) * 0.10
    col += glow[None, None, :] * core[..., None]
    col = np.clip(col, 0, 255).astype(np.uint8)
    alpha = (aa * 252).astype(np.uint8)
    rgba = np.dstack([col, alpha])
    return Image.fromarray(rgba, "RGBA"), inside


def draw_particles(orb_layer, cx, cy, R, rng):
    """Particles + rings, drawn additively as a separate luminous layer."""
    layer = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)

    def add_dot(x, y, z, color, alpha, radius_px, glow_color=None):
        if radius_px <= 0.2:
            return
        # Additive drawing with a soft halo and a hot core.
        halo_r = radius_px * 3.2
        if glow_color is not None:
            d.ellipse((x - halo_r, y - halo_r, x + halo_r, y + halo_r), fill=(*glow_color, int(alpha * 0.16)))
        d.ellipse((x - radius_px, y - radius_px, x + radius_px, y + radius_px), fill=(*color, int(alpha * 0.92)))
        core_r = max(0.8, radius_px * 0.42)
        d.ellipse((x - core_r, y - core_r, x + core_r, y + core_r), fill=(255, 252, 246, int(min(255, alpha * 1.05))))

    # Surface — Fibonacci sphere.
    n = 1250
    golden = math.pi * (3.0 - math.sqrt(5.0))
    for i in range(n):
        y = 1 - 2 * (i + 0.5) / n
        r = math.sqrt(max(0.0, 1 - y * y))
        th = i * golden + rng.uniform(-0.05, 0.05)
        vx, vy, vz = math.cos(th) * r, y, math.sin(th) * r
        # Slight rotation around Y and X for a more dynamic composition.
        ry = 0.55
        vx, vz = vx * math.cos(ry) + vz * math.sin(ry), -vx * math.sin(ry) + vz * math.cos(ry)
        rx = -0.28
        vy, vz = vy * math.cos(rx) - vz * math.sin(rx), vy * math.sin(rx) + vz * math.cos(rx)
        wob = 1.0 + 0.028 * math.sin(i * 1.73)
        px = cx + vx * R * wob
        py = cy - vy * R * wob
        front = (vz + 1) / 2
        if front > 0.5 and rng.random() < 0.15:
            continue
        color = POINT if rng.random() < 0.72 else HIGHLIGHT
        alpha = (0.18 + 0.78 * front ** 1.7) * (0.65 + 0.35 * rng.random())
        size = (1.5 + 4.6 * front ** 1.3) * (0.62 + 0.75 * rng.random())
        add_dot(px, py, vz, color, 255 * alpha, size, GLOW if front < 0.75 else None)

    # Three tilted orbit arcs of brighter motes.
    rings = [
        (R * 1.05, R * 0.965, -0.34, 0.42, 95, GLOW, 4.4),
        (R * 1.13, R * 1.045, 0.52, -0.58, 75, HIGHLIGHT, 3.6),
        (R * 0.98, R * 0.90, 0.12, 0.95, 55, POINT, 3.0),
    ]
    for rx, ry, rz, tilt, count, base_color, max_size in rings:
        for i in range(count):
            a = (i / count) * math.tau + rng.uniform(-0.025, 0.025)
            # leave gaps in the arcs
            if math.sin(a * 2.0 + rz * 3.0) < -0.55:
                continue
            ex = math.cos(a) * rx
            ey = math.sin(a) * ry
            # tilt around the axis through the orb center
            ox = ex * math.cos(rz) - ey * math.sin(rz)
            oy = ex * math.sin(rz) + ey * math.cos(rz)
            ox *= math.cos(tilt) + 0.25
            oy = oy * math.cos(tilt) + 0.07 * R * math.sin(a + tilt)
            px = cx + ox
            py = cy - oy
            front = 0.5 + 0.5 * math.sin(a + 0.55)
            color = base_color if rng.random() < 0.78 else HIGHLIGHT
            alpha = (0.32 + 0.58 * front) * (0.55 + 0.45 * rng.random())
            size = max_size * (0.55 + 0.65 * rng.random())
            add_dot(px, py, 0, color, 255 * alpha, size, GLOW)

    # Tiny halo dust.
    for _ in range(190):
        a = rng.uniform(0, math.tau)
        rad = R * rng.uniform(1.07, 1.29)
        px = cx + math.cos(a) * rad
        py = cy + math.sin(a) * rad * 0.98
        # keep dust near the icon's clean centre square
        if abs(px - cx) > 390 or abs(py - cy) > 390:
            continue
        add_dot(px, py, 0, GLOW if rng.random() < 0.6 else POINT, 255 * rng.uniform(0.10, 0.36), rng.uniform(1.0, 2.5), None)

    return layer


def main():
    rng = random.Random(20261230)
    cx, cy = SIZE / 2, SIZE * 0.485
    R = 292

    canvas = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    bg = make_background().convert("RGBA")
    mask = rounded_mask(SIZE, INSET, CORNER)
    canvas.paste(bg, (0, 0), mask)

    # Outer halo behind the orb.
    halo = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    hd = ImageDraw.Draw(halo)
    hd.ellipse((cx - 365, cy - 365, cx + 365, cy + 365), fill=(*GLOW, 110))
    hd.ellipse((cx - 250, cy - 250, cx + 250, cy + 250), fill=(*HIGHLIGHT, 36))
    halo = halo.filter(ImageFilter.GaussianBlur(95))
    canvas = Image.alpha_composite(canvas, Image.composite(halo, Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0)), mask))

    body, inside = make_body(cx, cy, R)
    canvas = Image.alpha_composite(canvas, body)

    # Particles: blurred bloom + sharper layer, composited additively over the orb.
    particles = draw_particles(None, cx, cy, R, rng)
    glow_bloom = particles.filter(ImageFilter.GaussianBlur(6.0))
    sharp = particles.filter(ImageFilter.GaussianBlur(0.55))

    base = np.asarray(canvas.convert("RGB")).astype(np.float32)
    sharp_arr = np.asarray(sharp).astype(np.float32)
    bloom_arr = np.asarray(glow_bloom).astype(np.float32)
    # additive light, respecting alpha
    add = (sharp_arr[..., :3] * (sharp_arr[..., 3:4] / 255.0) * 0.95
           + bloom_arr[..., :3] * (bloom_arr[..., 3:4] / 255.0) * 0.48)
    out_rgb = np.clip(base + add, 0, 255).astype(np.uint8)
    canvas = Image.fromarray(np.dstack([out_rgb, np.asarray(canvas)[..., 3]]), "RGBA")

    # Clip everything to the rounded-square icon silhouette.
    icon = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    icon.paste(canvas, (0, 0), mask)

    # Subtle glass edge highlight.
    edge = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    ed = ImageDraw.Draw(edge)
    ed.rounded_rectangle((INSET + 2, INSET + 2, SIZE - INSET - 2, SIZE - INSET - 2), radius=CORNER - 2, outline=(255, 255, 255, 32), width=4)
    icon = Image.alpha_composite(icon, edge)

    design_dir = os.path.join(ROOT, "Design")
    os.makedirs(design_dir, exist_ok=True)
    png_path = os.path.join(design_dir, "AppIcon-1024.png")
    icon.save(png_path)

    iconset = tempfile.mkdtemp(prefix="aether-icon-")
    sizes = [16, 32, 128, 256, 512]
    for s in sizes:
        img = icon.resize((s, s), Image.LANCZOS)
        img.save(os.path.join(iconset, f"icon_{s}x{s}.png"))
        img2 = icon.resize((s * 2, s * 2), Image.LANCZOS)
        img2.save(os.path.join(iconset, f"icon_{s}x{s}@2x.png"))
    iconset_dir = iconset + ".iconset"
    shutil.move(iconset, iconset_dir)
    icns_path = os.path.join(ROOT, "Resources", "AppIcon.icns")
    subprocess.run(["iconutil", "-c", "icns", iconset_dir, "-o", icns_path], check=True)
    shutil.rmtree(iconset_dir, ignore_errors=True)
    print("wrote", png_path)
    print("wrote", icns_path)


if __name__ == "__main__":
    main()
