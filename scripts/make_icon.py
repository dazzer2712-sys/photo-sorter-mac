#!/usr/bin/env python3
"""Draws the app icon (a friendly cartoon photo stack) as a 1024px PNG. usage: make_icon.py out.png"""
import sys
from PIL import Image, ImageDraw
S = 1024
img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(img)
# background tile with a simple vertical gradient
tile = Image.new("RGBA", (S, S))
td = ImageDraw.Draw(tile)
for y in range(S):
    t = y / S
    td.line([(0, y), (S, y)], fill=(int(70 + 40 * t), int(170 - 40 * t), int(255 - 20 * t), 255))
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([40, 40, S - 40, S - 40], radius=210, fill=255)
img.paste(tile, (0, 0), mask)
d = ImageDraw.Draw(img)
def photo(cx, cy, w, h, angle, fill):
    p = Image.new("RGBA", (w + 40, h + 40), (0, 0, 0, 0))
    pd = ImageDraw.Draw(p)
    pd.rounded_rectangle([20, 20, w + 20, h + 20], radius=28, fill=(255, 255, 255, 255), outline=(40, 60, 100, 255), width=10)
    pd.rectangle([50, 50, w - 10, h - 50], fill=fill)
    return p.rotate(angle, expand=True, resample=Image.BICUBIC), p
for (cx, cy, ang, col) in [(430, 470, 14, (255, 214, 102, 255)), (590, 520, -9, (160, 225, 160, 255))]:
    r, _ = photo(0, 0, 440, 340, ang, col)
    img.alpha_composite(r, (cx - r.width // 2, cy - r.height // 2))
# front photo with sun and hills
w, h = 460, 360
front = Image.new("RGBA", (w + 40, h + 40), (0, 0, 0, 0))
fd = ImageDraw.Draw(front)
fd.rounded_rectangle([20, 20, w + 20, h + 20], radius=28, fill=(255, 255, 255, 255), outline=(40, 60, 100, 255), width=10)
fd.rectangle([55, 55, w - 15, h - 55], fill=(150, 215, 255, 255))
fd.ellipse([w - 170, 80, w - 80, 170], fill=(255, 200, 40, 255), outline=(40, 60, 100, 255), width=6)
fd.polygon([(55, h - 55), (180, 150), (300, h - 55)], fill=(70, 160, 90, 255), outline=(40, 60, 100, 255))
fd.polygon([(220, h - 55), (330, 190), (w - 15, h - 55)], fill=(100, 190, 110, 255), outline=(40, 60, 100, 255))
front = front.rotate(-3, expand=True, resample=Image.BICUBIC)
img.alpha_composite(front, (512 - front.width // 2 + 20, 600 - front.height // 2 - 20))
# tick badge
d = ImageDraw.Draw(img)
d.ellipse([650, 620, 900, 870], fill=(60, 190, 90, 255), outline=(255, 255, 255, 255), width=14)
d.line([(715, 750), (765, 805), (848, 700)], fill=(255, 255, 255, 255), width=36, joint="curve")
img.save(sys.argv[1])
