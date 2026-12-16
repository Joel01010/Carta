#!/usr/bin/env python3
"""Generate the Carta app icon and Play Store graphics.

Regenerate everything (run from the repo root):

    python3 -m venv /tmp/iconvenv && /tmp/iconvenv/bin/pip install pillow numpy
    /tmp/iconvenv/bin/python tools/icons/generate_icons.py

Optional: `--preview DIR` writes review sheets (full size, 48 px, circle and
squircle masks) to DIR instead of touching the repo.

The mark is drawn from signed distance fields at 2048 px and downsampled with
Lanczos, so every output is anti-aliased. It is a bold "C" that is also a
route: the stroke runs from neon blue (start stop, top) round to deep blue
(end stop, bottom), and a map pin sits in the middle of the C.

Brand colours come from UI/event-planner-master/mosaic/lib/theme/app_theme.dart.
The feature graphic's wordmark uses Inter Display Bold if installed, else
DejaVu Sans Bold (store graphic only; the app itself uses Outfit).
"""

from __future__ import annotations

import argparse
import math
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

REPO = Path(__file__).resolve().parents[2]
APP = REPO / "UI" / "event-planner-master" / "mosaic"
RES = APP / "android" / "app" / "src" / "main" / "res"
IOS = APP / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
WEB = APP / "web"
STORE = REPO / "docs" / "store"

# Brand colours (AppColors)
NEON_BLUE = (0x00, 0xD4, 0xFF)
DEEP_BLUE = (0x00, 0x66, 0xFF)
WHITE = (0xFF, 0xFF, 0xFF)
TEXT_SECONDARY = (0x6B, 0x8F, 0xA8)
BG_INNER = (0x0B, 0x1C, 0x34)  # lifted surfaceBorder, centre of the radial
BG_OUTER = (0x01, 0x03, 0x08)  # near AppColors.background

MASTER = 2048

# Mark geometry, in mark units (outer edge of the C sits at radius 0.9).
ARC_R = 0.70  # centre-line radius of the C
ARC_W = 0.40  # stroke width
GAP_DEG = 48.0  # half-angle of the C's opening (opening faces right)
STOP_R = 0.105  # white stop dots at both ends of the C
PIN_HEAD = 0.20  # pin head radius
PIN_TIP = 0.30  # distance from head centre down to the tip
PIN_HOLE = 0.085
PIN_Y = 0.13  # head centre height
MARK_EXTENT = ARC_R + ARC_W / 2  # 0.9
# The C's opening makes it lopsided; shift right so its bounding box is centred.
MARK_DX = (MARK_EXTENT - (ARC_R * math.cos(math.radians(GAP_DEG)) + ARC_W / 2)) / 2


# --------------------------------------------------------------------------
# SDF helpers (numpy, y axis points up in mark space)
# --------------------------------------------------------------------------

def grid(w: int, h: int, cx: float, cy: float, scale: float):
    """Pixel-centre coordinates in mark units, origin at (cx, cy) px."""
    xs = (np.arange(w, dtype=np.float32) + 0.5 - cx) / scale - MARK_DX
    ys = -(np.arange(h, dtype=np.float32) + 0.5 - cy) / scale
    return np.meshgrid(xs, ys)


def cover(d: np.ndarray, scale: float) -> np.ndarray:
    """SDF (mark units) -> anti-aliased coverage 0..1."""
    return np.clip(0.5 - d * scale, 0.0, 1.0)


def sd_circle(u, v, cx, cy, r):
    return np.hypot(u - cx, v - cy) - r


def arc_ends():
    g = math.radians(GAP_DEG)
    return (ARC_R * math.cos(g), ARC_R * math.sin(g)), (ARC_R * math.cos(g), -ARC_R * math.sin(g))


