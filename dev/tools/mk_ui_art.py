# ui_art.png (1024x512): the small artwork the SELL FISH screens and the FISH SOLD card draw, so each piece costs 1 sprite instead of 4-22.
#   card        800x305 at (0,0)       the whole static FISH SOLD card: ribbon (heading, sunset, palms), body, gradient border, divider, wallet disc
#   pills       190x48 at (200*(i//3), 320+52*(i%3))  the six rarity badges (Common, Uncommon, Rare, Very rare, Legendary, Unclassified), outline and label in the rarity colour
#   keycap      36x34 at (808,0)       same pixels as v0.34.2's keycap_art.png
#   PS faces    96x96 at (808,40) (912,40) (808,144) (912,144)   Cross, Circle, Square, Triangle
# The card's ribbon, wallet disc and colours are taken from the approved reference picture (tools need it as argv[2]); the body, border, divider and
# sparkle are drawn here. Dynamic things (fish, rarity text, species, quantity, amount) are NOT in it.
#   python3 mk_ui_art.py out.png reference.png
from PIL import Image, ImageDraw, ImageFont
import numpy as np, math, sys

SS = 8
INK = (28, 28, 33)
DISC = (249, 249, 249)
AW, AH = 1024, 512
out_path, ref_path = sys.argv[1], sys.argv[2]

# ----------------------------------------------------------------------------------------------------------------- footer keycap + PS faces (unchanged)
def finish(big, size, fill_rgb):
    img = big.resize(size, Image.LANCZOS)
    px = img.load()
    for y in range(size[1]):
        for x in range(size[0]):
            r, g, b, a = px[x, y]
            if a == 0: px[x, y] = (fill_rgb[0], fill_rgb[1], fill_rgb[2], 0)
    return img

def keycap():
    H = 34; CAP = H // 2; W = CAP * 2 + 2
    big = Image.new("RGBA", (W * SS, H * SS), (0, 0, 0, 0)); d = ImageDraw.Draw(big)
    ring = H / 15.0
    d.rounded_rectangle([0, 0, W * SS - 1, H * SS - 1], radius=H * 0.22 * SS, fill=INK + (255,))
    d.rounded_rectangle([ring * SS, ring * SS, (W - ring) * SS - 1, (H - ring) * SS - 1], radius=H * 0.18 * SS, fill=DISC + (255,))
    return finish(big, (W, H), INK)

def circle(d, cx, cy, r, col):
    d.ellipse([(cx - r) * SS, (cy - r) * SS, (cx + r) * SS - 1, (cy + r) * SS - 1], fill=col + (255,))

def face(sym, S=96):
    big = Image.new("RGBA", (S * SS, S * SS), (0, 0, 0, 0)); d = ImageDraw.Draw(big)
    ring = S / 15.0
    circle(d, S / 2, S / 2, S / 2, INK)
    circle(d, S / 2, S / 2, S / 2 - ring, DISC)
    cx = cy = S / 2
    r = S * 0.27
    t = max(1, r * 0.28)
    if sym == "cross":
        k = r * 0.78
        n = max(2, math.ceil(k * 2 / (t * 0.65)))
        for i in range(n + 1):
            f = -k + 2 * k * i / n
            circle(d, cx + f, cy + f, t / 2, INK)
            circle(d, cx + f, cy - f, t / 2, INK)
    elif sym == "circle":
        k = r * 0.95
        circle(d, cx, cy, k, INK)
        circle(d, cx, cy, k - t, DISC)
    elif sym == "square":
        k = r * 0.86
        d.rounded_rectangle([(cx - k) * SS, (cy - k) * SS, (cx + k) * SS - 1, (cy + k) * SS - 1], radius=t * 0.7 * SS, fill=INK + (255,))
        k2 = k - t
        d.rounded_rectangle([(cx - k2) * SS, (cy - k2) * SS, (cx + k2) * SS - 1, (cy + k2) * SS - 1], radius=t * 0.2 * SS, fill=DISC + (255,))
    elif sym == "triangle":
        wt, ht = r * 2.0, r * 1.74
        top = cy - ht * 0.52
        base = top + ht
        leg = math.sqrt((wt / 2) ** 2 + ht ** 2)
        rho = (wt * ht / 2) / ((wt + 2 * leg) / 2)
        k = max(0.15, (rho - t) / rho)
        iy = base - rho
        wi, hi = wt * k, ht * k
        ibase = iy + (base - iy) * k
        def tri(w, h, mx, my, col):
            pts = [(mx * SS, (my - h / 2) * SS), ((mx - w / 2) * SS, (my + h / 2) * SS), ((mx + w / 2) * SS, (my + h / 2) * SS)]
            d.polygon(pts, fill=col + (255,))
        tri(wt, ht, cx, top + ht / 2, INK)
        tri(wi, hi, cx, ibase - hi / 2, DISC)
    return finish(big, (S, S), INK)

