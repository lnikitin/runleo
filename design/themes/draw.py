#!/usr/bin/env python3
"""Draws the picture themes as SVG and renders them to client/assets/themes.

Every scene is drawn twice, tall for phones and wide for computers. Task cards cover the upper part of the screen, so
the interesting things stand in the lower third, and the sky stays dark enough for white text.
Needs rsvg-convert and ImageMagick.
"""
import math
import random
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).parents[2]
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


# ---------- Russia: a winter evening, a wooden church and a log house among firs and birches ----------


def russia(w, h):
    r, u = random.Random(12), h / 1000
    o = ["<defs>", grad("sky", [(0, "#101C3A"), (.36, "#1F3B68"), (.62, "#4F7FAE"), (.76, "#C9A9BE"), (.84, "#F1C6B4"), (1, "#F1C6B4")]),
         grad("snow", [(0, "#F4F8FD"), (1, "#A9C3E0")]), grad("snow2", [(0, "#DDE9F6"), (1, "#93B1D3")]),
         grad("logs", [(0, "#8A5A3A"), (1, "#5C3823")]), grad("onion", [(0, "#5F7280"), (.45, "#C3D0D9"), (1, "#56677A")], 1, 0),
         grad("smoke", [(0, "#fff", 0), (1, "#fff", .45)]), "</defs>", f'<rect width="{w}" height="{h}" fill="url(#sky)"/>']
    for _ in range(int(70 * w / h) + 40):
        o.append(f'<circle cx="{r.uniform(0, w):.0f}" cy="{r.uniform(0, h * .5):.0f}" r="{r.uniform(.7, 1.9) * u:.1f}" fill="#fff" opacity="{r.uniform(.25, .8):.2f}"/>')
    gy = h * .80

    def fir(x, y, hh, dark, snow=None):
        d = ""
        for i in range(5):
            t = i / 5
            yy, ww = y - hh * (1 - t) + hh * .0, hh * (.10 + .20 * t)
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

    # Forest on the horizon
    for col, off, lo, hi in (("#7C93B8", 44, 50, 92), ("#4C6A93", 20, 56, 112)):
        x = -20 * u
        while x < w + 20 * u:
            fir(x, gy - off * u + 24 * u, r.uniform(lo, hi) * u, col)
            x += r.uniform(15, 27) * u
    o.append(ridge(w, h, gy + 4 * u, 20 * u, 210 * u, r, "url(#snow2)"))

    def onion(x, y, rr):
        o.append(f'<rect x="{x - rr * .55:.1f}" y="{y - rr * 1.1:.1f}" width="{rr * 1.1:.1f}" height="{rr * 1.15:.1f}" fill="url(#logs)"/>')
        t = y - rr * 1.1
        o.append(path(f"M{x - rr * .6:.1f},{t:.1f} C{x - rr * 1.55:.1f},{t - rr * .75:.1f} {x - rr * .55:.1f},{t - rr * 1.35:.1f} {x:.1f},{t - rr * 2.35:.1f} "
                      f"C{x + rr * .55:.1f},{t - rr * 1.35:.1f} {x + rr * 1.55:.1f},{t - rr * .75:.1f} {x + rr * .6:.1f},{t:.1f}Z", "url(#onion)"))
        for i in range(1, 6):
            yy = t - rr * (.12 + i * .27)
            ww = rr * (1.02 - abs(i - 2) * .17) * (.98 if i < 4 else .55 if i == 4 else .3)
            o.append(path(f"M{x - ww:.1f},{yy:.1f} " + " ".join(f"q{ww / 6:.1f},{rr * .13:.1f} {ww / 3:.1f},0" for _ in range(6)), stroke="#4B5B6B", stroke_width=f"{1.1 * u:.1f}", opacity=".55"))
        o.append(path(f"M{x - rr * .7:.1f},{t - rr * .98:.1f} Q{x - rr * .25:.1f},{t - rr * 1.5:.1f} {x:.1f},{t - rr * 2.3:.1f} Q{x - rr * .02:.1f},{t - rr * 1.4:.1f} {x - rr * .7:.1f},{t - rr * .98:.1f}Z", "#fff", opacity=".85"))
        c = t - rr * 2.35
        o.append(path(f"M{x:.1f},{c:.1f} v{-rr * .85:.1f} M{x - rr * .27:.1f},{c - rr * .52:.1f} h{rr * .54:.1f} M{x - rr * .15:.1f},{c - rr * .70:.1f} h{rr * .3:.1f} M{x - rr * .16:.1f},{c - rr * .30:.1f} l{rr * .32:.1f},{rr * .12:.1f}",
                      stroke="#E9C46A", stroke_width=f"{2.2 * u:.1f}", stroke_linecap="round"))

    def logs(x, y, ww, hh):
        o.append(f'<rect x="{x:.1f}" y="{y - hh:.1f}" width="{ww:.1f}" height="{hh:.1f}" fill="url(#logs)"/>')
        n = int(hh / (9 * u))
        for i in range(1, n):
            o.append(path(f"M{x:.1f},{y - i * hh / n:.1f} h{ww:.1f}", stroke="#3F2616", stroke_width=f"{1.4 * u:.1f}", opacity=".6"))
        for ex in (x, x + ww):
            for i in range(n):
                o.append(f'<circle cx="{ex:.1f}" cy="{y - (i + .5) * hh / n:.1f}" r="{hh / n * .5:.1f}" fill="#A87350"/>')

    def window(x, y, ww, hh):
        o.append(f'<rect x="{x - ww * .95:.1f}" y="{y - ww * .28:.1f}" width="{ww * 1.9:.1f}" height="{hh + ww * .56:.1f}" fill="#DDEBF7"/>')
        o.append(f'<rect x="{x - ww / 2:.1f}" y="{y:.1f}" width="{ww:.1f}" height="{hh:.1f}" fill="#FFD06B"/>')
        o.append(path(f"M{x:.1f},{y:.1f} v{hh:.1f} M{x - ww / 2:.1f},{y + hh * .45:.1f} h{ww:.1f}", stroke="#8A5A3A", stroke_width=f"{1.8 * u:.1f}"))
        o.append(path(f"M{x - ww * 1.1:.1f},{y - ww * .26:.1f} L{x:.1f},{y - ww * .95:.1f} L{x + ww * 1.1:.1f},{y - ww * .26:.1f}Z", "#7FB2DA"))

    def roof(x, y, ww, hh, over):
        o.append(path(f"M{x - over:.1f},{y + 3 * u:.1f} L{x + ww / 2:.1f},{y - hh:.1f} L{x + ww + over:.1f},{y + 3 * u:.1f}Z", "#6B4128"))
        o.append(path(f"M{x - over - 5 * u:.1f},{y + 3 * u:.1f} Q{x - over - 3 * u:.1f},{y - 8 * u:.1f} {x - over + 4 * u:.1f},{y - 9 * u:.1f} L{x + ww / 2:.1f},{y - hh - 15 * u:.1f} L{x + ww + over - 4 * u:.1f},{y - 9 * u:.1f} "
                      f"Q{x + ww + over + 3 * u:.1f},{y - 8 * u:.1f} {x + ww + over + 5 * u:.1f},{y + 3 * u:.1f} L{x + ww / 2:.1f},{y - hh + 5 * u:.1f}Z", "url(#snow)"))

    def church(x, y, k):
        a = u * k
        logs(x - 62 * a, y, 124 * a, 66 * a)
        roof(x - 62 * a, y - 66 * a, 124 * a, 34 * a, 9 * a)
        logs(x - 34 * a, y - 74 * a, 68 * a, 62 * a)
        roof(x - 34 * a, y - 136 * a, 68 * a, 34 * a, 8 * a)
        onion(x - 48 * a, y - 82 * a, 13 * a)
        onion(x + 48 * a, y - 82 * a, 13 * a)
        onion(x, y - 164 * a, 21 * a)
        window(x - 38 * a, y - 46 * a, 11 * a, 19 * a)
        window(x + 38 * a, y - 46 * a, 11 * a, 19 * a)
        window(x, y - 116 * a, 11 * a, 19 * a)
        o.append(path(f"M{x - 13 * a:.1f},{y:.1f} v{-30 * a:.1f} q{13 * a:.1f},{-17 * a:.1f} {26 * a:.1f},0 v{30 * a:.1f}Z", "#3B2314"))

    def izba(x, y, k):
        a = u * k
        o.append(path(f"M{x + 62 * a:.1f},{y - 128 * a:.1f} q{-22 * a:.1f},{-46 * a:.1f} {6 * a:.1f},{-84 * a:.1f} t{4 * a:.1f},{-84 * a:.1f} q{26 * a:.1f},{44 * a:.1f} {4 * a:.1f},{84 * a:.1f} t{2 * a:.1f},{84 * a:.1f}Z", "url(#smoke)"))
        o.append(f'<rect x="{x + 54 * a:.1f}" y="{y - 128 * a:.1f}" width="{17 * a:.1f}" height="{50 * a:.1f}" fill="#A4533B"/>')
        o.append(f'<rect x="{x + 51 * a:.1f}" y="{y - 134 * a:.1f}" width="{23 * a:.1f}" height="{8 * a:.1f}" rx="{4 * a:.1f}" fill="#fff"/>')
        logs(x - 70 * a, y, 140 * a, 64 * a)
        roof(x - 70 * a, y - 64 * a, 140 * a, 58 * a, 15 * a)
        for i in (-1, 0, 1):
            window(x + i * 43 * a, y - 48 * a, 16 * a, 24 * a)
        o.append(f'<circle cx="{x:.1f}" cy="{y - 86 * a:.1f}" r="{9 * a:.1f}" fill="#FFD06B" stroke="#DDEBF7" stroke-width="{4 * a:.1f}"/>')

    tall = w < h
    church(w * (.34 if tall else .60), gy + 12 * u, 1.12 if tall else 1.2)
    for x, hh in ((.60, 118), (.66, 92), (.10, 104)) if tall else ((.505, 128), (.475, 96), (.69, 130), (.72, 100), (.33, 120), (.12, 110), (.15, 80)):
        fir(w * x, gy + 26 * u, hh * u, "#24435F", "#E6EFF8")
    o.append(ridge(w, h, gy + 40 * u, 26 * u, 260 * u, r, "url(#snow)"))
    izba(w * (.72 if tall else .24), gy + 66 * u, 1.06 if tall else 1.2)
    o.append(path(f"M0,{gy + 74 * u:.0f} Q{w * .35:.0f},{gy + 44 * u:.0f} {w * .62:.0f},{gy + 66 * u:.0f} T{w},{gy + 62 * u:.0f} V{h} H0Z", "url(#snow)"))
    # Path to the house
    px = w * (.72 if tall else .24)
    o.append(path(f"M{px - 10 * u:.0f},{gy + 66 * u:.0f} Q{px - 60 * u:.0f},{gy + 110 * u:.0f} {px - 10 * u:.0f},{h} H{px + 90 * u:.0f} Q{px + 6 * u:.0f},{gy + 110 * u:.0f} {px + 10 * u:.0f},{gy + 66 * u:.0f}Z", "#8FAED0", opacity=".5"))

    # Birches in front
    def birch(x, k, lean):
        a = u * k
        top = gy - 330 * a
        o.append(path(f"M{x - 13 * a:.1f},{h} Q{x + lean * .3 * a:.1f},{gy - 80 * a:.1f} {x + lean * a - 3 * a:.1f},{top:.1f} h{6 * a:.1f} Q{x + lean * .3 * a + 24 * a:.1f},{gy - 80 * a:.1f} {x + 15 * a:.1f},{h}Z", "#F3F1EC"))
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
        birch(w * .045, 1.0, 26)
        birch(w * .965, .82, -14)
    else:
        birch(w * .035, 1.1, 30)
        birch(w * .075, .85, 10)
        birch(w * .94, 1.15, -24)
        birch(w * .86, .8, 12)
    # Falling snow
    for _ in range(int(120 * w / h) + 60):
        o.append(f'<circle cx="{r.uniform(0, w):.0f}" cy="{r.uniform(0, h):.0f}" r="{r.uniform(1.2, 3.6) * u:.1f}" fill="#fff" opacity="{r.uniform(.35, .9):.2f}"/>')
    return o


SCENES = {"philippines": philippines, "uzbekistan": uzbekistan, "russia": russia}


def main():
    out = ROOT / "client/assets/themes"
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


if __name__ == "__main__":
    main()