def sd_arc(u, v):
    g = math.radians(GAP_DEG)
    theta = np.arctan2(v, u)
    in_arc = np.abs(theta) >= g
    d_ring = np.abs(np.hypot(u, v) - ARC_R)
    (ax, ay), (bx, by) = arc_ends()
    d_end = np.minimum(np.hypot(u - ax, v - ay), np.hypot(u - bx, v - by))
    return np.where(in_arc, d_ring, d_end) - ARC_W / 2


def sd_polygon(u, v, pts):
    """Exact SDF of a simple polygon (Inigo Quilez)."""
    d = (u - pts[0][0]) ** 2 + (v - pts[0][1]) ** 2
    s = np.ones_like(u)
    n = len(pts)
    for i in range(n):
        j = i - 1
        (vix, viy), (vjx, vjy) = pts[i], pts[j]
        ex, ey = vjx - vix, vjy - viy
        wx, wy = u - vix, v - viy
        t = np.clip((wx * ex + wy * ey) / (ex * ex + ey * ey), 0, 1)
        bx, by = wx - ex * t, wy - ey * t
        d = np.minimum(d, bx * bx + by * by)
        c1 = v >= viy
        c2 = v < vjy
        c3 = ex * wy > ey * wx
        flip = (c1 & c2 & c3) | (~c1 & ~c2 & ~c3)
        s = np.where(flip, -s, s)
    return s * np.sqrt(d)


def sd_pin(u, v):
    """Map pin: circle head plus a tangent cone down to a point, with a hole."""
    cx, cy, a = 0.0, PIN_Y, PIN_HEAD
    tip = (cx, cy - PIN_TIP - a)
    h = cy - tip[1]
    alpha = math.asin(a / h)
    # tangent points on the head circle as seen from the tip
    ang = math.pi / 2 - alpha
    p1 = (cx + a * math.sin(ang), cy - a * math.cos(ang))
    p2 = (cx - a * math.sin(ang), cy - a * math.cos(ang))
    head = sd_circle(u, v, cx, cy, a)
    cone = sd_polygon(u, v, [tip, p1, (cx, cy), p2])
    body = np.minimum(head, cone)
    hole = sd_circle(u, v, cx, cy, PIN_HOLE)
    return np.maximum(body, -hole)


# --------------------------------------------------------------------------
# Layers
# --------------------------------------------------------------------------

def lerp(c0, c1, t):
    t = t[..., None]
    return np.array(c0, np.float32) * (1 - t) + np.array(c1, np.float32) * t


def over(dst_rgb, dst_a, src_rgb, src_a):
    """Straight-alpha 'over' compositing, all float 0..255 / 0..1."""
    out_a = src_a + dst_a * (1 - src_a)
    safe = np.where(out_a > 0, out_a, 1)[..., None]
    out_rgb = (src_rgb * src_a[..., None] + dst_rgb * (dst_a * (1 - src_a))[..., None]) / safe
    return out_rgb, out_a