# ----------------------------------------------------------------------------------------------------------------- the card (drawn at the reference's size, then reduced)
ref = np.array(Image.open(ref_path).convert("RGB")).astype(np.float32)
RH, RW, _ = ref.shape
yy, xx = np.mgrid[0:RH, 0:RW].astype(np.float32)
px_x, px_y = xx + 0.5, yy + 0.5

def sd_round_rect(x0, y0, x1, y1, r):
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    hx, hy = (x1 - x0) / 2 - r, (y1 - y0) / 2 - r
    qx = np.abs(px_x - cx) - hx
    qy = np.abs(px_y - cy) - hy
    return np.hypot(np.maximum(qx, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qx, qy), 0) - r

def cov(d):  # signed distance (negative inside) -> coverage 0..1
    return np.clip(0.5 - d, 0, 1)

BX0, BY0, BX1, BY1, BR, BT = 132, 228, 1913, 763, 80, 21
outer = cov(sd_round_rect(BX0, BY0, BX1, BY1, BR))
inner = cov(sd_round_rect(BX0 + BT, BY0 + BT, BX1 - BT, BY1 - BT, BR - BT))

# fill: the reference's smooth gradient, fitted from its clean pixels (dark plum at the top left to navy at the right)
coef = np.array([[0.0] * 9] * 3)
def fit_fill():
    from scipy import ndimage
    x0, x1, y0, y1 = 170, 1875, 275, 725
    sub = ref[y0:y1, x0:x1]
    mean = ndimage.uniform_filter(sub, size=(15, 15, 1))
    sq = ndimage.uniform_filter(sub ** 2, size=(15, 15, 1))
    std = np.sqrt(np.maximum(sq - mean ** 2, 0)).max(2)
    ys, xs = np.nonzero(std < 2.2)
    X = (xs + x0) / 1000.0; Y = (ys + y0) / 1000.0
    A = feats(X, Y)
    rs = np.random.RandomState(1)
    c = np.zeros((3, A.shape[1])); keep = np.ones(len(X), bool)
    for _ in range(8):
        idx = np.nonzero(keep)[0]; idx = rs.choice(idx, min(50000, len(idx)), replace=False)
        for ch in range(3):
            c[ch], _, _, _ = np.linalg.lstsq(A[idx], sub[ys, xs, ch][idx], rcond=None)
        res = np.abs(A @ c.T - sub[ys, xs]).max(1)
        keep = res < 5
    return c
def feats(X, Y):
    return np.stack([np.ones_like(X), X, Y, X * X, X * Y, Y * Y, X ** 3, X * X * Y, X * Y * Y], -1)
coef = fit_fill()
fx = np.clip(px_x, 170, 1875) / 1000.0
fy = np.clip(px_y, 275, 725) / 1000.0
F = feats(fx, fy)
fill = np.stack([F @ coef[c] for c in range(3)], -1)
# the plum glow reaches the top left corner in the reference more than the fit does
glow = np.clip(1 - np.hypot(px_x - 140, px_y - 240) / 380, 0, 1) ** 1.6
fill = fill + glow[..., None] * np.array([34, 0, 6], np.float32)
fill = np.clip(fill, 0, 255)

