"""Builds the sport icon fonts WaypointSport.ttf and WaypointSport-Bold.ttf (owner's choice,
2026-11-12: Material solid sport pictograms).

Most icons are Google's Material Symbols (rounded, filled; Apache License 2.0, notice in
app/assets/fonts/MATERIAL-SYMBOLS-LICENSE.txt): weight 400 for the regular font, 700 for the
bold. Sports Material has no icon for are drawn here in Material's construction (a solid round
head, thick rounded limbs, solid craft), some built from Material's own figures. Code points
from 0xF200, never Phosphor's or the old gear font's.

Run: python tools/sport_icons.py <material 400 rounded dir>
     <material 700 rounded dir> <regular.ttf> <bold.ttf> <preview.html>
"""
import math
import os
import sys

import pathops
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.reverseContourPen import ReverseContourPen
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.svgLib.path import parse_path

K = 0.5522847498
# Limb width and head radius on the 256 grid, matched to Material's figures at 400 and 700.
STYLE = {'regular': (20, 23), 'bold': (25, 26)}
CUR = {'w': 20, 'head': 23, 'dir': None}


def _stroke(p):
    p.stroke(CUR['w'], pathops.LineCap.ROUND_CAP, pathops.LineJoin.ROUND_JOIN, 4)
    p.convertConicsToQuads()
    return p


def line(*pts):
    p = pathops.Path()
    p.moveTo(*pts[0])
    for q in pts[1:]:
        p.lineTo(*q)
    return _stroke(p)


def curve(*cmds):
    p = pathops.Path()
    for c in cmds:
        {'M': p.moveTo, 'L': p.lineTo, 'Q': p.quadTo, 'C': p.cubicTo}[c[0]](*c[1:])
    return _stroke(p)


def shape(*cmds):
    """A filled shape (no stroke)."""
    p = pathops.Path()
    for c in cmds:
        {'M': p.moveTo, 'L': p.lineTo, 'Q': p.quadTo, 'C': p.cubicTo}[c[0]](*c[1:])
    p.close()
    return p


def disc(cx, cy, r):
    p = pathops.Path()
    p.moveTo(cx + r, cy)
    p.cubicTo(cx + r, cy + K * r, cx + K * r, cy + r, cx, cy + r)
    p.cubicTo(cx - K * r, cy + r, cx - r, cy + K * r, cx - r, cy)
    p.cubicTo(cx - r, cy - K * r, cx - K * r, cy - r, cx, cy - r)
    p.cubicTo(cx + K * r, cy - r, cx + r, cy - K * r, cx + r, cy)
    p.close()
    return p


def head(cx, cy):
    return disc(cx, cy, CUR['head'])


def box(x0, y0, x1, y1, r):
    r = min(r, (x1 - x0) / 2, (y1 - y0) / 2)
    return shape(('M', x0 + r, y0), ('L', x1 - r, y0), ('Q', x1, y0, x1, y0 + r),
                 ('L', x1, y1 - r), ('Q', x1, y1, x1 - r, y1), ('L', x0 + r, y1),
                 ('Q', x0, y1, x0, y1 - r), ('L', x0, y0 + r), ('Q', x0, y0, x0 + r, y0))


def blade(x0, y0, x1, y1, width):
    """A solid paddle blade from (x0, y0) to its tip (x1, y1)."""
    dx, dy = x1 - x0, y1 - y0
    n = math.hypot(dx, dy)
    ox, oy = -dy / n * width / 2, dx / n * width / 2
    return shape(('M', x0, y0), ('Q', x0 + dx * 0.3 + ox, y0 + dy * 0.3 + oy, x1 + ox * 0.6, y1 + oy * 0.6),
                 ('Q', x1 + dx / n * width * 0.4, y1 + dy / n * width * 0.4, x1 - ox * 0.6, y1 - oy * 0.6),
                 ('Q', x0 + dx * 0.3 - ox, y0 + dy * 0.3 - oy, x0, y0))


def material(name, scale=1.0, dx=0.0, dy=0.0):
    """A Material Symbols icon (filled, rounded) on the 256 grid, scaled about the centre."""
    p = os.path.join(CUR['dir'], name + '-fill.svg')
    if not os.path.exists(p):
        p = os.path.join(CUR['dir'], name + '.svg')
    d = open(p, encoding='utf-8').read().split(' d="', 1)[1].split('"', 1)[0]
    out = pathops.Path()
    s = 256 / 960 * scale
    # svg (0..960, -960..0) -> 256 grid, scaled about (128, 128), then moved.
    t = (s, 0, 0, s, 128 - 128 * scale + dx, 256 * scale + 128 - 128 * scale + dy)
    parse_path(d, TransformPen(out.getPen(), t))
    return out


def minus(a, b):
    return pathops.op(a, b, pathops.PathOp.DIFFERENCE)


ICONS = {}


def icon(name, cp):
    def reg(fn):
        ICONS[name] = (cp, fn)
        return fn
    return reg


