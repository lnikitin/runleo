#!/usr/bin/env python3
"""Draws the picture themes as SVG and renders them to design/assets/themes.

Every scene is drawn twice, tall for phones and wide for computers. Task cards cover the upper part of the screen, so
the interesting things stand in the lower third, and the sky stays dark enough for white text.
Needs rsvg-convert and ImageMagick.
"""
import json
import math
import random
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).parents[2]
sys.path.insert(0, str(ROOT / "design"))
import icon  # noqa: E402  the constellation is the one of the icon
XCODE = {"author": "xcode", "version": 1}
SIZES = {"tall": (1080, 2160), "wide": (2400, 1500)}


def grad(id_, stops, x2=0, y2=1):
    s = "".join(f'<stop offset="{o}" stop-color="{c}" stop-opacity="{a}"/>' for o, c, a in
                [(x + (1,))[:3] for x in stops])
    return f'<linearGradient id="{id_}" x1="0" y1="0" x2="{x2}" y2="{y2}">{s}</linearGradient>'


def path(d, fill="none", **kw):
    extra = "".join(f' {k.replace("_", "-")}="{v}"' for k, v in kw.items())
    return f'<path d="{d}" fill="{fill}"{extra}/>'


def ridge(w, h, base, amp, step, rnd, color, peaks=False):
    """A hill line across the whole picture, closed at the bottom."""
    x, pts = -step, []
    while x < w + step * 2:
        pts.append((x, base - rnd.uniform(0, amp)))
        x += step * rnd.uniform(.7, 1.3)
    d = f"M{pts[0][0]:.0f},{h} L{pts[0][0]:.0f},{pts[0][1]:.0f}"
    for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
        m = (x0 + x1) / 2
        d += f" L{x1:.0f},{y1:.0f}" if peaks else f" C{m:.0f},{y0:.0f} {m:.0f},{y1:.0f} {x1:.0f},{y1:.0f}"
    return path(d + f" V{h} Z", color)


# ---------- Philippines: a vinta under its striped sail, limestone islands, the sun with eight rays ----------


def philippines(w, h):
    r, u = random.Random(7), h / 1000
    hz, cx = h * .70, w * (.47 if w < h else .66)
    o = ["<defs>", grad("sky", [(0, "#0E2F56"), (.38, "#1B5E7E"), (.66, "#C8624F"), (.88, "#EE9A4D"), (1, "#F8C36B")]),
         grad("sea", [(0, "#D98A58"), (.12, "#2B7F8C"), (.5, "#125A74"), (1, "#0A3350")]),
         f'<radialGradient id="glow"><stop offset="0" stop-color="#FFE9A8" stop-opacity=".85"/>'
         f'<stop offset="1" stop-color="#FFC35A" stop-opacity="0"/></radialGradient>', "</defs>",
         f'<rect width="{w}" height="{hz}" fill="url(#sky)"/>']
    sr, sy = 62 * u, hz - 34 * u
    o.append(f'<circle cx="{cx}" cy="{sy}" r="{250 * u}" fill="url(#glow)"/>')
    for i in range(8):
        for da, ln in ((0, 2.55), (-.13, 2.15), (.13, 2.15)):
            a = i * math.pi / 4 + da
            t = .045
            p = [(cx + math.cos(a - t) * sr * 1.22, sy + math.sin(a - t) * sr * 1.22),
                 (cx + math.cos(a) * sr * ln, sy + math.sin(a) * sr * ln),
                 (cx + math.cos(a + t) * sr * 1.22, sy + math.sin(a + t) * sr * 1.22)]
            o.append(path("M" + " L".join(f"{x:.1f},{y:.1f}" for x, y in p) + "Z", "#FFE39A", opacity=".8"))
    o.append(f'<circle cx="{cx}" cy="{sy}" r="{sr}" fill="#FFE7A3"/>')
    # Clouds
    for _ in range(5 if w < h else 9):
        x, y, l = r.uniform(0, w), r.uniform(h * .40, h * .60), r.uniform(120, 260) * u
        o.append(f'<rect x="{x - l / 2:.0f}" y="{y:.0f}" width="{l:.0f}" height="{9 * u:.0f}" rx="{5 * u}" fill="#FFD9B0" opacity=".28"/>')
        o.append(f'<rect x="{x - l / 5:.0f}" y="{y + 15 * u:.0f}" width="{l * .8:.0f}" height="{7 * u:.0f}" rx="{4 * u}" fill="#FFD9B0" opacity=".2"/>')

    # Limestone islands: steep sides, rounded green tops
    def island(x, ww, hh, rock, green):
        n = max(3, int(ww / (34 * u)))
        tops = [hz - hh * math.sin(math.pi * (i + .6) / (n + .2)) * r.uniform(.72, 1.05) for i in range(n)]
        d, g = f"M{x:.0f},{hz + 1:.0f}", ""
        s = ww / n
        for i, t in enumerate(tops):
            a = x + i * s
            d += f" L{a + s * .10:.0f},{t + 16 * u:.0f} Q{a + s * .5:.0f},{t - 16 * u:.0f} {a + s * .9:.0f},{t + 16 * u:.0f}"
            g += (f"M{a + s * .02:.0f},{t + 30 * u:.0f} Q{a + s * .5:.0f},{t - 32 * u:.0f} {a + s * .98:.0f},{t + 30 * u:.0f} "
                  f"Q{a + s * .7:.0f},{t + 20 * u:.0f} {a + s * .5:.0f},{t + 34 * u:.0f} Q{a + s * .3:.0f},{t + 18 * u:.0f} {a + s * .02:.0f},{t + 30 * u:.0f}Z ")
        o.append(path(d + f" L{x + ww:.0f},{hz + 1:.0f}Z", rock))
        o.append(path(g, green))

    far, near = ("#8A5F6B", "#6F5A62"), ("#3B4B5C", "#245A4C")
    if w < h:
        island(-60 * u, 190 * u, 120 * u, *far)
        island(w - 120 * u, 230 * u, 90 * u, *far)
        island(-90 * u, 150 * u, 175 * u, *near)
    else:
        island(w * .22, 300 * u, 100 * u, *far)
        island(w * .82, 340 * u, 120 * u, *far)
        island(-60 * u, 360 * u, 190 * u, *near)
    o.append(f'<rect y="{hz}" width="{w}" height="{h - hz}" fill="url(#sea)"/>')
    # Sun path and ripples
    for i in range(26):
        t = i / 26
        y = hz + 6 * u + (h - hz) * t ** 1.25 * .8
        l = (26 + 120 * t) * u * r.uniform(.6, 1.2)
        o.append(f'<rect x="{cx - l / 2 + r.uniform(-24, 24) * u * (.4 + t):.0f}" y="{y:.0f}" width="{l:.0f}" height="{(2.4 + 3 * t) * u:.1f}" rx="{3 * u}" fill="#FFE0A0" opacity="{.75 - .5 * t:.2f}"/>')
    for _ in range(34 if w < h else 80):
        t = r.random()
        y, l = hz + 14 * u + (h - hz) * t, (30 + 90 * t) * u
        o.append(f'<rect x="{r.uniform(-40, w):.0f}" y="{y:.0f}" width="{l:.0f}" height="{(1.6 + 2 * t) * u:.1f}" rx="{2 * u}" fill="#BFE8E4" opacity=".16"/>')

    # The vinta
    def vinta(x, y, k):
        k *= u
        P = lambda *a: " ".join(f"{x + p * k:.1f},{y + q * k:.1f}" for p, q in a)
        colors = ["#D7263D", "#F6C445", "#1B998B", "#F4F1DE", "#2E5EAA", "#E8742C", "#7A3E9D", "#F6C445", "#D7263D"]
        n = len(colors)
        a, b, c = (-78, -26), (78, -196), (66, -20)  # tack, peak, clew of the triangular sail
        for i, col in enumerate(colors):
            t0, t1 = i / n, (i + 1) / n
            top = lambda t: (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)
            bot = lambda t: (a[0] + (c[0] - a[0]) * t, a[1] + (c[1] - a[1]) * t)
            o.append(path("M" + P(top(t0)) + " L" + P(top(t1)) + " L" + P(bot(t1)) + " L" + P(bot(t0)) + "Z", col))
        o.append(path("M" + P(a, b, c, a), "none", stroke="#3A2418", stroke_width=f"{3 * k:.1f}", stroke_linejoin="round"))
        o.append(path("M" + P((4, 0), (10, -150)), stroke="#3A2418", stroke_width=f"{4 * k:.1f}"))
        o.append(path(f"M{P((-120, -22))} Q{P((0, 34))} {P((122, -26))} Q{P((70, 14))} {P((0, 16))} Q{P((-70, 14))} {P((-120, -22))}Z", "#5B2E1C"))
        o.append(path(f"M{P((-104, -12))} Q{P((0, 24))} {P((106, -15))}", stroke="#F6C445", stroke_width=f"{2.6 * k:.1f}"))
        for ax in (-46, 46):
            o.append(path(f"M{P((ax, 2))} Q{P((ax + 4, 6))} {P((ax + 8, 26))}", stroke="#3A2418", stroke_width=f"{3 * k:.1f}"))
        o.append(path(f"M{P((-92, 24))} Q{P((6, 34))} {P((108, 22))}", stroke="#E9C08A", stroke_width=f"{4.4 * k:.1f}", stroke_linecap="round"))
        for i in range(4):
            o.append(f'<rect x="{x - (90 - i * 18) * k:.0f}" y="{y + (38 + i * 9) * k:.0f}" width="{(180 - i * 36) * k:.0f}" height="{3 * k:.1f}" rx="{2 * k:.1f}" fill="#0A3350" opacity=".35"/>')

    vinta(w * .36 if w < h else w * .45, h * (.86 if w < h else .815), .98 if w < h else 1.12)
    if w > h:
        vinta(w * .80, h * .765, .5)

    # Palm in the corner
    def palm(x, y, k, lean):
        k *= u
        tx, ty = x + lean * k, y - 400 * k
        o.append(path(f"M{x - 13 * k:.0f},{y:.0f} Q{x + lean * .15 * k:.0f},{y - 220 * k:.0f} {tx - 5 * k:.0f},{ty:.0f} L{tx + 6 * k:.0f},{ty:.0f} "
                      f"Q{x + lean * .15 * k + 22 * k:.0f},{y - 210 * k:.0f} {x + 15 * k:.0f},{y:.0f}Z", "#0B2233"))
        for ang in (-172, -148, -118, -84, -52, -22, 6, 172):
            a, ln = math.radians(ang), 175 * k
            ex, ey = tx + math.cos(a) * ln, ty + math.sin(a) * ln * .75 + 70 * k
            mx, my = tx + math.cos(a) * ln * .6, ty + math.sin(a) * ln * .95 - 18 * k
            leaf = f"M{tx:.0f},{ty:.0f} Q{mx:.0f},{my:.0f} {ex:.0f},{ey:.0f}"
            o.append(path(leaf, stroke="#0B2233", stroke_width=f"{3.4 * k:.1f}"))
            for i in range(3, 27):
                t = i / 26
                px = (1 - t) ** 2 * tx + 2 * t * (1 - t) * mx + t * t * ex
                py = (1 - t) ** 2 * ty + 2 * t * (1 - t) * my + t * t * ey
                q = 50 * k * math.sin(math.pi * min(1, t * .9 + .12)) + 6 * k
                dx = math.cos(a) * q * .55
                o.append(path(f"M{px:.1f},{py:.1f} l{dx - 5 * k:.1f},{q:.1f} M{px:.1f},{py:.1f} l{dx + 9 * k:.1f},{q * .55:.1f}", stroke="#0B2233", stroke_width=f"{3 * k:.1f}", stroke_linecap="round"))
        for dx in (-9, 3, 12):
            o.append(f'<circle cx="{tx + dx * k:.0f}" cy="{ty + 12 * k:.0f}" r="{9 * k:.1f}" fill="#13293A"/>')

    if w < h:
        palm(w + 10 * u, h * 1.01, .92, -48)
    else:
        palm(w * .955, h * 1.02, 1.25, -70)
        palm(w * 1.0, h * 1.02, 1.0, -34)
    return o