# border: left to right pink to cyan (the reference's bottom edge), orange at the top left
stops_x = [150, 180, 300, 500, 700, 900, 1100, 1300, 1500, 1700, 1850, 1913]
stops_c = [(252, 17, 98), (252, 17, 98), (251, 25, 109), (251, 32, 127), (251, 48, 160), (253, 86, 196), (227, 136, 209), (157, 183, 228),
           (65, 216, 252), (12, 238, 254), (4, 251, 254), (4, 251, 254)]
base = np.stack([np.interp(px_x, stops_x, [c[k] for c in stops_c]) for k in range(3)], -1)
f_or = (np.clip((430 - px_y) / 200, 0, 1) * np.clip((430 - px_x) / 280, 0, 1))[..., None]
ring_col = base * (1 - f_or) + np.array([253, 150, 72], np.float32) * f_or
# the left edge of the reference goes from pink-red to red-pink going down
ring_col = np.where((px_x < 400)[..., None], ring_col * 0.0 + (ring_col * 0.55 + np.array([250, 24, 90], np.float32) * 0.45) * (1 - f_or) + ring_col * f_or, ring_col)

canvas = np.zeros((RH, RW, 4), np.float32)
def over(rgb, alpha):
    a = alpha[..., None]
    outa = a + canvas[..., 3:4] * (1 - a)
    rgbm = (rgb * a + canvas[..., :3] * canvas[..., 3:4] * (1 - a)) / np.maximum(outa, 1e-6)
    canvas[..., :3] = rgbm
    canvas[..., 3:4] = outa

# body: ring (outer minus inner), then fill
over(ring_col, outer * (1 - inner))
over(fill, inner)

# long divider between the fish pane and the text pane (the reference: x 906..911, y 312..692)
dv = np.clip(np.minimum(px_x - 906, 912 - px_x), 0, 1) * np.clip(np.minimum(px_y - 312, 693 - px_y), 0, 1)
over(np.full((RH, RW, 3), (209, 205, 209), np.float32), dv)

# wallet disc: the green wallet on its dark disc, as in the reference
cxw, cyw, rw = 1771.5, 598.5, 75.0
disc = np.clip(rw + 0.5 - np.hypot(px_x - cxw, px_y - cyw), 0, 1)
over(ref, disc)

# ribbon: the reference's own pixels inside the slanted outline (heading, sunset, palms, border), edges pulled in 1.5 px so no background shows
def left_x(y): return 221 - 0.3875 * (y - 70)
def right_x(y): return 1852 - 0.381 * (y - 70)
inset = 1.5
poly_top, poly_bot = 60 + inset, 263 - inset
poly = [(left_x(poly_top) + inset, poly_top), (right_x(poly_top) - inset, poly_top), (right_x(poly_bot) - inset, poly_bot), (left_x(poly_bot) + inset, poly_bot)]
mask_img = Image.new("L", (RW * 4, RH * 4), 0)
ImageDraw.Draw(mask_img).polygon([(x * 4, y * 4) for x, y in poly], fill=255)
ribbon_a = np.array(mask_img.resize((RW, RH), Image.LANCZOS)).astype(np.float32) / 255.0
over(ref, ribbon_a)

# sparkle at the top left corner
star = Image.new("L", (RW * 4, RH * 4), 0)
cx, cy = 172.5, 250.0
tips = [(62, 249), (150, 232), (196, 160), (194, 236), (278, 251), (200, 266), (136, 344), (160, 268)]
ImageDraw.Draw(star).polygon([(x * 4, y * 4) for x, y in tips], fill=255)
from scipy import ndimage
star_a = ndimage.gaussian_filter(np.array(star.resize((RW, RH), Image.LANCZOS)).astype(np.float32) / 255.0, 0.9)
dist = np.hypot(px_x - cx, px_y - cy)
t = np.clip(dist / 115.0, 0, 1)[..., None]
star_rgb = np.array([255, 216, 104], np.float32) * (1 - t) + np.array([252, 138, 78], np.float32) * t
over(star_rgb, star_a)

