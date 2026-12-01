"""Draws the Waypoint mark (docs/brand.md, ADR 0020) and writes docs/brand/waypoint-mark.svg and
waypoint-mark-small.svg. Run: python make_mark.py <output folder>. Change the numbers at the top to
adjust the lean, lanes, gaps or corner rounding; everything else follows from them."""
import json, math, sys

def f(v):
    s = f"{v:.2f}".rstrip('0').rstrip('.')
    return '0' if s in ('-0', '') else s
def pt(p): return f"{f(p[0])} {f(p[1])}"

K = 0.175          # lean: tan(9.93 deg), Archivo Italic's slant
H, R1 = 12.4, 18.2 # straight half-length and outer-lane centre radius, before the lean
W, G = 6.7, 2.9    # lane width and every gap
RR = 1.7           # corner rounding at the start lines
N = 1600

def centre_line():
    straight = 2 * H; bend = math.pi * R1; total = 2 * straight + 2 * bend
    pts = []
    for i in range(N):
        s = total * i / N
        if s < bend:
            a = -math.pi / 2 + s / R1; x, y = 50 + H + R1 * math.cos(a), 50 + R1 * math.sin(a)
        elif s < bend + straight:
            x, y = 50 + H - (s - bend), 50 + R1
        elif s < 2 * bend + straight:
            a = math.pi / 2 + (s - bend - straight) / R1; x, y = 50 - H + R1 * math.cos(a), 50 + R1 * math.sin(a)
        else:
            x, y = 50 - H + (s - 2 * bend - straight), 50 - R1
        pts.append((x - (y - 50) * K, y))   # lean: slant, so the straights stay level
    return pts
C = centre_line()
cx = sum(p[0] for p in C) / N; cy = sum(p[1] for p in C) / N
def normal_in(i):
    a, b = C[(i - 1) % N], C[(i + 1) % N]
    tx, ty = b[0] - a[0], b[1] - a[1]; l = math.hypot(tx, ty); tx, ty = tx / l, ty / l
    nx, ny = -ty, tx
    if nx * (cx - C[i][0]) + ny * (cy - C[i][1]) < 0: nx, ny = -nx, -ny
    return (nx, ny), (tx, ty)
NT = [normal_in(i) for i in range(N)]
def offset(d):
    return [(C[i][0] + NT[i][0][0] * d, C[i][1] + NT[i][0][1] * d) for i in range(N)]

def seg_line_hit(p, q, o, v):
    """Where segment p-q crosses the line through o with direction v (None if it does not)."""
    nx, ny = -v[1], v[0]
    dp = (p[0] - o[0]) * nx + (p[1] - o[1]) * ny; dq = (q[0] - o[0]) * nx + (q[1] - o[1]) * ny
    if dp == dq or dp * dq > 0: return None
    t = dp / (dp - dq); return (p[0] + (q[0] - p[0]) * t, p[1] + (q[1] - p[1]) * t)
def hit(edge, i0, o, v, win=120):
    for j in range(i0 - win, i0 + win):
        r = seg_line_hit(edge[j % N], edge[(j + 1) % N], o, v)
        if r: return j % N, r
    raise ValueError('no hit')