def mark_layers(w, h, cx, cy, scale, simple=False):
    """Return (rgb, alpha) of the mark (with glow) on transparency.

    simple=True drops the pin and stop dots for icons under ~24 px.
    """
    u, v = grid(w, h, cx, cy, scale)
    d_arc = sd_arc(u, v)
    d_pin = sd_pin(u, v)
    (ax, ay), (bx, by) = arc_ends()
    d_stops = np.minimum(sd_circle(u, v, ax, ay, STOP_R), sd_circle(u, v, bx, by, STOP_R))

    a_arc = cover(d_arc, scale)
    a_pin = cover(d_pin, scale)
    a_stop = cover(d_stops, scale) * a_arc
    if simple:
        a_pin = np.zeros_like(a_pin)
        a_stop = np.zeros_like(a_stop)

    # Conic gradient along the route: top stop (neon) -> left -> bottom stop (deep)
    g = GAP_DEG
    theta = np.degrees(np.arctan2(v, u)) % 360.0
    t = np.clip((theta - g) / (360.0 - 2 * g), 0, 1)
    # inside the opening wedge, snap to whichever end is nearer
    in_gap = (theta < g) | (theta > 360 - g)
    t = np.where(in_gap, np.where(v >= 0, 0.0, 1.0), t)
    arc_rgb = lerp(NEON_BLUE, DEEP_BLUE, t.astype(np.float32))

    # Glow: blurred silhouette, neon tinted
    sil = np.maximum(a_arc, a_pin)
    sil_img = Image.fromarray((sil * 255).astype(np.uint8))
    glow_wide = np.asarray(sil_img.filter(ImageFilter.GaussianBlur(scale * 0.16)), np.float32) / 255
    glow_tight = np.asarray(sil_img.filter(ImageFilter.GaussianBlur(scale * 0.05)), np.float32) / 255
    glow_a = np.clip(glow_wide * 0.55 + glow_tight * 0.35, 0, 1)

    rgb = np.zeros((h, w, 3), np.float32)
    a = np.zeros((h, w), np.float32)
    rgb, a = over(rgb, a, np.broadcast_to(np.array(NEON_BLUE, np.float32), rgb.shape), glow_a)
    rgb, a = over(rgb, a, arc_rgb, a_arc)
    white = np.broadcast_to(np.array(WHITE, np.float32), rgb.shape)
    rgb, a = over(rgb, a, white, a_stop)
    rgb, a = over(rgb, a, white, a_pin)
    return rgb, a


def mono_mark(w, h, cx, cy, scale):
    """Single-colour silhouette for Android 13 themed icons (no glow)."""
    u, v = grid(w, h, cx, cy, scale)
    (ax, ay), (bx, by) = arc_ends()
    d_stops = np.minimum(sd_circle(u, v, ax, ay, STOP_R), sd_circle(u, v, bx, by, STOP_R))
    a_arc = cover(sd_arc(u, v), scale) * (1 - cover(d_stops, scale))
    a_pin = cover(sd_pin(u, v), scale)
    return np.maximum(a_arc, a_pin)


def background(w, h, cx=None, cy=None, radius=None):
    """Dark radial gradient, slightly brighter behind the mark."""
    cx = w / 2 if cx is None else cx
    cy = h / 2 if cy is None else cy
    radius = max(w, h) * 0.75 if radius is None else radius
    xs = np.arange(w, dtype=np.float32) + 0.5
    ys = np.arange(h, dtype=np.float32) + 0.5
    X, Y = np.meshgrid(xs, ys)
    r = np.clip(np.hypot(X - cx, Y - cy) / radius, 0, 1)
    t = r ** 1.4
    return lerp(BG_INNER, BG_OUTER, t)


def to_image(rgb, a=None) -> Image.Image:
    rgb8 = np.clip(rgb + 0.5, 0, 255).astype(np.uint8)
    if a is None:
        return Image.fromarray(rgb8, "RGB")
    a8 = np.clip(a * 255 + 0.5, 0, 255).astype(np.uint8)
    return Image.fromarray(np.dstack([rgb8, a8]), "RGBA")


def rounded_mask(n, inset_frac, corner_frac):
    """Rounded-square coverage (for legacy / web icons)."""
    xs = np.arange(n, dtype=np.float32) + 0.5 - n / 2
    X, Y = np.meshgrid(xs, xs)
    half = n / 2 * (1 - 2 * inset_frac)
    rad = n * corner_frac
    qx = np.abs(X) - (half - rad)
    qy = np.abs(Y) - (half - rad)
    d = np.hypot(np.maximum(qx, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qx, qy), 0) - rad
    return np.clip(0.5 - d, 0, 1)


# --------------------------------------------------------------------------
# Master compositions (all MASTER x MASTER)
# --------------------------------------------------------------------------

def full_bleed(mark_radius_frac: float, n: int = MASTER, simple=False) -> Image.Image:
    """Opaque square: background plus the mark (outer radius = frac * n)."""
    scale = mark_radius_frac * n / MARK_EXTENT
    bg = background(n, n)
    m_rgb, m_a = mark_layers(n, n, n / 2, n / 2, scale, simple)
    rgb, _ = over(bg, np.ones((n, n), np.float32), m_rgb, m_a)
    return to_image(rgb)