CROP = (56, 56, 1916, 766)
crop = canvas[CROP[1]:CROP[3], CROP[0]:CROP[2]]
pm = crop[..., :3] * crop[..., 3:4]
CW, CH = 800, 305
def resize_pm(arr, size):
    chans = [np.array(Image.fromarray(arr[..., k].astype(np.float32), "F").resize(size, Image.LANCZOS)) for k in range(arr.shape[2])]
    return np.stack(chans, -1)
small_pm = resize_pm(np.concatenate([pm, crop[..., 3:4]], -1), (CW, CH))
a_s = np.clip(small_pm[..., 3:4], 0, 1)
rgb_s = np.where(a_s > 1e-4, small_pm[..., :3] / np.maximum(a_s, 1e-4), 0)
card_img = Image.fromarray(np.concatenate([np.clip(rgb_s, 0, 255), a_s * 255], -1).astype(np.uint8), "RGBA")

# ----------------------------------------------------------------------------------------------------------------- rarity pills (the script's RARITY_STYLE colours)
PILLS = [("COMMON", (172, 184, 198)), ("UNCOMMON", (67, 230, 160)), ("RARE", (57, 186, 255)), ("VERY RARE", (209, 106, 255)),
         ("LEGENDARY", (255, 208, 90)), ("UNCLASSIFIED", (133, 145, 157))]
PW, PH = 190, 48
FONT = "/usr/share/fonts/truetype/google-fonts/ofl/anton/Anton-Regular.ttf"
def pill(label, col):
    S = 4
    big = Image.new("RGBA", (PW * S, PH * S), (0, 0, 0, 0)); d = ImageDraw.Draw(big)
    w, h = 184 * S, 46 * S
    ox, oy = 3 * S, 1 * S
    d.rounded_rectangle([ox, oy, ox + w, oy + h], radius=h / 2, fill=col + (255,))
    t = 3.4 * S
    d.rounded_rectangle([ox + t, oy + t, ox + w - t, oy + h - t], radius=(h - 2 * t) / 2, fill=(26, 26, 28, 255))
    cap_target = 21 * S
    f = ImageFont.truetype(FONT, 100)
    capb = f.getbbox("H"); scale = cap_target / (capb[3] - capb[1])
    size = int(100 * scale)
    f = ImageFont.truetype(FONT, size)
    tw = d.textlength(label, font=f)
    maxw = (w - 2 * t) - 26 * S
    if tw > maxw:
        size = int(size * maxw / tw); f = ImageFont.truetype(FONT, size); tw = d.textlength(label, font=f)
    hb = f.getbbox("H")
    cxp = ox + w / 2; cyp = oy + h / 2
    d.text((cxp - tw / 2, cyp - (hb[1] + hb[3]) / 2), label, font=f, fill=col + (255,))
    return big.resize((PW, PH), Image.LANCZOS)

atlas = Image.new("RGBA", (AW, AH), (0, 0, 0, 0))
atlas.paste(card_img, (0, 0))
for i, (lab, col) in enumerate(PILLS):
    atlas.paste(pill(lab, col), (200 * (i // 3), 320 + 52 * (i % 3)))
atlas.paste(keycap(), (808, 0))
for (n, (fx_, fy_)) in zip(["cross", "circle", "square", "triangle"], [(808, 40), (912, 40), (808, 144), (912, 144)]):
    atlas.paste(face(n), (fx_, fy_))
atlas.save(out_path, optimize=False)
print("ui_art", AW, "x", AH, "card", CW, "x", CH)