# ---------- Uzbekistan: a madrasa with ribbed turquoise domes under a sky of eight-pointed stars ----------


def uzbekistan(w, h):
    u, cx = h / 1000, w / 2
    o = ["<defs>", grad("sky", [(0, "#0A2447"), (.36, "#0D4C6E"), (.62, "#1E8C93"), (.80, "#E2B477"), (1, "#EBC48C")]),
         grad("dome", [(0, "#0C6F83"), (.45, "#2BB7B8"), (.7, "#1C98A3"), (1, "#0A5468")], 1, 0),
         grad("wall", [(0, "#E3BD84"), (1, "#C79457")]), grad("side", [(0, "#D2A468"), (1, "#B3803F")]),
         grad("ground", [(0, "#B98550"), (1, "#6E4527")]),
         grad("fade", [(0, "#fff", .95), (.55, "#fff", .5), (1, "#fff", 0)]),
         f'<mask id="m"><rect width="{w}" height="{h * .62}" fill="url(#fade)"/></mask>', "</defs>",
         f'<rect width="{w}" height="{h}" fill="url(#sky)"/>']
    # Girih: eight-pointed stars joined by crosses
    s = 92 * u
    g = []
    for i in range(-1, int(w / s) + 2):
        for j in range(-1, int(h * .62 / s) + 1):
            x, y = cx + (i - int(w / s / 2)) * s, j * s + s * .5
            pts = []
            for k in range(16):
                a, rr = k * math.pi / 8, s * (.5 if k % 2 == 0 else .382)
                pts.append(f"{x + math.cos(a) * rr:.1f},{y + math.sin(a) * rr:.1f}")
            g.append("M" + " L".join(pts) + "Z")
            pts = []
            for k in range(16):
                a, rr = k * math.pi / 8, s * (.24 if k % 2 == 0 else .15)
                pts.append(f"{x + math.cos(a) * rr:.1f},{y + math.sin(a) * rr:.1f}")
            g.append("M" + " L".join(pts) + "Z")
    o.append(f'<g mask="url(#m)" opacity=".34">{path(" ".join(g), "none", stroke="#8FE3DC", stroke_width=f"{1.7 * u:.1f}")}</g>')
    base = h * .885
    # Distant hills and town
    r = random.Random(3)
    o.append(ridge(w, h, base - 38 * u, 46 * u, 150 * u, r, "#C98F5E"))
    o.append(ridge(w, h, base - 14 * u, 22 * u, 90 * u, r, "#B77D4B"))

    def star8(x, y, rr, fill):
        p = " L".join(f"{x + math.cos(k * math.pi / 8) * rr * (1 if k % 2 == 0 else .7):.1f},{y + math.sin(k * math.pi / 8) * rr * (1 if k % 2 == 0 else .7):.1f}" for k in range(16))
        return path(f"M{p}Z", fill)

    def band(x, y, ww, hh, dark="#12526B", light="#35B8B5"):
        o.append(f'<rect x="{x:.1f}" y="{y:.1f}" width="{ww:.1f}" height="{hh:.1f}" fill="{dark}"/>')
        n = max(1, round(ww / hh))
        for i in range(n):
            c = x + (i + .5) * ww / n
            q = hh * .36
            o.append(path(f"M{c:.1f},{y + hh / 2 - q:.1f} l{q:.1f},{q:.1f} l{-q:.1f},{q:.1f} l{-q:.1f},{-q:.1f}Z", light if i % 2 else "#F0D9A8"))

    def arch(x, y, ww, hh, fill):
        """Pointed arch standing on y."""
        t = y - hh
        return path(f"M{x - ww / 2:.1f},{y:.1f} V{t + ww * .52:.1f} Q{x - ww / 2:.1f},{t + ww * .16:.1f} {x:.1f},{t:.1f} "
                    f"Q{x + ww / 2:.1f},{t + ww * .16:.1f} {x + ww / 2:.1f},{t + ww * .52:.1f} V{y:.1f}Z", fill)

    def dome(x, y, rr, drum):
        dw = rr * .86
        o.append(f'<rect x="{x - dw:.1f}" y="{y - drum:.1f}" width="{dw * 2:.1f}" height="{drum:.1f}" fill="url(#wall)"/>')
        band(x - dw, y - drum * .72, dw * 2, drum * .36)
        t = y - drum
        shape = (f"M{x - dw:.1f},{t:.1f} C{x - rr * 1.18:.1f},{t - rr * .55:.1f} {x - rr * .72:.1f},{t - rr * 1.25:.1f} {x:.1f},{t - rr * 1.62:.1f} "
                 f"C{x + rr * .72:.1f},{t - rr * 1.25:.1f} {x + rr * 1.18:.1f},{t - rr * .55:.1f} {x + dw:.1f},{t:.1f}Z")
        o.append(path(shape, "url(#dome)"))
        for i in range(-4, 5):
            f = i / 4.6
            o.append(path(f"M{x + dw * f:.1f},{t:.1f} C{x + rr * 1.16 * f:.1f},{t - rr * .55:.1f} {x + rr * .70 * f:.1f},{t - rr * 1.22:.1f} {x:.1f},{t - rr * 1.60:.1f}",
                          stroke="#0A4A5E", stroke_width=f"{1.8 * u:.1f}", opacity=".55"))
        o.append(path(f"M{x:.1f},{t - rr * 1.60:.1f} v{-rr * .24:.1f}", stroke="#F2CF7A", stroke_width=f"{3 * u:.1f}", stroke_linecap="round"))
        o.append(f'<circle cx="{x:.1f}" cy="{t - rr * 1.74:.1f}" r="{4.2 * u:.1f}" fill="#F2CF7A"/>')

    def minaret(x, y, ww, hh):
        o.append(path(f"M{x - ww / 2:.1f},{y:.1f} L{x - ww * .38:.1f},{y - hh:.1f} H{x + ww * .38:.1f} L{x + ww / 2:.1f},{y:.1f}Z", "url(#side)"))
        for i in range(6):
            t = (i + .6) / 6.6
            hw = ww * (.5 - .12 * t)
            band(x - hw, y - hh * t - 9 * u, hw * 2, 12 * u)
        o.append(f'<rect x="{x - ww * .52:.1f}" y="{y - hh - 13 * u:.1f}" width="{ww * 1.04:.1f}" height="{13 * u:.1f}" rx="{2 * u}" fill="#E8C68F"/>')
        o.append(path(f"M{x - ww * .36:.1f},{y - hh - 13 * u:.1f} Q{x - ww * .4:.1f},{y - hh - 34 * u:.1f} {x:.1f},{y - hh - 44 * u:.1f} Q{x + ww * .4:.1f},{y - hh - 34 * u:.1f} {x + ww * .36:.1f},{y - hh - 13 * u:.1f}Z", "url(#dome)"))

    def madrasa(x, k):
        W, H = 210 * u * k, 205 * u * k
        wing, wh = 120 * u * k, 104 * u * k
        dome(x - 132 * u * k, base - wh + 2, 42 * u * k, 40 * u * k)
        dome(x + 132 * u * k, base - wh + 2, 42 * u * k, 40 * u * k)
        for side in (-1, 1):
            x0 = x + side * W / 2 - (wing if side < 0 else 0)
            o.append(f'<rect x="{x0:.1f}" y="{base - wh:.1f}" width="{wing:.1f}" height="{wh:.1f}" fill="url(#side)"/>')
            band(x0, base - wh, wing, 11 * u * k)
            for row in range(2):
                for i in range(3):
                    ax, ay = x0 + (i + .5) * wing / 3, base - 6 * u * k - row * 46 * u * k
                    o.append(arch(ax, ay, 27 * u * k, 38 * u * k, "#1D7F8E"))
                    o.append(arch(ax, ay, 19 * u * k, 30 * u * k, "#5B371F"))
        o.append(f'<rect x="{x - W / 2:.1f}" y="{base - H:.1f}" width="{W:.1f}" height="{H:.1f}" fill="url(#wall)"/>')
        b = 13 * u * k
        band(x - W / 2 + b * .5, base - H + b * .5, W - b, b)
        for side in (-1, 1):
            xx = x + side * (W / 2 - b) - b / 2
            o.append(f'<rect x="{xx:.1f}" y="{base - H + b * 1.5:.1f}" width="{b:.1f}" height="{H - b * 1.5:.1f}" fill="#12526B"/>')
            for i in range(int((H - b * 1.5) / b)):
                yy = base - H + b * (2 + i)
                q = b * .36
                o.append(path(f"M{xx + b / 2:.1f},{yy - q:.1f} l{q:.1f},{q:.1f} l{-q:.1f},{q:.1f} l{-q:.1f},{-q:.1f}Z", "#35B8B5" if i % 2 else "#F0D9A8"))
        o.append(f'<rect x="{x - W * .37:.1f}" y="{base - H * .88:.1f}" width="{W * .74:.1f}" height="{H * .88:.1f}" fill="#1B8794"/>')
        for sx in (-1, 1):
            o.append(star8(x + sx * W * .27, base - H * .79, 13 * u * k, "#F0D9A8"))
            o.append(star8(x + sx * W * .27, base - H * .79, 7 * u * k, "#12526B"))
        o.append(arch(x, base, W * .60, H * .80, "#F0D9A8"))
        o.append(arch(x, base, W * .55, H * .765, "#8A5A30"))
        o.append(arch(x, base, W * .40, H * .56, "#5B371F"))
        o.append(arch(x, base, W * .17, H * .27, "#F6C667"))
        minaret(x - W / 2 - wing - 13 * u * k, base, 34 * u * k, 262 * u * k)
        minaret(x + W / 2 + wing + 13 * u * k, base, 34 * u * k, 262 * u * k)

    if w > h:
        for x in (.13, .88):
            dome(w * x, base + 4 * u, 46 * u, 56 * u)
        minaret(w * .215, base, 24 * u, 170 * u)
        minaret(w * .795, base, 24 * u, 170 * u)
        madrasa(cx, 1.28)
    else:
        madrasa(cx, .94)
    o.append(f'<rect y="{base:.1f}" width="{w}" height="{h - base:.1f}" fill="url(#ground)"/>')
    # Paving
    for i in range(-14, 15):
        o.append(path(f"M{cx + i * 46 * u:.0f},{base:.0f} L{cx + i * 170 * u:.0f},{h}", stroke="#E2B77E", stroke_width=f"{1.5 * u:.1f}", opacity=".28"))
    for t in (.10, .26, .5, .8):
        o.append(path(f"M0,{base + (h - base) * t:.0f} H{w}", stroke="#E2B77E", stroke_width=f"{1.5 * u:.1f}", opacity=".28"))
    return o