def from_material(name, cp, mat):
    ICONS[name] = (cp, lambda: [material(mat)])


# --- straight from Material Symbols -------------------------------------------------------
for i, (name, mat) in enumerate([
    ('run', 'steps'), ('runFigure', 'directions_run'), ('walk', 'directions_walk'),
    ('hike', 'hiking'), ('ride', 'pedal_bike'), ('rideFigure', 'directions_bike'),
    ('swim', 'pool'), ('strength', 'fitness_center'), ('yoga', 'self_improvement'),
    ('other', 'timer'), ('wheelchair', 'accessible_forward'), ('inlineSkate', 'roller_skating'),
    ('rowing', 'rowing'), ('kayak', 'kayaking'), ('surf', 'surfing'),
    ('skiAlpine', 'downhill_skiing'), ('snowboard', 'snowboarding'), ('snowshoe', 'snowshoeing'),
    ('iceSkate', 'ice_skating'), ('hiit', 'sprint'), ('circuit', 'exercise'),
    ('stretching', 'sports_gymnastics'), ('soccer', 'sports_soccer'),
    ('basketball', 'sports_basketball'), ('tennis', 'sports_tennis'),
    ('volleyball', 'sports_volleyball'), ('golf', 'sports_golf'),
    ('martialArts', 'sports_martial_arts'), ('boxing', 'sports_mma'), ('vr', 'head_mounted_device'),
]):
    from_material(name, 0xF200 + i, mat)


# --- built from Material's figures ---------------------------------------------------------
@icon('skiXc', 0xF240)
def _():
    # Material's Nordic walker (poles in hand) on long cross-country skis.
    return [material('nordic_walking', 0.86, 4, -14),
            curve(('M', 24, 222), ('L', 210, 222), ('Q', 236, 222, 238, 200))]


@icon('stairStepper', 0xF241)
def _():
    # Material's walker climbing Material's stairs.
    return [material('stairs_2', 1.0, 6, 22), material('directions_walk', 0.52, -24, -40)]


# --- drawn here in Material's construction -------------------------------------------------
@icon('canoe', 0xF242)
def _():
    hull = shape(('M', 20, 150), ('Q', 40, 150, 50, 166), ('L', 196, 166), ('Q', 206, 150, 226, 150),
                 ('Q', 210, 216, 124, 216), ('Q', 38, 216, 20, 150))
    # A single-bladed paddle crossing the body, as Material's kayaker holds a double one.
    return [hull, head(132, 60), line((128, 90), (124, 150)),
            line((126, 104), (98, 82)), line((126, 112), (136, 130)),
            line((72, 46), (178, 198)), blade(178, 198, 196, 240, 34)]


@icon('paddleBoard', 0xF243)
def _():
    # Standing on the board, the paddle crossing the body down to the water.
    return [box(16, 210, 240, 232, 11), head(118, 38), line((114, 68), (112, 140)),
            line((112, 140), (94, 200)), line((112, 140), (132, 200)),
            line((112, 86), (90, 72)), line((112, 98), (123, 112)),
            line((64, 40), (190, 192)), blade(190, 192, 204, 236, 34)]


@icon('indoorRower', 0xF244)
def _():
    flywheel = minus(disc(206, 168, 34), disc(206, 168, 10))
    return [line((20, 214), (190, 214)), box(56, 186, 112, 206, 8), flywheel,
            head(64, 98), line((84, 186), (72, 124)), line((76, 140), (152, 150)),
            line((152, 150), (182, 166)), line((86, 186), (130, 156), (160, 204))]


@icon('elliptical', 0xF245)
def _():
    return [line((28, 226), (226, 226)), line((206, 226), (194, 58)), line((176, 50), (222, 62)),
            head(108, 38), line((108, 66), (104, 134)), line((108, 86), (162, 112), (198, 98)),
            line((104, 134), (138, 166), (130, 202)), line((104, 134), (84, 170), (68, 198)),
            line((56, 202), (150, 206))]


@icon('pilates', 0xF246)
def _():
    # The hundred: lying on the mat, head and shoulders up, legs raised, arms reaching.
    return [box(16, 212, 240, 228, 8), head(52, 150), line((76, 168), (146, 196)),
            line((146, 196), (210, 122)), line((86, 174), (152, 160))]


@icon('dance', 0xF247)
def _():
    return [head(146, 36), line((142, 66), (128, 138)), line((138, 82), (182, 54), (200, 24)),
            line((138, 82), (90, 104)), line((128, 138), (184, 164)), line((128, 138), (114, 230))]


@icon('climbing', 0xF248)
def _():
    return [box(196, 12, 220, 244, 6), disc(176, 54, 14), disc(178, 126, 14), disc(174, 198, 14),
            line((92, 14), (136, 148)), head(140, 84), line((140, 112), (132, 166)),
            line((138, 120), (158, 78), (170, 58)), line((138, 120), (174, 128)),
            line((132, 166), (160, 186), (172, 198)), line((132, 166), (112, 202), (120, 238))]


