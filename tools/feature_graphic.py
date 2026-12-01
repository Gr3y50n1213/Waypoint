"""The 1024 x 500 Play feature graphic: the mark and the name (docs/brand.md), ink on white.

    python tools/feature_graphic.py <Archivo-Italic[wdth,wght].ttf> docs/brand/waypoint-mark.svg <out.png>

Archivo is an OFL Google Font (github.com/google/fonts, ofl/archivo); it is not kept here.
"""
import re, sys
from PIL import Image, ImageDraw, ImageFont

font_path, svg_path, out = sys.argv[1:4]
W, H = 1024, 500
INK = (18, 18, 18)
S = 4  # draw large, then scale down for smooth edges
img = Image.new("RGB", (W * S, H * S), "white")
d = ImageDraw.Draw(img)

# The mark: the SVG path is lines and a few quadratic curves in a 100-unit box.
path = open(svg_path, encoding="utf-8").read()
dpath = re.search(r' d="([^"]+)"', path).group(1)
font = ImageFont.truetype(font_path, 130 * S)
font.set_variation_by_axes([700, 112.5])  # weight bold, width 112.5
tw = d.textbbox((0, 0), "waypoint", font=font, anchor="ls")
text_w = tw[2] - tw[0]
scale = 3.4 * S
mark_w = (84.3 - 15.7) * scale  # the mark's extent in its 100-unit box
gap = 36 * S
left = (W * S - (mark_w + gap + text_w)) / 2
ox, oy = left - 15.7 * scale, (H * S - 100 * scale) / 2
def pt(x, y): return (ox + x * scale, oy + y * scale)
polys, cur, last = [], [], None
toks = re.findall(r"[MLQZ]|-?[\d.]+", dpath)
i = 0
while i < len(toks):
    t = toks[i]
    if t == "M":
        if cur: polys.append(cur)
        last = (float(toks[i+1]), float(toks[i+2])); cur = [pt(*last)]; i += 3
    elif t == "L":
        last = (float(toks[i+1]), float(toks[i+2])); cur.append(pt(*last)); i += 3
    elif t == "Q":
        cx, cy, x, y = map(float, toks[i+1:i+5])
        for k in range(1, 9):
            u = k / 8
            px = (1-u)**2*last[0] + 2*(1-u)*u*cx + u*u*x
            py = (1-u)**2*last[1] + 2*(1-u)*u*cy + u*u*y
            cur.append(pt(px, py))
        last = (x, y); i += 5
    elif t == "Z":
        polys.append(cur); cur = []; i += 1
    else:
        i += 1
if cur: polys.append(cur)
for p in polys:
    d.polygon(p, fill=INK)

d.text((left + mark_w + gap - tw[0], H * S / 2), "waypoint", font=font, fill=INK, anchor="lm")
img.resize((W, H), Image.LANCZOS).save(out)