def fir(o, x, y, hh, dark, snow=None):
    d = ""
    for i in range(5):
        t = i / 5
        yy, ww = y - hh * (1 - t), hh * (.10 + .20 * t)
        d += f"M{x:.1f},{yy - hh * .03:.1f} L{x + ww:.1f},{yy + hh * .24:.1f} Q{x:.1f},{yy + hh * .17:.1f} {x - ww:.1f},{yy + hh * .24:.1f}Z "
    o.append(path(d, dark))
    if snow:
        d = ""
        for i in range(5):
            t = i / 5
            yy, ww = y - hh * (1 - t), hh * (.10 + .20 * t)
            d += (f"M{x:.1f},{yy - hh * .03:.1f} L{x + ww * .86:.1f},{yy + hh * .20:.1f} Q{x + ww * .3:.1f},{yy + hh * .10:.1f} {x:.1f},{yy + hh * .12:.1f} "
                  f"Q{x - ww * .3:.1f},{yy + hh * .10:.1f} {x - ww * .86:.1f},{yy + hh * .20:.1f}Z ")
        o.append(path(d, snow, opacity=".9"))


def firs(o, r, w, y, lo, hi, step, color, wave=0.0):
    """A row of trees across the whole picture."""
    x = -hi / 2
    while x < w + hi / 2:
        fir(o, x, y + math.sin(x / max(1, hi) * .7) * wave, r.uniform(lo, hi), color)
        x += r.uniform(.6, 1.3) * step


def stars(o, r, w, h, bottom, n, u):
    for _ in range(n):
        o.append(f'<circle cx="{r.uniform(0, w):.0f}" cy="{r.uniform(0, bottom):.0f}" r="{r.uniform(.7, 1.9) * u:.1f}" fill="#fff" opacity="{r.uniform(.25, .85):.2f}"/>')


def glow(id_, color, strength=.85):
    """Fades out smoothly, without a visible edge."""
    s = "".join(f'<stop offset="{i / 10}" stop-color="{color}" stop-opacity="{strength * (1 - i / 10) ** 2.4:.3f}"/>' for i in range(11))
    return f'<radialGradient id="{id_}">{s}</radialGradient>'


# ---------- Russia: a winter evening over a frozen river, the taiga and birches ----------


def russia(w, h):
    r, u = random.Random(12), h / 1000
    tall = w < h
    o = ["<defs>", grad("sky", [(0, "#101C3A"), (.34, "#1F3B68"), (.56, "#4F7FAE"), (.68, "#C9A9BE"), (.76, "#F4CDB6"), (1, "#F4CDB6")]),
         grad("snow", [(0, "#F4F8FD"), (1, "#A9C3E0")]), grad("snow2", [(0, "#E3EDF8"), (1, "#9DB9DA")]),
         grad("ice", [(0, "#F0C9BE"), (.25, "#9DBBDA"), (1, "#4E7CAF")]), glow("sun", "#FFE3C0", .9), "</defs>",
         f'<rect width="{w}" height="{h}" fill="url(#sky)"/>']
    stars(o, r, w, h, h * .45, int(60 * w / h) + 40, u)
    gy = h * .735
    sx = w * (.56 if tall else .55)
    o.append(f'<circle cx="{sx}" cy="{gy - 62 * u}" r="{300 * u}" fill="url(#sun)"/>')
    o.append(f'<circle cx="{sx}" cy="{gy - 62 * u}" r="{30 * u}" fill="#FFF1DC"/>')
    # Hills and the forest on the horizon
    o.append(ridge(w, h, gy - 26 * u, 70 * u, 190 * u, r, "#9AA6CB"))
    o.append(ridge(w, h, gy - 10 * u, 46 * u, 150 * u, r, "#7F93BD"))
    firs(o, r, w, gy + 6 * u, 34 * u, 62 * u, 15 * u, "#6582AD")
    firs(o, r, w, gy + 22 * u, 40 * u, 84 * u, 19 * u, "#46658F")
    o.append(path(f"M0,{gy + 12 * u:.0f} H{w} V{h} H0Z", "url(#snow2)"))
    # The river comes from the forest in wide bends
    c = w * (.50 if tall else .52)
    k = 1 if tall else 1.7
    pts = [(12, 6 * k, 3 * k), (40, 46 * k, 9 * k), (72, -34 * k, 20 * k), (120, 40 * k, 40 * k), (200, -20 * k, 82 * k), (275, 30 * k, 130 * k)]
    left = [(c + (x - q) * u, gy + y * u) for y, x, q in pts]
    right = [(c + (x + q) * u, gy + y * u) for y, x, q in pts]

    def curve(ps):
        d = ""
        for (x0, y0), (x1, y1) in zip(ps, ps[1:]):
            m = (y0 + y1) / 2
            d += f" C{x0:.0f},{m:.0f} {x1:.0f},{m:.0f} {x1:.0f},{y1:.0f}"
        return d

    bank = [(x - 5 * u, y + 5 * u) for x, y in left], [(x - 3 * u, y + 5 * u) for x, y in right]
    o.append(path(f"M{bank[0][0][0]:.0f},{bank[0][0][1]:.0f}{curve(bank[0])} L{bank[1][-1][0]:.0f},{bank[1][-1][1]:.0f}{curve(bank[1][::-1])}Z", "#7FA0C9"))
    o.append(path(f"M{left[0][0]:.0f},{left[0][1]:.0f}{curve(left)} L{right[-1][0]:.0f},{right[-1][1]:.0f}{curve(right[::-1])}Z", "url(#ice)"))
    for i in range(16):
        t = r.random() ** .6
        y = gy + (60 + 200 * t) * u
        j = max(n for n, p in enumerate(pts) if gy + p[0] * u <= y)
        q = pts[j][2] * u
        x = c + pts[j][1] * u + r.uniform(-.5, .4) * q
        o.append(f'<rect x="{x:.0f}" y="{y:.0f}" width="{q * r.uniform(.2, .5):.0f}" height="{2 * u:.1f}" rx="{u:.1f}" fill="#fff" opacity=".4"/>')
    # Trees on the banks
    rows = [(.05, 34, 96), (.16, 44, 128), (.28, 40, 88), (.76, 36, 104), (.88, 52, 140), (.97, 46, 100)] if tall else \
        [(.17, 44, 104), (.21, 58, 146), (.255, 48, 98), (.31, 40, 118), (.345, 44, 82), (.64, 38, 92), (.675, 46, 126), (.72, 58, 156), (.765, 50, 108), (.81, 44, 86)]
    for x, y, hh in rows:
        o.append(f'<ellipse cx="{w * x + hh * .3 * u:.0f}" cy="{gy + y * u:.0f}" rx="{hh * .5 * u:.0f}" ry="{7 * u:.0f}" fill="#7FA0C9" opacity=".45"/>')
        fir(o, w * x, gy + y * u, hh * u, "#24435F", "#E6EFF8")
    # Snowdrifts in front
    e = w * (.26 if tall else .30)
    o.append(path(f"M0,{gy + 118 * u:.0f} C{e * .5:.0f},{gy + 122 * u:.0f} {e * .9:.0f},{gy + 205 * u:.0f} {e * 1.35:.0f},{h} H0Z", "url(#snow)"))
    o.append(path(f"M{w},{gy + 104 * u:.0f} C{w - e * .4:.0f},{gy + 112 * u:.0f} {w - e * .8:.0f},{gy + 200 * u:.0f} {w - e * 1.3:.0f},{h} H{w}Z", "url(#snow)"))

    def birch(x, k, lean):
        a = u * k
        top = h * .80 - 330 * a
        g = h * .80
        o.append(path(f"M{x - 13 * a:.1f},{h} Q{x + lean * .3 * a:.1f},{g - 80 * a:.1f} {x + lean * a - 3 * a:.1f},{top:.1f} h{6 * a:.1f} Q{x + lean * .3 * a + 24 * a:.1f},{g - 80 * a:.1f} {x + 15 * a:.1f},{h}Z", "#F3F1EC"))
        for i in range(24):
            t = i / 24
            yy = h - (h - top) * t
            cxx = x + lean * a * t ** 1.6 + (6 * a * math.sin(t * 3))
            ww = 13 * a * (1 - t * .75)
            sd = r.choice((-1, 1))
            o.append(path(f"M{cxx + sd * ww * .95:.1f},{yy:.1f} q{-sd * ww * .7:.1f},{-3 * a:.1f} {-sd * ww * r.uniform(.8, 1.3):.1f},{1 * a:.1f} q{sd * ww * .5:.1f},{5 * a:.1f} {sd * ww * r.uniform(.8, 1.3):.1f},{3 * a:.1f}Z", "#2B2B33"))
        for i in range(9):
            t = .52 + i * .052
            yy = h - (h - top) * t
            cxx = x + lean * a * t ** 1.6 + 6 * a * math.sin(t * 3)
            sd = 1 if i % 2 else -1
            ln = (120 - i * 7) * a
            ex, ey = cxx + sd * ln * .8, yy - ln * .42
            o.append(path(f"M{cxx:.1f},{yy:.1f} Q{cxx + sd * ln * .4:.1f},{yy - ln * .5:.1f} {ex:.1f},{ey:.1f}", stroke="#3A3A48", stroke_width=f"{2.8 * a:.1f}", stroke_linecap="round"))
            for j in range(6):
                q = .35 + j * .12
                bx = (1 - q) ** 2 * cxx + 2 * q * (1 - q) * (cxx + sd * ln * .4) + q * q * ex
                by = (1 - q) ** 2 * yy + 2 * q * (1 - q) * (yy - ln * .5) + q * q * ey
                o.append(path(f"M{bx:.1f},{by:.1f} q{sd * 12 * a:.1f},{8 * a:.1f} {sd * 13 * a:.1f},{r.uniform(28, 62) * a:.1f}", stroke="#4A4A5A", stroke_width=f"{1.3 * a:.1f}", stroke_linecap="round"))

    if tall:
        birch(w * .07, 1.0, 26)
        birch(w * .95, .84, -14)
    else:
        birch(w * .10, 1.1, 30)
        birch(w * .145, .85, 10)
        birch(w * .90, 1.15, -24)
        birch(w * .845, .8, 12)
    for _ in range(int(110 * w / h) + 50):
        o.append(f'<circle cx="{r.uniform(0, w):.0f}" cy="{r.uniform(0, h):.0f}" r="{r.uniform(1.2, 3.4) * u:.1f}" fill="#fff" opacity="{r.uniform(.35, .9):.2f}"/>')
    return o


