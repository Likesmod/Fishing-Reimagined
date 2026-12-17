# fish_caught_art.png (800x305): the static FISH CAUGHT card, drawn from scratch to match the supplied FISH KEPT reference image (pink gradient header with a check
# badge and palms, charcoal body, pink -> lavender -> cyan border, fish pane + divider, WEIGHT / VALUE labels, stock row with a cube icon).
# Same size and aspect as the FISH SOLD card in ui_art.png (800 x 305), so the card is drawn at exactly the same size and place.
# Dynamic things (species artwork, rarity badge, name, weight, value, stock count) are NOT in it. The layout numbers are mirrored in fish_ui_art.luau (CL).
#   python3 mk_caught_art.py out.png
from PIL import Image, ImageDraw, ImageFont, ImageFilter
import numpy as np, math, sys

if len(sys.argv) >= 3 and sys.argv[1] == "--boxes":  # python3 mk_caught_art.py --boxes fish_species_atlas.png : the FISH_BOX table of fish_ui_art.luau (opaque pixels of each 416 x 112 cell)
    _a = np.array(Image.open(sys.argv[2]).convert("RGBA"))
    _rows = []
    for _i in range(36):
        _cx, _cy = (_i % 4) * 416, (_i // 4) * 112
        _ys, _xs = np.where(_a[_cy:_cy + 112, _cx:_cx + 416, 3] > 16)
        _rows.append("{%d,%d,%d,%d}" % (max(_xs.min() - 1, 0), max(_ys.min() - 1, 0), min(_xs.max() + 2, 416), min(_ys.max() + 2, 112)) if len(_xs) else "{0,0,416,112}")
    print(",".join(_rows)); sys.exit(0)
W, H, SS = 800, 305, 4
FONT = "/usr/share/fonts/truetype/google-fonts/ofl/anton/Anton-Regular.ttf"
BW, BH = W * SS, H * SS
yy, xx = np.mgrid[0:BH, 0:BW].astype(np.float32)
X, Y = (xx + 0.5) / SS, (yy + 0.5) / SS

def rr_sd(x0, y0, x1, y1, r):
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    qx = np.abs(X - cx) - ((x1 - x0) / 2 - r); qy = np.abs(Y - cy) - ((y1 - y0) / 2 - r)
    return np.hypot(np.maximum(qx, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qx, qy), 0) - r
def cov(d): return np.clip(0.5 - d * SS, 0, 1)  # d in card pixels, negative inside
canvas = np.zeros((BH, BW, 4), np.float32)
def over(rgb, a):
    a = a[..., None]; oa = a + canvas[..., 3:4] * (1 - a)
    canvas[..., :3] = (rgb * a + canvas[..., :3] * canvas[..., 3:4] * (1 - a)) / np.maximum(oa, 1e-6); canvas[..., 3:4] = oa
def grad(xs, cols, v):
    return np.stack([np.interp(v, xs, [c[k] for c in cols]) for k in range(3)], -1)
def mask_from(draw_fn):
    im = Image.new("L", (BW, BH), 0); draw_fn(ImageDraw.Draw(im)); return np.array(im).astype(np.float32) / 255.0
def P(pts): return [(x * SS, y * SS) for x, y in pts]

# ---- body: x 36..784, y 80..299
BX0, BY0, BX1, BY1, BR, BT = 36, 80, 784, 299, 34, 6
outer = cov(rr_sd(BX0, BY0, BX1, BY1, BR)); inner = cov(rr_sd(BX0 + BT, BY0 + BT, BX1 - BT, BY1 - BT, BR - BT))
ring = grad([36, 120, 300, 480, 620, 720, 784], [(249, 7, 137), (250, 20, 128), (236, 60, 190), (167, 105, 238), (80, 190, 245), (8, 238, 240), (1, 244, 234)], X)
ring = np.where((Y > 190)[..., None], ring, ring * 0.0 + grad([36, 120, 300, 480, 620, 720, 784], [(249, 7, 137), (250, 20, 128), (244, 40, 160), (150, 110, 240), (60, 200, 245), (18, 240, 236), (1, 244, 234)], X))
over(ring, outer * (1 - inner))
# fill: plum glow top left, charcoal middle, teal tint bottom right
t = np.clip((X - 36) / 748, 0, 1); u = np.clip((Y - 80) / 219, 0, 1)
base = np.array([19, 14, 28], np.float32)
glow_tl = np.clip(1 - np.hypot(X - 40, Y - 90) / 330, 0, 1) ** 1.5
glow_br = np.clip(1 - np.hypot(X - 790, Y - 300) / 420, 0, 1) ** 1.5
fill = base + glow_tl[..., None] * np.array([52, 14, 12], np.float32) + glow_br[..., None] * np.array([-12, 18, 8], np.float32)
over(np.clip(fill, 0, 255), inner)

# ---- dividers
def vline(x, y0, y1, col, a=1.0, w=1.6):
    over(np.full((BH, BW, 3), col, np.float32), mask_from(lambda d: d.rectangle([x * SS - w * SS / 2, y0 * SS, x * SS + w * SS / 2, y1 * SS], fill=255)) * a)
vline(282, 100, 218, (150, 150, 160), 0.85)
vline(548, 142, 214, (150, 150, 160), 0.85)
vline(486, 246, 284, (150, 150, 160), 0.7)
# horizontal separator above the stock row: fades in from the left, teal tint
sep = mask_from(lambda d: d.rectangle([52 * SS, 230 * SS, 768 * SS, 231.6 * SS], fill=255))
fade = np.clip(np.minimum((X - 52) / 40, (768 - X) / 40), 0, 1)
over(grad([52, 400, 768], [(120, 190, 190), (130, 160, 170), (110, 150, 160)], X), sep * fade * 0.8)

# ---- cube icon (cyan-green outline), centre (84, 266)
cube_col = (46, 214, 180)
def cube(d):
    cx, cy, s = 84, 266, 17
    top = [(cx, cy - s), (cx + s, cy - s * 0.5), (cx, cy), (cx - s, cy - s * 0.5)]
    d.line(P(top + [top[0]]), fill=255, width=int(3.2 * SS), joint="curve")
    left = [(cx - s, cy - s * 0.5), (cx - s, cy + s * 0.5), (cx, cy + s), (cx + s, cy + s * 0.5), (cx + s, cy - s * 0.5)]
    d.line(P(left), fill=255, width=int(3.2 * SS), joint="curve")
    d.line(P([(cx - s, cy + s * 0.05), (cx, cy + s * 0.55), (cx + s, cy + s * 0.05)]), fill=255, width=int(2.4 * SS), joint="curve")
over(np.full((BH, BW, 3), cube_col, np.float32), mask_from(cube))

# ---- ribbon: slanted parallelogram with rounded feel; x 66..752, y 6..86
RP = [(98, 6), (752, 6), (726, 86), (62, 86)]
rib_outer = mask_from(lambda d: d.polygon(P(RP), fill=255))
RPi = [(100.5, 9.5), (747, 9.5), (722.5, 82.5), (66, 82.5)]
rib_inner = mask_from(lambda d: d.polygon(P(RPi), fill=255))
rib_ring = grad([62, 400, 752], [(255, 150, 200), (232, 140, 205), (255, 170, 205)], X)
over(rib_ring, rib_outer * (1 - rib_inner))
rib = grad([62, 140, 330, 520, 640, 752], [(236, 44, 128), (255, 60, 158), (214, 30, 108), (226, 38, 100), (250, 84, 116), (253, 98, 112)], X)
vert = np.clip((Y - 6) / 80, 0, 1)[..., None]
rib = rib * (1.0 - 0.10 * vert) + np.array([255, 120, 150], np.float32) * 0.10 * (1 - vert) * 0.0
over(np.clip(rib, 0, 255), rib_inner)

# ---- palms (black silhouettes, right end of the ribbon)
def palm(d, bx, by, h, lean, sc):
    top = (bx + lean, by - h)
    pts = []
    for i in range(0, 21):
        s = i / 20.0
        x = bx + lean * (s ** 1.6); y = by - h * s
        pts.append((x, y))
    wl = lambda s: (3.4 - 1.8 * s) * sc
    for i in range(len(pts) - 1):
        s = i / 20.0
        d.line(P([pts[i], pts[i + 1]]), fill=255, width=max(1, int(wl(s) * SS)))
    tx, ty = top
    for ang, ln, droop in [(-160, 24, .9), (-135, 27, .85), (-105, 24, .5), (-78, 22, .45), (-50, 27, .85), (-22, 25, .9), (10, 20, 1.0), (170, 20, 1.0), (-180, 13, .5), (0, 13, .5)]:
        a = math.radians(ang); L = ln * sc
        ex, ey = tx + L * math.cos(a), ty + L * math.sin(a) + L * 0.35 * droop
        mx, my = tx + L * 0.55 * math.cos(a), ty + L * 0.55 * math.sin(a) - L * 0.12
        nx, ny = -math.sin(a), math.cos(a)
        wd = L * 0.2
        d.polygon(P([(tx, ty), (mx + nx * wd, my + ny * wd), (ex, ey), (mx - nx * wd, my - ny * wd)]), fill=255)
palm_m = mask_from(lambda d: (palm(d, 648, 84, 34, -8, 1.0), palm(d, 706, 84, 46, 6, 1.12)))
palm_m = palm_m * rib_outer
over(np.full((BH, BW, 3), (18, 8, 20), np.float32), palm_m)

# ---- check badge (pink ring, check mark) at (92, 46)
def badge(d):
    cx, cy, r = 96, 46, 21
    d.ellipse([(cx - r) * SS, (cy - r) * SS, (cx + r) * SS, (cy + r) * SS], outline=255, width=int(3.4 * SS))
    d.line(P([(cx - 9, cy + 1), (cx - 2.5, cy + 8), (cx + 10, cy - 7)]), fill=255, width=int(4 * SS), joint="curve")
over(np.full((BH, BW, 3), (255, 150, 190), np.float32), mask_from(badge) * 0.95)
# fill the badge disc slightly darker so the ring reads
disc = cov(np.hypot(X - 96, Y - 46) - 19) * 0.22
over(np.full((BH, BW, 3), (120, 10, 60), np.float32), disc)

# ---- text helpers (Anton, sheared for the italic look)
def text_mask(txt, cap_px, x, y_mid, italic=True, anchor="l", tracking=0.0):
    f0 = ImageFont.truetype(FONT, 200); hb = f0.getbbox("H"); size = max(8, int(200 * cap_px * SS / (hb[3] - hb[1])))
    f = ImageFont.truetype(FONT, size); hb = f.getbbox("H")
    tw = int(sum(f.getlength(c) + tracking * SS for c in txt))
    pad = size
    im = Image.new("L", (tw + pad * 2, size * 2), 0); d = ImageDraw.Draw(im)
    cx = pad
    for c in txt:
        d.text((cx, size // 2 - hb[1]), c, font=f, fill=255); cx += f.getlength(c) + tracking * SS
    if italic:
        sh = 0.2
        im = im.transform(im.size, Image.AFFINE, (1, sh, -sh * (size // 2 + (hb[3] - hb[1]) / 2), 0, 1, 0), resample=Image.BICUBIC)
    out = Image.new("L", (BW, BH), 0)
    ox = int(x * SS - pad) if anchor == "l" else int(x * SS - tw - pad) if anchor == "r" else int(x * SS - tw / 2 - pad)
    oy = int(y_mid * SS - (size // 2 + (hb[3] - hb[1]) / 2))
    out.paste(im, (ox, oy)); return np.array(out).astype(np.float32) / 255.0

# header text with a soft shadow
tm = text_mask("FISH CAUGHT", 40, 134, 46, True, "l", 0.8)
sh_ = np.array(Image.fromarray((tm * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(2.2 * SS))).astype(np.float32) / 255.0
over(np.full((BH, BW, 3), (90, 0, 40), np.float32), np.clip(sh_ * 0.5, 0, 1) * rib_inner)
over(np.full((BH, BW, 3), (255, 255, 255), np.float32), tm)
# labels (grey, italic): WEIGHT, VALUE, CURRENT STOCK
grey = (176, 176, 188)
over(np.full((BH, BW, 3), grey, np.float32), text_mask("WEIGHT", 19, 300, 157, True, "l", 0.5))
over(np.full((BH, BW, 3), grey, np.float32), text_mask("VALUE", 19, 566, 157, True, "l", 0.5))
over(np.full((BH, BW, 3), grey, np.float32), text_mask("CURRENT STOCK", 21, 118, 266, True, "l", 0.5))

# ---- sparkle at the top left of the body (the same four-point flare as the FISH SOLD card)
star = mask_from(lambda d: d.polygon(P([(2, 86), (34, 80), (54, 50), (53, 78), (82, 86), (54, 93), (36, 121), (44, 93)]), fill=255))
from scipy import ndimage
star = ndimage.gaussian_filter(star, 0.9 * SS)
t2 = np.clip(np.hypot(X - 46, Y - 86) / 48, 0, 1)[..., None]
over(np.array([255, 224, 120], np.float32) * (1 - t2) + np.array([252, 138, 78], np.float32) * t2, star)

pm = canvas[..., :3] * canvas[..., 3:4]
big = Image.fromarray(np.clip(np.concatenate([pm, canvas[..., 3:4]], -1) * 255 / 255, 0, 255).astype(np.uint8), "RGBA")
# straight-alpha reduction through premultiplied space
small = [np.array(Image.fromarray(np.concatenate([pm, canvas[..., 3:4] * 255], -1)[..., k].astype(np.float32), "F").resize((W, H), Image.LANCZOS)) for k in range(4)]
rgb = np.stack(small[:3], -1); a = np.clip(small[3], 0, 255) / 255.0
out = np.where(a[..., None] > 1e-4, rgb / np.maximum(a[..., None], 1e-4), 0)
img = Image.fromarray(np.clip(np.concatenate([out, a[..., None] * 255], -1), 0, 255).astype(np.uint8), "RGBA")
img.save(sys.argv[1], optimize=False)
print("fish_caught_art", W, "x", H)
