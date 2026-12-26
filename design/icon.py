#!/usr/bin/env python3
"""The icon of Asterleo: the constellation Leo at night. The brightest star, Regulus, is a task that is done.

Draws it once and puts it into every program in the form that each system wants:
    python3 design/icon.py            needs rsvg-convert (librsvg), Pillow and the font Inter
"""
import io, math, pathlib, random, subprocess
from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parent.parent
# Where the stars stand in a square of 1024. As in the sky, with more room between the close ones.
STARS = {"denebola": (146, 646), "chertan": (366, 650), "zosma": (314, 406), "algieba": (552, 440), "adhafera": (556, 254), "rasalas": (708, 150), "algenubi": (864, 258)}
REGULUS = (700, 694)
SIZE = {"denebola": 80, "chertan": 57, "zosma": 71, "algieba": 81, "adhafera": 59, "rasalas": 66, "algenubi": 71}
LINES = [("algenubi", "rasalas"), ("rasalas", "adhafera"), ("adhafera", "algieba"), ("algieba", None), (None, "chertan"), ("chertan", "denebola"), ("denebola", "zosma"), ("zosma", "algieba")]
# 16 to 32 points: fewer and larger stars, thick lines, an empty sky
FEW = {"denebola": (138, 650), "zosma": (296, 390), "algieba": (548, 432), "rasalas": (664, 172), "algenubi": (872, 280)}
FEW_LINES = [("algenubi", "rasalas"), ("rasalas", "algieba"), ("algieba", None), (None, "denebola"), ("denebola", "zosma"), ("zosma", "algieba")]
SKY = [(0, "#35508A"), (.48, "#1B2B57"), (1, "#0C1430")]
SILVER = [(0, "#FFFFFF"), (.5, "#E6EBF7"), (1, "#B4C0DE")]
LINE, LINE_SMALL, ORBIT, DUST, INK = "#A9B8DC", "#C3CFEC", "#9DB0DC", "#C9D5F2", "#111C3E"


def at(r, degrees, x, y): return x + r * math.cos(math.radians(degrees)), y + r * math.sin(math.radians(degrees))
def n(v): return f"{v:.1f}".rstrip("0").rstrip(".")
def p(q): return f"{n(q[0])},{n(q[1])}"


def star(x, y, r, waist=.225):
    """A star with four points. The ends are round because the outline is drawn too, `soft(r)` wide."""
    d = f"M{p(at(r, -90, x, y))}"
    for a in (-45, 45, 135, 225): d += f"Q{p(at(r * waist * 1.41, a, x, y))} {p(at(r, a + 45, x, y))}"
    return d + "Z"


def soft(r): return r * .12
def tick(x, y, k): return [(x - k * .44, y + k * .03), (x - k * .11, y + k * .35), (x + k * .49, y - k * .35)]


def outline(points, width):
    """The outline of a check mark with round ends, for the systems that cannot cut a line out of a shape"""
    a, b, c = points; h = width / 2
    u, v = (math.atan2(b[1] - a[1], b[0] - a[0]), math.atan2(c[1] - b[1], c[0] - b[0]))
    side = lambda q, ang, s: (q[0] - s * h * math.sin(ang), q[1] + s * h * math.cos(ang))
    # the inner corner: where the two upper sides meet
    (x1, y1), (x2, y2) = side(a, u, -1), side(c, v, -1); du, dv = (math.cos(u), math.sin(u)), (math.cos(v), math.sin(v))
    t = ((x2 - x1) * dv[1] - (y2 - y1) * dv[0]) / (du[0] * dv[1] - du[1] * dv[0]); inner = x1 + t * du[0], y1 + t * du[1]
    arc = lambda q: f"A{n(h)},{n(h)} 0 0 0 {p(q)}"
    return f"M{p(side(a, u, -1))}{arc(side(a, u, 1))}L{p(side(b, u, 1))}{arc(side(b, v, 1))}L{p(side(c, v, 1))}{arc(side(c, v, -1))}L{p(inner)}Z"


def place(name, few): return REGULUS if name is None else (FEW if few else STARS)[name]


def segments(few=False, short=0):
    """The lines. With `short` they end before the middle of Regulus, where the check mark may be a hole."""
    for a, b in FEW_LINES if few else LINES:
        a, b = place(a, few), place(b, few)
        if short and REGULUS in (a, b):
            if a == REGULUS: a, b = b, a
            d = math.dist(a, b); b = b[0] + (a[0] - b[0]) * short / d, b[1] + (a[1] - b[1]) * short / d
        yield a, b


