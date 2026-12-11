#!/usr/bin/env python3
"""FaceFloat's app icon, drawn entirely in code (no image generation, no artwork files).

The app icon is the amber CRT pixel-art design: a 24x24 pixel grid with a TV screen
in the lower left and a floating face bubble in the top right, amber phosphor glow
and scanlines on a dark body. Every art pixel lands on whole device pixels down to
32 px, so it stays crisp in the Dock and Finder.

Run:      python3 scripts/make_icon.py         -> Resources/AppIcon.png + Resources/AppIcon.icns
          python3 scripts/make_icon.py --all   -> also renders the other explored designs
                                                  (neon, CRT TV, papercut, synthwave, pixel
                                                  variants) into build/icon-designs/
Requires: pip install cairocffi pillow numpy
"""

from __future__ import annotations

import io
import math
import struct
from pathlib import Path

import cairocffi as cairo
import numpy as np
from PIL import Image, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "build" / "icon-designs"
SHEET_PATH = OUT_DIR / "sheet_graphic.png"
APP_ICON_DIR = ROOT / "Resources"
FIRST_NUMBER = 33

SIZE = 1024
BODY = 824
BODY_X = BODY_Y = (SIZE - BODY) / 2
ICNS_SIZES = [16, 32, 64, 128, 256, 512, 1024]
TAU = 2 * math.pi


# --------------------------------------------------------------------------
# Colour / gradient helpers
# --------------------------------------------------------------------------

def rgb(hex_str: str, a: float = 1.0):
    h = hex_str.lstrip("#")
    return (int(h[0:2], 16) / 255, int(h[2:4], 16) / 255, int(h[4:6], 16) / 255, a)


def mix(c1, c2, t):
    c1 = rgb(c1) if isinstance(c1, str) else c1
    c2 = rgb(c2) if isinstance(c2, str) else c2
    return tuple(a + (b - a) * t for a, b in zip(c1, c2))


def _add_stops(grad, stops):
    for offset, colour in stops:
        if isinstance(colour, str):
            colour = rgb(colour)
        grad.add_color_stop_rgba(offset, *colour)
    return grad


def linear(x0, y0, x1, y1, stops):
    return _add_stops(cairo.LinearGradient(x0, y0, x1, y1), stops)


def radial(cx, cy, r, stops, fx=None, fy=None, r0=0.0):
    fx = cx if fx is None else fx
    fy = cy if fy is None else fy
    return _add_stops(cairo.RadialGradient(fx, fy, r0, cx, cy, r), stops)


def set_src(ctx, src):
    if isinstance(src, cairo.Pattern):
        ctx.set_source(src)
    else:
        ctx.set_source_rgba(*(rgb(src) if isinstance(src, str) else src))


# --------------------------------------------------------------------------
# Path helpers
# --------------------------------------------------------------------------

def squircle_path(ctx, x, y, w, h, n=5.0, steps=720, new=True):
    cx, cy, rx, ry = x + w / 2, y + h / 2, w / 2, h / 2
    if new:
        ctx.new_path()
    else:
        ctx.new_sub_path()
    for i in range(steps):
        t = TAU * i / steps
        c, s = math.cos(t), math.sin(t)
        px = cx + rx * math.copysign(abs(c) ** (2 / n), c)
        py = cy + ry * math.copysign(abs(s) ** (2 / n), s)
        if i == 0:
            ctx.move_to(px, py)
        else:
            ctx.line_to(px, py)
    ctx.close_path()


def body_path(ctx):
    squircle_path(ctx, BODY_X, BODY_Y, BODY, BODY)


def rounded_rect(ctx, x, y, w, h, r):
    r = min(r, w / 2, h / 2)
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    ctx.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    ctx.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    ctx.close_path()


def circle(ctx, cx, cy, r):
    ctx.new_sub_path()
    ctx.arc(cx, cy, r, 0, TAU)
    ctx.close_path()


def head_parts(ctx, cx, cy, s, gap=0.0):
    """Generic head-and-shoulders bust centred on (cx, cy); s = overall height."""
    head_r = 0.235 * s
    head_cy = cy - 0.255 * s

    def head():
        circle(ctx, cx, head_cy, head_r)

    def shoulders():
        top = cy + 0.03 * s + gap * s
        bottom = cy + 0.5 * s
        half = 0.47 * s
        ctx.new_sub_path()
        ctx.move_to(cx - half, bottom)
        ctx.line_to(cx - half, top + 0.27 * s)
        ctx.curve_to(cx - half, top + 0.07 * s, cx - 0.27 * s, top, cx, top)
        ctx.curve_to(cx + 0.27 * s, top, cx + half, top + 0.07 * s, cx + half, top + 0.27 * s)
        ctx.line_to(cx + half, bottom)
        ctx.close_path()

    return head, shoulders


def fill_bust(ctx, cx, cy, s, source, gap=0.045):
    head, shoulders = head_parts(ctx, cx, cy, s, gap)
    set_src(ctx, source)
    ctx.new_path()
    head()
    ctx.fill()
    shoulders()
    ctx.fill()


def bust_path(ctx, cx, cy, s, gap=0.045):
    head, shoulders = head_parts(ctx, cx, cy, s, gap)
    ctx.new_path()
    head()
    shoulders()


def play_triangle(ctx, cx, cy, r, corner=0.18):
    pts = [(cx + r * math.cos(a), cy + r * math.sin(a)) for a in (0, TAU / 3, 2 * TAU / 3)]
    cr = r * corner
    ctx.new_sub_path()
    for i in range(3):
        p0, p1, p2 = pts[i - 1], pts[i], pts[(i + 1) % 3]
        v1 = (p0[0] - p1[0], p0[1] - p1[1])
        v2 = (p2[0] - p1[0], p2[1] - p1[1])
        l1, l2 = math.hypot(*v1), math.hypot(*v2)
        a = (p1[0] + v1[0] / l1 * cr * 1.7, p1[1] + v1[1] / l1 * cr * 1.7)
        b = (p1[0] + v2[0] / l2 * cr * 1.7, p1[1] + v2[1] / l2 * cr * 1.7)
        if i == 0:
            ctx.move_to(*a)
        else:
            ctx.line_to(*a)
        ctx.curve_to(p1[0], p1[1], p1[0], p1[1], *b)
    ctx.close_path()


# --------------------------------------------------------------------------
# Raster helpers
# --------------------------------------------------------------------------

def new_surface():
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, SIZE, SIZE)
    return surf, cairo.Context(surf)