# ---------- Mountains: snowy peaks at sunrise and their reflection in a lake ----------


def mountains(w, h):
    r, u = random.Random(21), h / 1000
    tall = w < h
    hz = h * .775
    o = ["<defs>", grad("sky", [(0, "#0F2D4A"), (.30, "#2A668C"), (.55, "#86B4CB"), (.72, "#F3CDB9"), (.78, "#FBE3C8"), (1, "#FBE3C8")]),
         grad("water", [(0, "#BFD9DC"), (.18, "#4F97A8"), (1, "#0F4A63")]), grad("mist", [(0, "#FBE9DA", 0), (1, "#FBE9DA", .75)]),
         "</defs>", f'<rect width="{w}" height="{h}" fill="url(#sky)"/>']
    for _ in range(5 if tall else 10):
        x, y, l = r.uniform(0, w), r.uniform(h * .34, h * .50), r.uniform(120, 260) * u
        o.append(f'<rect x="{x - l / 2:.0f}" y="{y:.0f}" width="{l:.0f}" height="{8 * u:.0f}" rx="{4 * u}" fill="#FFE9DC" opacity=".35"/>')
        o.append(f'<rect x="{x - l / 5:.0f}" y="{y + 14 * u:.0f}" width="{l * .8:.0f}" height="{6 * u:.0f}" rx="{3 * u}" fill="#FFE9DC" opacity=".25"/>')
    m = []

    def peak(x, hh, wl, wr, lit, dark, snow, shade, cap=.42):
        top, base = hz - hh * u, hz + 2
        wl, wr = wl * u, wr * u

        def edge(sign, ww, n=9):
            out = [(x, top)]
            for i in range(1, n + 1):
                t = i / n
                j = 0 if i == n else r.uniform(-.045, .045) * ww
                out.append((x + sign * ww * t ** .94 + j, top + (base - top) * t))
            return out

        le, ri = edge(-1, wl), edge(1, wr)
        spine = [(x, top)] + [(x + (r.uniform(.02, .12) if i % 2 else r.uniform(-.10, 0)) * wr + wr * .16 * i / 8, top + (base - top) * i / 8) for i in range(1, 9)]
        pt = lambda ps: " L".join(f"{a:.1f},{b:.1f}" for a, b in ps)
        m.append(path(f"M{pt(le)} L{pt(spine[::-1])}Z", lit))
        m.append(path(f"M{pt(ri)} L{pt(spine[::-1])}Z", dark))
        for side, eg, col in ((-1, le, snow), (1, ri, shade)):
            n = max(2, round(cap * 9))
            up = eg[:n + 1]
            sp = [q for q in spine if q[1] <= up[-1][1]]
            (ax, ay), (bx, by) = up[-1], sp[-1]
            zig = []
            for i in range(1, 6):
                t = i / 6
                zig.append((ax + (bx - ax) * t, ay + (by - ay) * t + (24 if i % 2 else -20) * u * hh / 300))
            m.append(path(f"M{pt(up)} L{pt(zig)} L{pt(sp[::-1])}Z", col))

    far = ("#8FA9C6", "#7690B3", "#F8DCD2", "#B9C6DD")
    near = ("#5F7FA3", "#3D5C84", "#FFE6DA", "#A9BBD8")
    c = w * (.55 if tall else .53)
    if tall:
        peak(w * .12, 200, 190, 170, *far); peak(w * .92, 230, 180, 190, *far)
        peak(c, 372, 250, 230, *near); peak(w * .14, 176, 170, 150, *near, .36)
    else:
        for x, q in ((.06, 190), (.20, 250), (.36, 210), (.72, 260), (.88, 220), (.99, 180)):
            peak(w * x, q, 200, 210, *far)
        peak(w * .335, 280, 230, 210, *near); peak(w * .745, 250, 220, 230, *near, .38); peak(c, 392, 300, 270, *near)
        peak(w * .13, 190, 190, 180, *near, .36); peak(w * .93, 200, 190, 190, *near, .36)
    m.append(ridge(w, hz + 2, hz - 12 * u, 26 * u, 90 * u, r, "#2F5C66"))
    firs(m, r, w, hz + 2 * u, 16 * u, 40 * u, 10 * u, "#1F4A52")
    o += m
    o.append(f'<rect y="{hz - 90 * u:.0f}" width="{w}" height="{90 * u:.0f}" fill="url(#mist)" opacity=".35"/>')
    o.append(f'<rect y="{hz}" width="{w}" height="{h - hz}" fill="url(#water)"/>')
    o.append(f'<svg y="{hz}" width="{w}" height="{h - hz}" viewBox="0 {hz} {w} {h - hz}"><g transform="translate(0,{hz * 2}) scale(1,-1)" opacity=".42">{"".join(m)}</g></svg>')
    for _ in range(26 if tall else 70):
        t = r.random()
        y, l = hz + (h - hz) * t, (30 + 110 * t) * u
        o.append(f'<rect x="{r.uniform(-40, w):.0f}" y="{y:.0f}" width="{l:.0f}" height="{(1.4 + 2 * t) * u:.1f}" rx="{2 * u}" fill="#E9F6F6" opacity=".28"/>')
    # The near shore
    if tall:
        o.append(path(f"M0,{h * .90:.0f} C{w * .2:.0f},{h * .885:.0f} {w * .3:.0f},{h * .95:.0f} {w * .52:.0f},{h} H0Z", "#0E3140"))
        for x, y, q in ((.02, .915, 200), (.13, .93, 150), (.24, .95, 104), (.98, .985, 170), (.89, 1.0, 112)):
            fir(o, w * x, h * y, q * u, "#0E3140")
    else:
        o.append(path(f"M0,{h * .89:.0f} C{w * .14:.0f},{h * .87:.0f} {w * .22:.0f},{h * .95:.0f} {w * .36:.0f},{h} H0Z", "#0E3140"))
        o.append(path(f"M{w},{h * .91:.0f} C{w * .88:.0f},{h * .89:.0f} {w * .82:.0f},{h * .96:.0f} {w * .70:.0f},{h} H{w}Z", "#0E3140"))
        for x, y, q in ((.02, .92, 220), (.065, .93, 160), (.11, .925, 250), (.15, .94, 170), (.19, .95, 120), (.86, .95, 150), (.90, .94, 230), (.945, .95, 170), (.985, .95, 240)):
            fir(o, w * x, h * y, q * u, "#0E3140")
    return o


# ---------- Forest: a tent with a light among misty firs ----------


def forest(w, h):
    r, u = random.Random(5), h / 1000
    tall = w < h
    o = ["<defs>", grad("sky", [(0, "#0C3030"), (.30, "#1F5F56"), (.52, "#6FAE8E"), (.68, "#DDE9B9"), (1, "#DDE9B9")]), glow("sun", "#FFF6CF", .95),
         grad("mist", [(0, "#E4F0CB", 0), (1, "#E4F0CB", .55)]), grad("ground", [(0, "#1E4A3A"), (1, "#0B2620")]), glow("lamp", "#FFC769", .75),
         grad("ray", [(0, "#FFF9D8", .34), (1, "#FFF9D8", 0)]), "</defs>", f'<rect width="{w}" height="{h}" fill="url(#sky)"/>']
    sx, sy = w * (.44 if tall else .47), h * .565
    o.append(f'<circle cx="{sx}" cy="{sy}" r="{430 * u}" fill="url(#sun)"/><circle cx="{sx}" cy="{sy}" r="{34 * u}" fill="#FFFBE6"/>')
    for x, y in ((-90, -150), (-58, -172), (-30, -146), (60, -196), (88, -180)):
        x, y = sx + x * u, sy + y * u
        o.append(path(f"M{x - 11 * u:.1f},{y - 4 * u:.1f} q{6 * u:.1f},{-6 * u:.1f} {11 * u:.1f},{4 * u:.1f} q{5 * u:.1f},{-10 * u:.1f} {11 * u:.1f},{-4 * u:.1f}", stroke="#1F5148", stroke_width=f"{2.4 * u:.1f}", stroke_linecap="round"))
    base = h * .72
    for i, (col, dy, lo, hi) in enumerate((("#A5CBA2", -26, 60, 120), ("#79AE8C", 4, 80, 160), ("#4C8B72", 34, 90, 190), ("#2D6A57", 66, 90, 170))):
        firs(o, r, w, base + dy * u, lo * u, hi * u, hi * .30 * u, col, 10 * u)
        o.append(f'<rect y="{base + (dy - 70) * u:.0f}" width="{w}" height="{(h * .02 + 90 * u):.0f}" fill="url(#mist)" opacity="{.8 - i * .2:.1f}"/>')
        o.append(path(f"M0,{base + dy * u + h * .02 - 2:.0f} H{w} V{h} H0Z", col))
    for a in (-.52, -.24, .06, .36, .62):
        q = .055
        x1, x2 = sx + math.tan(a - q) * 460 * u, sx + math.tan(a + q) * 460 * u
        o.append(path(f"M{sx:.0f},{sy:.0f} L{x1:.0f},{sy + 330 * u:.0f} L{x2:.0f},{sy + 330 * u:.0f}Z", "url(#ray)"))
    gy = h * .835
    o.append(path(f"M0,{gy + 12 * u:.0f} C{w * .25:.0f},{gy - 26 * u:.0f} {w * .6:.0f},{gy + 26 * u:.0f} {w},{gy - 6 * u:.0f} V{h} H0Z", "url(#ground)"))
    # The tent
    tx, ty, k = w * (.56 if tall else .54), gy + 44 * u, u * (1.0 if tall else 1.12)
    o.append(f'<ellipse cx="{tx}" cy="{ty - 20 * k}" rx="{270 * k}" ry="{170 * k}" fill="url(#lamp)"/>')
    o.append(path(f"M{tx - 34 * k:.1f},{ty - 92 * k:.1f} L{tx + 62 * k:.1f},{ty - 84 * k:.1f} L{tx + 118 * k:.1f},{ty - 6 * k:.1f} L{tx + 40 * k:.1f},{ty:.1f}Z", "#C4552D"))
    o.append(path(f"M{tx - 34 * k:.1f},{ty - 92 * k:.1f} L{tx + 40 * k:.1f},{ty:.1f} L{tx - 96 * k:.1f},{ty:.1f}Z", "#F08A3C"))
    o.append(path(f"M{tx - 34 * k:.1f},{ty - 74 * k:.1f} Q{tx - 22 * k:.1f},{ty - 26 * k:.1f} {tx + 6 * k:.1f},{ty:.1f} L{tx - 64 * k:.1f},{ty:.1f} Q{tx - 42 * k:.1f},{ty - 26 * k:.1f} {tx - 34 * k:.1f},{ty - 74 * k:.1f}Z", "#FFE3A0"))
    o.append(path(f"M{tx - 34 * k:.1f},{ty - 92 * k:.1f} L{tx - 122 * k:.1f},{ty + 5 * k:.1f} M{tx + 62 * k:.1f},{ty - 84 * k:.1f} L{tx + 142 * k:.1f},{ty + 1 * k:.1f}", stroke="#F6D9A8", stroke_width=f"{1.6 * k:.1f}"))
    # Large trees frame the picture
    big = ((.00, .97, 420), (.17, .985, 280), (1.0, .98, 380), (.87, 1.0, 210)) if tall else \
        ((.03, .97, 470), (.105, .985, 330), (.165, 1.0, 240), (.97, .98, 480), (.90, .985, 350), (.84, 1.0, 250), (.235, 1.01, 170), (.775, 1.01, 180))
    for x, y, q in big:
        fir(o, w * x, h * y, q * u, "#0B2620")
    for _ in range(int(120 * w / h) + 60):
        x, y, q = r.uniform(0, w), h - r.uniform(0, 14) * u, r.uniform(14, 42) * u
        o.append(path(f"M{x:.0f},{h} q{r.uniform(-8, 8) * u:.0f},{-q * .6:.0f} {r.uniform(-14, 14) * u:.0f},{-q:.0f}", stroke="#0B2620", stroke_width=f"{3 * u:.1f}", stroke_linecap="round"))
    return o


