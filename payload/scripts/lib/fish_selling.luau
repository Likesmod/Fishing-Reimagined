-- fish_selling.luau 3.3 | Kenton's fish selling for Fishing Reimagined (GTA VI build 1.0.2.1)
--
-- The world interaction is the game's own: a standalone "SELL FISH" interaction prompt attached to Kenton's ped (fishing_prompt.luau = VISE prompt_helpers,
-- unchanged). Pressing it opens the SELL FISH panel, which is drawn by the script's own inventory renderer (same fonts, colours, borders, artwork and
-- footer as the Fishing Inventory panel). This module holds the state, the sale logic and the money; the script draws the panel and feeds the inputs.
--
-- Money: fish_wallet.luau (VISE::_ADD_CASH, read back and cross-checked). A sale is journalled in the saved inventory BEFORE any money moves, so a crash
-- at any point is recovered at the next start from the wallet balance: never a duplicate payment, never fish lost without payment.
-- Fish weights and weight-based prices come from the script's own rows. 3.0: any quantity, or individually picked fish, of a species.
-- 3.1: an empty ($0) wallet can be paid (VISE 0.5.2 credits it); a payment the game books a moment late is settled by the recovery step;
-- Kenton is searched with several probe points because PED::GET_CLOSEST_PED answers with ONE ped.
-- 3.2: the player sees "FISH SOLD +$amount" (a card, or one native line when the frame has no room); payment steps stay in vise.log and only a genuine failure is
-- shown. A credit that arrives after the settle window is still matched to its sale. Kenton is also found through the game's own interaction target
-- (PLAYER::GET_PLAYER_INTERACTION_TARGET_ENTITY: the ped the player faces / locks on to), with a height limit and without fish, and F8 reports in small batches.
-- 3.3 / 3.4 (targeting and a HUD row, tried in v0.34.4 and v0.34.5) are gone in 3.5: proximity is the only interaction, see M.tick.
-- 3.6: the prompt is placed at Kenton's WORLD POSITION (Prompt.at) instead of on his ped (Prompt.on), and Kenton is found by position and model alone (no interaction target).
--      Why: v0.34.6 log + test: the entity-attached prompt only showed after L2 (the game appears to show a ped's prompt only while he is the interaction focus), whereas VISE's own
--      example places prompts at a position that you just walk up to. cfg.prompt_anchor = "entity" restores the old behaviour. The ring probes only run when the centre probe found a ped.
-- 3.7 (v0.34.8): Kenton is no longer searched around the PLAYER. v0.34.7 log: GET_CLOSEST_PED answered with fish for every probe from the player's spot (Kenton, 1.28 m away,
--      was never returned: with the default flags he is not part of its answer), so no handle, no prompt. Now the search is anchored on the counter (cfg.shop_pos, the coordinates
--      the F8 report confirmed), only runs while the player is within cfg.shop_scan_range of it, ignores fish / non-humans / anything on another level, and the prompt is
--      registered AT THOSE COORDINATES: it does not need an NPC handle. Kenton's presence is extra evidence (model match from a counter-centred probe, the remembered handle,
--      the interaction target if it happens to name him): validated -> prompt; never seen this session -> prompt anyway (coordinates only, logged); seen earlier and gone ->
--      no prompt (empty shop); cfg.require_kenton = true makes validation mandatory.
-- 3.5: the game's own SELL FISH prompt shows whenever Kenton is within cfg.radius (2.5 m) and the player has fish; no targeting input (L2 / LT / RMB / lock-on / aim) is read.
-- An unpaid sale whose credit might still arrive is kept in the saved inventory (one record, "late") until the credit shows or the watch ends with a readable balance; it
-- survives another sale attempt (selling waits for it) and a script restart. The card gets the species, quantity and rarity of the sale.
--
-- Written in the Lua subset Luau shares, so it runs unchanged in both. Call M.configure once, M.tick(dt, input) every tick (inside vise.on_tick).

local M = {}
M.VERSION = "3.8"