@icon('bouldering', 0xF249)
def _():
    return [line((16, 26), (174, 26)), curve(('M', 174, 26), ('Q', 222, 26, 240, 90)),
            disc(104, 42, 12), disc(160, 42, 12), head(132, 92), line((132, 120), (132, 162)),
            line((130, 126), (104, 52)), line((134, 126), (160, 52)),
            line((132, 162), (108, 178), (100, 206)), line((132, 162), (156, 178), (164, 206)),
            box(40, 218, 216, 240, 8)]


@icon('pickleball', 0xF24A)
def _():
    paddle = box(36, 20, 158, 142, 50)
    ball = minus(minus(minus(disc(196, 190, 40), disc(182, 176, 8)), disc(210, 184, 8)), disc(194, 208, 8))
    return [paddle, box(82, 132, 112, 222, 12), ball]


@icon('badminton', 0xF24B)
def _():
    cork = shape(('M', 96, 176), ('L', 160, 176), ('Q', 160, 232, 128, 232), ('Q', 96, 232, 96, 176))
    return [cork, line((104, 168), (60, 36)), line((152, 168), (196, 36)), line((60, 36), (196, 36)),
            line((120, 168), (110, 40)), line((136, 168), (146, 40)), line((76, 96), (180, 96))]


def glyph_of(fn):
    b = pathops.OpBuilder(fix_winding=True, keep_starting_points=False)
    for part in fn():
        b.add(part, pathops.PathOp.UNION)
    res = b.resolve()
    res.convertConicsToQuads()
    return res


def build(out_ttf, family):
    names = ['.notdef'] + list(ICONS)
    glyphs = {'.notdef': TTGlyphPen(None).glyph()}
    svgs = {}
    for name, (cp, fn) in ICONS.items():
        res = glyph_of(fn)
        sp = SVGPathPen(None)
        res.draw(sp)
        svgs[name] = sp.getCommands()
        tt = TTGlyphPen(None)
        # 256 grid -> font units (Phosphor's em box: x * 4, y = 960 - y * 4).
        res.draw(TransformPen(ReverseContourPen(Cu2QuPen(tt, max_err=1.0, reverse_direction=False)),
                              (4, 0, 0, -4, 0, 960)))
        glyphs[name] = tt.glyph()
    fb = FontBuilder(1024, isTTF=True)
    fb.setupGlyphOrder(names)
    fb.setupCharacterMap({cp: name for name, (cp, _) in ICONS.items()})
    fb.setupGlyf(glyphs)
    gtab = fb.font['glyf']
    metrics = {}
    for n in names:
        g = gtab[n]
        g.recalcBounds(gtab)
        metrics[n] = (1024, getattr(g, 'xMin', 0))
    fb.setupHorizontalMetrics(metrics)
    fb.setupHorizontalHeader(ascent=960, descent=-64)
    fb.setupNameTable({'familyName': family, 'styleName': 'Regular',
                       'copyright': 'Material Symbols (Apache License 2.0, Google) and Waypoint sport icons'})
    fb.setupOS2(sTypoAscender=960, sTypoDescender=-64, usWinAscent=960, usWinDescent=64)
    fb.setupPost()
    fb.save(out_ttf)
    return svgs


def preview(path, regular, bold):
    cells = []
    for name, (cp, _) in ICONS.items():
        r, b = regular[name], bold[name]
        cells.append('<figure><svg viewBox="0 0 256 256" width="72"><path d="%s"/></svg>'
                     '<svg viewBox="0 0 256 256" width="72"><path d="%s"/></svg>'
                     '<svg viewBox="0 0 256 256" width="24"><path d="%s"/></svg>'
                     '<figcaption>%s %s</figcaption></figure>' % (r, b, b, name, hex(cp)))
    html = ('<style>body{font:12px system-ui;margin:12px;background:#fff;color:#121714}main{display:grid;'
            'grid-template-columns:repeat(6,1fr);gap:8px}figure{margin:0;display:flex;flex-wrap:wrap;'
            'justify-content:center;align-items:flex-end;gap:4px;border:1px solid #ddd;border-radius:10px;'
            'padding:6px}figcaption{width:100%;text-align:center}path{fill:#121714}</style><main>'
            + ''.join(cells) + '</main>')
    open(path, 'w', encoding='utf-8').write(html)


if __name__ == '__main__':
    d400, d700, out_r, out_b, prev = sys.argv[1:6]
    CUR.update(w=STYLE['regular'][0], head=STYLE['regular'][1], dir=d400)
    reg = build(out_r, 'WaypointSport')
    CUR.update(w=STYLE['bold'][0], head=STYLE['bold'][1], dir=d700)
    bold = build(out_b, 'WaypointSportBold')
    preview(prev, reg, bold)
    print('ok', len(ICONS), 'icons')
