"""Draw the CaptionPad app icon: scarlet field, grey play-in-ring with pause bars, black outline."""

import math
import sys

from PIL import Image, ImageDraw

S = 4  # supersample
N = 1024 * S
SCARLET = (255, 36, 0)  # Wikipedia "Scarlet" #FF2400
GREY = (190, 190, 190)
BLACK = (0, 0, 0)


def u(v):  # design units (0..1000) -> pixels
    return v * N / 1000


C = (500, 500)
R, W = 330, 54  # ring radius and stroke width
B = 12  # black border thickness
GAP = (22, 81.5)  # degrees (y-down, clockwise from 3 o'clock) left open for pause bars
TRI = [(-68, -100), (-68, 104), (112, 2)]
TRI_R = 20  # triangle corner rounding
BARS = [(133, 182, 300), (233, 182, 300)]  # x offset, y top, y bottom (from center)


def disk(d, x, y, r, col):
    d.ellipse([u(x - r), u(y - r), u(x + r), u(y + r)], fill=col)


def capsule(d, x0, y0, x1, y1, r, col):
    d.line([u(x0), u(y0), u(x1), u(y1)], fill=col, width=int(u(2 * r)))
    disk(d, x0, y0, r, col)
    disk(d, x1, y1, r, col)


def layer(d, extra, col):
    half = W / 2 + extra
    # ring arc as a dense polyline of disks for clean round caps
    a0, a1 = GAP[1], GAP[0] + 360
    steps = 2000
    for i in range(steps + 1):
        a = math.radians(a0 + (a1 - a0) * i / steps)
        disk(d, C[0] + R * math.cos(a), C[1] + R * math.sin(a), half, col)
    for x, y0, y1 in BARS:
        capsule(d, C[0] + x, C[1] + y0, C[0] + x, C[1] + y1, half, col)
    pts = [(C[0] + x, C[1] + y) for x, y in TRI]
    r = TRI_R + extra
    d.polygon([(u(x), u(y)) for x, y in pts], fill=col)
    for i in range(3):
        capsule(d, *pts[i], *pts[(i + 1) % 3], r, col)


img = Image.new("RGB", (N, N), SCARLET)
d = ImageDraw.Draw(img)
layer(d, B, BLACK)
layer(d, 0, GREY)
img = img.resize((1024, 1024), Image.LANCZOS)
img.save(sys.argv[1], optimize=True)
