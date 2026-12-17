#!/usr/bin/env python3
"""Draws FishingReimagined_Setup.ico (pink-to-orange square with a hook, the same mark as the Setup window header). Needs Pillow:  py -3 -m pip install pillow"""
import os, sys
from PIL import Image, ImageDraw
S = 1024
im = Image.new("RGBA", (S, S), (0, 0, 0, 0)); d = ImageDraw.Draw(im)
grad = Image.new("RGBA", (S, S))
for x in range(S):                                                         # orange #ff8a4c (left) to the inventory pink #ee4778 (right)
    t = x / float(S - 1); c = (int(255 + (238 - 255) * t), int(138 + (71 - 138) * t), int(76 + (120 - 76) * t), 255)
    ImageDraw.Draw(grad).line([(x, 0), (x, S)], fill=c)
mask = Image.new("L", (S, S), 0); ImageDraw.Draw(mask).rounded_rectangle([40, 40, S - 40, S - 40], radius=170, fill=255)
im.paste(grad, (0, 0), mask)
dark = (42, 12, 36, 255); w = 92
d.line([(620, 300), (620, 560)], fill=dark, width=w)                      # shank
d.arc([300, 400, 620, 720], start=0, end=205, fill=dark, width=w)         # bend
d.polygon([(250, 560), (372, 520), (300, 400)], fill=dark)                # barb
d.ellipse([560, 150, 680, 270], outline=dark, width=44)                   # eye
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "FishingReimagined_Setup.ico")
im.save(out, sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
print("wrote", out)