def dust(left=-250, end=1150):
    """Fine stars in rows that run out from Regulus and keep away from the constellation"""
    rnd = random.Random(4); near = [(q, 62) for q in STARS.values()] + [((a[0] + (b[0] - a[0]) * t / 8, a[1] + (b[1] - a[1]) * t / 8), 40) for a, b in segments() for t in range(9)]
    for i in range(20):
        a, r = 18 * i + rnd.uniform(-4, 4), 325 + rnd.uniform(0, 30)
        while r < end:
            q = at(r, a + 3 * math.sin(r / 60), *REGULUS); r += rnd.uniform(30, 46); size, light = rnd.choice((3.5, 4.5, 6)), rnd.choice((.25, .38, .5))
            if left < q[0] < 1274 and -250 < q[1] < 1274 and all(math.dist(q, c) > far for c, far in near): yield q, size, light


ORBITS = (300, 432, 580, 745, 930)


# ---- SVG

def gradient(id, stops, where): return f'<{where[0]} id="{id}" {where[1]}>' + "".join(f'<stop offset="{o}" stop-color="{c}"/>' for o, c in stops) + f"</{where[0]}>"


def sky(few=False):
    b = '<rect x="-256" y="-256" width="1536" height="1536" fill="url(#sky)"/>'
    if few: return b
    b += "".join(f'<circle cx="{REGULUS[0]}" cy="{REGULUS[1]}" r="{r}" fill="none" stroke="{ORBIT}" stroke-width="5" stroke-opacity=".34"/>' for r in ORBITS)
    return b + "".join(f'<circle cx="{n(q[0])}" cy="{n(q[1])}" r="{r}" fill="{DUST}" fill-opacity="{o}"/>' for q, r, o in dust())


def leo(few=False, line=LINE, fill="url(#silver)", ink=INK):
    """The constellation. Without `ink` the check mark is a hole."""
    width = 44 if few else 21; mark = 160 if few else 152; R = 222 if few else 228; waist = .36 if few else .31
    one = lambda x, y, r, w: f'<path d="{star(x, y, r, w)}" fill="{fill}" stroke="{fill}" stroke-width="{n(soft(r))}" stroke-linejoin="round"/>'
    b = "".join(f'<path d="M{p(a)}L{p(z)}" stroke="{line}" stroke-width="{width}" stroke-linecap="round"/>' for a, z in segments(few, 0 if ink else 120))
    b += "".join(one(*q, 104 if few else SIZE[k], .27 if few else .225) for k, q in (FEW if few else STARS).items())
    (x, y), thick = REGULUS, mark * (.35 if few else .3)
    if not ink: return b + f'<path d="{star(x, y, R, waist)}{outline(tick(x, y, mark), thick)}" fill="{fill}" fill-rule="evenodd"/><path d="{star(x, y, R, waist)}" fill="none" stroke="{fill}" stroke-width="{n(soft(R))}" stroke-linejoin="round"/>'
    return b + one(x, y, R, waist) + f'<path d="M{"L".join(map(p, tick(x, y, mark)))}" fill="none" stroke="{ink}" stroke-width="{n(thick)}" stroke-linecap="round" stroke-linejoin="round"/>'


def alone(radius=230):
    """16 and 20 points: the star with the check mark and two others are all that can be seen"""
    b = "".join(f'<path d="{star(*q, r, w)}" fill="url(#silver)" stroke="url(#silver)" stroke-width="{n(soft(r))}" stroke-linejoin="round"/>' for q, r, w in (((600, 610), 356, .42), ((216, 250), 128, .3), ((560, 128), 84, .3)))
    return svg(sky(True) + b + f'<path d="M{"L".join(map(p, tick(600, 610, 270)))}" fill="none" stroke="{INK}" stroke-width="112" stroke-linecap="round" stroke-linejoin="round"/>', f'<rect width="1024" height="1024" rx="{radius}"/>')


def moved(body, scale): return f'<g transform="translate(512 512) scale({scale}) translate(-524 -500)">{body}</g>'


def svg(body, clip="", box="0 0 1024 1024"):
    defs = gradient("sky", SKY, ("radialGradient", f'gradientUnits="userSpaceOnUse" cx="{REGULUS[0]}" cy="{REGULUS[1]}" r="880"')) + gradient("silver", SILVER, ("linearGradient", 'x1="0" y1="0" x2=".5" y2="1"'))
    if clip: defs += f'<clipPath id="clip">{clip}</clipPath>'; body = f'<g clip-path="url(#clip)">{body}</g>'
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{box}"><defs>{defs}</defs>{body}</svg>'


def tile(few=False, radius=230): return svg(sky(few) + leo(few, LINE_SMALL if few else LINE), f'<rect width="1024" height="1024" rx="{radius}"/>')