def rounded_icon(mark_radius_frac: float, inset=0.0, corner=0.22, n: int = MASTER, simple=False) -> Image.Image:
    """Rounded-square icon on transparency (legacy Android, web)."""
    img = full_bleed(mark_radius_frac, n, simple)
    a = rounded_mask(n, inset, corner)
    rgb = np.asarray(img, np.float32)
    # faint top highlight border to lift the tile off dark launchers
    edge = rounded_mask(n, inset, corner) - rounded_mask(n, inset + 0.006, corner * 0.97)
    edge = np.clip(edge, 0, 1)
    ys = np.linspace(1, 0, n, dtype=np.float32)[:, None]
    rgb, _ = over(rgb, np.ones_like(a), np.broadcast_to(np.array(NEON_BLUE, np.float32), rgb.shape),
                  edge * 0.28 * ys)
    return to_image(rgb, a)


def adaptive_foreground(n: int = MASTER) -> Image.Image:
    # 108dp canvas; keep the mark inside a 27dp radius (safe zone is 33dp).
    scale = 0.25 * n / MARK_EXTENT
    rgb, a = mark_layers(n, n, n / 2, n / 2, scale)
    return to_image(rgb, a)


def adaptive_monochrome(n: int = MASTER) -> Image.Image:
    scale = 0.25 * n / MARK_EXTENT
    a = mono_mark(n, n, n / 2, n / 2, scale)
    return to_image(np.full((n, n, 3), 255, np.float32), a)


def adaptive_background(n: int = MASTER) -> Image.Image:
    return to_image(background(n, n, radius=n * 0.62))


def down(img: Image.Image, size) -> Image.Image:
    if isinstance(size, int):
        size = (size, size)
    return img.resize(size, Image.LANCZOS)


# --------------------------------------------------------------------------
# Feature graphic
# --------------------------------------------------------------------------

def find_font(names):
    for p in names:
        if Path(p).exists():
            return p
    raise SystemExit("No suitable bold font found; install fonts-dejavu-core")


BOLD_FONTS = [
    "/usr/share/fonts/opentype/inter/InterDisplay-Bold.otf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
]
REG_FONTS = [
    "/usr/share/fonts/opentype/inter/InterDisplay-Medium.otf",
    "/usr/share/fonts/opentype/inter/Inter-Medium.otf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
]


def feature_graphic() -> Image.Image:
    ss = 2  # supersample
    W, H = 1024 * ss, 500 * ss
    mark_cx, mark_cy = 290 * ss, 250 * ss
    bg = background(W, H, cx=mark_cx, cy=mark_cy, radius=W * 0.75)

    # faint dotted route sweeping across the background
    route = Image.new("L", (W, H), 0)
    dr = ImageDraw.Draw(route)
    pts = []
    for i in range(0, 241):
        x = -40 * ss + i * (W + 80 * ss) / 240
        y = H * 0.80 - math.sin(i / 240 * math.pi * 1.15 + 0.2) * H * 0.42
        pts.append((x, y))
    for i in range(0, len(pts), 6):
        x, y = pts[i]
        r = 2.2 * ss
        dr.ellipse([x - r, y - r, x + r, y + r], fill=255)
    route_a = np.asarray(route.filter(ImageFilter.GaussianBlur(0.6 * ss)), np.float32) / 255 * 0.22
    rgb, a = over(bg, np.ones((H, W), np.float32),
                  np.broadcast_to(np.array(NEON_BLUE, np.float32), bg.shape), route_a)

    scale = 145 * ss / MARK_EXTENT
    m_rgb, m_a = mark_layers(W, H, mark_cx, mark_cy, scale)
    rgb, a = over(rgb, a, m_rgb, m_a)
    img = to_image(rgb)

    draw = ImageDraw.Draw(img)
    bold = ImageFont.truetype(find_font(BOLD_FONTS), 150 * ss)
    reg = ImageFont.truetype(find_font(REG_FONTS), 40 * ss)
    tx = 505 * ss
    # Baseline-align "Car" + "ta" like the in-app wordmark
    asc, _ = bold.getmetrics()
    word_top = 122 * ss
    w_car = draw.textlength("Car", font=bold)
    # soft glow behind the wordmark
    glow = Image.new("L", (W, H), 0)
    ImageDraw.Draw(glow).text((tx, word_top), "Carta", font=bold, fill=255)
    glow_a = np.asarray(glow.filter(ImageFilter.GaussianBlur(18 * ss)), np.float32) / 255 * 0.45
    base = np.asarray(img, np.float32)
    rgb2, _ = over(base, np.ones((H, W), np.float32),
                   np.broadcast_to(np.array(NEON_BLUE, np.float32), base.shape), glow_a)
    img = to_image(rgb2)
    draw = ImageDraw.Draw(img)
    draw.text((tx, word_top), "Car", font=bold, fill=NEON_BLUE)
    draw.text((tx + w_car, word_top), "ta", font=bold, fill=DEEP_BLUE)
    draw.text((tx + 6 * ss, word_top + asc + 12 * ss), "Your evening, planned.", font=reg, fill=WHITE)
    small = ImageFont.truetype(find_font(REG_FONTS), 26 * ss)
    draw.text((tx + 6 * ss, word_top + asc + 70 * ss), "AI itineraries for Indian cities",
              font=small, fill=TEXT_SECONDARY)
    return img.resize((1024, 500), Image.LANCZOS).convert("RGB")


