-- fish_ui_art.luau 2.4 | the small artwork picture, the FISH SOLD card and (2.2) the FISH CAUGHT card for Fishing Reimagined (GTA VI build 1.0.2.1)
--
-- ui_art.png (1024x512) holds artwork drawn as ONE sprite a piece instead of 4-22 (the game shows at most 360 script sprites a frame):
--   the whole static FISH SOLD card (red italic heading, sunset ribbon with palms, plum-to-navy body, pink/orange/cyan border, divider, wallet disc),
--   the six rarity badges, the footer keycap and the PlayStation face buttons. See tools/mk_ui_art.py.
-- The card draws only what changes, on top of that picture: the species' artwork, the rarity badge, the species name, the quantity and the payment.
-- A mixed sale (more than one species) shows a count and a "MIXED CATCH" summary: no single fish artwork or rarity is shown for it.
-- Technical payment steps stay in vise.log; the player sees this card (or, when the frame has no sprite room or the picture is missing, one plain notice).
--
-- 2.3 (v0.34.9): the FISH CAUGHT picture is drawn with its OWN uv (CAUGHT_UV, from its 800 x 305 size); 2.2 used the 1024 x 512 atlas uv and cropped it in game.
-- 2.2: the FISH CAUGHT card (M.caught): the same size, place and scaling as the FISH SOLD card (cfg.width / top / right), drawn from its own 800 x 305 picture
--   scripts/fishing_ui/fish_caught_art.png (header, border, labels, dividers; tools/mk_caught_art.py). It is NOT timed: the main script calls M.caught(dt, info) every frame
--   for as long as KEEP / THROW BACK are available (info = { name, art, badge, weight_text, value_text, stock_text }) and M.caught(dt, nil, reason) the moment they are not.
--   It reuses the species artwork atlas and the rarity badges of ui_art.png. Nothing is drawn when its picture is missing or the frame has no room (logged once).
--
-- Written in the Lua subset Luau shares.
--   M.configure({ draw = Draw, log = fn, notice = fn(text, seconds), species = fn(name) -> { art = cell index, rarity = badge index } or nil, cfg = {...} })
--   M.picture() loads the file once | M.show({ amount_text, items = { { name, n } ... }, plain }) | M.draw(dt) every frame after everything else is drawn.
-- The card is drawn LAST and only when the frame has room for it (Draw.count() + its pieces <= the kit's limit).

local M = {}
M.VERSION = "2.5"

local cfg = {
    file = "fishing_ui/ui_art.png",
    key = "fishing_ui_art_v0345",
    species_file = "fishing_ui/fish_species_atlas.png", -- the inventory's own species artwork: same path and key, so it is loaded once and shared
    species_key = "fishing_fish_species_v028",
    width = 350,        -- UI units (the screen is 1080 high). The height follows the picture: 350 x 133.5 (v1.0.0 final: 290 x 110.6; v0.34.4 was 400). Every size, gap, border, icon and text scales with this number, including the minimum text sizes below
    top = 108,          -- just under the game's money (measured on a 2559 x 1439 screenshot: the wallet row ends at about y 98, the card top at 108)
    right = 40,         -- the game's money ends about 40 units from the right edge (wallet icon at 1880 of 1920); the card's border lines up with it
    seconds = 4.2,
    fade_in = 0.18,
    fade_out = 0.5,
    reserve = 2,        -- pieces left free under the kit's limit
}
local D, say, notice, species_fn = nil, function() end, nil, nil
local pic, tried = nil, false
local fish_pic, fish_tried = nil, false
local card = nil
local caught, cpic, ctried, c_noroom = nil, nil, false, false
local CAUGHT_FILE, CAUGHT_KEY = "fishing_ui/fish_caught_art.png", "fishing_caught_art_v0349"
-- v0.34.9: Draw.image's uv is in FRACTIONS OF THE PICTURE (0..1), so it must be made from the size of the picture it is drawn from. v0.34.8 drew the standalone 800 x 305 file with CARD_UV, which is made from
-- the 1024 x 512 atlas (ui_art.png): the game showed only the left 78 % and top 60 % of the picture, stretched over the card (no palms, no right edge, no bottom row, text out of place).
local CW, CH = 800, 305 -- fish_caught_art.png, its own size
-- The FISH CAUGHT picture's layout, in pixels of its 800 x 305 art (scaled like the sale card by S()): fish pane, name row, WEIGHT / VALUE row, stock row.
local CL = {
    fish_cx = 160, fish_cy = 133, fish_w = 205, fish_h = 80, -- the fish's own outline (FISH_BOX) is fitted into this box, so a long mackerel and a deep bass fill the pane alike
    pill_x = 95, pill_y = 181, pill_w = 130,
    name_x = 300, name_right = 768, name_top = 100,
    weight_x = 300, weight_right = 536, value_x = 566, value_right = 768, vals_top = 177,
    stock_right = 760, stock_left = 500, stock_top = 254,
}
-- Each species cell of the 2048 x 1024 species atlas is 416 x 112 with the fish somewhere inside; FISH_BOX[i + 1] = { x0, y0, x1, y1 } is where its opaque pixels are (measured from the atlas by tools/mk_caught_art.py --boxes).
local FISH_BOX = { {5,31,411,81},{146,2,269,110},{40,2,376,110},{64,2,352,110},{85,2,331,110},{98,2,318,110},{94,2,322,110},{122,2,293,110},{101,2,314,110},{122,2,293,110},{67,2,349,110},{56,2,360,110},{71,2,345,110},{15,2,401,110},{64,2,352,110},{5,27,411,84},{134,2,281,110},{109,2,307,110},{88,2,328,110},{5,15,411,97},{120,2,296,110},{85,2,330,110},{111,2,304,110},{112,2,303,110},{129,2,286,110},{117,2,299,110},{46,7,369,105},{100,2,316,110},{106,2,310,110},{5,27,411,85},{98,2,318,110},{81,2,335,110},{88,2,328,110},{115,2,301,110},{95,2,320,110},{105,18,324,95} }
local CAPC = { name = 33, vals = 30, stock = 24 } -- cap heights in art pixels; units = px * width / 800, never under 8.5 units

-- ---------------------------------------------------------------------------------------------------------------------------
-- the picture: 1024 x 512
local AW, AH = 1024, 512
local function uv(x0, y0, x1, y1) return { x0 / AW, y0 / AH, x1 / AW, y1 / AH } end
M.uv = {
    -- footer keycap 36x34 at (808,0): the same pixels as v0.34.2's keycap_art.png
    left = uv(808.5, 0.5, 825, 33.5), mid = uv(825.5, 0.5, 826.5, 33.5), right = uv(827, 0.5, 843.5, 33.5),
    -- PlayStation face buttons 96x96
    faces = {
        cross = uv(808.5, 40.5, 903.5, 135.5), circle = uv(912.5, 40.5, 1007.5, 135.5),
        square = uv(808.5, 144.5, 903.5, 239.5), triangle = uv(912.5, 144.5, 1007.5, 239.5),
    },
}
local CARD_UV = uv(0.5, 0.5, 799.5, 304.5)
local CARD_ASPECT = 305 / 800
local CAUGHT_UV = { 0.5 / CW, 0.5 / CH, (CW - 0.5) / CW, (CH - 0.5) / CH } -- the whole of fish_caught_art.png, half a pixel in from every edge (no bleed from the neighbouring texel)
local function pill_uv(i)
    local x0, y0 = 200 * (i // 3), 320 + 52 * (i % 3)
    return uv(x0 + 0.5, y0 + 0.5, x0 + 189.5, y0 + 47.5)
end
local SPECIES_W, SPECIES_H = 2048, 1024
local function species_uv(i)
    local x0, y0 = (i % 4) * 416, (i // 4) * 112
    return { (x0 + 0.5) / SPECIES_W, (y0 + 0.5) / SPECIES_H, (x0 + 415.5) / SPECIES_W, (y0 + 111.5) / SPECIES_H }
end

-- Where things go, in pixels of the reference picture the card was made from (1860 x 710 after cropping); converted with S() to UI units at the card's width.
local REF_W = 1860
local L = {
    fish_cx = 472, fish_cy = 384, fish_w = 640,            -- the species artwork's box (its 416:112 shape is kept)
    pill_x = 263, pill_y = 529, pill_w = 441,              -- the rarity badge (its picture is 190 x 48)
    name_x = 924, name_right = 1794, name_top = 279, name_top2 = 250,
    row_top = 489,                                         -- cap top of the "x2 | +$1,849" row
    amount_right = 1604,
    div_y = 484, div_h = 120,                              -- the short divider between quantity and payment
    count_cx = 472, count_top = 250,                       -- mixed sale: the fish count in the left pane
}
local CAP = { name = 18.5, name2 = 15.5, qty = 21, amount = 23.5, count = 40, small = 13.5 } -- at width 400; scaled by KS() with a floor so small text stays readable
local function KS() return cfg.width / 400 end
-- the minimum text sizes were set for the 290-wide card, so they scale with the width too (at 290 they are exactly what they were)
local function FS() return cfg.width / 290 end
local function CP(k) return math.max(CAP[k] * KS(), (k == "count" and 20 or 10.5) * FS()) end

function M.configure(o)
    o = o or {}
    D = o.draw or D
    if type(o.log) == "function" then say = o.log end
    if type(o.notice) == "function" then notice = o.notice end
    if type(o.species) == "function" then species_fn = o.species end
    for k, v in pairs(o.cfg or {}) do if cfg[k] ~= nil then cfg[k] = v end end
end

-- The picture handle, or nil when the file or the renderer is not there. Loaded once, logged once.
function M.picture()
    if tried then return pic end
    if not D or type(D.picture) ~= "function" or type(D.image) ~= "function" then return nil end
    tried = true
    local ok, p = pcall(D.picture, cfg.file, cfg.key)
    if ok and p then
        pic = p
        say("UI ART: loaded")
    else
        say("UI ART: unavailable; footer glyphs are drawn with shapes and the sale card is shown as a plain notice (copy scripts/fishing_ui/ui_art.png)")
    end
    return pic
end

local function species_picture()
    if fish_tried then return fish_pic end
    fish_tried = true
    if D and type(D.picture) == "function" then
        local ok, p = pcall(D.picture, cfg.species_file, cfg.species_key)
        if ok and p then fish_pic = p end
    end
    return fish_pic
end

local function glyphs(s)
    local t = string.gsub(tostring(s), "%s", "")
    return #t
end

local function S(v) return v * cfg.width / REF_W end

-- ---------------------------------------------------------------------------------------------------------------------------
-- layout (text sizes and the rows are worked out once per card and again if the game's font changes)
local function fit(text, cap, maxw)
    local size = D.cap_size(cap, "condensed")
    if type(D.measure) == "function" then
        local m = D.measure(text, size, "condensed")
        if m > maxw and m > 0 then size = size * maxw / m; m = maxw end
        return size, m
    end
    local m = #text * size * 0.5
    if m > maxw then size = size * maxw / m; m = maxw end
    return size, m
end

-- One line when the name fits at the normal size, else two lines at a smaller size (split at the space that balances them), else shrunk to fit.
local function name_lines(text, maxw)
    local size, m = fit(text, CP("name"), 1e9)
    if m <= maxw then return { text }, { size }, CP("name") end
    local best, bestd = nil, 1e9
    for i = 1, #text do
        if string.sub(text, i, i) == " " then
            local d = math.abs(i - (#text - i))
            if d < bestd then best, bestd = i, d end
        end
    end
    if best then
        local a, b = string.sub(text, 1, best - 1), string.sub(text, best + 1)
        local s1 = fit(a, CP("name2"), maxw)
        local s2 = fit(b, CP("name2"), maxw)
        local s = math.min(s1, s2)
        return { a, b }, { s, s }, CP("name2")
    end
    local s = fit(text, CP("name"), maxw)
    return { text }, { s }, CP("name")
end

local function layout(c)
    local face_font = type(D.font_source) == "function" and D.font_source() or "x"
    c.font = face_font
    local right = S(L.amount_right)
    if c.single then
        local maxw = S(L.name_right) - S(L.name_x)
        c.lines, c.sizes, c.name_cap = name_lines(string.upper(c.name), maxw)
        c.qty_text = "x" .. tostring(c.count)
        c.qty_size, c.qty_w = fit(c.qty_text, CP("qty"), 80 * KS())
        local div_x = S(L.name_x) + c.qty_w + 13 * KS()
        c.div_x = div_x
        c.amount_size, c.amount_w = fit(c.amount, CP("amount"), right - (div_x + 13 * KS()))
    else
        local mixed_size = fit("MIXED CATCH", CP("name"), S(L.name_right) - S(L.name_x))
        c.lines, c.sizes = { "MIXED CATCH" }, { mixed_size }
        c.sub_text = string.format("%d SPECIES", c.species)
        c.sub_size = fit(c.sub_text, CP("small") + 0.5 * FS(), S(L.name_right) - S(L.name_x))
        c.count_text = tostring(c.count)
        c.count_size = fit(c.count_text, CP("count"), 150 * KS())
        c.count_label = "FISH"
        c.count_label_size = fit(c.count_label, CP("small"), 100 * KS())
        c.amount_size, c.amount_w = fit(c.amount, CP("amount"), right - S(L.name_x))
    end
    c.laid = true
end

-- Starts a card. info = { amount_text = "+$1,849", items = { { name = "Atlantic Spanish Mackerel", n = 2 } }, plain = "FISH SOLD +$1,849 | ..." }
-- Returns true when a card will be drawn; false when the plain notice was used instead.
function M.show(info)
    if type(info) ~= "table" then return false end
    local p = M.picture()
    local items = info.items
    if not p or not D or D.backend == nil or D.backend() ~= "game" or type(items) ~= "table" or #items == 0 then
        say(string.format("SALE CARD | no art, renderer or sale details: shown as a plain notice | %s", tostring(info.amount_text)))
        if notice then pcall(notice, info.plain or "FISH SOLD", 5) end
        return false
    end
    local count = 0
    for _, it in ipairs(items) do count = count + (tonumber(it.n) or 0) end
    local c = {
        t = 0, dur = cfg.seconds, amount = tostring(info.amount_text), plain = info.plain,
        count = count, species = #items, single = (#items == 1), test = (info.test == true),
    }
    local cost = 1 + glyphs(c.amount) -- the card picture and the payment
    if c.single then
        local it = items[1]
        c.name = tostring(it.name)
        local sp = species_fn and species_fn(c.name) or nil
        c.art = sp and sp.art or nil
        c.badge = sp and sp.rarity or nil
        cost = cost + glyphs(c.name) + glyphs("x" .. count) + 1 -- name, quantity, divider
        if c.art and species_picture() then cost = cost + 1 end
        if c.badge then cost = cost + 1 end
    else
        cost = cost + glyphs("MIXED CATCH") + glyphs(c.species .. " SPECIES") + glyphs(count) + 4
    end
    if c.test then cost = cost + glyphs("TEST") end -- v0.35.0: the small TEST tag of a developer-session sale
    c.cost = cost
    card = c
    say(string.format("SALE CARD | %s | %s", tostring(info.amount_text), c.single and string.format("%s x%d", c.name, count) or string.format("mixed: %d fish, %d species", count, c.species)))
    return true
end

function M.active() return card ~= nil end

local function white(a) return { 255, 255, 255, a } end

function M.draw(dt)
    local c = card
    if not c or not D then return end
    local step = tonumber(dt) or 0
    if step < 0 or step > 0.25 then step = 1 / 60 end
    c.t = c.t + step
    if c.t >= c.dur then card = nil; return end
    if not c.laid or (type(D.font_source) == "function" and D.font_source() ~= c.font) then layout(c) end
    local used = type(D.count) == "function" and D.count() or 0
    local cap = (type(D.GAME) == "table" and D.GAME.max_per_frame) or 360
    if used + c.cost > cap - cfg.reserve then
        -- no room this frame: the panel under it must not lose a piece, so the sale is shown as one native line instead, once
        say(string.format("SALE CARD: no room in this frame (%d used + %d > %d); shown as a plain notice", used, c.cost, cap - cfg.reserve))
        if notice then pcall(notice, c.plain or "FISH SOLD", math.max(2, c.dur - c.t)) end
        card = nil
        return
    end
    local a = math.min(1, c.t / cfg.fade_in) * math.min(1, (c.dur - c.t) / cfg.fade_out)
    if a <= 0 then return end
    local W = D.width()
    local w = cfg.width
    local h = w * CARD_ASPECT
    local x = W - cfg.right - w
    local y = cfg.top
    local tint = white(a)
    D.image(pic, x, y, w, h, tint, CARD_UV)
    local green = { 52, 238, 106, a }
    local muted = { 196, 196, 204, a }
    local face = "condensed"
    local nx = x + S(L.name_x)
    local ry = y + S(L.row_top)
    if c.single then
        local fp = c.art and species_picture() or nil
        if fp then
            local fw = S(L.fish_w)
            local fh = fw * 112 / 416
            D.image(fp, x + S(L.fish_cx) - fw / 2, y + S(L.fish_cy) - fh / 2, fw, fh, tint, species_uv(c.art))
        end
        if c.badge then
            local pw = S(L.pill_w)
            D.image(pic, x + S(L.pill_x), y + S(L.pill_y), pw, pw * 48 / 190, tint, pill_uv(c.badge))
        end
        if #c.lines == 1 then
            D.text(c.lines[1], nx, y + S(L.name_top), { size = c.sizes[1], face = face, align = "left", capline = true, color = tint })
        else
            local top = y + S(L.name_top2)
            D.text(c.lines[1], nx, top, { size = c.sizes[1], face = face, align = "left", capline = true, color = tint })
            D.text(c.lines[2], nx, top + c.name_cap + 4 * KS(), { size = c.sizes[2], face = face, align = "left", capline = true, color = tint })
        end
        D.text(c.qty_text, nx, ry, { size = c.qty_size, face = face, align = "left", capline = true, color = tint })
        D.rect(x + c.div_x, y + S(L.div_y), math.max(1, 1.4 * KS()), S(L.div_h), { 190, 186, 192, a })
    else
        local cx = x + S(L.count_cx)
        D.text(c.count_text, cx, y + S(L.count_top) + 4 * KS(), { size = c.count_size, face = face, align = "center", capline = true, color = tint })
        D.text(c.count_label, cx, y + S(L.count_top) + CP("count") + 14 * KS(), { size = c.count_label_size, face = face, align = "center", capline = true, color = muted })
        D.text(c.lines[1], nx, y + S(L.name_top2) + 2 * KS(), { size = c.sizes[1], face = face, align = "left", capline = true, color = tint })
        D.text(c.sub_text, nx, y + S(L.name_top2) + 2 * KS() + CP("name") + 6 * KS(), { size = c.sub_size, face = face, align = "left", capline = true, color = muted })
    end
    D.text(c.amount, x + S(L.amount_right), ry, { size = c.amount_size, face = face, align = "right", capline = true, color = green })
    if c.test then D.text("TEST", x + S(850), y + S(66), { size = CP("small") + FS(), face = face, align = "left", capline = true, color = { 255, 166, 90, a } }) end
end


-- ---------------------------------------------------------------------------------------------------------------------------
-- the FISH CAUGHT card
local function SC(v) return v * cfg.width / 800 end
local function CPC(k) return math.max(CAPC[k] * cfg.width / 800, 8.5 * cfg.width / 290) end

local function caught_picture()
    if ctried then return cpic end
    if not D or type(D.picture) ~= "function" or type(D.image) ~= "function" then return nil end
    ctried = true
    local ok, p = pcall(D.picture, CAUGHT_FILE, CAUGHT_KEY)
    if ok and p then cpic = p; say("CAUGHT CARD: art loaded")
    else say("CAUGHT CARD: art unavailable (copy scripts/fishing_ui/fish_caught_art.png); no card is shown") end
    return cpic
end

local function caught_layout(c)
    c.font = type(D.font_source) == "function" and D.font_source() or "x"
    local info = c.info
    c.name_size, c.name_w = fit(string.upper(tostring(info.name)), CPC("name"), SC(CL.name_right - CL.name_x))
    c.weight_size = fit(string.upper(tostring(info.weight_text)), CPC("vals"), SC(CL.weight_right - CL.weight_x))
    c.value_size = fit(tostring(info.value_text), CPC("vals"), SC(CL.value_right - CL.value_x))
    c.stock_size = fit(tostring(info.stock_text), CPC("stock"), SC(CL.stock_right - CL.stock_left))
    c.cost = 1 + glyphs(info.name) + glyphs(info.weight_text) + glyphs(info.value_text) + glyphs(info.stock_text)
    if info.art then c.cost = c.cost + 1 end
    if info.badge then c.cost = c.cost + 1 end
    c.laid = true
end

-- Every frame while KEEP / THROW BACK are available: info = the live catch. Hidden at once with info = nil (reason is only for vise.log). Returns true when drawn.
function M.caught(dt, info, reason)
    if not info then
        if caught then say("CAUGHT CARD | hidden | " .. tostring(reason or "no catch")); caught = nil; c_noroom = false end
        return false
    end
    if not D or D.backend == nil or D.backend() ~= "game" then return false end
    local p = caught_picture()
    if not p then return false end
    local key = table.concat({ tostring(info.name), tostring(info.weight_text), tostring(info.value_text), tostring(info.stock_text), tostring(info.art), tostring(info.badge) }, "|")
    if not caught then
        caught = { t = 0, key = key, info = info }
        say(string.format("CAUGHT CARD | shown | %s | weight %s | value %s | %s | rarity badge %s", tostring(info.name), tostring(info.weight_text), tostring(info.value_text), tostring(info.stock_text), tostring(info.badge)))
    elseif caught.key ~= key then
        caught.key, caught.info, caught.laid = key, info, false
    end
    local c = caught
    local step = tonumber(dt) or 0
    if step < 0 or step > 0.25 then step = 1 / 60 end
    c.t = c.t + step
    if not c.laid or (type(D.font_source) == "function" and D.font_source() ~= c.font) then caught_layout(c) end
    local used = type(D.count) == "function" and D.count() or 0
    local cap = (type(D.GAME) == "table" and D.GAME.max_per_frame) or 360
    if used + c.cost > cap - cfg.reserve then
        if not c_noroom then c_noroom = true; say(string.format("CAUGHT CARD: no room in this frame (%d used + %d > %d); skipped until there is", used, c.cost, cap - cfg.reserve)) end
        return false
    end
    c_noroom = false
    local a = math.min(1, c.t / cfg.fade_in)
    local W = D.width()
    local w = cfg.width
    local h = w * CARD_ASPECT
    local x = W - cfg.right - w
    local y = cfg.top
    local tint = white(a)
    D.image(p, x, y, w, h, tint, CAUGHT_UV)
    local info2 = c.info
    local fp = info2.art and species_picture() or nil
    if fp then
        local b = FISH_BOX[info2.art + 1] or { 0, 0, 416, 112 }
        local bw, bh = b[3] - b[1], b[4] - b[2]
        local k = math.min(SC(CL.fish_w) / bw, SC(CL.fish_h) / bh)
        local fw, fh = bw * k, bh * k
        local x0, y0 = (info2.art % 4) * 416, (info2.art // 4) * 112
        local fuv = { (x0 + b[1]) / SPECIES_W, (y0 + b[2]) / SPECIES_H, (x0 + b[3]) / SPECIES_W, (y0 + b[4]) / SPECIES_H }
        D.image(fp, x + SC(CL.fish_cx) - fw / 2, y + SC(CL.fish_cy) - fh / 2, fw, fh, tint, fuv)
    end
    local up = M.picture()
    if info2.badge and up then
        local pw = SC(CL.pill_w)
        D.image(up, x + SC(CL.pill_x), y + SC(CL.pill_y), pw, pw * 48 / 190, tint, pill_uv(info2.badge))
    end
    local face = "condensed"
    D.text(string.upper(tostring(info2.name)), x + SC(CL.name_x), y + SC(CL.name_top), { size = c.name_size, face = face, align = "left", capline = true, color = tint })
    D.text(string.upper(tostring(info2.weight_text)), x + SC(CL.weight_x), y + SC(CL.vals_top), { size = c.weight_size, face = face, align = "left", capline = true, color = tint })
    D.text(tostring(info2.value_text), x + SC(CL.value_x), y + SC(CL.vals_top), { size = c.value_size, face = face, align = "left", capline = true, color = { 52, 238, 106, a } })
    D.text(tostring(info2.stock_text), x + SC(CL.stock_right), y + SC(CL.stock_top), { size = c.stock_size, face = face, align = "right", capline = true, color = { 46, 224, 176, a } })
    return true
end

function M.caught_active() return caught ~= nil end

return M