# ---------- Autumn: hills with golden trees, a path and falling leaves ----------


def autumn(w, h):
    r, u = random.Random(9), h / 1000
    tall = w < h
    o = ["<defs>", grad("sky", [(0, "#3A2036"), (.26, "#6E3344"), (.48, "#C06A4C"), (.64, "#F0B26A"), (.74, "#FBDFA6"), (1, "#FBDFA6")]), glow("sun", "#FFF0C2", .9),
         grad("g1", [(0, "#E0A24C"), (1, "#B9742F")]), grad("g2", [(0, "#C9822F"), (1, "#8E4C1E")]), grad("g3", [(0, "#A9602A"), (1, "#5A2A1A")]), "</defs>",
         f'<rect width="{w}" height="{h}" fill="url(#sky)"/>']
    sx, sy = w * (.66 if tall else .60), h * .60
    o.append(f'<circle cx="{sx}" cy="{sy}" r="{390 * u}" fill="url(#sun)"/><circle cx="{sx}" cy="{sy}" r="{40 * u}" fill="#FFF6DC"/>')
    palettes = [("#B8371F", "#D8552B", "#EE7F3D"), ("#C8641A", "#E68A26", "#F7B14A"), ("#C98E15", "#E8B62B", "#FAD562"), ("#8E2A23", "#B53E2C", "#D9623F")]

    def tree(x, y, k, pal=None):
        a = u * k
        dark, mid, light = pal or r.choice(palettes)
        o.append(path(f"M{x - 5 * a:.1f},{y:.1f} Q{x - 2 * a:.1f},{y - 40 * a:.1f} {x - 3 * a:.1f},{y - 78 * a:.1f} H{x + 3 * a:.1f} Q{x + 2 * a:.1f},{y - 40 * a:.1f} {x + 6 * a:.1f},{y:.1f}Z", "#4A2A20"))
        o.append(path(f"M{x:.1f},{y - 48 * a:.1f} l{-20 * a:.1f},{-26 * a:.1f} M{x:.1f},{y - 42 * a:.1f} l{18 * a:.1f},{-24 * a:.1f}", stroke="#4A2A20", stroke_width=f"{3.4 * a:.1f}"))
        blobs = [(-26, -78, 26), (24, -76, 27), (0, -92, 32), (-16, -108, 25), (18, -106, 26), (0, -126, 22)]
        for col, dx, dy, s in ((dark, 0, 4, 1.06), (mid, -3, -3, .92), (light, -8, -10, .52)):
            for bx, by, br in blobs:
                o.append(f'<circle cx="{x + (bx + dx) * a:.1f}" cy="{y + (by + dy) * a:.1f}" r="{br * s * a:.1f}" fill="{col}"/>')

    o.append(ridge(w, h, h * .705, 50 * u, 200 * u, r, "#D79A74"))
    o.append(ridge(w, h, h * .73, 34 * u, 170 * u, r, "#C47E55"))
    n = 9 if tall else 30
    for i in range(n):
        tree((i + r.uniform(.2, .8)) * w / n, h * .757 + r.uniform(-4, 6) * u, r.uniform(.34, .5))
    o.append(path(f"M0,{h * .755:.0f} C{w * .3:.0f},{h * .735:.0f} {w * .6:.0f},{h * .775:.0f} {w},{h * .745:.0f} V{h} H0Z", "url(#g1)"))
    for x, y, k in ((.08, .80, .82), (.28, .79, .62), (.92, .80, .86), (.74, .787, .6)) if tall else \
            ((.15, .80, .9), (.21, .79, .66), (.27, .805, .84), (.36, .79, .6), (.66, .79, .66), (.72, .806, .92), (.79, .792, .7), (.86, .805, .95), (.05, .80, .8), (.95, .80, .8)):
        tree(w * x, h * y, k)
    o.append(path(f"M0,{h * .83:.0f} C{w * .25:.0f},{h * .79:.0f} {w * .5:.0f},{h * .85:.0f} {w},{h * .80:.0f} V{h} H0Z", "url(#g2)"))
    # The path runs to the sun
    c, k = w * (.52 if tall else .53), 1 if tall else 1.35
    o.append(path(f"M{c - 90 * u * k:.0f},{h} C{c - 40 * u * k:.0f},{h * .93:.0f} {c + 70 * u * k:.0f},{h * .90:.0f} {c + 34 * u * k:.0f},{h * .862:.0f} C{c + 10 * u * k:.0f},{h * .842:.0f} {c + 14 * u * k:.0f},{h * .832:.0f} {c + 40 * u * k:.0f},{h * .824:.0f} "
                  f"L{c + 50 * u * k:.0f},{h * .824:.0f} C{c + 34 * u * k:.0f},{h * .836:.0f} {c + 40 * u * k:.0f},{h * .845:.0f} {c + 66 * u * k:.0f},{h * .862:.0f} C{c + 130 * u * k:.0f},{h * .905:.0f} {c + 90 * u * k:.0f},{h * .94:.0f} {c + 80 * u * k:.0f},{h}Z", "#F3CF93", opacity=".9"))
    o.append(path(f"M0,{h * .905:.0f} C{w * .12:.0f},{h * .885:.0f} {w * .26:.0f},{h * .93:.0f} {w * (.36 if tall else .42):.0f},{h} H0Z", "url(#g3)"))
    o.append(path(f"M{w},{h * .89:.0f} C{w * .88:.0f},{h * .875:.0f} {w * .76:.0f},{h * .93:.0f} {w * (.72 if tall else .64):.0f},{h} H{w}Z", "url(#g3)"))
    for x, y, k, p in ((.06, .945, 1.9, 0), (.95, .93, 1.7, 2)) if tall else ((.10, .945, 2.1, 0), (.20, .955, 1.5, 1), (.90, .935, 2.0, 2), (.805, .945, 1.45, 3)):
        tree(w * x, h * y, k, palettes[p])
    for _ in range(int(34 * w / h) + 16):
        x, y, q, a = r.uniform(0, w), r.uniform(h * .05, h), r.uniform(5, 10) * u, r.uniform(0, 360)
        o.append(f'<g transform="translate({x:.0f},{y:.0f}) rotate({a:.0f})">{path(f"M{-q:.1f},0 Q0,{-q * .9:.1f} {q:.1f},0 Q0,{q * .9:.1f} {-q:.1f},0Z", r.choice(["#F7B14A", "#EE7F3D", "#FAD562", "#D8552B"]), opacity=".9")}</g>')
    return o


# ---------- Ocean: a whale above a reef ----------