# --------------------------------------------------------------------------
# Output
# --------------------------------------------------------------------------

ANDROID_DENSITIES = {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}

ADAPTIVE_XML = """<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_launcher_background" />
    <foreground android:drawable="@mipmap/ic_launcher_foreground" />
    <monochrome android:drawable="@mipmap/ic_launcher_monochrome" />
</adaptive-icon>
"""

# Icon masters, shared by all outputs
LEGACY_MARK = 0.30  # outer radius of the C as a fraction of icon width
IOS_MARK = 0.32
WEB_MASKABLE_MARK = 0.27  # inside the 40% (80% diameter) safe circle
PLAY_MARK = 0.31


def write_png(img: Image.Image, path: Path):
    path.parent.mkdir(parents=True, exist_ok=True)
    img.save(path, "PNG", optimize=True)
    print(f"wrote {path.relative_to(REPO)}  {img.size[0]}x{img.size[1]} {img.mode}")


def generate_all():
    legacy = rounded_icon(LEGACY_MARK, inset=0.02, corner=0.21)
    fg = adaptive_foreground()
    mono = adaptive_monochrome()
    bgm = adaptive_background()
    ios = full_bleed(IOS_MARK)
    maskable = full_bleed(WEB_MASKABLE_MARK)
    play = full_bleed(PLAY_MARK)

    # Android legacy + adaptive layers
    for dens, k in ANDROID_DENSITIES.items():
        d = RES / f"mipmap-{dens}"
        write_png(down(legacy, round(48 * k)), d / "ic_launcher.png")
        write_png(down(fg, round(108 * k)), d / "ic_launcher_foreground.png")
        write_png(down(mono, round(108 * k)), d / "ic_launcher_monochrome.png")
        write_png(down(bgm, round(108 * k)).convert("RGB"), d / "ic_launcher_background.png")
    xml = RES / "mipmap-anydpi-v26" / "ic_launcher.xml"
    xml.parent.mkdir(parents=True, exist_ok=True)
    xml.write_text(ADAPTIVE_XML)
    print(f"wrote {xml.relative_to(REPO)}")

    # iOS: every PNG in the appiconset, at the size its filename asks for
    ios_simple = full_bleed(IOS_MARK + 0.04, simple=True)
    for png in sorted(IOS.glob("Icon-App-*.png")):
        stem = png.stem.replace("Icon-App-", "")  # e.g. 83.5x83.5@2x
        pts, mult = stem.split("@")
        px = round(float(pts.split("x")[0]) * int(mult.rstrip("x")))
        write_png(down(ios_simple if px < 24 else ios, px).convert("RGB"), png)

    # Web
    write_png(down(rounded_icon(0.38, inset=0.0, corner=0.22, simple=True), 16), WEB / "favicon.png")
    web_icon = rounded_icon(LEGACY_MARK, inset=0.0, corner=0.21)
    write_png(down(web_icon, 192), WEB / "icons" / "Icon-192.png")
    write_png(down(web_icon, 512), WEB / "icons" / "Icon-512.png")
    write_png(down(maskable, 192), WEB / "icons" / "Icon-maskable-192.png")
    write_png(down(maskable, 512), WEB / "icons" / "Icon-maskable-512.png")

    # Play Store: 512x512 32-bit PNG (Play applies its own mask and shadow)
    write_png(down(play, 512).convert("RGBA"), STORE / "play-icon-512.png")
    write_png(feature_graphic(), STORE / "feature-graphic-1024x500.png")