def lane(d_centre, slot_i):
    """A lane whose centre line is `d_centre` in from C, cut by a parallel-sided slot at index slot_i."""
    E_out, E_in = offset(d_centre - W / 2), offset(d_centre + W / 2)
    mid = offset(d_centre)[slot_i]
    (n, t) = NT[slot_i]
    oa = (mid[0] - t[0] * G / 2, mid[1] - t[1] * G / 2)   # slot side behind
    ob = (mid[0] + t[0] * G / 2, mid[1] + t[1] * G / 2)   # slot side ahead
    ja, pa_o = hit(E_out, slot_i, oa, n); jb, pb_o = hit(E_out, slot_i, ob, n)
    ia, pa_i = hit(E_in, slot_i, oa, n); ib, pb_i = hit(E_in, slot_i, ob, n)
    def walk(edge, start, end):   # indices start+1 .. end, wrapping forward
        out, k = [], (start + 1) % N
        while True:
            out.append(edge[k])
            if k == end: break
            k = (k + 1) % N
        return out
    outer = [pb_o] + walk(E_out, jb, ja) + [pa_o]
    inner = [pb_i] + walk(E_in, ib, ia) + [pa_i]
    def trim_start(poly, r):
        acc = 0
        for k in range(1, len(poly)):
            d = math.hypot(poly[k][0] - poly[k - 1][0], poly[k][1] - poly[k - 1][1])
            if acc + d >= r:
                u = (r - acc) / d
                return (poly[k - 1][0] + (poly[k][0] - poly[k - 1][0]) * u, poly[k - 1][1] + (poly[k][1] - poly[k - 1][1]) * u), k
            acc += d
    def toward(a, b, r):
        dx, dy = b[0] - a[0], b[1] - a[1]; l = math.hypot(dx, dy); return (a[0] + dx / l * r, a[1] + dy / l * r)
    o_s, ko = trim_start(outer, RR); o_e, ke = trim_start(outer[::-1], RR)
    i_s, ki = trim_start(inner, RR); i_e, kie = trim_start(inner[::-1], RR)
    outer_mid = outer[ko:len(outer) - ke]
    inner_mid = inner[ki:len(inner) - kie]
    d = f"M{pt(o_s)}" + "".join(f" L{pt(p)}" for p in outer_mid[::4]) + f" L{pt(o_e)}"
    d += f" Q{pt(pa_o)} {pt(toward(pa_o, pa_i, RR))} L{pt(toward(pa_i, pa_o, RR))} Q{pt(pa_i)} {pt(i_e)}"
    d += "".join(f" L{pt(p)}" for p in inner_mid[::-4]) + f" L{pt(i_s)}"
    d += f" Q{pt(pb_i)} {pt(toward(pb_i, pb_o, RR))} L{pt(toward(pb_o, pb_i, RR))} Q{pt(pb_o)} {pt(o_s)} Z"
    return d

# Slot positions: outer start line 32 degrees round the right bend; inner one on the bottom straight.
bend_len = math.pi * R1; total = 4 * H + 2 * bend_len
i_outer = int(N * (R1 * math.radians(32 + 90)) / total)
inner_c = offset(W + G)
target_x = None
best = None
for i in range(N):
    x, y = inner_c[i]
    if y > 55 and abs(NT[i][1][1]) < 1e-9:   # on the bottom straight
        if best is None or abs(x - 55.5) < abs(inner_c[best][0] - 55.5): best = i
i_inner = best

d_outer = lane(0, i_outer)
d_inner = lane(W + G, i_inner)
# Tiny: one wide lane, one slot.
W_t, G_t = 11.2, 3.8
def lane_tiny():
    global W, G, RR
    W0, G0, R0 = W, G, RR
    W, G, RR = W_t, G_t, 2.2
    dd = lane((W_t - W0) / 2 + 0.0 + (W0 + G0 + W0) / 2 - W_t / 2, i_inner)
    W, G, RR = W0, G0, R0
    return dd
d_tiny = lane_tiny()

# Centre the whole mark on its outline.
import re
def nums(d): v = [float(x) for x in re.findall(r'-?\d+\.?\d*', d)]; return list(zip(v[0::2], v[1::2]))
allp = nums(d_outer) + nums(d_inner)
x0, x1 = min(p[0] for p in allp), max(p[0] for p in allp); y0, y1 = min(p[1] for p in allp), max(p[1] for p in allp)
dx, dy = 50 - (x0 + x1) / 2, 50 - (y0 + y1) / 2
def shift(d):
    return re.sub(r'(-?\d+\.?\d*) (-?\d+\.?\d*)', lambda m: f"{f(float(m.group(1)) + dx)} {f(float(m.group(2)) + dy)}", d)
reach = max(math.hypot(x + dx - 50, y + dy - 50) for x, y in allp)
print('box', round(x0 + dx, 1), round(x1 + dx, 1), round(y0 + dy, 1), round(y1 + dy, 1), 'reach', round(reach, 1), 'shift', round(dx, 2), round(dy, 2))

import os
outdir = sys.argv[1] if len(sys.argv) > 1 else '.'
svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100"><path fill="currentColor" d="{}"/></svg>' + chr(10)
open(os.path.join(outdir, 'waypoint-mark.svg'), 'w', newline=chr(10)).write(svg.format(shift(d_outer) + ' ' + shift(d_inner)))
open(os.path.join(outdir, 'waypoint-mark-small.svg'), 'w', newline=chr(10)).write(svg.format(shift(d_tiny)))