def ocean(w, h):
    r, u = random.Random(17), h / 1000
    tall = w < h
    o = ["<defs>", grad("sea", [(0, "#0F5F86"), (.30, "#0E7C9E"), (.58, "#0B5C85"), (1, "#062A4C")]), grad("ray", [(0, "#D8FBFF", .30), (1, "#D8FBFF", 0)]),
         grad("whale", [(0, "#3F6E9A"), (1, "#234A74")]), grad("sand", [(0, "#2B6A86"), (1, "#0C3554")]), "</defs>",
         f'<rect width="{w}" height="{h}" fill="url(#sea)"/>']
    for i in range(5 if tall else 10):
        x = w * (i + .5) / (5 if tall else 10) + r.uniform(-40, 40) * u
        q, l = r.uniform(18, 46) * u, r.uniform(420, 700) * u
        o.append(path(f"M{x:.0f},0 h{q:.0f} L{x + q * 3 - 120 * u:.0f},{l:.0f} H{x - q - 150 * u:.0f}Z", "url(#ray)"))

    def fish(x, y, k, col, d=1):
        a = u * k
        o.append(path(f"M{x - 14 * a * d:.1f},{y:.1f} Q{x:.1f},{y - 11 * a:.1f} {x + 14 * a * d:.1f},{y:.1f} Q{x:.1f},{y + 11 * a:.1f} {x - 14 * a * d:.1f},{y:.1f}Z M{x - 11 * a * d:.1f},{y:.1f} L{x - 22 * a * d:.1f},{y - 8 * a:.1f} V{y + 8 * a:.1f}Z", col))
        o.append(f'<circle cx="{x + 7 * a * d:.1f}" cy="{y - 2 * a:.1f}" r="{1.5 * a:.1f}" fill="#062A4C"/>')

    def whale(x, y, k):
        a = u * k
        P = lambda q: " ".join(f"{x + float(c.split(',')[0]) * a:.1f},{y + float(c.split(',')[1]) * a:.1f}" for c in q.split())
        o.append(path(f"M{P('0,60')} C{P('6,18 80,-4 140,6')} C{P('200,16 245,42 276,38')} C{P('284,28 292,10 316,0')} C{P('318,20 310,34 300,44')} C{P('314,50 326,62 326,82')} C{P('304,78 286,66 274,58')} C{P('240,72 200,100 130,104')} C{P('60,108 4,95 0,60')}Z", "url(#whale)"))
        o.append(path(f"M{P('0,62')} C{P('6,96 60,108 130,104')} C{P('175,101 208,86 236,73')} C{P('190,84 140,88 104,80')} C{P('70,72 30,72 0,62')}Z", "#D5E7F0"))
        for i in range(5):
            o.append(path(f"M{P(f'{14 + i * 9},{75 + i * 4.6}')} Q{P(f'{70 + i * 6},{86 + i * 4}')} {P(f'{128 + i * 5},{88 + i * 3}')}", stroke="#9DBDD0", stroke_width=f"{1.6 * a:.1f}"))
        o.append(path(f"M{P('92,84')} C{P('100,112 122,138 154,146')} C{P('154,124 142,100 126,86')}Z", "#1E4168"))
        o.append(path(f"M{P('0,62')} C{P('20,70 44,72 62,66')}", stroke="#163555", stroke_width=f"{2.2 * a:.1f}", stroke_linecap="round"))
        o.append(f'<circle cx="{x + 66 * a:.1f}" cy="{y + 55 * a:.1f}" r="{3.6 * a:.1f}" fill="#0A2038"/><circle cx="{x + 65 * a:.1f}" cy="{y + 54 * a:.1f}" r="{1.2 * a:.1f}" fill="#fff"/>')

    if tall:
        whale(w * .14, h * .575, 1.08)
        whale(w * .60, h * .715, .46)
    else:
        whale(w * .36, h * .53, 1.45)
        whale(w * .60, h * .72, .6)
    for cx, cy, n, d in ((.80, .545, 8, 1),) if tall else ((.24, .66, 12, 1), (.74, .52, 12, -1)):
        for _ in range(n):
            fish(w * cx + r.uniform(-70, 70) * u, h * cy + r.uniform(-34, 34) * u, r.uniform(.45, .75), r.choice(["#FFC45C", "#FF9A57", "#FFE08A"]), d)
    # The bottom with corals and seaweed
    o.append(ridge(w, h, h * .885, 46 * u, 170 * u, r, "#15557A"))
    o.append(path(f"M0,{h * .905:.0f} C{w * .3:.0f},{h * .87:.0f} {w * .62:.0f},{h * .935:.0f} {w},{h * .895:.0f} V{h} H0Z", "url(#sand)"))

    def coral(x, y, k, col):
        def branch(x, y, ln, a, wd, n):
            ex, ey = x + math.cos(a) * ln, y + math.sin(a) * ln
            o.append(path(f"M{x:.1f},{y:.1f} L{ex:.1f},{ey:.1f}", stroke=col, stroke_width=f"{wd:.1f}", stroke_linecap="round"))
            if n:
                for da in (-.52, .05, .55):
                    branch(ex, ey, ln * r.uniform(.62, .8), a + da + r.uniform(-.1, .1), wd * .72, n - 1)
        branch(x, y, 34 * u * k, -math.pi / 2, 10 * u * k, 3)

    def weed(x, y, q, col):
        d = f"M{x:.1f},{y:.1f}"
        s = 1
        for i in range(5):
            d += f" q{s * 16 * u:.1f},{-q / 10:.1f} 0,{-q / 5:.1f}"
            s = -s
        o.append(path(d, stroke=col, stroke_width=f"{8 * u:.1f}", stroke_linecap="round"))

    spots = ((.06, 1.25, "#E8607A"), (.90, 1.35, "#F08A4B"), (.76, .8, "#C65BA6"), (.27, .75, "#F2B84B")) if tall else \
        ((.10, 1.4, "#E8607A"), (.17, .9, "#F2B84B"), (.88, 1.5, "#F08A4B"), (.80, 1.0, "#C65BA6"), (.31, .8, "#C65BA6"), (.66, .75, "#E8607A"), (.96, 1.1, "#F2B84B"))
    for x, k, col in spots:
        coral(w * x, h * .925, k, col)
    for _ in range(9 if tall else 24):
        x = r.uniform(0, w)
        if .36 * w < x < .64 * w:
            continue
        weed(x, h * .945, r.uniform(70, 150) * u, r.choice(["#1E8C7A", "#2BA58A", "#177367"]))
    for _ in range(int(26 * w / h) + 14):
        x, y, q = r.uniform(0, w), r.uniform(h * .12, h * .88), r.uniform(2.5, 8) * u
        o.append(f'<circle cx="{x:.0f}" cy="{y:.0f}" r="{q:.1f}" fill="#fff" fill-opacity=".10" stroke="#DDFBFF" stroke-opacity=".55" stroke-width="{1.4 * u:.1f}"/>')
    return o


# ---------- Space: a ringed planet and a rocket over a moon ----------


def space(w, h):
    r, u = random.Random(33), h / 1000
    tall = w < h
    o = ["<defs>", grad("sky", [(0, "#0A0A26"), (.40, "#1C1450"), (.72, "#46246F"), (1, "#8A3B82")]), glow("n1", "#B14BC8", .45), glow("n2", "#3F6FE0", .40),
         grad("planet", [(0, "#FFD28A"), (.5, "#F08F5E"), (1, "#A8435F")], .7, 1), grad("small", [(0, "#8EE3E0"), (1, "#2B6E9E")], .8, 1),
         grad("moon", [(0, "#8F7BC0"), (1, "#352457")]), grad("trail", [(0, "#FFE9B0", 0), (1, "#FFE9B0", .75)], 1, 0), "</defs>",
         f'<rect width="{w}" height="{h}" fill="url(#sky)"/>']
    for x, y, q, g in ((.2, .52, 330, "n1"), (.85, .36, 300, "n2"), (.55, .72, 300, "n1")):
        o.append(f'<ellipse cx="{w * x}" cy="{h * y}" rx="{q * u * (1 if tall else 1.7)}" ry="{q * .62 * u}" fill="url(#{g})"/>')
    stars(o, r, w, h, h * .86, int(150 * w / h) + 70, u)
    for _ in range(6 if tall else 14):
        x, y, q = r.uniform(0, w), r.uniform(0, h * .7), r.uniform(5, 9) * u
        o.append(path(f"M{x:.1f},{y - q:.1f} Q{x:.1f},{y:.1f} {x + q:.1f},{y:.1f} Q{x:.1f},{y:.1f} {x:.1f},{y + q:.1f} Q{x:.1f},{y:.1f} {x - q:.1f},{y:.1f} Q{x:.1f},{y:.1f} {x:.1f},{y - q:.1f}Z", "#FFF4D6"))
    # The ringed planet
    px, py, pr = w * (.60 if tall else .62), h * (.565 if tall else .60), 104 * u
    o.append(f'<clipPath id="pc"><circle cx="{px}" cy="{py}" r="{pr}"/></clipPath>')
    ring = lambda sweep, rr, col, wd: path(f"M{px - rr:.1f},{py:.1f} A{rr:.1f},{rr * .26:.1f} 0 0 {sweep} {px + rr:.1f},{py:.1f}", stroke=col, stroke_width=f"{wd:.1f}")
    rings = ((1.42, "#F6D8A8", 13), (1.62, "#D99A8E", 17), (1.82, "#F6D8A8", 6))
    o.append(f'<g transform="rotate(-16 {px} {py})">' + "".join(ring(1, pr * a, c, q * u) for a, c, q in rings))
    o.append(f'<circle cx="{px}" cy="{py}" r="{pr}" fill="url(#planet)"/><g clip-path="url(#pc)">')
    for y, q, col, op in ((-66, 16, "#FFF0C8", .45), (-34, 22, "#C95B55", .40), (2, 14, "#FFE0A6", .45), (30, 24, "#9E3E5A", .40), (66, 18, "#FFD28A", .25)):
        o.append(path(f"M{px - pr:.0f},{py + y * u:.0f} Q{px:.0f},{py + (y + 20) * u:.0f} {px + pr:.0f},{py + y * u:.0f} v{q * u:.0f} Q{px:.0f},{py + (y + q + 20) * u:.0f} {px - pr:.0f},{py + (y + q) * u:.0f}Z", col, opacity=op))
    o.append(path(f"M{px:.0f},{py - pr:.0f} A{pr},{pr} 0 0 1 {px:.0f},{py + pr:.0f} A{pr * 1.35},{pr * 1.35} 0 0 0 {px:.0f},{py - pr:.0f}Z", "#3A1748", opacity=".0") + "</g>")
    o.append("".join(ring(0, pr * a, c, q * u) for a, c, q in rings) + "</g>")
    sx, sy = w * (.17 if tall else .30), h * (.44 if tall else .45)
    o.append(f'<circle cx="{sx}" cy="{sy}" r="{34 * u}" fill="url(#small)"/><circle cx="{sx - 10 * u}" cy="{sy - 8 * u}" r="{7 * u}" fill="#D9FFFB" opacity=".45"/><circle cx="{sx + 11 * u}" cy="{sy + 12 * u}" r="{5 * u}" fill="#174A78" opacity=".45"/>')
    # The moon under everything
    o.append(path(f"M0,{h * .86:.0f} C{w * .25:.0f},{h * .80:.0f} {w * .7:.0f},{h * .80:.0f} {w},{h * .87:.0f} V{h} H0Z", "url(#moon)"))
    for x, y, q in ((.16, .875, 34), (.42, .848, 20), (.66, .872, 40), (.88, .885, 22), (.34, .92, 48), (.80, .945, 44)) if tall else \
            ((.09, .875, 34), (.20, .855, 24), (.33, .875, 46), (.46, .842, 22), (.57, .872, 38), (.70, .85, 26), (.80, .88, 48), (.93, .885, 30), (.25, .94, 52), (.66, .95, 50)):
        o.append(f'<ellipse cx="{w * x:.0f}" cy="{h * y:.0f}" rx="{q * u:.0f}" ry="{q * .30 * u:.0f}" fill="#2F2052" opacity=".55"/>')
        o.append(path(f"M{w * x - q * u:.0f},{h * y:.0f} A{q * u:.0f},{q * .30 * u:.0f} 0 0 0 {w * x + q * u:.0f},{h * y:.0f}", stroke="#C3B2E6", stroke_width=f"{2.4 * u:.1f}", opacity=".7"))
    # The rocket
    rx, ry, k = w * (.25 if tall else .40), h * (.735 if tall else .70), u * (1.0 if tall else 1.1)
    g = [path(f"M{-7 * k:.1f},{34 * k:.1f} Q0,{190 * k:.1f} 0,{190 * k:.1f} Q0,{190 * k:.1f} {7 * k:.1f},{34 * k:.1f}Z", "#FFE9B0", opacity=".35"),
         path(f"M{-10 * k:.1f},{32 * k:.1f} Q{-9 * k:.1f},{58 * k:.1f} 0,{78 * k:.1f} Q{9 * k:.1f},{58 * k:.1f} {10 * k:.1f},{32 * k:.1f}Z", "#FF9A3D"),
         path(f"M{-5 * k:.1f},{32 * k:.1f} Q{-4 * k:.1f},{46 * k:.1f} 0,{56 * k:.1f} Q{4 * k:.1f},{46 * k:.1f} {5 * k:.1f},{32 * k:.1f}Z", "#FFF1B8"),
         path(f"M{-15 * k:.1f},{4 * k:.1f} Q{-32 * k:.1f},{18 * k:.1f} {-30 * k:.1f},{42 * k:.1f} L{-12 * k:.1f},{28 * k:.1f}Z M{15 * k:.1f},{4 * k:.1f} Q{32 * k:.1f},{18 * k:.1f} {30 * k:.1f},{42 * k:.1f} L{12 * k:.1f},{28 * k:.1f}Z", "#D8435A"),
         path(f"M0,{-62 * k:.1f} C{20 * k:.1f},{-40 * k:.1f} {22 * k:.1f},{4 * k:.1f} {12 * k:.1f},{32 * k:.1f} H{-12 * k:.1f} C{-22 * k:.1f},{4 * k:.1f} {-20 * k:.1f},{-40 * k:.1f} 0,{-62 * k:.1f}Z", "#F5F3FB"),
         path(f"M0,{-62 * k:.1f} C{9 * k:.1f},{-52 * k:.1f} {13.6 * k:.1f},{-40 * k:.1f} {15.6 * k:.1f},{-28 * k:.1f} H{-15.6 * k:.1f} C{-13.6 * k:.1f},{-40 * k:.1f} {-9 * k:.1f},{-52 * k:.1f} 0,{-62 * k:.1f}Z", "#D8435A"),
         f'<circle cx="0" cy="{-10 * k:.1f}" r="{8.4 * k:.1f}" fill="#2B4E8E" stroke="#B9BCD6" stroke-width="{3 * k:.1f}"/>']
    o.append(f'<g transform="translate({rx:.0f},{ry:.0f}) rotate(34)">{"".join(g)}</g>')
    return o