def preview(out: Path):
    """Review sheets for eyeballing the design."""
    out.mkdir(parents=True, exist_ok=True)
    legacy = rounded_icon(LEGACY_MARK, inset=0.02, corner=0.21)
    down(legacy, 512).save(out / "legacy_512.png")
    # 48 px, then blown up with nearest so pixels are visible
    small = down(legacy, 48)
    small.save(out / "legacy_48.png")
    small.resize((384, 384), Image.NEAREST).save(out / "legacy_48_zoom.png")

    # Adaptive composite under circle and squircle masks (72dp viewport of 108dp)
    n = 432
    comp = Image.alpha_composite(down(adaptive_background(), n).convert("RGBA"),
                                 down(adaptive_foreground(), n))
    view = comp.crop((n // 6, n // 6, n - n // 6, n - n // 6))  # visible 72/108
    m = view.size[0]
    circle = Image.new("L", (m, m), 0)
    ImageDraw.Draw(circle).ellipse([0, 0, m - 1, m - 1], fill=255)
    sq = Image.fromarray((rounded_mask(m, 0, 0.32) * 255).astype(np.uint8))
    sheet = Image.new("RGBA", (m * 3 + 80, m + 40), (235, 235, 240, 255))
    for i, mask in enumerate([circle, sq]):
        tile = view.copy()
        tile.putalpha(mask)
        sheet.alpha_composite(tile, (20 + i * (m + 20), 20))
    mono = down(adaptive_monochrome(), n).crop((n // 6, n // 6, n - n // 6, n - n // 6))
    tinted = Image.new("RGBA", (m, m), (40, 60, 90, 255))
    tinted.putalpha(circle)
    fgm = Image.new("RGBA", (m, m), (190, 215, 255, 255))
    fgm.putalpha(Image.fromarray((np.asarray(mono)[..., 3] * (np.asarray(circle) / 255)).astype(np.uint8)))
    tinted.alpha_composite(fgm)
    sheet.alpha_composite(tinted, (20 + 2 * (m + 20), 20))
    sheet.save(out / "adaptive_masks.png")
    # same at 48 px
    small_sheet = sheet.resize((sheet.size[0] * 48 // m, sheet.size[1] * 48 // m), Image.LANCZOS)
    small_sheet.save(out / "adaptive_masks_48.png")
    feature_graphic().save(out / "feature.png")
    down(full_bleed(IOS_MARK), 512).save(out / "ios_512.png")
    down(full_bleed(WEB_MASKABLE_MARK), 512).save(out / "maskable_512.png")
    down(rounded_icon(0.38, inset=0.0, corner=0.22, simple=True), 16).resize((256, 256), Image.NEAREST).save(out / "favicon_zoom.png")
    print(f"previews in {out}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--preview", type=Path, help="write review sheets here instead of the repo")
    args = ap.parse_args()
    if args.preview:
        preview(args.preview)
    else:
        generate_all()