def mac(few=False, one=False):
    """The tile of macOS is smaller than its picture and has a shadow. At 16 points it fills the picture."""
    if one: return alone()
    inner = f'<g transform="translate(100 100) scale(.8047)"><g clip-path="url(#clip)">{sky(few)}{leo(few, LINE_SMALL if few else LINE)}</g></g>'
    shade = '<filter id="shade" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="14"/></filter>'
    s = svg(f'<rect x="100" y="112" width="824" height="824" rx="185" fill="#000" fill-opacity=".3" filter="url(#shade)"/>{inner}')
    return s.replace("<defs>", f'<defs>{shade}<clipPath id="clip"><rect width="1024" height="1024" rx="230"/></clipPath>', 1)


def banner(lines):
    """The wide picture at the top of the page in Google Play"""
    k = .47; dots = "".join(f'<circle cx="{n(q[0])}" cy="{n(q[1])}" r="{r}" fill="{DUST}" fill-opacity="{o}"/>' for q, r, o in dust(-1200, 2200))
    rings = "".join(f'<circle cx="{REGULUS[0]}" cy="{REGULUS[1]}" r="{r}" fill="none" stroke="{ORBIT}" stroke-width="5" stroke-opacity=".3"/>' for r in (*ORBITS, 1130, 1345, 1575))
    wide = '<rect x="-1700" y="-700" width="3400" height="2400" fill="url(#sky)"/>'
    text = "".join(f'<text x="72" y="{y}" font-family="Inter" font-size="{size}" font-weight="{weight}" fill="{color}" letter-spacing="{gap}">{t}</text>'
        for t, y, size, weight, color, gap in (("Asterleo", 232, 92, 600, "#FFFFFF", -2.5), (lines[0], 298, 34, 400, "#C9D5F2", 0), (lines[1], 344, 34, 400, "#C9D5F2", 0)))
    # The dots do not run through the words.
    veil = gradient("veil", [(0, "#0F1A3B"), (.62, "#0F1A3B")], ("linearGradient", "")).replace("</linearGradient>", '<stop offset="1" stop-color="#0F1A3B" stop-opacity="0"/></linearGradient>')
    return svg(f'<defs>{veil}</defs><g transform="translate(772 250) scale({k}) translate(-524 -440)">{wide}{rings}{dots}</g><rect width="640" height="500" fill="url(#veil)" fill-opacity=".72"/>'
        f'<g transform="translate(772 250) scale({k}) translate(-524 -440)">{leo()}</g>{text}', box="0 0 1024 500")


def png(source, size, height=None):
    return Image.open(io.BytesIO(subprocess.run(["rsvg-convert", "-w", str(size), "-h", str(height or size)], input=source.encode(), capture_output=True, check=True).stdout)).convert("RGBA")


def save(image, path, mode="RGBA"): image.convert(mode).save(ROOT / path, optimize=True)


# ---- Android: the picture is 108 wide, of which 72 are seen. 1024 is the seen part, so the whole is 1536.

HEAD = '<?xml version="1.0" encoding="utf-8"?>\n<!-- Made by design/icon.py -->\n<vector xmlns:android="http://schemas.android.com/apk/res/android"{more} android:width="{s}dp" android:height="{s}dp" android:viewportWidth="{v}" android:viewportHeight="{v}">\n'


def circle(q, r): return f"M{n(q[0] - r)},{n(q[1])}a{n(r)},{n(r)} 0 1,0 {n(2 * r)},0a{n(r)},{n(r)} 0 1,0 {n(-2 * r)},0"


def items(stops): return "".join(f'<item android:offset="{o}" android:color="{c}"/>' for o, c in stops)


def android_background():
    x, y = REGULUS
    s = HEAD.format(more=' xmlns:aapt="http://schemas.android.com/aapt"', s=108, v=1536) + '    <group android:translateX="256" android:translateY="256">\n'
    s += f'        <path android:pathData="M-256,-256h1536v1536h-1536z"><aapt:attr name="android:fillColor"><gradient android:type="radial" android:centerX="{x}" android:centerY="{y}" android:gradientRadius="880">{items(SKY)}</gradient></aapt:attr></path>\n'
    s += "".join(f'        <path android:pathData="{circle(REGULUS, r)}" android:strokeColor="{ORBIT}" android:strokeWidth="5" android:strokeAlpha="0.34"/>\n' for r in ORBITS)
    rows = list(dust())
    for light in (.25, .38, .5): s += f'        <path android:pathData="{"".join(circle(q, r) for q, r, o in rows if o == light)}" android:fillColor="{DUST}" android:fillAlpha="{light}"/>\n'
    return s + "    </group>\n</vector>\n"