local cfg = {
    kenton_model = { "0xA27C3730945B0C1C" }, -- cs_kenton_rees in VISE's ped catalogue: confirmed in game as the shop Kenton's model (v0.34.3 log: the interaction target matched it).
    radius = 2.5,                -- metres on the ground: how near the player must be for the near-prompt to show (2.5 m is the distance verified in game)
    max_dz = 3.0,                -- metres up or down: Kenton on another level, or a fish under the pier, does not count
    kenton_pos = false,          -- { x =, y =, z =, r = 3.0 }: a ped that is not a fish standing there counts as Kenton whatever its model (F8 prints the line to paste)
    pending_notice_after = 3.0,  -- a payment still not visible after this many seconds shows "CONFIRMING YOUR PAYMENT" (it is silent before)
    late_watch_seconds = 30.0,   -- after the settle window gave up, a credit of exactly the sale's amount in this time still completes that sale
    scan_seconds = 0.5,          -- how often the nearest ped is looked up
    lost_scans = 3,              -- scans without Kenton before the prompt goes / the panel closes
    prompt_text = "SELL FISH",
    prompt_anchor = "position",  -- "position": the game's prompt at Kenton's world position (shows on approach) | "entity": on his ped (v0.34.6: showed only after targeting him)
    prompt_move = 0.75,          -- metres Kenton may drift from where the prompt was placed before it is placed again
    prompt_min_life = 2.0,       -- seconds a prompt stays before it may be moved
    prompt_height = 0.0,         -- metres above Kenton's origin (0 = on the entity); only used by the "entity" anchor
    prompt_lift = 0.5,           -- metres above the counter coordinates the "position" prompt floats at (the coordinates are Kenton's origin, about counter height)
    shop_pos = false,            -- { x =, y =, z = }: Kenton's counter (the F8 report of v0.34.7 confirmed -2009.0 -5707.2 2.2). false = search around the player instead
    shop_scan_range = 12.0,      -- metres: the shop is only looked at while the player is this close to the counter (nothing is scanned farther away)
    shop_leash = 4.0,            -- metres: a Kenton found farther than this from the counter coordinates is not "the shop's Kenton"
    probe_radius = 2.5,          -- metres (3-D) around the counter for the ped probe: fish swimming 3 m or more underneath are outside it
    probe_per_scan = 6,          -- flag sets tried per scan until one of them returns Kenton (64 exist; after a full unsuccessful cycle it rests 20 s)
    absent_seconds = 3.0,        -- Kenton seen before and not seen for this long: the shop counts as empty
    require_kenton = false,      -- true: the prompt only shows while Kenton is positively detected (never on the coordinates alone)
    settle_seconds = 8.0,        -- a payment the game accepted but the balance does not show yet is waited for this long before it counts as unpaid
    probe_ring = 3.0,            -- metres: the ring of extra probe points around the player when the nearest ped is not Kenton
    arm_seconds = 0.45,          -- how long after opening / after asking for confirmation before the accept button counts
    pay_bucket = "WALLET",       -- WALLET (on-hand cash, the default) | BANK. Which of the player's money buckets a sale pays into.
    resolve_pending = false,    -- "PAID" | "UNPAID": settles a recovered sale whose outcome the wallet cannot tell (see INSTALL.txt)
}
local api = {}
local P, Wallet = nil, nil
local disabled = "not configured"

local clock = 0
local scan_clock = 0
local kenton, kenton_dist = nil, nil
local misses = 0
local prompt_id, prompt_for = nil, nil
local prompt_retry = 0
local state = "idle" -- idle | browse | confirm
local sel = 1
local armed_at = 0
local confirm = nil -- { id, entries, rows_ref, text, amount, count }
local selmap = {}      -- per species id: { n, mode = "qty" | "pick", q, marks, cur }
local journal = nil    -- the sale in flight (saved with the inventory); nil when none
local recovering = false
local recover_clock, recover_logged, recover_text = 0, false, nil
local recover_wait_until, recover_fast = 0, 0 -- a balance equal to "before" is only called unpaid after recover_wait_until; steps run every 0.25 s until recover_fast
local sale_seq = 0
local live_id, pending_since, pending_told = nil, 0, false -- the sale of THIS session that is waiting for its credit to show
local late = nil -- { txn, until } after the settle window ended unpaid: a credit of exactly txn.amount still completes the sale
local late_clock = 0
local kenton_at = nil -- { x, y, z, t }: where Kenton was last found
local prompt_pos, prompt_made, prompt_regs, prompt_valid = nil, 0, 0, nil
local shop = { h = nil, seen_t = nil, seen_ever = false, how = nil, combo = nil, idx = 0, tried = 0, cycles = 0, next_cycle = 0, near = false, reach = nil, note = nil, status = "no scan yet", player_d = nil }
local target_ok = true -- false once GET_PLAYER_INTERACTION_TARGET_ENTITY has raised an error (Kenton is then found by position only)
local HUD_PAD_Y = { 0xD596CFB0, 0x771D6E13, 0x7C0162C0 } -- the game actions behind Y / Triangle (VISE's ui_kit_game.luau "extra", the same hashes input_glyphs.luau reads)
local diag_done = false
local view_cache, view_rows = nil, nil
local view_obj = nil
local learned = nil
local logged = {}

local function say(s)
    if api.log then pcall(api.log, s) elseif vise and vise.log then pcall(vise.log, "[fish_selling] " .. s) end
end
local function once(key, s)
    if not logged[key] then logged[key] = true; say(s) end
end
local function tell(s, seconds)
    if api.notice then pcall(api.notice, s, seconds) else say(s) end
end
-- What the player sees after a paid sale: the FISH SOLD card (fish_ui_art.luau), or one plain notice when the card cannot be drawn.
local function announce_sale(amount, line, items, test)
    local plain = string.format("FISH SOLD +%s | %s%s", api.money(amount), tostring(line), test and " | TEST" or "")
    if M.card then
        local ok = pcall(M.card.show, { amount_text = "+" .. api.money(amount), line = line, items = items, plain = plain, test = test == true })
        if ok then return end
    end
    tell(plain, 5)
end

-- ---------------------------------------------------------------------------------------------------------------------------
-- natives (all through pcall; every signature below is one VISE's own scripts use)
local function natives_ready()
    return vise ~= nil and vise.native ~= nil and type(vise.native.call) == "function"
        and type(vise.native.available) == "function" and vise.native.available() == true
end
local function ncall(name, sig, ...)
    local ok, a, b, c = pcall(vise.native.call, name, sig, ...)
    if ok then return true, a, b, c end
    return false, a
end

local function norm(h)
    if type(h) == "number" then return string.format("%016X", h) end
    if type(h) ~= "string" then return nil end
    local s = string.upper(h)
    if string.sub(s, 1, 2) == "0X" then s = string.sub(s, 3) end
    if not string.match(s, "^%x+$") or #s > 16 then return nil end
    return string.rep("0", 16 - #s) .. s
end
local function model_set()
    local set = {}
    local list = cfg.kenton_model
    if type(list) == "string" then list = { list } end
    for _, m in ipairs(list or {}) do local n = norm(m); if n then set[n] = true end end
    if learned then set[learned] = true end
    return set
end

local ZERO = string.rep("\0", 16)
local function handle_ok(h)
    return type(h) == "string" and #h == 16 and h ~= ZERO
end

-- PED::GET_CLOSEST_PED ("v3,f32,b,b,buf,b,b,b,b->b", the signature VISE's npc_director uses) answers with ONE ped: the closest to the point. Fish, birds and other
-- animals are peds too, so the closest one is often not Kenton. peds_near() therefore asks from several points and collects every distinct ped it finds.
local FLAGS_DEFAULT = { true, true, false, false, false, false } -- p4, p5, p7, p8, p9, p10 as VISE's helper passes them
local function closest_at(x, y, z, r, flags)
    local out = buffer.create(16)
    local f = flags or FLAGS_DEFAULT
    local ok, found = ncall("PED::GET_CLOSEST_PED", "v3,f32,b,b,buf,b,b,b,b->b", x, y, z, r, f[1], f[2], out, f[3], f[4], f[5], f[6])
    if not ok or found ~= true then return nil end
    local h = buffer.readstring(out, 0, 16)
    if not handle_ok(h) then return nil end
    return h
end

local function player_pos()
    if not natives_ready() then return nil, nil, nil, nil, "natives unavailable" end
    local ok, ped = ncall("PLAYER::PLAYER_PED_ID", "->h")
    if not ok or not handle_ok(ped) or (vise.native.handle_valid and not vise.native.handle_valid(ped)) then return nil, nil, nil, nil, "no player ped" end
    local okp, x, y, z = ncall("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
    if not okp or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil, nil, nil, nil, "no player position" end
    return x, y, z, ped
end

local function describe_ped(h, px, py, pz)
    local okm, model = ncall("ENTITY::GET_ENTITY_MODEL", "h->u64", h)
    local okq, qx, qy, qz = ncall("ENTITY::GET_ENTITY_COORDS", "h,b->v3", h, true)
    local d, flat, dz = nil, nil, nil
    if okq and type(qx) == "number" and type(qy) == "number" and type(qz) == "number" then
        d = math.sqrt((qx - px) ^ 2 + (qy - py) ^ 2 + (qz - pz) ^ 2)
        flat = math.sqrt((qx - px) ^ 2 + (qy - py) ^ 2)
        dz = qz - pz
    else
        qx, qy, qz = nil, nil, nil
    end
    return { h = h, d = d, flat = flat, dz = dz, model = okm and norm(model) or nil, x = qx, y = qy, z = qz }
end

-- PED::IS_PED_HUMAN ("h->b"): true / false, or nil when the game does not answer. Fish and animals are not human.
local function ped_human(h)
    local ok, v = ncall("PED::IS_PED_HUMAN", "h->b", h)
    if ok and type(v) == "boolean" then return v end
    return nil
end

local function is_fish_info(info)
    local lo = info.model and tonumber(string.sub(info.model, 9), 16) or nil
    return (lo and api.is_fish_model and api.is_fish_model(lo)) or false
end

-- Within reach: on the ground within the radius, and not on another level (a fish under the pier is 4 m below a player standing on it).
local function in_reach(info, r)
    return info.flat ~= nil and info.flat <= (r or cfg.radius) + 0.01 and math.abs(info.dz or 0) <= cfg.max_dz
end

-- The ped the game itself says the player faces or locks on to (PLAYER::GET_PLAYER_INTERACTION_TARGET_ENTITY, VISE's ambient-speech findings: player 0,
-- 16-byte handle out, two false flags). Read only; nil when there is none or the native does not answer.
local function interaction_target()
    if not target_ok or not natives_ready() then return nil end
    local out = buffer.create(16)
    local ok, found = ncall("PLAYER::GET_PLAYER_INTERACTION_TARGET_ENTITY", "i32,buf,b,b->b", 0, out, false, false)
    if not ok then
        target_ok = false
        once("target_fail", "GET_PLAYER_INTERACTION_TARGET_ENTITY is not available (" .. tostring(found) .. "); Kenton is found by position only")
        return nil
    end
    if found ~= true then return nil end
    local h = buffer.readstring(out, 0, 16)
    if not handle_ok(h) or (vise.native.handle_valid and not vise.native.handle_valid(h)) then return nil end
    return h
end

-- Every distinct ped (never the player) found within `radius` of the player by a centre probe and `rings` rings of 8 probes. Sorted by distance.
local function peds_near(radius, rings, flags, reach)
    local px, py, pz, player, why = player_pos()
    if not px then return nil, why end
    local seen, list = {}, {}
    local function take(h)
        if h and h ~= player and not seen[h] then
            seen[h] = true
            local info = describe_ped(h, px, py, pz)
            if reach then
                if reach(info) then list[#list + 1] = info end
            elseif info.d == nil or info.d <= radius + 0.01 then list[#list + 1] = info end
        end
    end
    local centre = closest_at(px, py, pz, radius, flags)
    take(centre)
    for _, ring in ipairs(rings or {}) do
        local rr, pr = ring[1], ring[2]
        for k = 0, 7 do
            local a = k * math.pi / 4
            take(closest_at(px + rr * math.cos(a), py + rr * math.sin(a), pz, pr, flags))
        end
    end
    table.sort(list, function(a, b) return (a.d or 1e9) < (b.d or 1e9) end)
    return list, nil, px, py, pz
end

-- Is this ped Kenton? By model, or (kenton_pos) a ped that is not a fish standing at the configured spot.
local function is_kenton(info, set)
    if info.model and set[info.model] then return true end
    local kp = cfg.kenton_pos
    if type(kp) == "table" and type(kp.x) == "number" and type(kp.y) == "number" and info.x then
        local r = kp.r or 3.0
        local dx, dy = info.x - kp.x, info.y - kp.y
        local dz = kp.z and ((info.z or kp.z) - kp.z) or 0
        if dx * dx + dy * dy <= r * r and math.abs(dz) <= cfg.max_dz and not is_fish_info(info) and ped_human(info.h) ~= false then return true end
    end
    return false
end

local function valid_handle(h)
    return h and natives_ready() and handle_ok(h) and (not vise.native.handle_valid or vise.native.handle_valid(h))
end

-- v0.34.8: finding Kenton. GET_CLOSEST_PED has 64 combinations of its boolean arguments; the default one never returned Kenton in the v0.34.7 log (it answered with a fish
-- 4 m underneath while he stood 1.28 m away). FLAG_SETS lists all 64 (the default first); probe_kenton() learns which one returns him.
local FLAG_SETS = (function()
    local list, seen = {}, {}
    local function add(f)
        local key = ""
        for i = 1, 6 do key = key .. (f[i] and "T" or "F") end
        if not seen[key] then seen[key] = true; list[#list + 1] = f end
    end
    add(FLAGS_DEFAULT)
    for n = 0, 63 do
        local f = {}
        for b = 1, 6 do f[b] = (math.floor(n / 2 ^ (b - 1)) % 2) == 1 end
        add(f)
    end
    return list
end)()
local function flag_text(f)
    local t = ""
    for i = 1, 6 do t = t .. (f[i] and "T" or "F") end
    return t
end

local function shop_anchor()
    local sp = cfg.shop_pos
    if type(sp) == "table" and type(sp.x) == "number" and type(sp.y) == "number" and type(sp.z) == "number" then return sp.x, sp.y, sp.z end
    return nil
end

-- A ped may be Kenton only if it is a person (not a fish or another animal), is not on another level than the counter (the fish swim 3 to 4 m under it), and is Kenton by model.
local function counter_candidate(info, set, cz)
    if not info or not info.h then return false end
    if is_fish_info(info) then return false end
    if cz and info.z and math.abs(info.z - cz) > 2.0 then return false end
    if ped_human(info.h) == false then return false end
    return is_kenton(info, set)
end

local function shop_note(key, text)
    if shop.note ~= key then shop.note = key; say(text) end
end

-- Looks for Kenton around (cx, cy, cz). Returns his info and how he was found, or nil. Nothing here is required for the prompt: it is evidence of presence.
local function probe_kenton(px, py, pz, player, cx, cy, cz, anchored, near, set)
    local function consider(h, how)
        if not h or h == player then return nil end
        local info = describe_ped(h, px, py, pz)
        if not counter_candidate(info, set, anchored and cz or nil) then return nil end
        if not info.x then return nil end
        local lim = anchored and cfg.shop_leash or (cfg.radius + 0.4)
        if (info.x - cx) ^ 2 + (info.y - cy) ^ 2 > lim * lim then return nil end
        return info, how
    end
    if shop.h and valid_handle(shop.h) then
        local info, how = consider(shop.h, "remembered handle")
        if info then return info, how end
    end
    local r = anchored and cfg.probe_radius or math.sqrt(cfg.radius ^ 2 + cfg.max_dz ^ 2)
    if not anchored then -- no counter coordinates configured: one ordinary probe around the player per scan, nothing more
        local info = consider(closest_at(cx, cy, cz, r, FLAGS_DEFAULT), "ped probe around the player")
        return info, info and "ped probe around the player" or nil
    end
    if shop.combo then
        local info = consider(closest_at(cx, cy, cz, r, FLAG_SETS[shop.combo]), "ped probe")
        if info then return info, "ped probe (flag set #" .. shop.combo .. ")" end
    end
    if clock >= shop.next_cycle then
        for _ = 1, cfg.probe_per_scan do
            shop.idx = shop.idx % #FLAG_SETS + 1
            shop.tried = shop.tried + 1
            local info = consider(closest_at(cx, cy, cz, r, FLAG_SETS[shop.idx]), "ped probe")
            if info then
                shop.combo = shop.idx
                say(string.format("KENTON probe | flag set #%d (%s) returns Kenton at the counter; using it from now on", shop.idx, flag_text(FLAG_SETS[shop.idx])))
                return info, "ped probe (flag set #" .. shop.idx .. ")"
            end
            if shop.tried >= #FLAG_SETS then
                shop.tried = 0; shop.cycles = shop.cycles + 1; shop.next_cycle = clock + 20
                say(string.format("KENTON probe | cycle %d: none of the %d flag sets returned Kenton within %.1f m of the counter; resting 20 s", shop.cycles, #FLAG_SETS, r))
                break
            end
        end
    end
    if near and shop.cycles > 0 and not shop.combo then -- last resort, after every flag set failed: the ped the game says the player faces (never needed, never required)
        local info = consider(interaction_target(), "interaction target")
        if info then return info, "interaction target" end
    end
    return nil
end

-- Returns a token (Kenton's handle when he was seen, else "SHOP" = the counter coordinates on their own), ground distance, model, how; or nil, distance.
-- The player's own position is only used to decide whether to look at all (shop_scan_range) and whether the 2.5 m radius is met. Also records the prompt position (kenton_at).
local function find_kenton()
    local px, py, pz, player = player_pos()
    if not px then return nil, nil, nil end
    local set = model_set()
    local ax, ay, az = shop_anchor()
    local anchored = ax ~= nil
    local cx, cy, cz = px, py, pz
    if anchored then cx, cy, cz = ax, ay, az end
    local cflat = math.sqrt((cx - px) ^ 2 + (cy - py) ^ 2)
    if anchored and cflat > cfg.shop_scan_range then
        if shop.near then
            shop.near = false; shop.h = nil; shop.reach = nil; shop.note = nil
            say(string.format("SHOP | player left the area (%.1f m from the counter): scanning stopped", cflat))
        end
        return nil, cflat, nil
    end
    if not shop.near then
        shop.near = true
        say(string.format("SHOP | player %.1f m from the counter (scan range %.0f m): looking for Kenton at %.2f %.2f %.2f", cflat, cfg.shop_scan_range, cx, cy, cz))
    end
    local info, how = probe_kenton(px, py, pz, player, cx, cy, cz, anchored, cflat <= cfg.radius + 1.5, set)
    if info then
        shop.h, shop.seen_t, shop.seen_ever, shop.how = info.h, clock, true, how
        kenton_at = { x = info.x, y = info.y, z = info.z, t = clock }
    else
        shop.h = nil
        if anchored and not kenton_at then kenton_at = { x = ax, y = ay, z = az, t = clock } end
    end
    if not kenton_at then return nil, nil, nil end
    local ex, ey, ez = kenton_at.x, kenton_at.y, kenton_at.z
    local flat = math.sqrt((ex - px) ^ 2 + (ey - py) ^ 2)
    local dzv = ez - pz
    local seen_recently = shop.seen_t and (clock - shop.seen_t) <= cfg.absent_seconds
    local present, key
    if info or (anchored and seen_recently) then
        present, key = true, "v"
        shop.status = "validated" .. (shop.how and (" by " .. shop.how) or "")
    elseif cfg.require_kenton then
        present, key = false, "r"
        shop.status = "not detected (require_kenton is on)"
    elseif shop.seen_ever then
        present, key = false, "e"
        shop.status = "shop looks empty (Kenton was seen earlier, not for " .. cfg.absent_seconds .. " s)"
    elseif anchored then
        present, key = true, "u"
        shop.status = "not validated (no probe has returned him this session): the counter coordinates are used on their own"
    else
        present, key = false, "n"
        shop.status = "not detected"
    end
    if key == "v" then
        shop_note("v" .. tostring(shop.h), string.format("KENTON validation | %s | model=0x%s | at %.2f %.2f %.2f | %.2f m from you", shop.status,
            tostring(info and info.model or "?"), ex, ey, ez, flat))
    else
        shop_note(key, string.format("KENTON validation | %s | probes: %d flag sets tried in %d complete cycle(s), learned set: %s", shop.status, shop.tried, shop.cycles, tostring(shop.combo)))
    end
    local reach = flat <= cfg.radius + (kenton and 0.4 or 0) and math.abs(dzv) <= cfg.max_dz
    if reach ~= shop.reach then
        shop.reach = reach
        say(string.format("SHOP | %s the %.1f m interaction radius | %.2f m from the counter (height %+.2f m) | Kenton: %s", reach and "inside" or "outside", cfg.radius, flat, dzv, shop.status))
    end
    shop.player_d = flat
    if present and reach then return shop.h or "SHOP", flat, info and info.model or nil, how end
    return nil, flat, nil
end

-- ---------------------------------------------------------------------------------------------------------------------------

-- ---------------------------------------------------------------------------------------------------------------------------
-- the panel's rows: the script's own species rows plus a SELL ALL FISH row. Cached per rows table (it only changes when the stock does).
local function weight_summary(entries)
    local sum, weighed = 0, 0
    for _, e in ipairs(entries) do
        if e.lb then sum = sum + e.lb; weighed = weighed + 1 end
    end
    local n = #entries
    if weighed == 0 then return "N/A" end
    local text = api.format_weight(sum)
    if weighed < n then text = string.format("%s (%d N/A)", text, n - weighed) end
    return text
end

-- The detail texts for a set of fish (whole stack, a quantity, or picked fish). total_n = the stack size, for "x2 / 3".
local function fill_sell(row, entries, base_total, total_n, label)
    local total = 0
    for _, e in ipairs(entries) do total = total + e.price end
    local bonus = total - base_total
    local weighed = 0
    for _, e in ipairs(entries) do if e.lb then weighed = weighed + 1 end end
    local n = #entries
    row.sell = {
        count = n,
        total = total,
        qty_label = "SELECTED",
        qty_text = string.format("%d OF %d", n, total_n or n),
        total_label = "YOU RECEIVE",
        weight_text = weight_summary(entries),
        weight_known = weighed > 0,
        unweighed = n - weighed,
        base_text = api.money(base_total),
        bonus_text = (weighed > 0 and bonus > 0) and ("+" .. api.money(bonus)) or "N/A",
        bonus_known = weighed > 0 and bonus > 0,
        total_text = api.money(total),
        label = label or "",
    }
end

-- Selection state of one species: quantity mode takes the first q fish in the panel's order (heaviest first, unweighed last); pick mode takes the marked fish.
local function sel_of(row)
    local st = selmap[row.id]
    local n = #row.fish
    if not st or st.n ~= n then
        st = { n = n, mode = "qty", q = n, marks = {}, cur = 1 }
        selmap[row.id] = st
        row.sell_sig = nil
    end
    return st
end

local function selected_entries(row)
    if row.is_all then return row.fish end
    local st = sel_of(row)
    local out = {}
    if st.mode == "pick" then
        for i, e in ipairs(row.fish) do if st.marks[i] then out[#out + 1] = e end end
    else
        for i = 1, math.min(st.q, #row.fish) do out[i] = row.fish[i] end
    end
    return out
end

local function refresh_sell(row)
    if row.is_all then return end
    local st = sel_of(row)
    local sig
    if st.mode == "pick" then
        local parts = {}
        for i = 1, st.n do parts[#parts + 1] = st.marks[i] and "1" or "0" end
        sig = "p" .. st.cur .. ":" .. table.concat(parts)
    else
        sig = "q" .. st.q
    end
    if row.sell_sig == sig and row.sell then return end
    local entries = selected_entries(row)
    local label, label_on = "", nil
    if st.mode == "pick" then
        local e = row.fish[st.cur]
        label = string.format(" | FISH %d OF %d: %s", st.cur, st.n, e and e.lb and api.format_weight(e.lb) or "N/A")
        label_on = st.marks[st.cur] and true or false
    elseif st.q < st.n then
        label = " | HEAVIEST FIRST"
    end
    fill_sell(row, entries, (row.price or 0) * #entries, st.n, label)
    row.sell.label_on = label_on
    row.sell_sig = sig
end

local function build_view(rows)
    local list = {}
    local all_entries, all_base, all_rows = {}, 0, 0
    for i, r in ipairs(rows) do
        list[i] = r
        r.sell, r.sell_sig = nil, nil
        for _, e in ipairs(r.fish) do all_entries[#all_entries + 1] = e end
        all_base = all_base + (r.price or 0) * #r.fish
        all_rows = all_rows + 1
    end
    if all_rows > 0 then
        local row = { display = "Sell All Fish", up = "SELL ALL FISH", id = "*all*", is_all = true, rarity = "Legendary",
            count = #all_entries, fish = all_entries, total = 0, price = 0, keys = {} }
        fill_sell(row, all_entries, all_base)
        row.total = row.sell.total
        list[#list + 1] = row
    end
    return list
end

local function rows_now()
    local rows = api.rows()
    if rows ~= view_rows then view_rows = rows; view_cache = build_view(rows); view_obj = nil end
    return view_cache
end

local function find_row(list, id)
    for _, r in ipairs(list) do if r.id == id then return r end end
    return nil
end

-- ---------------------------------------------------------------------------------------------------------------------------
-- payment readiness
local function pay_ready()
    if not Wallet then return false, nil, "wallet module missing" end
    return Wallet.ready(cfg.pay_bucket)
end

local function wallet_report()
    if Wallet then Wallet.diagnose(say) end
end

-- ---------------------------------------------------------------------------------------------------------------------------
-- sale, journal, recovery
local function finish(reason)
    state = "idle"; confirm = nil; view_obj = nil
    if reason then say("selling closed: " .. reason) end
    if api.after_close then pcall(api.after_close) end
end

-- { { name = "Common Snook", n = 1 }, ... } in order of first appearance, for the FISH SOLD card and the journal. nil when the script gives no species names.
local function sale_items(entries)
    if type(api.entry_name) ~= "function" then return nil end
    local out, at = {}, {}
    for _, e in ipairs(entries) do
        local ok, name = pcall(api.entry_name, e)
        if not ok or type(name) ~= "string" then return nil end
        local i = at[name]
        if not i then out[#out + 1] = { name = name, n = 0 }; i = #out; at[name] = i end
        out[i].n = out[i].n + 1
    end
    return out
end

local function sold_list(entries)
    local out = {}
    for i, e in ipairs(entries) do out[i] = { k = e.key, w = e.lb or false } end
    return out
end

-- Never pays without a journal, never commits without checked payment. Returns true, text | false, text.
local function perform(sale)
    local entries = sale.entries
    if late then -- an earlier unpaid sale may still be credited: another payment on top of it could not be told apart from it
        return false, string.format("CHECKING YOUR EARLIER PAYMENT: TRY AGAIN IN %d S", math.max(1, math.ceil(late.until_t - clock))), { keep = true }
    end
    if not entries or #entries == 0 or api.rows() ~= sale.rows_ref then return false, "INVENTORY CHANGED: NOTHING SOLD" end
    local amount = 0
    for _, e in ipairs(entries) do amount = amount + e.price end
    if amount ~= sale.amount then return false, "INVENTORY CHANGED: NOTHING SOLD" end
    local desc = sale.desc
    local plan, why = api.plan(entries)
    if not plan then return false, "SALE CANCELLED: " .. tostring(why) end
    local ok_ready, before, reason, kind = pay_ready()
    if not ok_ready then wallet_report(); return false, "PAYMENT UNAVAILABLE: " .. tostring(reason) end
    local bucket = cfg.pay_bucket
    if before + amount > Wallet.MAX then return false, "WALLET FULL: SELL FEWER FISH" end
    -- 1. journal first: the inventory file now says "a sale of these fish for this amount, from this balance, may be in flight".
    sale_seq = sale_seq + 1
    local txn = { v = 1, id = string.format("%d-%d-%d", before, amount, sale_seq), bucket = bucket, before = before, amount = amount, sold = sold_list(entries), desc = desc, line = sale.line, items = sale.items }
    journal = txn
    if not (api.save_now and api.save_now()) then
        journal = nil
        return false, "INVENTORY NOT SAVED: NOTHING SOLD"
    end
    -- 2. pay, then read the balance back. Balance before = what Wallet.balance said (0 for an empty wallet).
    local want = before + amount
    local returned, why_add = Wallet.add(bucket, amount)
    local now = Wallet.balance(bucket)
    say(string.format("PAY | %s | before=%s (%s) | credit=%d | add_returned=%s | readback=%s | expected=%d%s", bucket, tostring(before), tostring(kind), amount, tostring(returned), tostring(now), want, why_add and (" | " .. why_add) or ""))
    if not (returned == want and now == want) then
        if (returned == nil or returned == before) and (now == before or (now == nil and kind == "empty")) then
            -- the game refused the booking and the balance did not move: nothing was paid, nothing sold
            journal = nil
            if api.save_now then api.save_now() end -- if this write fails the journal stays; recovery sees the unchanged balance and drops it
            return false, "PAYMENT FAILED: NOTHING SOLD"
        end
        -- accepted but not visible yet (the game books a credit into an empty wallet through its own transaction), or the balance is not what was expected:
        -- the recovery step keeps reading the balance and decides. Selling is locked meanwhile.
        journal = txn; recovering = true
        recover_wait_until = clock + ((returned == want and (now == before or now == nil)) and cfg.settle_seconds or 0)
        recover_fast = clock + 12
        recover_clock = 1.0
        recover_text = "PAYMENT PENDING: CHECKING YOUR BALANCE"
        live_id, pending_since, pending_told = txn.id, clock, false
        if api.lock then api.lock("payment pending") end
        if returned == want and (now == before or now == nil) then return false, "PAYMENT PENDING: CHECKING YOUR BALANCE", { quiet = true } end -- normal: shown to the player only if it takes long
        return false, "PAYMENT UNCERTAIN: SELLING LOCKED"
    end
    -- 3. commit: the fish leave the inventory and the journal is cleared in one write.
    journal = nil
    if api.apply(plan) then
        say(string.format("SOLD: %s | %d fish | %s | %s %s -> %s (read back %s)", desc, #entries, api.money(amount), bucket, tostring(before), tostring(returned), tostring(now)))
        return true, string.format("SOLD %s | %s", desc, api.money(amount)), { sold = true, amount = amount, line = sale.line or desc, items = sale.items }
    end
    -- the payment is in the wallet but the inventory could not be written: reverse it.
    journal = txn
    Wallet.add(bucket, -amount)
    local rb = Wallet.balance(bucket)
    if rb == before then
        journal = nil
        if api.save_now then api.save_now() end
        return false, "INVENTORY NOT SAVED: PAYMENT REVERSED"
    end
    say(string.format("SAVE FAILED AND REFUND UNCERTAIN: before=%s readback_after_refund=%s", tostring(before), tostring(rb)))
    recovering = true; recover_wait_until = 0; recover_fast = clock + 12; recover_clock = 1.0
    recover_text = "SALE UNCERTAIN: CHECKING YOUR BALANCE"
    if api.lock then api.lock("save failed after payment") end
    return false, "SALE UNCERTAIN: SELLING LOCKED"
end

-- Valid journal from the saved inventory? Returns the table or nil.
local function valid_txn(t)
    if type(t) ~= "table" or t.v ~= 1 or type(t.bucket) ~= "string" or (Wallet and not Wallet.BUCKETS[t.bucket]) then return nil end
    if type(t.before) ~= "number" or type(t.amount) ~= "number" or t.before < 0 or t.amount < 1 or type(t.sold) ~= "table" or #t.sold == 0 then return nil end
    for _, s in ipairs(t.sold) do
        if type(s) ~= "table" or type(s.k) ~= "string" or (s.w ~= false and type(s.w) ~= "number") then return nil end
    end
    return t
end

-- Called by the script at load with the journal read from the saved inventory (nil when there is none).
function M.restore(txn)
    if txn == nil then return end
    if type(txn) == "table" and txn.late == true and valid_txn(txn) then
        -- an unpaid sale whose credit might still arrive (the script restarted inside its watch window): keep watching, with a fresh window
        late = { txn = txn, until_t = clock + cfg.late_watch_seconds, restored = true, read = false }
        say("EARLIER UNPAID SALE found in the saved inventory | journal: " .. tostring(txn.id) .. " | watching for a late credit")
        return
    end
    journal = txn
    recovering = true
    recover_text = "FINISHING A PREVIOUS SALE"
    recover_wait_until = 0
    say("UNFINISHED SALE found in the saved inventory | journal: " .. tostring(type(txn) == "table" and txn.id or "unreadable"))
end

-- Entries of the journalled fish in the current inventory (nil if one cannot be matched).
local function match_sold(txn)
    local rows = api.rows()
    local pool = {}
    for _, r in ipairs(rows) do
        for _, e in ipairs(r.fish) do pool[#pool + 1] = { e = e, used = false } end
    end
    local out = {}
    for _, s in ipairs(txn.sold) do
        local found = nil
        for _, p in ipairs(pool) do
            if not p.used and p.e.key == s.k then
                if s.w == false then
                    if not p.e.lb then found = p; break end
                elseif p.e.lb and math.abs(p.e.lb - s.w) < 1e-6 then found = p; break end
            end
        end
        if not found then return nil end
        found.used = true
        out[#out + 1] = found.e
    end
    return out
end

local function recovery_done(text)
    journal = nil; recovering = false; recover_text = nil; recover_wait_until = 0; recover_fast = 0
    live_id = nil; pending_told = false
    if api.unlock then api.unlock() end
    if text then tell(text, 7) end
end

-- One recovery attempt: decide from the wallet balance whether the journalled payment happened.
local function recover_step()
    local txn = valid_txn(journal)
    if not txn then
        recover_text = "UNREADABLE SALE RECORD: SELLING LOCKED"
        once("txn_bad", "RECOVERY: the journal in the saved inventory is unreadable; selling stays locked and the record is kept untouched")
        return
    end
    local bal, _, why = Wallet and Wallet.balance(txn.bucket)
    if not bal then
        if not recover_logged then recover_logged = true; say("RECOVERY: waiting for the " .. txn.bucket .. " balance (" .. tostring(why) .. ")") end
        return
    end
    local decision = nil
    if bal == txn.before + txn.amount then decision = "PAID"
    elseif bal == txn.before then
        if clock < recover_wait_until then
            recover_text = "PAYMENT PENDING: CHECKING YOUR BALANCE"
            return -- the game accepted the payment a moment ago; give it time to show up before calling it unpaid
        end
        decision = "UNPAID"
        if live_id == txn.id then once("late_" .. txn.id, string.format("RECOVERY: no credit after %.1f s; watching %d s more for a late one", clock - pending_since, cfg.late_watch_seconds)) end
    end
    if not decision and cfg.resolve_pending then
        decision = string.upper(tostring(cfg.resolve_pending))
        say("RECOVERY: balance " .. bal .. " matches neither " .. txn.before .. " nor " .. (txn.before + txn.amount) .. "; using resolve_pending=" .. decision)
    end
    if decision == "PAID" then
        local entries = match_sold(txn)
        local plan = entries and api.plan(entries)
        if not plan then
            recover_text = "SALE RECORD DOES NOT MATCH THE INVENTORY: SELLING LOCKED"
            once("txn_nomatch", "RECOVERY: payment was made (balance " .. bal .. ") but the journalled fish are not all in the inventory; nothing changed")
            return
        end
        journal = nil
        if api.apply(plan) then
            local live = (live_id == txn.id)
            say(string.format("RECOVERY: payment confirmed (balance %d)%s; the sold fish were removed", bal, live and string.format(" after %.2f s", clock - pending_since) or ""))
            if live then
                recovery_done(nil)
                announce_sale(txn.amount, txn.line or txn.desc, txn.items) -- an ordinary sale whose credit showed up a moment late: the player sees the same FISH SOLD
            else
                recovery_done("SALE RECOVERED: " .. tostring(txn.desc) .. " was paid; fish removed")
            end
        else
            journal = txn
            say("RECOVERY: could not save the inventory; will retry")
        end
    elseif decision == "UNPAID" then
        -- the fish stay. The record is not dropped: it becomes the "late" record (saved with the inventory) and is watched for a credit that might still arrive.
        local live = (live_id == txn.id)
        txn.late = true
        journal = nil
        late = { txn = txn, until_t = clock + cfg.late_watch_seconds, restored = not live, read = true }
        if api.save_now and api.save_now() then
            say("RECOVERY: no payment was made (balance " .. bal .. "); the fish were kept; watching " .. cfg.late_watch_seconds .. " s for a late credit")
            recovery_done(live and "PAYMENT FAILED: NOTHING SOLD" or "EARLIER SALE NOT PAID: FISH KEPT")
        else
            late, txn.late, journal = nil, nil, txn
            say("RECOVERY: could not save the inventory; will retry")
        end
    else
        recover_text = "SALE UNCERTAIN: BALANCE CHANGED, SELLING LOCKED"
        once("txn_amb", string.format("RECOVERY: balance %d matches neither %d (unpaid) nor %d (paid). Selling stays locked. Set RESOLVE_PENDING_SALE in the script to PAID or UNPAID once you know.", bal, txn.before, txn.before + txn.amount))
    end
end

-- After a sale was found unpaid: the "late" record (saved with the inventory, one at a time; selling waits for it) is watched for cfg.late_watch_seconds. A balance of exactly
-- before + amount means the credit arrived late: the sale completes (fish removed, the same FISH SOLD shown) only if the journalled fish are all still there, so nothing is
-- removed twice. The record is dropped only when the watch ended with at least one successful balance reading (an unreadable wallet extends it), and the drop is logged.
local function late_drop(w)
    late = nil
    w.txn.late = nil
    if api.save_now and not api.save_now() then
        late, w.txn.late = w, true -- the record is still in the saved file: keep it until the file can be written
        w.until_t = clock + 5
        return false
    end
    return true
end

local function late_step()
    local w = late
    if not w or not Wallet then return end
    if recovering or journal ~= nil then return end -- an earlier unfinished sale is being settled first; the record waits
    local txn = w.txn
    local bal = Wallet.balance(txn.bucket)
    if bal ~= nil then w.read = true end
    if bal ~= nil and bal == txn.before + txn.amount then
        local entries = match_sold(txn)
        local plan = entries and api.plan(entries)
        if not plan then
            if late_drop(w) then say("LATE CREDIT: the balance now matches the sale but the fish are no longer all in the inventory; nothing changed") end
            return
        end
        late = nil
        txn.late = nil
        if api.apply(plan) then
            say(string.format("LATE CREDIT: payment arrived %s (balance %d); the sold fish were removed", w.restored and "for the earlier sale" or "after the settle window", bal))
            if w.restored then tell("SALE RECOVERED: " .. tostring(txn.desc) .. " was paid; fish removed", 7)
            else announce_sale(txn.amount, txn.line or txn.desc, txn.items) end
        else
            late, txn.late = w, true
            w.until_t = clock + 5
            say("LATE CREDIT: the inventory could not be saved; fish kept, will retry")
        end
        return
    end
    if clock > w.until_t then
        if not w.read then
            if not w.told_unreadable then w.told_unreadable = true; say("LATE CREDIT: the wallet balance cannot be read; the record is kept and the watch continues") end
            w.until_t = clock + 10
            return
        end
        if late_drop(w) then
            say(string.format("LATE CREDIT: none arrived within the watch window (balance %s, sale expected %d); the record was removed", tostring(bal), txn.before + txn.amount))
            if w.restored then tell("EARLIER SALE CANCELLED: no payment arrived, fish kept", 6) end
        end
    end
end

local function input_live() return clock >= armed_at end

local function arm() armed_at = clock + cfg.arm_seconds end

local function confirm_text(row, entries, amount)
    if row.is_all then return string.format("SELL ALL FISH for %s?", api.money(amount)) end
    return string.format("SELL %s x%d for %s?", row.up or string.upper(row.display), #entries, api.money(amount))
end

local function browse(inp)
    local list = rows_now()
    if #list == 0 then finish("no fish left"); return end
    if sel > #list then sel = #list end
    if sel < 1 then sel = 1 end
    local row = list[sel]
    local st = (not row.is_all) and sel_of(row) or nil
    if inp.back then
        if st and st.mode == "pick" then
            local c = 0
            for i = 1, st.n do if st.marks[i] then c = c + 1 end end
            st.mode = "qty"; st.q = math.max(1, c); st.marks = {}; row.sell_sig = nil
            armed_at = math.max(armed_at, clock + 0.1)
        else
            finish("closed by the player")
        end
        return
    end
    if not input_live() then return end
    if inp.up then sel = sel - 1; if sel < 1 then sel = #list end
    elseif inp.dn then sel = sel + 1; if sel > #list then sel = 1 end
    elseif st and st.n > 1 and (inp.left or inp.right) then
        local d = inp.right and 1 or -1
        if st.mode == "pick" then st.cur = ((st.cur - 1 + d) % st.n) + 1
        else st.q = math.max(1, math.min(st.n, st.q + d)) end
    elseif st and st.n > 1 and inp.mark then
        if st.mode == "qty" then
            st.mode = "pick"; st.cur = 1; st.marks = {}
            for i = 1, math.min(st.q, st.n) do st.marks[i] = true end
        else
            st.marks[st.cur] = not st.marks[st.cur] or nil
        end
    elseif inp.accept then
        local entries = selected_entries(row)
        if #entries == 0 then tell("SELECT AT LEAST ONE FISH", 3); return end
        local ok_ready, _, reason = pay_ready()
        if not ok_ready then
            wallet_report()
            tell("SALES DISABLED: " .. tostring(reason), 7)
            return
        end
        if late then
            tell(string.format("CHECKING YOUR EARLIER PAYMENT: TRY AGAIN IN %d S", math.max(1, math.ceil(late.until_t - clock))), 4)
            return
        end
        local amount = 0
        for _, e in ipairs(entries) do amount = amount + e.price end
        local desc = row.is_all and string.format("ALL FISH x%d", #entries) or string.format("%s x%d", row.up or string.upper(row.display), #entries)
        local line = row.is_all and string.format("All fish x%d", #entries) or string.format("%s x%d", row.display or row.up, #entries)
        confirm = { id = row.id, entries = entries, rows_ref = api.rows(), amount = amount, count = #entries, desc = desc, line = line, items = sale_items(entries), text = confirm_text(row, entries, amount) }
        state = "confirm"; arm(); view_obj = nil
    end
end

local function do_confirm(inp)
    if inp.back then confirm = nil; state = "browse"; view_obj = nil; armed_at = clock + 0.15; return end -- cancelling is never delayed
    if not input_live() then return end
    if inp.accept then
        local sale = confirm
        confirm = nil; state = "browse"; view_obj = nil; arm()
        local ok, text, extra = perform(sale)
        if ok and extra and extra.sold then announce_sale(extra.amount, extra.line, extra.items, extra.test)
        elseif extra and extra.quiet then say("SALE | " .. tostring(text)) -- the credit is booked a moment late: nothing to tell the player yet
        else tell(text, 5) end
        selmap = {}
        if not ok and not (extra and extra.keep) then finish("sale did not complete") end
    end
end

-- ---------------------------------------------------------------------------------------------------------------------------
-- the prompt on Kenton
local orphans = {} -- ids the game would not let go of: removal is tried again at every scan, they are never forgotten
local function try_remove(id)
    local ok, done, err = pcall(P.remove, id)
    if not ok then return false, tostring(done) end
    if done == true then return true end
    return false, tostring(err)
end
local function drop_prompt(why)
    if prompt_id and P then
        local ok, err = try_remove(prompt_id)
        if not ok then orphans[#orphans + 1] = prompt_id; say("PROMPT removal failed (id=" .. tostring(prompt_id) .. "): " .. tostring(err) .. "; will try again") end
    end
    prompt_id, prompt_for, prompt_pos, prompt_valid = nil, nil, nil, nil
end
local function retry_orphans()
    if #orphans == 0 or not P then return end
    local keep = {}
    for _, id in ipairs(orphans) do
        local ok = try_remove(id)
        if ok then say("PROMPT orphan removed (id=" .. tostring(id) .. ")") else keep[#keep + 1] = id end
    end
    orphans = keep
end

local function make_prompt()
    local k = kenton_at
    local ent = shop.h
    if cfg.prompt_anchor == "entity" and ent then
        local id, err = P.on(ent, cfg.prompt_text, 0, 0, cfg.prompt_height)
        return id, "entity", nil, err
    end
    if not k then return nil, "position", nil, "no counter position" end
    local id, err = P.at(k.x, k.y, k.z + cfg.prompt_lift, cfg.prompt_text)
    if not id then
        say("PROMPT at position failed (" .. tostring(err) .. ")")
        if ent then
            -- the position prompt could not be made: fall back to the prompt on the ped (it shows once Kenton is the interaction focus)
            local id2, err2 = P.on(ent, cfg.prompt_text, 0, 0, cfg.prompt_height)
            if id2 then return id2, "entity", nil, err2 end
            return nil, "entity", nil, err2
        end
        return nil, "position", nil, err
    end
    return id, "position", { x = k.x, y = k.y, z = k.z + cfg.prompt_lift }, err
end

local function keep_prompt(want, why)
    retry_orphans()
    if not want then
        if prompt_id then
            drop_prompt()
            say("SELL FISH prompt removed" .. (why and (" (" .. why .. ")") or ""))
        end
        return
    end
    if prompt_id then
        local valid = P.exists(prompt_id)
        if valid ~= prompt_valid then
            prompt_valid = valid
            say(string.format("PROMPT validity | id=%s | valid=%s", tostring(prompt_id), tostring(valid)))
        end
        local entity_prompt = prompt_pos == nil
        if (entity_prompt and prompt_for ~= kenton) or not valid then
            local w = (entity_prompt and prompt_for ~= kenton) and "Kenton handle changed" or "the game dropped it"
            drop_prompt(); say("SELL FISH prompt gone (" .. w .. "); making it again")
        elseif prompt_pos and kenton_at and clock - prompt_made >= cfg.prompt_min_life
            and (kenton_at.x - prompt_pos.x) ^ 2 + (kenton_at.y - prompt_pos.y) ^ 2 + (kenton_at.z + cfg.prompt_lift - prompt_pos.z) ^ 2 > cfg.prompt_move ^ 2 then
            say(string.format("PROMPT moved | Kenton is now %.1f m from where it was placed; placing it again", math.sqrt((kenton_at.x - prompt_pos.x) ^ 2 + (kenton_at.y - prompt_pos.y) ^ 2 + (kenton_at.z + cfg.prompt_lift - prompt_pos.z) ^ 2)))
            drop_prompt()
        else
            return
        end
    end
    if #orphans > 0 then return end -- never stack a new prompt on one the game has not released
    if clock < prompt_retry then return end
    local id, mode_used, pos, err = make_prompt()
    if id then
        prompt_id, prompt_for, prompt_pos, prompt_made, prompt_valid = id, kenton, pos, clock, nil
        prompt_regs = prompt_regs + 1
        local valid = P.exists(id)
        prompt_valid = valid
        local px, py, pz = player_pos()
        local at = (pos and px) and string.format(" | at %.2f %.2f %.2f | player %.1f m away", pos.x, pos.y, pos.z, math.sqrt((pos.x - px) ^ 2 + (pos.y - py) ^ 2)) or ""
        say(string.format("SELL FISH prompt registered | id=%s | anchor=%s%s | registration #%d | valid=%s | Kenton: %s | no ped handle needed: %s%s", tostring(id), mode_used, at, prompt_regs, tostring(valid),
            shop.status, tostring(mode_used == "position"), err and (" | " .. tostring(err)) or ""))
        -- Diagnostic only, once per registration, never used for a decision: is Kenton also the game's interaction target right now? (Whether the prompt is VISIBLE
        -- cannot be read by a script; "valid" only says the game holds it. Compare this line with what you see on screen.)
        local th = interaction_target()
        say("PROMPT visibility | not readable by a script; valid=" .. tostring(valid) .. " | Kenton is the game's interaction target right now: " .. (th == nil and "no / unknown" or (th == shop.h and "yes" or "no (another ped)")))
    else
        prompt_retry = clock + 3
        once("prompt_fail_" .. tostring(err), "could not make the SELL FISH prompt: " .. tostring(err))
    end
end

local function start(reason)
    local ok, why = api.available()
    if not ok then tell(tostring(why), 4); return false end
    if #api.rows() == 0 then tell("NO FISH TO SELL", 3); return false end
    if api.before_open then pcall(api.before_open) end
    keep_prompt(false)
    if not diag_done then diag_done = true; wallet_report() end -- one read-only wallet report per session, in the log
    sel = 1; confirm = nil; state = "browse"; view_obj = nil; selmap = {}
    armed_at = clock + cfg.arm_seconds
    say("selling opened | " .. tostring(reason))
    return true
end

-- ---------------------------------------------------------------------------------------------------------------------------
-- public
function M.configure(opts)
    opts = opts or {}
    for k, v in pairs(opts) do
        if k == "api" then api = v
        elseif cfg[k] ~= nil then cfg[k] = v end
    end
    api = opts.api or api
    if not P then
        local okp, p = pcall(require, "fishing_prompt")
        if okp and type(p) == "table" then P = p end
    end
    if not Wallet then
        local okw, w = pcall(require, "fish_wallet")
        if okw and type(w) == "table" then Wallet = w end
    end
    if not M.card then
        local okc, c = pcall(require, "fish_ui_art")
        if okc and type(c) == "table" then
            M.card = c
            c.configure({ draw = api.draw, log = say, notice = api.notice, species = api.species_info, cfg = api.card_cfg })
        end
    end
    local need = { "rows", "money", "format_weight", "available", "plan", "apply" }
    local missing = nil
    for _, k in ipairs(need) do if type(api[k]) ~= "function" then missing = k end end
    if missing then disabled = "missing api." .. missing
    elseif not P then disabled = "fishing_prompt.luau missing from scripts/lib"
    elseif not Wallet then disabled = "fish_wallet.luau missing from scripts/lib"
    elseif not Wallet.BUCKETS[cfg.pay_bucket] or cfg.pay_bucket == "STASH" then disabled = "pay_bucket must be WALLET or BANK"
    else disabled = nil end
    if disabled then say("SELLING DISABLED: " .. disabled) end
    return disabled == nil
end

function M.enabled() return disabled == nil end
function M.disabled_reason() return disabled end
function M.state() return state end
function M.busy() return state ~= "idle" end
function M.prompt_id() return prompt_id end
function M.kenton() return kenton end
function M.journal() return journal or (late and late.txn) or nil end
function M.late() return late end
function M.recovering() return recovering end
function M.recovery_text() return recover_text end

-- What the script draws: nil when the panel is closed. The table is reused until something changes.
function M.view()
    if state == "idle" then return nil end
    local list = rows_now()
    if not view_obj then view_obj = {} end
    view_obj.rows = list
    view_obj.sel = math.max(1, math.min(sel, math.max(1, #list)))
    local row = list[view_obj.sel]
    if row then refresh_sell(row) end
    view_obj.confirm = confirm and confirm.text or nil
    view_obj.armed = input_live()
    -- footer: { label, action, enabled }. Three layouts: confirm (3 items), picking fish (4), browsing (5).
    if confirm then
        view_obj.footer = { { "SELECT", "select", true }, { "CONFIRM", "sell", true }, { "CANCEL", "back", true } }
        view_obj.mode = "confirm"
    else
        local st = row and (not row.is_all) and sel_of(row) or nil
        if st and st.mode == "pick" then
            view_obj.footer = {
                { "FISH", "fish", true },
                { st.marks[st.cur] and "DESELECT FISH" or "SELECT FISH", "pick", true },
                { "SELL", "sell", true },
                { "BACK", "back", true },
            }
            view_obj.mode = "pick"
        else
            view_obj.footer = {
                { "SELECT", "select", true },
                { "QUANTITY", "fish", st ~= nil and st.n > 1 },
                { "SELECT FISH", "pick", st ~= nil and st.n > 1 },
                { "SELL", "sell", true },
                { "BACK", "back", true },
            }
            view_obj.mode = "browse"
        end
    end
    return view_obj
end

-- Call once per tick with the player's inputs { up, dn, accept, back } (booleans, already edge-detected).
-- Returns true while the SELL FISH panel is open (the script then draws it and leaves the other controls alone).
function M.tick(dt, inp)
    if disabled then return false end
    inp = inp or {}
    local step = tonumber(dt) or 0
    if step < 0 or step > 0.25 then step = 1 / 60 end
    clock = clock + step

    if recovering and Wallet then
        recover_clock = recover_clock + step
        if recover_clock >= ((clock < recover_fast) and 0.25 or 1.0) then recover_clock = 0; recover_step() end
        if recovering and live_id and not pending_told and clock - pending_since >= cfg.pending_notice_after then
            pending_told = true
            tell("CONFIRMING YOUR PAYMENT...", 4)
        end
    end
    if late then
        late_clock = late_clock + step
        if late_clock >= 0.5 then late_clock = 0; late_step() end
    end
    if state ~= "idle" then
        local ok, why = api.available(true)
        if not ok then
            finish("not available: " .. tostring(why)); tell(tostring(why), 4)
            return false
        end
        scan_clock = scan_clock + step
        if scan_clock >= cfg.scan_seconds then
            scan_clock = 0
            local h = find_kenton()
            if h then misses = 0; kenton = h else misses = misses + 1 end
            if misses >= cfg.lost_scans then finish("Kenton is out of range"); tell("TOO FAR FROM KENTON", 3); return false end
        end
        if state == "browse" then browse(inp) elseif state == "confirm" then do_confirm(inp) end
        return state ~= "idle"
    end
    -- idle: keep the prompt, wait for a press
    if prompt_id and not api.available() then keep_prompt(false) end -- gone the moment selling becomes unavailable (inventory panel, fishing, lock)
    -- Proximity is the only interaction (v0.34.6): the game's own SELL FISH prompt shows whenever Kenton is within cfg.radius and there is
    -- something to sell, and goes when the player walks away, opens a menu or has no fish. No targeting input (L2 / LT / right mouse /
    -- lock-on / aim) is read here at all, so the game's own targeting is never touched.
    scan_clock = scan_clock + step
    if scan_clock >= cfg.scan_seconds then
        scan_clock = 0
        if natives_ready() then
            local h, d, model = find_kenton()
            if h then
                kenton, kenton_dist, misses = h, d, 0
            else
                misses = misses + 1
                if misses >= cfg.lost_scans and kenton then say("SHOP | counter out of reach or shop empty: " .. tostring(shop.status)); kenton = nil end
            end
        end
        local ok = api.available()
        keep_prompt(kenton ~= nil and ok and #api.rows() > 0)
    end
    if prompt_id and P.pressed(prompt_id) then
        misses = 0
        say(string.format("SELL FISH | activation | prompt id=%s | %.2f m from the counter | Kenton: %s", tostring(prompt_id), shop.player_d or -1, tostring(shop.status)))
        start("prompt pressed")
        return state ~= "idle"
    end
    return false
end

function M.shutdown()
    drop_prompt()
    finish(nil)
end

return M