# ---------- Desert: dunes and cacti in front of a huge setting sun ----------


def desert(w, h):
    r, u = random.Random(41), h / 1000
    tall = w < h
    o = ["<defs>", grad("sky", [(0, "#2C1440"), (.28, "#6B2150"), (.50, "#C24350"), (.66, "#F08250"), (.76, "#FBC078"), (1, "#FBC078")]),
         grad("sun", [(0, "#FFF0B8"), (1, "#FF9E57")]), "</defs>", f'<rect width="{w}" height="{h}" fill="url(#sky)"/>']
    stars(o, r, w, h, h * .30, int(30 * w / h) + 20, u)
    sx, sy, sr = w * (.42 if tall else .48), h * .655, 112 * u
    o.append(f'<circle cx="{sx}" cy="{sy}" r="{sr * 1.7}" fill="#FFD08A" opacity=".16"/><circle cx="{sx}" cy="{sy}" r="{sr * 1.33}" fill="#FFD08A" opacity=".20"/><circle cx="{sx}" cy="{sy}" r="{sr}" fill="url(#sun)"/>')
    for x, y, l in ((.30, .60, 200), (.62, .625, 230), (.10, .53, 190), (.86, .555, 220)) if tall else ((.42, .60, 240), (.55, .628, 260), (.20, .52, 240), (.76, .55, 280), (.90, .60, 200), (.08, .60, 200)):
        o.append(f'<rect x="{w * x - l * u / 2:.0f}" y="{h * y:.0f}" width="{l * u:.0f}" height="{7 * u:.0f}" rx="{4 * u}" fill="#FFE0B0" opacity=".45"/>')

    def mesa(x, ww, hh, col, side):
        x, ww, hh = w * x, ww * u, hh * u
        b = h * .775
        o.append(path(f"M{x - ww * .72:.0f},{b:.0f} L{x - ww * .5:.0f},{b - hh * .55:.0f} L{x - ww * .42:.0f},{b - hh:.0f} H{x + ww * .40:.0f} L{x + ww * .48:.0f},{b - hh * .55:.0f} L{x + ww * .72:.0f},{b:.0f}Z", col))
        o.append(path(f"M{x + ww * .12:.0f},{b:.0f} L{x + ww * .08:.0f},{b - hh * .5:.0f} L{x + ww * .16:.0f},{b - hh:.0f} H{x + ww * .40:.0f} L{x + ww * .48:.0f},{b - hh * .55:.0f} L{x + ww * .72:.0f},{b:.0f}Z", side))

    for a in ((.90, 150, 120), (.05, 130, 86)) if tall else ((.80, 210, 140), (.90, 130, 90), (.20, 180, 112), (.09, 120, 74)):
        mesa(*a, "#B5455A", "#8C2F52")

    def dune(x, y, xl, xr, lit, shade, bend):
        x, y, xl, xr = w * x, h * y, w * xl, w * xr
        H = h - y
        o.append(path(f"M{xl:.0f},{h} C{xl + (x - xl) * .45:.0f},{y + H * .55:.0f} {x - (x - xl) * .30:.0f},{y + H * .03:.0f} {x:.0f},{y:.0f} C{x + (xr - x) * .28:.0f},{y + H * .08:.0f} {x + (xr - x) * .5:.0f},{y + H * .52:.0f} {xr:.0f},{h}Z", lit))
        o.append(path(f"M{x:.0f},{y:.0f} C{x + bend * 34 * u:.0f},{y + H * .20:.0f} {x - bend * 60 * u:.0f},{y + H * .42:.0f} {x + bend * 10 * u:.0f},{y + H * .62:.0f} S{x + bend * 90 * u:.0f},{y + H * .9:.0f} {x + bend * 60 * u:.0f},{h} H{xr:.0f} C{x + (xr - x) * .5:.0f},{y + H * .52:.0f} {x + (xr - x) * .28:.0f},{y + H * .08:.0f} {x:.0f},{y:.0f}Z", shade))

    if tall:
        o.append(path(f"M0,{h * .77:.0f} H{w} V{h} H0Z", "#E98A55"))
        dune(.74, .745, .1, 1.35, "#F2A264", "#C65A4E", 1)
        dune(.20, .775, -.4, .95, "#EE9058", "#B34A4B", 1)
        dune(.80, .845, -.1, 1.5, "#D9694A", "#8C3148", -1)
        dune(.12, .875, -.9, 1.35, "#B24A45", "#6B2443", 1)
    else:
        o.append(path(f"M0,{h * .77:.0f} H{w} V{h} H0Z", "#E98A55"))
        dune(.30, .745, -.15, .80, "#F2A264", "#C65A4E", 1)
        dune(.66, .75, .22, 1.2, "#F2A264", "#C65A4E", 1)
        dune(.92, .77, .45, 1.5, "#EE9058", "#B34A4B", 1)
        dune(.10, .785, -.5, .66, "#EE9058", "#B34A4B", 1)
        dune(.50, .825, -.15, 1.25, "#D9694A", "#8C3148", 1)
        dune(.84, .86, .18, 1.7, "#B24A45", "#6B2443", -1)
        dune(.14, .87, -.6, .84, "#B24A45", "#6B2443", 1)

    def cactus(x, y, k, col="#2E1838", edge="#7C3049"):
        a, x, y = u * k, w * x, h * y
        for c, dx, wd in ((edge, -1.6, 0), (col, 0, 0)):
            q = lambda d, ww: o.append(path(d, stroke=c, stroke_width=f"{ww * a:.1f}", stroke_linecap="round", stroke_linejoin="round"))
            X = x + dx * a
            q(f"M{X:.1f},{y:.1f} V{y - 150 * a:.1f}", 24)
            q(f"M{X:.1f},{y - 58 * a:.1f} H{X - 24 * a:.1f} Q{X - 40 * a:.1f},{y - 58 * a:.1f} {X - 40 * a:.1f},{y - 76 * a:.1f} V{y - 112 * a:.1f}", 17)
            q(f"M{X:.1f},{y - 40 * a:.1f} H{X + 22 * a:.1f} Q{X + 38 * a:.1f},{y - 40 * a:.1f} {X + 38 * a:.1f},{y - 58 * a:.1f} V{y - 88 * a:.1f}", 17)

    for a in ((.86, .925, 1.25), (.16, .905, .8), (.61, .845, .42)) if tall else ((.86, .93, 1.5), (.935, .945, .95), (.17, .925, 1.25), (.10, .945, .8), (.40, .845, .48), (.665, .84, .42)):
        cactus(*a)
    return o


# ---------- City: lit windows on a river bank at night ----------