def android_leo(size, view, scale, shift, color=None):
    """In colour, or in one colour with the check mark as a hole"""
    s = HEAD.format(more="" if color else ' xmlns:aapt="http://schemas.android.com/aapt"', s=size, v=view)
    s += f'    <group android:scaleX="{scale}" android:scaleY="{scale}" android:translateX="{n(shift[0])}" android:translateY="{n(shift[1])}">\n'
    s += f'        <path android:pathData="{"".join(f"M{p(a)}L{p(b)}" for a, b in segments(False, 120))}" android:strokeColor="{color or LINE}" android:strokeWidth="{26 if color else 21}" android:strokeLineCap="round"' + (' android:strokeAlpha="0.75"' if color else "") + "/>\n"
    for q, r, waist in [(STARS[k], SIZE[k] * (1.12 if color else 1), .225) for k in STARS] + [(REGULUS, 228, .31)]:
        d, w = star(*q, r, waist), n(soft(r))
        if color:
            hole = outline(tick(*q, 156), 48) if q == REGULUS else ""
            s += f'        <path android:pathData="{d}{hole}" android:fillColor="{color}" android:fillType="evenOdd"/>\n        <path android:pathData="{d}" android:strokeColor="{color}" android:strokeWidth="{w}" android:strokeLineJoin="round"/>\n'
        else:
            g = f'<gradient android:type="linear" android:startX="{n(q[0] - r * .7)}" android:startY="{n(q[1] - r)}" android:endX="{n(q[0] + r * .3)}" android:endY="{n(q[1] + r)}">{items(SILVER)}</gradient>'
            s += f'        <path android:pathData="{d}" android:strokeWidth="{w}" android:strokeLineJoin="round"><aapt:attr name="android:fillColor">{g}</aapt:attr><aapt:attr name="android:strokeColor">{g}</aapt:attr></path>\n'
    if not color: s += f'        <path android:pathData="M{"L".join(map(p, tick(*REGULUS, 152)))}" android:strokeColor="{INK}" android:strokeWidth="45.6" android:strokeLineCap="round" android:strokeLineJoin="round"/>\n'
    return s + "    </group>\n</vector>\n"


def main():
    full, small = tile(), tile(True)
    square = svg(sky() + leo())
    mask = svg(sky() + moved(leo(), .78)) # the circle that is always seen is four fifths of the picture
    one = lambda color, scale=1.0: svg(moved(leo(line=color, fill=color, ink=None), scale))
    save(png(square, 512), "store/icon.png", "RGB")
    for language, lines in {"en-US": ("Your tasks on your phone", "and your computer"), "ru-RU": ("Ваши задачи на телефоне", "и компьютере")}.items():
        save(png(banner(lines), 1024, 500), f"store/{language}/images/featureGraphic.png", "RGB")
    save(png(full, 128), "rust/windows/ui/icon.png")
    sizes = [16, 20, 24, 32, 40, 48, 64, 256]; pictures = [png(alone() if s <= 20 else small if s <= 32 else full, s) for s in sizes]
    pictures[-1].save(ROOT / "rust/windows/ui/icon.ico", sizes=[(s, s) for s in sizes], append_images=pictures[:-1])
    ios = "ios/App/Assets.xcassets/AppIcon.appiconset/"
    save(png(square, 1024), ios + "light.png", "RGB")
    save(png(svg(leo()), 1024), ios + "dark.png") # the system puts its own dark sky behind it
    grey = Image.new("RGBA", (1024, 1024), "#000"); grey.alpha_composite(png(one("#FFFFFF"), 1024)); save(grey, ios + "tinted.png", "L")
    for s in (16, 32, 64, 128, 256, 512, 1024): save(png(mac(s <= 32, s == 16), s), f"ios/Mac/Assets.xcassets/AppIcon.appiconset/{s}.png")
    web = "web/public/icons/"
    save(png(small, 48), web + "48.png"); save(png(full, 192), web + "192.png"); save(png(full, 512), web + "512.png"); save(png(square, 180), web + "apple.png", "RGB"); save(png(mask, 512), web + "maskable.png", "RGB")
    save(png(one("#FFFFFF", 1.06), 96), web + "badge.png")
    res = ROOT / "android/app/src/main/res/drawable"
    (res / "ic_launcher_background.xml").write_text(android_background())
    k = .84; (res / "ic_launcher_foreground.xml").write_text(android_leo(108, 1536, k, (768 - 524 * k, 768 - 500 * k)))
    k = .8; (res / "ic_launcher_monochrome.xml").write_text(android_leo(108, 1536, k, (768 - 524 * k, 768 - 500 * k), "#FFFFFF"))
    k = 1.06; (res / "ic_notification.xml").write_text(android_leo(24, 1024, k, (512 - 524 * k, 512 - 500 * k), "#FFFFFF"))


if __name__ == "__main__": main()