def blur_surface(surf, radius):
    surf.flush()
    w, h, stride = surf.get_width(), surf.get_height(), surf.get_stride()
    buf = np.ndarray((h, stride // 4, 4), dtype=np.uint8, buffer=surf.get_data())
    for ch in range(4):
        band = Image.fromarray(np.ascontiguousarray(buf[:, :w, ch]))
        buf[:, :w, ch] = np.asarray(band.filter(ImageFilter.GaussianBlur(radius)))
    surf.mark_dirty()


def soft(ctx, draw, radius, colour, dx=0.0, dy=0.0, alpha=1.0, op=None, stroke=None):
    """Paint a blurred copy of the shape built by draw(ctx): shadows and glows.

    stroke=<line width> strokes the path instead of filling it."""
    surf, c = new_surface()
    c.translate(dx, dy)
    c.set_line_cap(cairo.LINE_CAP_ROUND)
    c.set_line_join(cairo.LINE_JOIN_ROUND)
    draw(c)
    set_src(c, colour)
    if stroke:
        c.set_line_width(stroke)
        c.stroke()
    else:
        c.set_fill_rule(cairo.FILL_RULE_EVEN_ODD)
        c.fill()
    if radius > 0:
        blur_surface(surf, radius)
    ctx.save()
    if op is not None:
        ctx.set_operator(op)
    ctx.set_source_surface(surf, 0, 0)
    ctx.paint_with_alpha(alpha)
    ctx.restore()


def surface_to_image(surf) -> Image.Image:
    surf.flush()
    return Image.frombuffer("RGBA", (surf.get_width(), surf.get_height()),
                            bytes(surf.get_data()), "raw", "BGRa", surf.get_stride(), 1).copy()


def image_to_surface(img: Image.Image):
    arr = np.asarray(img.convert("RGBA")).astype(np.float32)
    a = arr[..., 3:4] / 255.0
    bgra = np.concatenate([arr[..., 2:3] * a, arr[..., 1:2] * a, arr[..., 0:1] * a, arr[..., 3:4]], axis=2)
    data = bytearray(np.ascontiguousarray(bgra.round().astype(np.uint8)).tobytes())
    return cairo.ImageSurface.create_for_data(data, cairo.FORMAT_ARGB32, img.width, img.height,
                                              img.width * 4), data


def noise_overlay(ctx, amount=0.05, seed=3, scale=1):
    """Fine monochrome grain (paper fibre / CRT texture), painted at low alpha."""
    rng = np.random.default_rng(seed)
    n = SIZE // scale
    g = rng.random((n, n))
    img = Image.fromarray((g * 255).astype(np.uint8), "L")
    if scale > 1:
        img = img.resize((SIZE, SIZE), Image.BILINEAR)
    rgba = Image.merge("RGBA", (img, img, img, Image.new("L", (SIZE, SIZE), 255)))
    surf, _keep = image_to_surface(rgba)
    ctx.save()
    ctx.set_operator(cairo.OPERATOR_OVERLAY)
    ctx.set_source_surface(surf, 0, 0)
    ctx.paint_with_alpha(amount)
    ctx.restore()


# --------------------------------------------------------------------------
# Icon frame: body clip, drop shadow, edge
# --------------------------------------------------------------------------

def render_icon(paint_fn, sheen=0.08) -> Image.Image:
    surf, ctx = new_surface()
    soft(ctx, body_path, 14, (0, 0, 0, 1), dy=10, alpha=0.30)
    soft(ctx, body_path, 3, (0, 0, 0, 1), dy=2, alpha=0.18)

    ctx.save()
    body_path(ctx)
    ctx.clip()
    paint_fn(ctx)
    if sheen:
        ctx.set_source(linear(0, BODY_Y, 0, BODY_Y + BODY,
                              [(0, (1, 1, 1, sheen)), (0.45, (1, 1, 1, 0.0)), (1, (0, 0, 0, 0.06))]))
        ctx.paint()
    ctx.restore()

    ctx.save()
    body_path(ctx)
    ctx.clip()
    body_path(ctx)
    ctx.set_line_width(4)
    ctx.set_source(linear(0, BODY_Y, 0, BODY_Y + BODY,
                          [(0, (1, 1, 1, 0.26)), (0.5, (1, 1, 1, 0.05)), (1, (0, 0, 0, 0.12))]))
    ctx.stroke()
    ctx.restore()
    return surface_to_image(surf)


# ==========================================================================
# 33 -- Neon sign
# ==========================================================================

NEON_PINK = rgb("#ff3fb4")
NEON_CYAN = rgb("#31e6ff")


def neon_tube(ctx, build, colour, w, clip=None):
    """Glowing neon tube along the path made by build(ctx).

    Layers (back to front): wide halo, mid glow, tight glow (all additive),
    coloured glass tube, hot white-ish core."""
    def drawer(c):
        if clip:
            clip(c)
        build(c)

    for lw, blur, alpha in [(w * 5.0, 70, 0.55), (w * 2.4, 26, 0.85), (w * 1.4, 8, 0.95)]:
        soft(ctx, drawer, blur, colour, alpha=alpha, op=cairo.OPERATOR_ADD, stroke=lw)
    ctx.save()
    if clip:
        clip(ctx)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)
    build(ctx)
    ctx.set_line_width(w)
    set_src(ctx, mix(colour, (1, 1, 1, 1), 0.35))
    ctx.stroke_preserve()
    ctx.set_line_width(w * 0.42)
    set_src(ctx, mix(colour, (1, 1, 1, 1), 0.85))
    ctx.stroke()
    ctx.restore()


def brick_wall(ctx, base, mortar, row_h=60, brick_w=150, seed=7):
    rng = np.random.default_rng(seed)
    set_src(ctx, mortar)
    ctx.paint()
    m = 7
    rows = int(SIZE / row_h) + 2
    for r in range(rows):
        y = r * row_h - 20
        off = (brick_w / 2) * (r % 2) - brick_w
        x = off
        while x < SIZE + brick_w:
            t = rng.uniform(-0.05, 0.05)
            col = tuple(min(1, max(0, c + t * (0.8 + 0.4 * i))) for i, c in enumerate(base[:3])) + (1,)
            rounded_rect(ctx, x + m / 2, y + m / 2, brick_w - m, row_h - m, 6)
            ctx.set_source(linear(0, y, 0, y + row_h,
                                  [(0, mix(col, (1, 1, 1, 1), 0.04)), (1, mix(col, (0, 0, 0, 1), 0.18))]))
            ctx.fill()
            x += brick_w


def icon_neon(ctx):
    brick_wall(ctx, rgb("#2c1a2c"), rgb("#140c18"))
    # neon light spilling onto the wall
    ctx.save()
    ctx.set_operator(cairo.OPERATOR_ADD)
    ctx.set_source(radial(440, 590, 430, [(0, rgb("#1fb6d6", 0.26)), (1, rgb("#1fb6d6", 0))]))
    ctx.paint()
    ctx.set_source(radial(688, 366, 330, [(0, rgb("#ff3fb4", 0.30)), (1, rgb("#ff3fb4", 0))]))
    ctx.paint()
    ctx.restore()
    # vignette
    ctx.set_source(radial(512, 520, 560, [(0.55, (0, 0, 0, 0)), (1, (0, 0, 0, 0.55))]))
    ctx.paint()

    sx, sy, sw, sh, sr = 178, 404, 532, 380, 58
    bx, by, br = 688, 366, 142
    gap = 34
    w = 30

    def screen(c):
        c.new_path()
        rounded_rect(c, sx, sy, sw, sh, sr)

    def outside_bubble(c):
        c.new_path()
        c.rectangle(0, 0, SIZE, SIZE)
        circle(c, bx, by, br + gap)
        c.set_fill_rule(cairo.FILL_RULE_EVEN_ODD)
        c.clip()
        c.set_fill_rule(cairo.FILL_RULE_WINDING)
        c.new_path()

    neon_tube(ctx, screen, NEON_CYAN, w, clip=outside_bubble)

    # play triangle in the screen
    def play(c):
        c.new_path()
        play_triangle(c, 420, 604, 84, corner=0.16)

    neon_tube(ctx, play, NEON_CYAN, w * 0.8)

    # bubble ring
    def ring(c):
        c.new_path()
        circle(c, bx, by, br)

    neon_tube(ctx, ring, NEON_PINK, w)

    # bust inside the bubble: head ring + closed shoulder dome (user glyph)
    bw = w * 0.78

    def head(c):
        c.new_path()
        circle(c, bx, by - 44, 32)

    def shoulders(c):
        c.new_path()
        c.move_to(bx - 64, by + 70)
        c.line_to(bx - 64, by + 58)
        c.curve_to(bx - 64, by + 32, bx - 38, by + 20, bx, by + 20)
        c.curve_to(bx + 38, by + 20, bx + 64, by + 32, bx + 64, by + 58)
        c.line_to(bx + 64, by + 70)
        c.close_path()

    neon_tube(ctx, head, NEON_PINK, bw)
    neon_tube(ctx, shoulders, NEON_PINK, bw)


# ==========================================================================
# 34 -- Retro CRT TV
# ==========================================================================

def icon_crt(ctx):
    # 70s sunburst background
    ctx.set_source(linear(0, BODY_Y, 0, BODY_Y + BODY, [(0, "#f6b65a"), (1, "#e8742e")]))
    ctx.paint()
    cx, cy = 512, 560
    rays = 28
    ctx.save()
    for i in range(rays):
        if i % 2:
            continue
        a0 = TAU * i / rays
        a1 = TAU * (i + 1) / rays
        ctx.move_to(cx, cy)
        ctx.arc(cx, cy, 1000, a0, a1)
        ctx.close_path()
    ctx.set_source_rgba(1, 0.97, 0.88, 0.16)
    ctx.fill()
    ctx.restore()
    ctx.set_source(radial(cx, cy, 520, [(0, (1, 0.95, 0.8, 0.35)), (1, (1, 0.95, 0.8, 0))]))
    ctx.paint()

    brown_d = rgb("#3f2114")
    brown = rgb("#6b3a1f")

    # antennae
    ctx.save()
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_width(16)
    set_src(ctx, brown_d)
    for ex, ey in [(352, 168), (676, 158)]:
        ctx.move_to(512, 300)
        ctx.line_to(ex, ey)
        ctx.stroke()
        circle(ctx, ex, ey, 20)
        ctx.fill()
    rounded_rect(ctx, 450, 272, 124, 50, 24)
    ctx.fill()
    ctx.restore()

    # legs
    set_src(ctx, brown_d)
    for lx in (262, 762):
        ctx.move_to(lx - 26, 770)
        ctx.line_to(lx + 26, 770)
        ctx.line_to(lx + 12, 862)
        ctx.line_to(lx - 12, 862)
        ctx.close_path()
        ctx.fill()

    # cabinet
    kx, ky, kw, kh = 160, 296, 704, 500
    soft(ctx, lambda c: rounded_rect(c, kx, ky, kw, kh, 86), 18, (0.25, 0.08, 0, 1), dy=16, alpha=0.45)
    rounded_rect(ctx, kx, ky, kw, kh, 86)
    ctx.set_source(linear(0, ky, 0, ky + kh, [(0, "#8a4d27"), (1, "#5c301a")]))
    ctx.fill()
    # wood grain
    ctx.save()
    rounded_rect(ctx, kx, ky, kw, kh, 86)
    ctx.clip()
    rng = np.random.default_rng(11)
    ctx.set_line_width(3)
    for i in range(26):
        y = ky + 12 + i * 19 + rng.uniform(-4, 4)
        amp = rng.uniform(3, 9)
        ph = rng.uniform(0, TAU)
        ctx.move_to(kx, y)
        for x in range(int(kx), int(kx + kw) + 20, 20):
            ctx.line_to(x, y + amp * math.sin(x / 90 + ph))
        ctx.set_source_rgba(0.2, 0.08, 0.02, rng.uniform(0.10, 0.22))
        ctx.stroke()
    # top highlight / bottom shade
    ctx.set_source(linear(0, ky, 0, ky + 40, [(0, (1, 0.9, 0.7, 0.35)), (1, (1, 0.9, 0.7, 0))]))
    ctx.paint()
    ctx.restore()
    # cabinet rim
    rounded_rect(ctx, kx + 4, ky + 4, kw - 8, kh - 8, 82)
    ctx.set_line_width(6)
    ctx.set_source_rgba(1, 0.85, 0.6, 0.18)
    ctx.stroke()

    # cream screen surround
    fx, fy, fw, fh = 200, 336, 480, 420
    rounded_rect(ctx, fx, fy, fw, fh, 64)
    ctx.set_source(linear(0, fy, 0, fy + fh, [(0, "#fbeed3"), (1, "#e6cfa3")]))
    ctx.fill()

    # screen (bulgy CRT superellipse)
    gx, gy, gw, gh = 230, 364, 420, 364

    def screen_path(c):
        squircle_path(c, gx, gy, gw, gh, n=3.4)

    ctx.save()
    screen_path(ctx)
    ctx.clip()
    # movie: warm sunset with a dark hill
    ctx.set_source(linear(0, gy, 0, gy + gh, [(0, "#ffd27a"), (0.55, "#f58b3a"), (1, "#c2471f")]))
    ctx.paint()
    circle(ctx, 330, 628, 62)
    ctx.set_source_rgba(1, 0.96, 0.82, 0.95)
    ctx.fill()
    ctx.move_to(gx - 10, 660)
    ctx.curve_to(310, 600, 420, 610, 500, 650)
    ctx.curve_to(560, 680, 620, 640, gx + gw + 10, 630)
    ctx.line_to(gx + gw + 10, gy + gh + 10)
    ctx.line_to(gx - 10, gy + gh + 10)
    ctx.close_path()
    set_src(ctx, "#5a2414")
    ctx.fill()

    # face bubble floating on the movie
    bxx, byy, brr = 532, 498, 102
    soft(ctx, lambda c: circle(c, bxx, byy + 10, brr + 10), 14, (0.3, 0.08, 0, 1), alpha=0.5)
    circle(ctx, bxx, byy, brr + 12)
    set_src(ctx, "#fbeed3")
    ctx.fill()
    circle(ctx, bxx, byy, brr)
    ctx.set_source(linear(0, byy - brr, 0, byy + brr, [(0, "#2f8f8a"), (1, "#1f5f63")]))
    ctx.fill()
    ctx.save()
    circle(ctx, bxx, byy, brr)
    ctx.clip()
    fill_bust(ctx, bxx, byy + 26, 168, rgb("#fbeed3"))
    ctx.restore()

    # scanlines
    ctx.set_line_width(3.2)
    for y in range(gy, gy + gh, 9):
        ctx.move_to(gx, y + 0.5)
        ctx.line_to(gx + gw, y + 0.5)
    ctx.set_source_rgba(0.25, 0.05, 0.0, 0.16)
    ctx.stroke()
    # CRT vignette
    ctx.set_source(radial(gx + gw / 2, gy + gh / 2, gw * 0.62,
                          [(0.6, (0, 0, 0, 0)), (1, (0.15, 0.04, 0, 0.55))]))
    ctx.paint()
    # glass reflection
    ctx.move_to(gx, gy)
    ctx.line_to(gx + gw * 0.62, gy)
    ctx.curve_to(gx + gw * 0.42, gy + gh * 0.18, gx + gw * 0.2, gy + gh * 0.32, gx, gy + gh * 0.42)
    ctx.close_path()
    ctx.set_source(linear(gx, gy, gx + gw * 0.4, gy + gh * 0.4,
                          [(0, (1, 1, 1, 0.38)), (1, (1, 1, 1, 0.04))]))
    ctx.fill()
    ctx.restore()
    # inner bezel shade
    screen_path(ctx)
    ctx.set_line_width(8)
    set_src(ctx, rgb("#3f2114", 0.55))
    ctx.stroke()

    # control panel: two knobs + speaker grille
    px = 772
    for ky_, ang in [(420, -0.9), (548, 0.6)]:
        soft(ctx, lambda c, y=ky_: circle(c, px, y + 6, 48), 6, (0.15, 0.05, 0, 1), alpha=0.5)
        circle(ctx, px, ky_, 48)
        ctx.set_source(linear(0, ky_ - 48, 0, ky_ + 48, [(0, "#fff4dc"), (1, "#dcc092")]))
        ctx.fill()
        circle(ctx, px, ky_, 30)
        ctx.set_source(linear(0, ky_ - 30, 0, ky_ + 30, [(0, "#e3c89a"), (1, "#fff1d6")]))
        ctx.fill()
        ctx.set_line_cap(cairo.LINE_CAP_ROUND)
        ctx.set_line_width(11)
        ctx.move_to(px, ky_)
        ctx.line_to(px + 34 * math.sin(ang), ky_ - 34 * math.cos(ang))
        set_src(ctx, "#d8612a")
        ctx.stroke()
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_width(10)
    for i in range(4):
        y = 636 + i * 24
        ctx.move_to(730, y)
        ctx.line_to(814, y)
    set_src(ctx, rgb("#2e170d", 0.85))
    ctx.stroke()


# ==========================================================================
# 35 -- Papercut / layered paper
# ==========================================================================

def icon_paper(ctx):
    sage = rgb("#9fb89a")
    sand = rgb("#ecdcbc")
    coral = rgb("#e9876a")
    deep = rgb("#4c6b5f")

    windows = [  # (x, y, w, h, r) outermost first
        (168, 268, 688, 528, 92),
        (206, 306, 612, 452, 66),
        (240, 340, 544, 384, 44),
    ]
    sheet_cols = [sage, sand, coral]

    # innermost scene: dusky movie landscape in paper layers
    ctx.set_source(linear(0, 340, 0, 724, [(0, "#3f5d57"), (1, "#5d7d6c")]))
    ctx.paint()
    circle(ctx, 372, 452, 44)
    set_src(ctx, "#f4e6c8")
    ctx.fill()

    def hill(c, base, pts):
        c.new_path()
        c.move_to(0, SIZE)
        c.line_to(0, pts[0][1])
        x0, y0 = 0, pts[0][1]
        for (x, y) in pts[1:]:
            mx = (x0 + x) / 2
            c.curve_to(mx, y0, mx, y, x, y)
            x0, y0 = x, y
        c.line_to(SIZE, SIZE)
        c.close_path()

    hills = [
        ([(0, 600), (330, 540), (560, 610), (1024, 560)], "#7f9d86"),
        ([(0, 650), (300, 690), (520, 620), (760, 680), (1024, 640)], "#b9cba8"),
        ([(0, 720), (420, 670), (1024, 720)], "#e7d6b4"),
    ]
    for pts, col in hills:
        soft(ctx, lambda c, p=pts: hill(c, 0, p), 10, (0.1, 0.18, 0.15, 1), dy=-6, alpha=0.35)
        hill(ctx, 0, pts)
        set_src(ctx, col)
        ctx.fill()

    # paper sheets, innermost (deepest) first; each casts an inner shadow
    for (wx, wy, ww, wh, wr), col in reversed(list(zip(windows, sheet_cols))):
        def sheet(c, wx=wx, wy=wy, ww=ww, wh=wh, wr=wr):
            c.new_path()
            c.rectangle(-50, -50, SIZE + 100, SIZE + 100)
            rounded_rect(c, wx, wy, ww, wh, wr)

        soft(ctx, sheet, 14, (0.1, 0.12, 0.08, 1), dy=12, alpha=0.45)
        soft(ctx, sheet, 3, (0.1, 0.12, 0.08, 1), dy=3, alpha=0.25)
        ctx.save()
        ctx.set_fill_rule(cairo.FILL_RULE_EVEN_ODD)
        sheet(ctx)
        set_src(ctx, col)
        ctx.fill()
        # paper edge highlight along the bottom of the cut
        ctx.restore()
        ctx.save()
        rounded_rect(ctx, wx, wy, ww, wh, wr)
        ctx.new_path()
        rounded_rect(ctx, wx - 1.5, wy - 1.5, ww + 3, wh + 3, wr + 1.5)
        ctx.set_line_width(3)
        ctx.set_source(linear(0, wy, 0, wy + wh, [(0, (0, 0, 0, 0.0)), (1, (1, 1, 1, 0.45))]))
        ctx.stroke()
        ctx.restore()

    # floating paper bubble with a cut-out figure
    bx, by, br = 702, 316, 142
    soft(ctx, lambda c: circle(c, bx, by, br), 22, (0.12, 0.14, 0.1, 1), dy=22, alpha=0.5)
    soft(ctx, lambda c: circle(c, bx, by, br), 4, (0.12, 0.14, 0.1, 1), dy=4, alpha=0.3)
    circle(ctx, bx, by, br)
    set_src(ctx, "#fbf4e6")
    ctx.fill()
    circle(ctx, bx, by, br - 26)
    set_src(ctx, coral)
    ctx.fill()
    # figure layer (sand) sitting on the coral disc, clipped to it
    ctx.save()
    circle(ctx, bx, by, br - 26)
    ctx.clip()
    s = 230
    soft(ctx, lambda c: bust_path(c, bx, by + 40, s, gap=0.05), 8, (0.35, 0.1, 0.05, 1), dy=8, alpha=0.45)
    fill_bust(ctx, bx, by + 40, s, rgb("#fbf4e6"), gap=0.05)
    ctx.restore()

    noise_overlay(ctx, amount=0.07, seed=5)


# ==========================================================================
# 36 -- Synthwave
# ==========================================================================

def chrome_stops(top="#f4fbff", mid="#7ccaff", dark="#2a1458", low="#ff7fd0"):
    return [(0, top), (0.46, mid), (0.5, dark), (0.62, "#7a2c8f"), (1, low)]


def icon_synth(ctx):
    # body: deep purple -> magenta
    ctx.set_source(linear(0, BODY_Y, 0, BODY_Y + BODY,
                          [(0, "#1a0840"), (0.55, "#4c1279"), (1, "#c3227f")]))
    ctx.paint()
    rng = np.random.default_rng(4)
    for _ in range(40):
        x, y = rng.uniform(120, 900), rng.uniform(110, 330)
        circle(ctx, x, y, rng.uniform(1.5, 3.5))
        ctx.set_source_rgba(1, 1, 1, rng.uniform(0.35, 0.8))
        ctx.fill()

    sx, sy, sw, sh, sr = 158, 330, 640, 470, 52
    hz = sy + sh * 0.56          # horizon
    vx = sx + sw * 0.46          # vanishing point x

    # cyan glow around the screen
    soft(ctx, lambda c: rounded_rect(c, sx, sy, sw, sh, sr), 30, "#35e4ff", alpha=0.55,
         op=cairo.OPERATOR_ADD, stroke=24)
    # bezel
    rounded_rect(ctx, sx - 14, sy - 14, sw + 28, sh + 28, sr + 14)
    set_src(ctx, "#12052a")
    ctx.fill()

    ctx.save()
    rounded_rect(ctx, sx, sy, sw, sh, sr)
    ctx.clip()
    ctx.set_source(linear(0, sy, 0, hz, [(0, "#2a0b62"), (0.45, "#8a1f95"), (0.8, "#ff4f8e"), (1, "#ffb067")]))
    ctx.paint()
    # striped sun
    sun_cx, sun_cy, sun_r = vx, hz - 8, 150
    ctx.save()
    ctx.rectangle(0, 0, SIZE, hz)
    ctx.clip()
    circle(ctx, sun_cx, sun_cy, sun_r)
    ctx.set_source(linear(0, sun_cy - sun_r, 0, sun_cy, [(0, "#ffe970"), (0.55, "#ff9a4c"), (1, "#ff3d8f")]))
    ctx.fill()
    # stripe gaps (sky colour) widening towards the horizon
    y = sun_cy - sun_r * 0.42
    gapw = 6
    while y < hz:
        ctx.rectangle(sun_cx - sun_r, y, 2 * sun_r, gapw)
        y += gapw + 22 - gapw * 0.6
        gapw += 5
    ctx.set_source(linear(0, sy, 0, hz, [(0, "#2a0b62"), (0.45, "#8a1f95"), (0.8, "#ff4f8e"), (1, "#ffb067")]))
    ctx.fill()
    ctx.restore()
    # mountains
    ctx.move_to(sx, hz)
    for x, y in [(sx + 60, hz - 70), (sx + 120, hz - 40), (sx + 190, hz - 110), (sx + 270, hz)]:
        ctx.line_to(x, y)
    ctx.close_path()
    ctx.move_to(sx + sw * 0.62, hz)
    for x, y in [(sx + sw * 0.74, hz - 90), (sx + sw * 0.82, hz - 55), (sx + sw * 0.92, hz - 120),
                 (sx + sw + 10, hz - 60), (sx + sw + 10, hz)]:
        ctx.line_to(x, y)
    ctx.close_path()
    ctx.set_source(linear(0, hz - 120, 0, hz, [(0, "#3a0f6b"), (1, "#1a0640")]))
    ctx.fill()
    # floor + perspective grid
    ctx.rectangle(sx, hz, sw, sy + sh - hz)
    ctx.set_source(linear(0, hz, 0, sy + sh, [(0, "#22064a"), (1, "#0e0224")]))
    ctx.fill()

    def grid(c):
        c.new_path()
        depth = sy + sh - hz
        for i in range(1, 9):
            t = (i / 8) ** 2.1
            yy = hz + depth * t
            c.move_to(sx - 20, yy)
            c.line_to(sx + sw + 20, yy)
        for k in range(-9, 10):
            c.move_to(vx + k * 18, hz)
            c.line_to(vx + k * 150, sy + sh + 120)

    soft(ctx, grid, 8, "#ff3fd0", alpha=0.9, op=cairo.OPERATOR_ADD, stroke=10)
    grid(ctx)
    ctx.set_line_width(4)
    set_src(ctx, "#ff8be6")
    ctx.stroke()
    # horizon haze
    ctx.rectangle(sx, hz - 30, sw, 60)
    ctx.set_source(linear(0, hz - 30, 0, hz + 30,
                          [(0, (1, 0.5, 0.7, 0)), (0.5, (1, 0.6, 0.8, 0.45)), (1, (1, 0.5, 0.7, 0))]))
    ctx.fill()
    ctx.restore()
    # crisp cyan screen edge
    rounded_rect(ctx, sx, sy, sw, sh, sr)
    ctx.set_line_width(7)
    set_src(ctx, "#5ff0ff")
    ctx.stroke()

    # chrome bubble head
    bx, by, br = 712, 334, 146
    soft(ctx, lambda c: circle(c, bx, by, br + 6), 40, "#36e2ff", alpha=0.55, op=cairo.OPERATOR_ADD)
    soft(ctx, lambda c: circle(c, bx, by + 20, br), 20, (0.05, 0, 0.12, 1), alpha=0.6)
    circle(ctx, bx, by, br)
    ctx.set_source(linear(0, by - br, 0, by + br, chrome_stops()))
    ctx.fill()
    ri = br - 26
    circle(ctx, bx, by, ri)
    ctx.set_source(radial(bx, by - ri * 0.3, ri * 1.2, [(0, "#3a1680"), (1, "#14042e")]))
    ctx.fill()
    ctx.save()
    circle(ctx, bx, by, ri)
    ctx.clip()
    s = 214
    cy_b = by + 34
    ctx.set_source(linear(0, cy_b - 0.5 * s, 0, cy_b + 0.5 * s,
                          chrome_stops(top="#ffffff", mid="#8fd6ff", dark="#3a1670", low="#ff74c8")))
    bust_path(ctx, bx, cy_b, s)
    ctx.fill()
    ctx.restore()
    # specular glint on the ring
    ctx.save()
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.set_line_width(9)
    ctx.arc(bx, by, br - 13, math.radians(200), math.radians(245))
    ctx.set_source_rgba(1, 1, 1, 0.9)
    ctx.stroke()
    ctx.restore()


# ==========================================================================
# 37 -- Pixel art (24x24 grid, 32 px per art pixel, origin 128)
# ==========================================================================

PX_N = 24
PX = 32
PX_O = 128

# Pocket-style 4-tone green palette (+ one highlight tint)
P0 = rgb("#0b2416")   # darkest
P1 = rgb("#2f6b4a")   # dark
P2 = rgb("#8cc46a")   # light
PM = rgb("#4f9a5e")   # mid (hills)
P3 = rgb("#e3f6c4")   # lightest


def pixel_grid():
    """24x24 palette-index grid (-1 = body colour), assembled from hand-sized parts.

    Index: 0 darkest, 1 dark, 2 light, 3 lightest, 4 mid (hills)."""
    g = np.full((PX_N, PX_N), -1, dtype=int)

    # --- screen: cols 1..17, rows 10..20, 1 px darkest outline, stepped corners
    x0, x1, y0, y1 = 1, 17, 10, 20
    g[y0:y1 + 1, x0:x1 + 1] = 0
    for (c, r) in [(x0, y0), (x1, y0), (x0, y1), (x1, y1)]:
        g[r, c] = -1
    g[y0 + 1:y1, x0 + 1:x1] = 2                       # sky
    # sun (4x4, corners knocked off)
    g[12:16, 4:8] = 3
    for (c, r) in [(4, 12), (7, 12), (4, 15), (7, 15)]:
        g[r, c] = 2
    # rolling hills (top row per column)
    tops = [17, 16, 16, 15, 15, 16, 17, 17, 16, 15, 15, 16, 17, 18, 18]
    for i, t in enumerate(tops):
        g[t:y1, x0 + 1 + i] = 4
    # stand
    g[21, 7:12] = 0
    g[22, 5:14] = 0

    # --- face bubble: 14 px pixel circle, cols 9..22, rows 1..14
    widths = [4, 8, 10, 12, 12, 14, 14, 14, 14, 12, 12, 10, 8, 4]
    disc = np.zeros((PX_N, PX_N), bool)
    for k, w in enumerate(widths):
        disc[1 + k, 16 - w // 2:16 + w // 2] = True
    pad = np.pad(disc, 1)
    interior = disc & pad[:-2, 1:-1] & pad[2:, 1:-1] & pad[1:-1, :-2] & pad[1:-1, 2:]
    g[disc] = 0
    g[interior] = 3
    # user glyph: head + shoulders, floating inside with a lightest margin
    bust = np.zeros_like(disc)
    bust[3, 15:17] = True
    bust[4:6, 14:18] = True
    bust[6, 15:17] = True
    bust[8, 14:18] = True
    bust[9, 13:19] = True
    bust[10:12, 12:20] = True
    g[bust] = 0

    # sparkles in the empty body
    for (r, c) in [(2, 8), (21, 20), (18, 21)]:
        g[r, c] = 2
    for (dr, dc) in [(-1, 0), (1, 0), (0, -1), (0, 1)]:
        g[4 + dr, 4 + dc] = 2
    g[4, 4] = 3
    return g


def icon_pixel(ctx):
    # body: dark green with a soft, stepped vignette (still flat-looking)
    set_src(ctx, P1)
    ctx.paint()
    # faint pixel dither in the top area for texture
    g = pixel_grid()
    pal = [P0, P1, P2, P3, PM]
    ctx.set_antialias(cairo.ANTIALIAS_NONE)
    for r in range(PX_N):
        for c in range(PX_N):
            v = g[r, c]
            if v < 0:
                continue
            ctx.rectangle(PX_O + c * PX, PX_O + r * PX, PX, PX)
            set_src(ctx, pal[v])
            ctx.fill()
    ctx.set_antialias(cairo.ANTIALIAS_DEFAULT)
    # subtle LCD pixel-gap grid (only visible at large sizes)
    ctx.set_line_width(2)
    for i in range(PX_N + 1):
        p = PX_O + i * PX
        ctx.move_to(p, 0)
        ctx.line_to(p, SIZE)
        ctx.move_to(0, p)
        ctx.line_to(SIZE, p)
    ctx.set_source_rgba(0, 0, 0, 0.06)
    ctx.stroke()


ICONS = [icon_neon, icon_crt, icon_paper, icon_synth, icon_pixel]
SHEENS = [0.04, 0.08, 0.06, 0.06, 0.0]


# ==========================================================================
# 38-42 -- pixel-art variants of 37 (bubble top-right, screen lower-left)
#
# Pixel-perfect rule: art-cell size and grid origin are multiples of 32 px
# (1024 / 32) so every cell lands on whole pixels at 32 px and above.
# 41 uses 16 px cells but keeps all outlines/structure on 2-cell blocks;
# 42 uses 64 px cells on a full-canvas 16x16 grid (1 cell = 1 px at 16 px).
# ==========================================================================

def cell_coords(n):
    yy, xx = np.mgrid[0:n, 0:n]
    return xx + 0.5, yy + 0.5


def disc_mask(cx, cy, r, n=PX_N):
    xc, yc = cell_coords(n)
    return np.hypot(xc - cx, yc - cy) <= r


def erode(m, k=1):
    for _ in range(k):
        p = np.pad(m, 1)
        m = m & p[:-2, 1:-1] & p[2:, 1:-1] & p[1:-1, :-2] & p[1:-1, 2:]
    return m


def dilate(m, k=1):
    for _ in range(k):
        p = np.pad(m, 1)
        m = m | p[:-2, 1:-1] | p[2:, 1:-1] | p[1:-1, :-2] | p[1:-1, 2:]
    return m


def shift(m, dx, dy):
    out = np.zeros_like(m)
    h, w = m.shape
    out[max(dy, 0):h + min(dy, 0), max(dx, 0):w + min(dx, 0)] = \
        m[max(-dy, 0):h + min(-dy, 0), max(-dx, 0):w + min(-dx, 0)]
    return out


def rows_mask(cx, spec, n=PX_N):
    """spec: [(row, width)] centred on boundary coordinate cx."""
    m = np.zeros((n, n), bool)
    for r, w in spec:
        c0 = int(round(cx - w / 2))
        m[r, c0:c0 + w] = True
    return m


def screen_mask(x0, x1, y0, y1, n=PX_N, notch=1):
    m = np.zeros((n, n), bool)
    m[y0:y1 + 1, x0:x1 + 1] = True
    for (c, r) in [(x0, y0), (x1 - notch + 1, y0), (x0, y1 - notch + 1), (x1 - notch + 1, y1 - notch + 1)]:
        m[r:r + notch, c:c + notch] = False
    return m


def paint_cells(ctx, g, pal, cell, origin):
    ctx.save()
    ctx.set_antialias(cairo.ANTIALIAS_NONE)
    n = g.shape[0]
    for r in range(n):
        for c in range(n):
            v = g[r, c]
            if v < 0:
                continue
            ctx.rectangle(origin + c * cell, origin + r * cell, cell, cell)
            set_src(ctx, pal[v])
            ctx.fill()
    ctx.restore()


def lcd_lines(ctx, n, cell, origin, alpha):
    ctx.set_line_width(2)
    for i in range(n + 1):
        p = origin + i * cell
        ctx.move_to(p, 0)
        ctx.line_to(p, SIZE)
        ctx.move_to(0, p)
        ctx.line_to(SIZE, p)
    ctx.set_source_rgba(0, 0, 0, alpha)
    ctx.stroke()


def plus_sparkle(g, r, c, arm, centre):
    for dr, dc in [(-1, 0), (1, 0), (0, -1), (0, 1)]:
        g[r + dr, c + dc] = arm
    g[r, c] = centre


# ---------------------------------------------------------------- 38 NES ---

NES = [rgb("#0c0c18"), rgb("#fcfcfc"), rgb("#f8b888"), rgb("#a44000"), rgb("#d82800"),
       rgb("#f8b800"), rgb("#3cbcfc"), rgb("#00a800"), rgb("#005800"), rgb("#7c7c7c"),
       rgb("#bcbcbc")]
NES_BG = rgb("#13208c")


def grid_nes():
    K, W, SKIN, HAIR, RED, YEL, SKY, GRN, DGRN, GRY, LGRY = range(11)
    g = np.full((PX_N, PX_N), -1, dtype=int)
    # screen cols 1..17, rows 10..20: black outline, grey bezel
    scr = screen_mask(1, 17, 10, 20)
    g[scr] = K
    inner = erode(scr)
    g[inner] = SKY
    # cloud
    for r, c0, c1 in [(12, 4, 6), (13, 3, 8)]:
        g[r, c0:c1 + 1] = W
    # hills: dark-green rim, green fill
    tops = [16, 15, 15, 15, 16, 17, 17, 16, 15, 15, 16, 17, 18, 18, 18]
    for i, t in enumerate(tops):
        g[t:20, 2 + i] = GRN
        g[t, 2 + i] = DGRN
    # ground strip
    g[19, 2:17] = DGRN
    # stand
    g[21, 7:12] = GRY
    g[22, 5:14] = K
    g[21, 7] = g[21, 11] = K
    # bubble d=14: black rim, yellow ring, white fill
    disc = disc_mask(16, 8, 6.9)
    g[dilate(disc) & inner] = K                 # sticker gap on the screen
    g[disc] = K
    ring = erode(disc)
    g[ring] = YEL
    fill = erode(disc, 2)
    g[fill] = W
    # portrait: hair, skin face, neck, red shirt
    head = rows_mask(16, [(3, 2), (4, 4), (5, 4), (6, 4), (7, 2)])
    g[head] = SKIN
    g[rows_mask(16, [(3, 2), (4, 4)])] = HAIR
    g[5, 14] = g[5, 17] = HAIR
    g[8, 15:17] = SKIN
    shirt = rows_mask(16, [(9, 6), (10, 8), (11, 8), (12, 8)]) & fill
    g[shirt] = RED
    g[9, 15:17] = SKIN                          # collar notch
    # sparkles
    plus_sparkle(g, 4, 4, YEL, W)
    g[2, 8] = W
    g[19, 21] = YEL
    g[21, 19] = W
    return g


def icon_pixel_nes(ctx):
    set_src(ctx, NES_BG)
    ctx.paint()
    paint_cells(ctx, grid_nes(), NES, PX, PX_O)
    lcd_lines(ctx, PX_N, PX, PX_O, 0.05)


# -------------------------------------------------------------- 39 amber ---

AMBER = [rgb("#2a1402"), rgb("#7a4300"), rgb("#ffaa1c"), rgb("#ffe39a")]
AMBER_BG = rgb("#120802")


def grid_amber():
    DIM, MID, BRT, HOT = range(4)
    g = np.full((PX_N, PX_N), -1, dtype=int)
    # screen as terminal line-art: bright outline, dim fill
    scr = screen_mask(1, 17, 10, 20)
    inner = erode(scr)
    g[scr] = BRT
    g[inner] = DIM
    # play triangle + progress bar
    tri = rows_mask(0, [])
    for c, (r0, r1) in zip(range(6, 10), [(11, 17), (12, 16), (13, 15), (14, 14)]):
        tri[r0:r1 + 1, c] = True
    g[tri] = HOT
    g[18, 4:15] = MID
    g[18, 4:9] = BRT
    # stand
    g[21, 8:11] = MID
    g[22, 5:14] = BRT
    # bubble d=13 centred (16.5, 7.5): bright rim, dim face, hot bust
    disc = disc_mask(16.5, 7.5, 6.45)
    g[dilate(disc) & inner] = DIM
    g[dilate(disc) & scr & ~inner] = -1         # break the screen line at the bubble
    g[disc] = BRT
    face = erode(disc)
    g[face] = DIM
    bust = rows_mask(16.5, [(3, 3), (4, 5), (5, 5), (6, 5), (7, 3),
                            (9, 5), (10, 7), (11, 9), (12, 9)]) & erode(face)
    g[bust] = HOT
    # cursor-like sparkles
    plus_sparkle(g, 4, 4, MID, BRT)
    g[2, 9] = MID
    g[20, 21] = MID
    return g


def icon_pixel_amber(ctx):
    set_src(ctx, AMBER_BG)
    ctx.paint()
    ctx.set_source(radial(512, 480, 520, [(0, rgb("#3a1d06")), (1, rgb("#0c0501"))]))
    ctx.paint()
    g = grid_amber()
    # phosphor bloom from the lit cells
    surf, c = new_surface()
    paint_cells(c, np.where(g >= 2, g, -1), AMBER, PX, PX_O)
    blur_surface(surf, 22)
    ctx.save()
    ctx.set_operator(cairo.OPERATOR_ADD)
    ctx.set_source_surface(surf, 0, 0)
    ctx.paint_with_alpha(0.55)
    ctx.restore()
    paint_cells(ctx, g, AMBER, PX, PX_O)
    # scanlines: a dark band in the lower quarter of every cell row
    for r in range(PX_N):
        ctx.rectangle(0, PX_O + r * PX + PX * 0.78, SIZE, PX * 0.22)
    ctx.set_source_rgba(0, 0, 0, 0.22)
    ctx.fill()
    # curved-glass glare
    ctx.set_source(radial(380, 300, 420, [(0, (1, 0.85, 0.6, 0.10)), (1, (1, 0.85, 0.6, 0))]))
    ctx.paint()


# ------------------------------------------------------------- 40 PICO-8 ---

PICO = [rgb("#000000"), rgb("#1d2b53"), rgb("#7e2553"), rgb("#008751"), rgb("#ab5236"),
        rgb("#5f574f"), rgb("#c2c3c7"), rgb("#fff1e8"), rgb("#ff004d"), rgb("#ffa300"),
        rgb("#ffec27"), rgb("#00e436"), rgb("#29adff"), rgb("#83769c"), rgb("#ff77a8"),
        rgb("#ffccaa")]


def grid_pico():
    (BLK, NAVY, PURP, DGRN, BRWN, DGRY, LGRY, WHT, RED, ORG, YEL, LIME, BLUE, LAV, PINK,
     PEACH) = range(16)
    g = np.full((PX_N, PX_N), -1, dtype=int)
    scr = screen_mask(1, 17, 10, 20)
    inner = erode(scr)
    g[scr] = BLK
    # sunset sky bands (rows 11..15) with dithered seams
    for r, col in {11: PURP, 12: PURP, 13: PURP, 14: PINK, 15: PINK}.items():
        g[r, 2:17] = col
    g[13, 2:17:2] = PINK
    # sun: half-disc resting on the horizon, centred on col 6.5
    for r, (c0, c1) in [(12, (5, 8)), (13, (4, 9)), (14, (4, 9)), (15, (4, 9))]:
        g[r, c0:c1 + 1] = YEL
    g[14, 4:10] = PINK                   # retro stripe through the sun
    # mountain silhouettes on both sides
    for c, top in zip(range(9, 17), [15, 14, 13, 12, 13, 14, 13, 14]):
        g[top:16, c] = NAVY
    g[12, 12] = LAV
    g[15, 2] = g[15, 3] = NAVY
    g[14, 2] = NAVY
    # sea with the sun's reflection
    g[16:20, 2:17] = NAVY
    g[16, 2:17] = PURP
    g[17, 4:7] = ORG
    g[18, 7:10] = PINK
    g[17, 10:12] = PINK
    g[19, 3:5] = BLUE
    g[18, 13:15] = BLUE
    # stand
    g[21, 7:12] = LAV
    g[22, 5:14] = BLK
    # bubble d=15 centred (16.5, 8.5): pink rim on a black sticker edge
    disc = disc_mask(16.5, 8.5, 7.45)
    g[dilate(disc)] = BLK
    g[disc] = PINK
    g[erode(disc)] = PEACH
    bust = rows_mask(16.5, [(4, 3), (5, 5), (6, 5), (7, 5), (8, 3),
                            (10, 7), (11, 9), (12, 9), (13, 9), (14, 9)]) & erode(disc)
    g[bust] = NAVY
    g[5, 15] = LAV                               # tiny highlight on the head
    # sparkles
    plus_sparkle(g, 4, 4, LIME, WHT)
    g[2, 9] = LIME
    g[19, 21] = PINK
    g[21, 20] = LIME
    return g


def icon_pixel_pico(ctx):
    set_src(ctx, PICO[1])
    ctx.paint()
    paint_cells(ctx, grid_pico(), PICO, PX, PX_O)
    lcd_lines(ctx, PX_N, PX, PX_O, 0.07)


# ------------------------------------------------------- 41 hi-res 48x48 ---

HR_N, HR_CELL, HR_O = 48, 16, 128
HR = {
    "ink": "#160c22", "bodysh": "#2a1838", "bezel": "#55466c", "bezel_hi": "#7d6c95",
    "sky0": "#14214d", "sky1": "#22397a", "sky2": "#3a5fa8", "glow": "#6f8fd0",
    "moon": "#fff4cf", "star": "#ffe8a3",
    "mtn_far": "#2b3d78", "mtn_near": "#172452", "snow": "#c9d6f2", "ground": "#0f1838",
    "cream": "#fbeed5", "cream_sh": "#e2c7a0", "white": "#ffffff",
    "coral": "#f07a5a", "coral_sh": "#c24c3c", "coral_hi": "#ffab88",
    "wood": "#8c5530", "wood_hi": "#b8783f", "wood_dk": "#5c3420", "knob": "#f3c06a",
    "spark": "#ffd76a",
}
HR_BG = "#3b2448"


def grid_hires():
    keys = list(HR)
    K = {k: i for i, k in enumerate(keys)}
    n = HR_N
    g = np.full((n, n), -1, dtype=int)
    xc, yc = cell_coords(n)

    # ---- screen (structure on 2-cell blocks): outline rows 20..41, cols 2..35
    scr = screen_mask(2, 35, 20, 41, n=n, notch=2)
    g[scr] = K["ink"]
    bez = erode(scr, 2)
    g[bez] = K["bezel"]
    g[bez & ~erode(bez) & (yc < 23)] = K["bezel_hi"]
    g[bez & ~erode(bez) & (xc < 5)] = K["bezel_hi"]
    view = erode(scr, 3)
    # sky gradient with checker dithering at the seams
    sky_rows = [(23, 26, "sky0"), (27, 30, "sky1"), (31, 34, "sky2"), (35, 38, "glow")]
    for r0, r1, k in sky_rows:
        g[r0:r1 + 1][view[r0:r1 + 1]] = K[k]
    for r, k in [(27, "sky0"), (31, "sky1"), (35, "sky2")]:
        sel = view[r] & ((np.arange(n) % 2) == 0)
        g[r][sel] = K[k]
    # moon (crescent) and stars
    moon = disc_mask(11, 27, 3.2, n) & ~disc_mask(12.6, 25.8, 2.9, n)
    g[moon & view] = K["moon"]
    for (r, c) in [(24, 18), (26, 24), (29, 7), (25, 30), (30, 20)]:
        g[r, c] = K["star"]
    # far and near mountain ranges with snow caps
    far = [33, 32, 31, 30, 29, 30, 31, 32, 31, 30, 29, 28, 29, 30, 31, 32, 33, 33, 32, 31,
           30, 31, 32, 33, 34, 34, 33, 32]
    near = [35, 35, 34, 33, 33, 34, 35, 36, 36, 35, 34, 34, 35, 36, 37, 37, 36, 35, 34, 33,
            32, 33, 34, 35, 36, 36, 37, 37]
    for i, (tf, tn) in enumerate(zip(far, near)):
        c = 5 + i
        g[tf:39, c] = K["mtn_far"]
        if tf <= 29:
            g[tf, c] = K["snow"]
        g[tn:39, c] = K["mtn_near"]
    g[37:39][view[37:39]] = K["ground"]

    # ---- bubble: centre (32, 16), r ~14, 2-cell outline
    bx, by, br = 32.0, 16.0, 13.9
    disc = disc_mask(bx, by, br, n)
    shadow = shift(disc, 2, 2) & ~disc
    g[shadow & (g == -1)] = K["bodysh"]
    g[shadow & view] = K["ground"]
    g[dilate(disc, 2) & scr & ~shift(disc, 2, 2)] = -1   # sticker gap where it meets the screen
    g[dilate(disc, 2) & view & ~disc] = K["ink"]
    g[disc] = K["ink"]
    inner = erode(disc, 2)
    g[inner] = K["cream"]
    # shading crescent (bottom-right) and specular arc (top-left)
    g[inner & ~disc_mask(bx - 2.2, by - 2.2, br - 2.2, n)] = K["cream_sh"]
    d = np.hypot(xc - bx, yc - by)
    ang = np.degrees(np.arctan2(yc - by, xc - bx)) % 360
    g[inner & (d > br - 4.6) & (d <= br - 3.2) & (ang > 200) & (ang < 250)] = K["white"]
    g[inner & (np.hypot(xc - (bx - 6.5), yc - (by - 8.5)) <= 0.8)] = K["white"]
    # bust with shading
    head = disc_mask(bx, 11.0, 4.6, n)
    shoulders = (((xc - bx) / 9.6) ** 2 + ((yc - 26.5) / 7.6) ** 2 <= 1.0) & (yc >= 18.9)
    bust = (head | shoulders) & erode(disc, 2)
    g[bust] = K["coral"]
    g[bust & ~shift(bust, 2, 0)] = K["coral_sh"]          # right-hand rim shade
    g[bust & ~shift(bust, -1, 1) & (xc < bx)] = K["coral_hi"]
    g[head & ~disc_mask(bx + 1.2, 11.8, 4.6, n) & (xc < bx)] = K["coral_hi"]

    # ---- TV console with legs
    g[42:46, 6:32] = K["wood"]
    g[42, 6:32] = K["wood_hi"]
    g[44:46, 6:32] = K["wood_dk"]
    g[42:46, 6] = K["ink"]
    g[42:46, 31] = K["ink"]
    g[46, 6:32] = K["ink"]
    g[43, 12:14] = K["knob"]
    g[43, 24:26] = K["knob"]
    g[47, 8:10] = K["ink"]
    g[47, 28:30] = K["ink"]

    # ---- sparkles (4-point stars) in the empty body
    def star(r, c, arm):
        g[r, c] = K["white"]
        for k in range(1, arm + 1):
            for dr, dc in [(-k, 0), (k, 0), (0, -k), (0, k)]:
                g[r + dr, c + dc] = K["spark"]
    star(8, 8, 2)
    star(4, 15, 1)
    star(40, 42, 2)
    g[44, 37] = K["spark"]
    return g, [rgb(HR[k]) for k in keys]


def icon_pixel_hires(ctx):
    set_src(ctx, HR_BG)
    ctx.paint()
    g, pal = grid_hires()
    paint_cells(ctx, g, pal, HR_CELL, HR_O)
    lcd_lines(ctx, HR_N, HR_CELL, HR_O, 0.04)


# --------------------------------------------------- 42 chunky 16x16 ----

CH_N, CH_CELL = 16, 64          # full-canvas grid: 1 cell = 1 px at 16 px
CHUNKY = [rgb("#141414"), rgb("#f4ead4"), rgb("#ff4f2e")]


def grid_chunky():
    INK, CREAM, ACC = range(3)
    g = np.full((CH_N, CH_N), -1, dtype=int)
    # screen: solid accent, cols 3..9, rows 8..12, cream play triangle
    g[8:13, 3:10] = ACC
    g[9:12, 5] = CREAM
    g[10, 6] = CREAM
    # stand
    g[13, 4:9] = INK
    # bubble d=8 (ink) at cols 6..13, rows 2..9, over the screen's top-right corner
    disc = rows_mask(10, [(2, 4), (3, 6), (4, 8), (5, 8), (6, 8), (7, 8), (8, 6), (9, 4)], n=CH_N)
    g[disc] = INK
    g[3:5, 9:11] = CREAM                # head
    g[6, 8:12] = CREAM                  # shoulders
    g[7, 7:13] = CREAM
    return g


def icon_pixel_chunky(ctx):
    set_src(ctx, CHUNKY[1])
    ctx.paint()
    paint_cells(ctx, grid_chunky(), CHUNKY, CH_CELL, 0)


PIXEL_VARIANTS = [icon_pixel_nes, icon_pixel_amber, icon_pixel_pico, icon_pixel_hires,
                  icon_pixel_chunky]
PIXEL_FIRST = 38
PIXEL_SHEET_PATH = OUT_DIR / "sheet_pixel.png"


# --------------------------------------------------------------------------
# ICNS + review sheet
# --------------------------------------------------------------------------

ICNS_TYPES = [
    (b"icp4", 16), (b"icp5", 32), (b"icp6", 64),
    (b"ic07", 128), (b"ic08", 256), (b"ic09", 512), (b"ic10", 1024),
    (b"ic11", 32), (b"ic12", 64), (b"ic13", 256), (b"ic14", 512),
]


def resize(img, px):
    return img.resize((px, px), Image.LANCZOS)


def write_icns(img: Image.Image, path: Path):
    pngs = {}
    for px in ICNS_SIZES:
        buf = io.BytesIO()
        resize(img, px).save(buf, format="PNG", optimize=True)
        pngs[px] = buf.getvalue()
    elements = [(t, pngs[px]) for t, px in ICNS_TYPES]
    body = b"".join(t + struct.pack(">I", len(d) + 8) + d for t, d in elements)
    toc = b"".join(t + struct.pack(">I", len(d) + 8) for t, d in elements)
    toc = b"TOC " + struct.pack(">I", len(toc) + 8) + toc
    total = 8 + len(toc) + len(body)
    path.write_bytes(b"icns" + struct.pack(">I", total) + toc + body)

    with Image.open(path) as check:
        found = sorted(set(check.info.get("sizes", [])))
        avail = {w * scale for (w, _h, scale) in found}
        missing = [s for s in ICNS_SIZES if s not in avail]
        if missing:
            raise RuntimeError(f"{path.name}: missing sizes {missing}")
        for (w, h, scale) in found:
            check.size = (w, h)
            check.load(scale=scale)
            if check.size != (w * scale, h * scale):
                raise RuntimeError(f"{path.name}: element {w}@{scale}x unreadable")
        return sorted(avail)


def paste_image(ctx, img, x, y):
    surf, _keep = image_to_surface(img)
    ctx.set_source_surface(surf, x, y)
    ctx.paint()


def make_sheet(images, numbers=None, path=SHEET_PATH):
    numbers = numbers or [FIRST_NUMBER + i for i in range(len(images))]
    cell, gap, margin = 256, 32, 40
    n = len(images)
    width = margin * 2 + n * cell + (n - 1) * gap
    band_h = margin + cell + 36 + 64 + margin
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, width, band_h * 2)
    ctx = cairo.Context(surf)
    bands = [((0.95, 0.95, 0.97), (0.25, 0.25, 0.3)), ((0.11, 0.11, 0.13), (0.85, 0.85, 0.9))]
    ctx.select_font_face("sans-serif", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
    ctx.set_font_size(20)
    for b, (bg, fg) in enumerate(bands):
        y0 = b * band_h
        ctx.rectangle(0, y0, width, band_h)
        ctx.set_source_rgb(*bg)
        ctx.fill()
        for i, img in enumerate(images):
            x = margin + i * (cell + gap)
            paste_image(ctx, resize(img, cell), x, y0 + margin)
            row = y0 + margin + cell + 36
            ctx.set_source_rgb(*fg)
            ctx.move_to(x + 8, row + 40)
            ctx.show_text(str(numbers[i]))
            paste_image(ctx, resize(img, 64), x + 70, row)
            paste_image(ctx, resize(img, 32), x + 160, row + 16)
    surf.write_to_png(str(path))


def make_app_icon():
    """Renders the app icon (the amber CRT pixel design) into Resources/."""
    img = render_icon(icon_pixel_amber, sheen=0.0)
    img.save(APP_ICON_DIR / "AppIcon.png")
    sizes = write_icns(img, APP_ICON_DIR / "AppIcon.icns")
    print(f"AppIcon: {img.size} {img.mode}; icns sizes {sizes}")


def make_all_designs():
    """Renders every explored design plus review sheets into build/icon-designs/."""
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    images = []
    for i, (fn, sheen) in enumerate(zip(ICONS, SHEENS)):
        num = FIRST_NUMBER + i
        img = render_icon(fn, sheen=sheen)
        png = OUT_DIR / f"AppIcon{num}.png"
        img.save(png)
        sizes = write_icns(img, OUT_DIR / f"AppIcon{num}.icns")
        print(f"AppIcon{num}: {img.size} {img.mode}; icns sizes {sizes}")
        images.append(img)
    make_sheet(images)
    print(f"sheet: {SHEET_PATH}")

    pixel = [images[-1]]
    for i, fn in enumerate(PIXEL_VARIANTS):
        num = PIXEL_FIRST + i
        img = render_icon(fn, sheen=0.0)
        img.save(OUT_DIR / f"AppIcon{num}.png")
        sizes = write_icns(img, OUT_DIR / f"AppIcon{num}.icns")
        print(f"AppIcon{num}: {img.size} {img.mode}; icns sizes {sizes}")
        pixel.append(img)
    make_sheet(pixel, [FIRST_NUMBER + 4] + [PIXEL_FIRST + i for i in range(5)], PIXEL_SHEET_PATH)
    print(f"sheet: {PIXEL_SHEET_PATH}")


def main():
    import sys
    make_app_icon()
    if "--all" in sys.argv:
        make_all_designs()


if __name__ == "__main__":
    main()