def city(w, h):
    r, u = random.Random(64), h / 1000
    tall = w < h
    hz = h * .865
    o = ["<defs>", grad("sky", [(0, "#0A1030"), (.36, "#1B2459"), (.62, "#4C3B83"), (.80, "#B65C8A"), (.88, "#F0A08A"), (1, "#F0A08A")]), glow("mg", "#FFF1CE", .5),
         grad("river", [(0, "#5A4080"), (.3, "#232A5E"), (1, "#0B1233")]), "</defs>", f'<rect width="{w}" height="{h}" fill="url(#sky)"/>']
    stars(o, r, w, h, h * .52, int(70 * w / h) + 40, u)
    mx, my = w * (.74 if tall else .64), h * .47
    o.append(f'<circle cx="{mx}" cy="{my}" r="{260 * u}" fill="url(#mg)"/><circle cx="{mx}" cy="{my}" r="{40 * u}" fill="#FFF4DA"/>')
    for dx, dy, q in ((-12, -10, 8), (13, 4, 10), (-6, 17, 6)):
        o.append(f'<circle cx="{mx + dx * u}" cy="{my + dy * u}" r="{q * u}" fill="#EBD9B4" opacity=".7"/>')
    m = []

    def block(x, ww, hh, col, side, lit, cell):
        x, ww, hh = x, ww * u, hh * u
        t = hz - hh
        kind = r.choice(("flat", "flat", "step", "mast", "slant", "round"))
        if kind == "step":
            m.append(f'<rect x="{x + ww * .2:.1f}" y="{t - 22 * u:.1f}" width="{ww * .6:.1f}" height="{24 * u:.1f}" fill="{col}"/>')
            m.append(f'<rect x="{x + ww * .36:.1f}" y="{t - 38 * u:.1f}" width="{ww * .28:.1f}" height="{18 * u:.1f}" fill="{col}"/>')
        elif kind == "mast":
            m.append(path(f"M{x + ww * .5:.1f},{t:.1f} v{-46 * u:.1f}", stroke=col, stroke_width=f"{3 * u:.1f}"))
            m.append(f'<circle cx="{x + ww * .5:.1f}" cy="{t - 47 * u:.1f}" r="{3 * u:.1f}" fill="#FF6B6B"/>')
        elif kind == "slant":
            m.append(path(f"M{x:.1f},{t + 1:.1f} L{x + ww:.1f},{t - 34 * u:.1f} V{t + 1:.1f}Z", col))
        elif kind == "round":
            m.append(path(f"M{x:.1f},{t + 1:.1f} Q{x + ww / 2:.1f},{t - 40 * u:.1f} {x + ww:.1f},{t + 1:.1f}Z", col))
        m.append(f'<rect x="{x:.1f}" y="{t:.1f}" width="{ww:.1f}" height="{hh + 2:.1f}" fill="{col}"/>')
        m.append(f'<rect x="{x + ww * .78:.1f}" y="{t:.1f}" width="{ww * .22:.1f}" height="{hh + 2:.1f}" fill="{side}"/>')
        c = cell * u
        nx, ny = int((ww * .74 - c * .5) / c), int((hh - c) / (c * 1.25))
        gap = (ww * .78 - nx * c) / 2
        for i in range(nx):
            for j in range(ny):
                if r.random() < lit:
                    m.append(f'<rect x="{x + gap + (i + .2) * c:.1f}" y="{t + c * .8 + j * c * 1.25:.1f}" width="{c * .6:.1f}" height="{c * .72:.1f}" fill="{r.choice(["#FFD98C", "#FFD98C", "#FFEBC0", "#FFB870", "#A9D4FF"])}" opacity="{r.uniform(.65, 1):.2f}"/>')

    for col, side, lo, hi, wl, wh, lit, cell in (("#6A5296", "#5C4788", 130, 300, 40, 74, .16, 9), ("#3A3672", "#312E66", 100, 250, 46, 84, .34, 11), ("#1A1E49", "#13173C", 60, 170, 58, 100, .48, 13)):
        x = -r.uniform(0, 40) * u
        while x < w:
            ww = r.uniform(wl, wh)
            # Buildings are taller around the middle, like in a real center.
            f = 1 - .55 * abs(x / w - .48) * (1.2 if tall else 1.6)
            block(x, ww, r.uniform(lo, hi) * max(.4, f), col, side, lit, cell)
            x += (ww + r.uniform(-4, 12)) * u
    o += m
    o.append(f'<rect y="{hz}" width="{w}" height="{h - hz}" fill="url(#river)"/>')
    o.append(f'<svg y="{hz}" width="{w}" height="{h - hz}" viewBox="0 {hz} {w} {h - hz}"><g transform="translate(0,{hz * 2}) scale(1,-1)" opacity=".38">{"".join(m)}</g></svg>')
    o.append(f'<rect y="{hz - 5 * u}" width="{w}" height="{9 * u}" fill="#0E1230"/>')
    n = 8 if tall else 24
    for i in range(n):
        x = (i + .5) * w / n
        o.append(path(f"M{x:.0f},{hz - 4 * u:.0f} v{-22 * u:.0f}", stroke="#0E1230", stroke_width=f"{2.4 * u:.1f}"))
        o.append(f'<circle cx="{x:.0f}" cy="{hz - 27 * u:.0f}" r="{11 * u:.0f}" fill="#FFD98C" opacity=".25"/><circle cx="{x:.0f}" cy="{hz - 27 * u:.0f}" r="{4 * u:.1f}" fill="#FFF0C4"/>')
        for j in range(4):
            l = r.uniform(8, 22) * u
            o.append(f'<rect x="{x - l / 2:.0f}" y="{hz + (10 + j * 11) * u:.0f}" width="{l:.0f}" height="{2.6 * u:.1f}" rx="{u:.1f}" fill="#FFD98C" opacity="{.6 - j * .13:.2f}"/>')
    for _ in range(24 if tall else 70):
        t = r.random()
        l = (24 + 70 * t) * u
        o.append(f'<rect x="{r.uniform(-20, w):.0f}" y="{hz + (h - hz) * (.08 + t * .9):.0f}" width="{l:.0f}" height="{2 * u:.1f}" rx="{u:.1f}" fill="#C9B6EE" opacity=".22"/>')
    return o


# ---------- Constellation: Leo in the night sky, as on the icon ----------


def constellation(w, h, done=8):
    """`done` stars of eight shine, the last one is Regulus. A picture of the theme shows all of them."""
    r, u = random.Random(8), h / 1000
    tall = w < h
    k, ox, oy = (w / 1080 * 1.06, w * .49, h * .685) if tall else (h / 1500 * .84, w * .57, h * .665)
    at = lambda q: (ox + (q[0] - 505) * k, oy + (q[1] - 425) * k)
    rx, ry = at(icon.REGULUS)
    o = ["<defs>", f'<radialGradient id="sky" gradientUnits="userSpaceOnUse" cx="{rx:.0f}" cy="{ry:.0f}" r="{(h if tall else w) * .74:.0f}"><stop offset="0" stop-color="#4668AC"/><stop offset=".34" stop-color="#25407C"/><stop offset=".72" stop-color="#14224F"/><stop offset="1" stop-color="#0B1230"/></radialGradient>',
         glow("shine", "#BFD3FF", .75), grad("silver", [(0, "#FFFFFF"), (.5, "#E6EBF7"), (1, "#B4C0DE")], .5, 1), "</defs>", f'<rect width="{w}" height="{h}" fill="url(#sky)"/>']
    for q in (215, 340, 500, 700, 950, 1260, 1640):
        o.append(f'<circle cx="{rx:.0f}" cy="{ry:.0f}" r="{q * k:.0f}" fill="none" stroke="#9DB0DC" stroke-width="{1.7 * k:.1f}" stroke-opacity=".30"/>')
    places = [at(q) for q in icon.STARS.values()]
    near = [(q, 60 * k) for q in places] + [((a[0] + (b[0] - a[0]) * t / 8, a[1] + (b[1] - a[1]) * t / 8), 26 * k) for a, b in ((at(a), at(b)) for a, b in icon.segments()) for t in range(9)] + [((rx, ry), 190 * k)]
    free = lambda q: all(math.dist(q, c) > far for c, far in near)
    for i in range(54):  # rows of fine stars that run out from Regulus
        a, d = 360 / 54 * i + r.uniform(-2, 2), (215 + r.uniform(0, 40)) * k
        while d < max(w, h) * 1.1:
            q = icon.at(d, a + 3 * math.sin(d / 90 / k), rx, ry)
            d += r.uniform(26, 50) * k
            if 0 < q[0] < w and 0 < q[1] < h and free(q):
                o.append(f'<circle cx="{q[0]:.0f}" cy="{q[1]:.0f}" r="{r.choice((1.3, 1.8, 2.6)) * k:.1f}" fill="#D3DEF8" opacity="{r.choice((.35, .5, .8))}"/>')
    n = 0
    while n < (16 if tall else 26):  # and some larger ones
        q = r.uniform(.03, .97) * w, r.uniform(.03, .97) * h
        if free(q) and math.dist(q, (rx, ry)) > 260 * k:
            n += 1
            o.append(path(icon.star(*q, r.uniform(7, 14) * k, .2), "#E6EBF7", opacity=r.choice((.45, .7, .95))))
    order = ["denebola", "chertan", "zosma", "algieba", "adhafera", "rasalas", "algenubi", None]
    lit = set(order[:done])
    for a, b in icon.LINES:
        (x1, y1), (x2, y2) = at(icon.place(a, False)), at(icon.place(b, False))
        on = a in lit and b in lit
        o.append(f'<path d="M{x1:.1f},{y1:.1f}L{x2:.1f},{y2:.1f}" stroke="#B9C7EA" stroke-width="{(13 if on else 2.6) * k:.1f}" stroke-opacity="{1 if on else .45}" stroke-linecap="round"/>')
    for name in order:
        x, y = at(icon.place(name, False))
        q, waist = (228 * .76 * k, .31) if name is None else (icon.SIZE[name] * .84 * k, .225)
        d = icon.star(x, y, q, waist)
        if name in lit:
            o.append(f'<circle cx="{x:.1f}" cy="{y:.1f}" r="{q * (1.7 if name is None else 2.1):.1f}" fill="url(#shine)"/>')
            o.append(path(d, "url(#silver)", stroke="url(#silver)", stroke_width=f"{icon.soft(q):.1f}", stroke_linejoin="round"))
        else:
            o.append(path(d, "#25407C", stroke="#D5DEF3", stroke_width=f"{3.4 * k:.1f}", stroke_linejoin="round", fill_opacity=".75"))
        if name is None and name in lit:
            o.append(path("M" + "L".join(map(icon.p, icon.tick(x, y, 116 * k))), stroke="#14224F", stroke_width=f"{35 * k:.1f}", stroke_linecap="round", stroke_linejoin="round"))
    return o


SCENES = {f.__name__: f for f in (philippines, uzbekistan, russia, mountains, forest, autumn, ocean, space, desert, city, constellation)}


def main():
    out = ROOT / "design/assets/themes"
    out.mkdir(parents=True, exist_ok=True)
    for name, scene in SCENES.items():
        if len(sys.argv) > 1 and name not in sys.argv[1:]:
            continue
        for shape, (w, h) in SIZES.items():
            svg = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}">{"".join(scene(w, h))}</svg>'
            tmp = Path(f"/tmp/{name}_{shape}")
            tmp.with_suffix(".svg").write_text(svg)
            subprocess.run(["rsvg-convert", "-w", str(w), tmp.with_suffix(".svg"), "-o", tmp.with_suffix(".png")], check=True)
            subprocess.run(["convert", tmp.with_suffix(".png"), "-quality", "86", out / f"{name}_{shape}.webp"], check=True)
        # The iPhone shows only the tall picture and the Mac the wide one; the samples in the theme panel and the widgets use the small one.
        tall = f"/tmp/{name}_tall.png"
        asset(name, [tall, "-quality", "84"], [f"/tmp/{name}_wide.png", "-resize", "1920x", "-quality", "84"])
        asset(f"{name}_small", [tall, "-gravity", "south", "-crop", "1080x720+0+230", "+repage", "-resize", "510x340", "-quality", "84"])


def asset(name, args, mac=None):
    """A picture for Xcode."""
    folder = ROOT / f"ios/Shared/Themes.xcassets/{name}.imageset"
    folder.mkdir(parents=True, exist_ok=True)
    subprocess.run(["convert", *args, folder / "picture.jpg"], check=True)
    images = [{"filename": "picture.jpg", "idiom": "universal"}]
    if mac:
        subprocess.run(["convert", *mac, folder / "wide.jpg"], check=True)
        images.append({"filename": "wide.jpg", "idiom": "mac"})
    (folder / "Contents.json").write_text(json.dumps({"images": images, "info": XCODE}, indent=2) + "\n")


if __name__ == "__main__":
    main()
