-- input_glyphs.luau 2.4 | shared input detection + button glyph drawing for VODKA / VISE scripts (GTA VI build 1.0.2.1)
--
-- One place for: which device the player is using (keyboard/mouse, PlayStation pad, Xbox pad), the pad button reads that
-- work even when VISE cannot see the physical controller, and the button icons drawn in the game's own style.
-- Any script can `require("input_glyphs")` instead of writing its own detection or drawing its own symbols.
--
--   local IG = require("input_glyphs")
--   IG.configure({ draw = Draw, log = log, style = "AUTO", unidentified = "PLAYSTATION" })
--   IG.define("drop", { pad = "Y", key = "DEL" })           -- once
--   each tick:  local changed = IG.poll(dt)                     -- reads keys and pad (call first)
--               local mode = IG.update(dt, keyboard_hint, pad_hint, changed)   -- "keyboard" | "pad"
--   input:      IG.pad_edge.A / IG.pad_now.A are the controller's own presses: a press that only echoes a keyboard or mouse press
--               (the game binds keys to the same actions) is dropped. They never depend on which glyphs are showing.
--   drawing:    IG.draw_action("drop", right_x, y, height)      -- the icon for the device in use, right edge at right_x
--   text:       IG.action_name("drop")                          -- "TRIANGLE" on a PlayStation pad, "Y" on Xbox, "DEL" on keyboard
--
-- What the icons are (see INSTALL.txt for the full limits):
--   * Xbox pad: the game's OWN button icons, taken from VISE's game atlas (vise.gameui.game_atlas -> Draw.icon "btn_a" ...).
--     Where the atlas is not built yet the kit draws its stand-in disc.
--   * D-pad, sticks, view and menu icons: the game's own (shared by both pad families).
--   * PlayStation pad: VISE's atlas is built from scaleform_platform_xbsx (Xbox Series) and holds NO PlayStation art, so Cross, Circle,
--     Square, Triangle, L1, R1, L2 and R2 are DRAWN here in the same disc/pill geometry, ring, ink and size as the game's own icons.
--   * Keyboard: key caps drawn in the same ring/ink style (the atlas has no key art).
-- No natives are called here except the verified PAD::IS_CONTROL_PRESSED (the game-action fallback read).

local M = {}
M.VERSION = "2.4"

local cfg = { style = "AUTO", unidentified = "XBOX", start = "AUTO", draw = nil, log = nil, diagnostics = false, fallback_priority = false }
local D = nil -- the draw module (ui_kit_draw), set by configure()

-- ---------------------------------------------------------------------------------------------------------------------------
-- Game pad actions (VISE-main/scripts/lib/ui_kit_game.luau, build 1.0.2.1): game menu / script pad / frontend aliases per button.
M.GAME_PAD_ACTIONS = {
    DPAD_UP = { 0x911CB09E, 0x0DC15ADD, 0x6319DB71 },
    DPAD_DOWN = { 0x4403F97F, 0xB1DA5574, 0x05CA7C52 },
    DPAD_LEFT = { 0xAD7FCC5B, 0x1AF81D9E, 0xA65EBAB4 },
    DPAD_RIGHT = { 0x65F9EC5B, 0x82A9B758, 0xDEB34313 },
    A = { 0x43DBF61F, 0x37933367, 0xC7B5340A },
    B = { 0x308588E6, 0x22A3B800, 0x156F7119 },
    X = { 0xFBD7B3E6, 0xA4DB0458, 0x6DB8C62F },
    Y = { 0xD596CFB0, 0x771D6E13, 0x7C0162C0 },
    LB = { 0xCBD5B26E, 0xE624C062, 0xE885EF16 },
    RB = { 0x110AD1D2, 0x91E9231C, 0x17BEC168 },
}
local TRACKED = { "A", "B", "Y", "LB", "RB", "DPAD_UP", "DPAD_DOWN", "DPAD_LEFT", "DPAD_RIGHT", "X", "LS", "RS", "LT", "RT" }

-- Keys whose presses VODKA/vise-mnk mirror onto a virtual pad (and so onto the game's actions). Within a short
-- time after, a pad press is treated as echo of the key press (see ECHO_AFTER). Held keys never decide anything: only new presses count.
M.KEYBOARD_KEYS = {
    "W", "A", "S", "D", "Q", "E", "R", "F", "H", "X", "C", "V", "Z", "G", "T", "B", "N", "M", "I", "O", "P", "U", "J", "K", "L", "Y",
    "SPACE", "SHIFT", "CTRL", "ALT", "TAB", "RETURN", "BACK", "ESCAPE", "UP", "DOWN", "LEFT", "RIGHT", "DELETE", "F11",
    "1", "2", "3", "4", "LMB", "RMB", "MMB",
}
-- Mouse buttons: the game binds them to menu actions too (so they can echo onto pad actions) but they are not evidence of the keyboard.
local MOUSE = { LMB = true, RMB = true, MMB = true }
-- v1.7: SHIFT is AMBIGUOUS. vise.log 20261214-134138 (PS5 pad, menus): "INPUT325 raw A=true | keys=SHIFT" then "A fallback rejected | echo=true" - the key edge
-- came together with a genuine Cross press, so the old echo filter threw the real press away. A SHIFT edge is therefore neither a keyboard claim nor an echo
-- of a pad press. (If it is a real keyboard SHIFT, the pad read stays false and nothing changes.) The INPUT LAB records the keys held with every reading.
local AMBIGUOUS_KEYS = { SHIFT = true }
-- The game-action fallback rejects ambiguous presses in neighbouring samples; raw physical input is authoritative.
local ECHO_AFTER = 0.25 -- legacy reporting window; actual fallback filtering is tick-local
M.ECHO_AFTER = ECHO_AFTER

-- ---------------------------------------------------------------------------------------------------------------------------
local function say(s)
    if cfg.log then pcall(cfg.log, s) elseif vise and vise.log then pcall(vise.log, "[input_glyphs] " .. s) end
end

local STYLES = { AUTO = true, PLAYSTATION = true, XBOX = true }
function M.configure(opts)
    opts = opts or {}
    if opts.diagnostics ~= nil then cfg.diagnostics = opts.diagnostics == true end
    if opts.fallback_priority ~= nil then cfg.fallback_priority = opts.fallback_priority == true end
    if opts.draw ~= nil then D = opts.draw; cfg.draw = opts.draw end
    if opts.log ~= nil then cfg.log = opts.log end
    if opts.style ~= nil then M.set_style(opts.style) end
    if opts.start ~= nil then
        local st = string.upper(tostring(opts.start))
        if st == "AUTO" or st == "KEYBOARD" or st == "CONTROLLER" or st == "PAD" then cfg.start = st end
    end
    if opts.unidentified ~= nil then
        local u = string.upper(tostring(opts.unidentified))
        if u == "PLAYSTATION" or u == "XBOX" then cfg.unidentified = u end
    end
end
function M.set_style(style)
    local s = string.upper(tostring(style))
    if not STYLES[s] then say("unknown glyph style '" .. tostring(style) .. "', using AUTO"); s = "AUTO" end
    cfg.style = s
    return s
end
function M.get_style() return cfg.style end

-- ---------------------------------------------------------------------------------------------------------------------------
-- Detection state
local direct_api = vise ~= nil and vise.input ~= nil and type(vise.input.pad_is_down) == "function"
local game_api = vise ~= nil and vise.native ~= nil and type(vise.native.call) == "function"
M.pad_now, M.pad_edge = {}, {}
local pad_prev = {}
local S = { connected = false, fallback = false, raw = "none", backend = "none", name = "", virtual = false, identity = "" }
local game_seen = {}
local mode = "keyboard"
local report_last = ""

local function info(name, fallback)
    local fn = vise.input[name]
    if type(fn) ~= "function" then return fallback end
    local ok, v = pcall(fn)
    if ok and v ~= nil then return v end
    return fallback
end

local function direct_read(b)
    if not direct_api then return false end
    local ok, v = pcall(vise.input.pad_is_down, b)
    return ok and v == true
end

-- v1.6: a second game-action read for the keep/release buttons. PAD::IS_CONTROL_PRESSED can behave as a one-sample pulse for the accept/back actions
-- (the game debounces them), which cannot show a 1.5 s hold. PAD::GET_CONTROL_UNBOUND_NORMAL (documented in VISE's native list, i32,u32->f32) reads the
-- control's raw value, so it can show a held button. It is only read for the buttons in `watched` (set by the script while a catch can be kept) and is
-- switched off for the session after three failed calls or when the game does not resolve it.
local watched = {}
-- Time in seconds, advanced by the dt each poll (os.clock is not available in the game's Luau).
local clock = 0
-- v2.2: ONE reader for every GET_CONTROL_UNBOUND_NORMAL call. Finding (offline reproduction, tests/test_input_recovery.py): three failed calls, counted over the WHOLE
-- session and across three call sites, switched the read off until the game was restarted, and a resolve answer of nil at start did the same. In free roam this read is the
-- ONLY way R1 and D-pad Left are seen (the menu aliases are false on foot), so after a short burst of failed native calls (a loading screen, a scene change) the
-- inventory shortcut worked "at first" and then never again. Now: failures count only when consecutive, three in a row pause the read for UB_PAUSE seconds, then ONE read
-- probes it again and the first success restores it. Pauses and recoveries are logged (first ones in full, then counted), so a failing native is never silent.
local UB_PAUSE = 1.0
local ub = { fails = 0, total = 0, paused_until = nil, resolve_next = 0, pauses = 0, logged = 0 }
local unbound_ok = nil
local scan_keep_actions -- v1.7: defined below, after the key state it reads
local function ub_log(s2)
    if ub.logged < 6 then ub.logged = ub.logged + 1; say(s2) end
end
local function unbound_ready()
    if not game_api then return false end
    if ub.paused_until and clock < ub.paused_until then return false end
    if unbound_ok ~= true then
        if clock < ub.resolve_next then return false end
        local okr, h = pcall(function() return vise.native.resolve and vise.native.resolve("PAD::GET_CONTROL_UNBOUND_NORMAL") end)
        unbound_ok = okr and h ~= nil
        if unbound_ok then ub_log("[FISH V160 INPUT] PAD::GET_CONTROL_UNBOUND_NORMAL resolves=true")
        else ub.resolve_next = clock + UB_PAUSE * 2; ub_log("[FISH V160 INPUT] PAD::GET_CONTROL_UNBOUND_NORMAL resolves=false (checked again in " .. tostring(UB_PAUSE * 2) .. " s)") end
    end
    return unbound_ok == true
end
-- One unbound read of action h. Returns ok, value. A failed call is counted; a success clears the count and ends a pause.
local function unbound_call(h)
    local ok, r = pcall(vise.native.call, "PAD::GET_CONTROL_UNBOUND_NORMAL", "i32,u32->f32", 0, h)
    if ok and type(r) == "number" then
        if ub.fails > 0 or ub.paused_until then
            if ub.paused_until then ub_log(string.format("[FISH V220 INPUT] unbound read restored after %d failed call(s) in total", ub.total)) end
            ub.fails = 0; ub.paused_until = nil
        end
        return true, r
    end
    ub.fails = ub.fails + 1; ub.total = ub.total + 1
    if ub.fails >= 3 then
        ub.paused_until = clock + UB_PAUSE; ub.pauses = ub.pauses + 1
        if ub.fails == 3 then ub_log("[FISH V220 INPUT] unbound read paused for " .. tostring(UB_PAUSE) .. " s after 3 failed calls in a row (it is tried again): " .. tostring(r)) end
    end
    return false, nil
end
function M.unbound_status() return { failed_total = ub.total, pauses = ub.pauses, paused = ub.paused_until ~= nil and clock < ub.paused_until, resolved = unbound_ok == true } end
local function game_read(b)
    if not game_api then return false end
    local list = M.GAME_PAD_ACTIONS[b]
    if not list then return false end
    for _, h in ipairs(list) do
        local ok, r = pcall(vise.native.call, "PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, h)
        if ok and r == true then
            if not game_seen[b] then
                game_seen[b] = true
                if cfg.diagnostics then say(string.format("[FISH V024 INPUT] game action %s hash=0x%08X held", b, h)) end
            end
            return true, "game-actions"
        end
    end
    if watched[b] and unbound_ready() then
        for _, h in ipairs(list) do
            local ok, r = unbound_call(h)
            if not ok then
                break
            elseif r > 0.5 then
                if not game_seen[b .. "u"] then
                    game_seen[b .. "u"] = true
                    if cfg.diagnostics then say(string.format("[FISH V160 INPUT] unbound action %s hash=0x%08X value=%.2f", b, h, r)) end
                end
                return true, "game-unbound"
            end
        end
    end
    -- v1.7: the on-foot actions the fishing activity may leave bound to X / Cross (the menu aliases above stay false while fishing)
    if b == "A" and watched[b] then
        local hit, source = scan_keep_actions()
        if hit then return true, source end
    end
    return false
end
function M.watch(b, on) watched[b] = on == true or nil end


-- ---------------------------------------------------------------------------------------------------------------------------
-- v1.7: the KEEP button in FISHING.
-- Finding (vise.log 20261214-134138): the pad read that works in the SELL FISH panel (action input_game_menu_accept = 0x43DBF61F, the third
-- alias of "A") is a MENU action. While fishing, the game does not bind the physical X/Cross button to it, so every read of the three menu aliases
-- stays false and a hold of X never started (raw_A=false for the whole catch). The names below are the on-foot actions VISE itself documents for
-- build 1.0.2.1 (scripts/lib/ui_kit_game.luau BLOCK list and plugins/vise-menu trainer.cpp); every hash is the game's JOAAT of the lower-case
-- name (checked offline). Which of them the fishing activity leaves bound to X/Cross is NOT documented, so the script reads all of them while a
-- catch can be kept, and the INPUT LAB (developer menu) logs which ones react to which physical button.
M.KEEP_ACTIONS = {
    -- v1.8: ONE action, measured. The v0.35.2 INPUT LAB (vise.log 20261214-152012, PS5 pad) showed that while the FISH CAUGHT card is up and X is held the only
    -- action that moves is 0xF63A17F9 (pressed and unbound 1.00, no keyboard key held). The ten guessed candidates of v1.7 are gone: JUMP, SPRINT, CONTEXT,
    -- ENTER, RELOAD, COVER, DUCK, TALK and the two "interact" hashes did not react during the card, so reading them could only add false keeps.
    { "KEEP_F63A17F9", 0xF63A17F9 },
}
-- While that action is down, none of these may be down too. Triggers and the throw-back / menu-cancel buttons were seen (LAB, same log) on other actions; if a press ever
-- raises one of these together with 0xF63A17F9 the read is rejected and the reason logged. L1 / R1 / Circle use the same hashes the hold already treats as B / LB / RB.
M.KEEP_EXCLUDE = {
    { "AIM", 0xF84FA74F }, { "ATTACK", 0x07CE1E61 }, { "ACTION_F8982F00", 0xF8982F00 },
    { "GAME_MENU_CANCEL", 0x308588E6 }, { "B_ALIAS_22A3B800", 0x22A3B800 }, { "FRONTEND_CANCEL", 0x156F7119 },
    { "LB", 0xCBD5B26E }, { "LB_ALIAS_E624C062", 0xE624C062 }, { "LB_ALIAS_E885EF16", 0xE885EF16 },
    { "RB", 0x110AD1D2 }, { "RB_ALIAS_91E9231C", 0x91E9231C }, { "RB_ALIAS_17BEC168", 0x17BEC168 },
}
local function has(hay, needle) return string.find(string.lower(hay), needle, 1, true) ~= nil end

-- What the pad is, from VISE's pad_type and name. "virtual" pads (vise-mnk / VODKA keyboard mirror) never count as a real device.
local function classify(raw, name)
    if has(name, "virtual") then return "unknown", true end
    if raw == "dualsense" or raw == "dualshock" or raw == "xbox" then return raw, false end
    if has(name, "dualsense") or has(name, "dualshock") or has(name, "ps5") or has(name, "ps4") or has(name, "playstation")
        or has(name, "wireless controller") then
        return "dualsense", false
    end
    if has(name, "xbox") or has(name, "xinput") then return "xbox", false end
    return raw, false
end

local key_prev, key_edge_at = {}, -100
local sample, key_sample = 0, -100
local key_edges = {}
local physical_edge_tick, pad_edge_tick = false, false
local sources = {}
M.raw_now = {}
M.raw_source = sources
local evidence = false -- a genuine key or pad press has been seen (until then the start device applies)
local latch, pending, edge_now = {}, {}, {}
local last_seen = {}
local kb_edge_tick = false
-- v1.5: a key press is only a CLAIM for the keyboard until the next sample confirms that no pad press started beside it.
-- VODKA mirrors pad buttons onto keys, and the mirrored key edge can land one sample BEFORE the pad action (log e1143871: mode flipped to
-- "keyboard" between PS5 presses and the following A press was then rejected as an echo). A claim that has a pad press within one sample of it
-- is ambiguous and leaves the current device unchanged.
local kb_claim = nil
local pad_raw_sample = -100
local scan_ok = vise ~= nil and vise.input ~= nil and type(vise.input.is_down) == "function"

-- Real time. The tick's dt is what the host reports; vise.perf.now_ms() (documented: monotonic milliseconds since the runtime started) is
-- the independent clock. Hold timers and timeouts use the larger-trust value: the measured time between two polls, clamped to 0..0.25 s.
local last_ms = nil
M.real_dt, M.given_dt, M.clock_note, M.gap = nil, nil, nil, nil
local function perf_ms()
    if vise ~= nil and type(vise.perf) == "table" and type(vise.perf.now_ms) == "function" then
        local ok, v = pcall(vise.perf.now_ms)
        if ok and type(v) == "number" then return v end
    end
    return nil
end
function M.now_ms() return perf_ms() end

-- KEEP candidates, read once per poll while the script says a catch can be kept (M.watch("A", true)).
local keep_scan = { sample = -1, hit = nil, active = {}, held_keys = {}, last = "" }
M.keep_info = keep_scan
scan_keep_actions = function()
    if keep_scan.sample == sample then return keep_scan.hit, keep_scan.source end
    keep_scan.sample = sample
    local active, held = {}, {}
    for k, v in pairs(key_prev) do
        if v and not MOUSE[k] then held[#held + 1] = k end
    end
    table.sort(held)
    if game_api then
        local use_unbound = unbound_ready()
        for _, a in ipairs(M.KEEP_ACTIONS) do
            local okp, pr = pcall(vise.native.call, "PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, a[2])
            local u = 0
            if use_unbound then
                local oku, un = unbound_call(a[2])
                if oku then u = un else use_unbound = false end
            end
            if (okp and pr == true) or u > 0.5 then active[#active + 1] = { name = a[1], hash = a[2], pressed = okp and pr == true, unbound = u } end
        end
    end
    -- exclusions: read only when the candidate itself is active (keeps the idle cost at one pair of reads)
    local excluded = nil
    if game_api and #active > 0 then
        for _, e in ipairs(M.KEEP_EXCLUDE) do
            local okp, pr = pcall(vise.native.call, "PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, e[2])
            local u = 0
            if unbound_ready() then
                local oku, un = unbound_call(e[2])
                if oku then u = un end
            end
            if (okp and pr == true) or u > 0.5 then excluded = e[1]; break end
        end
        if excluded then active = {} end
    end
    keep_scan.active, keep_scan.held_keys = active, held
    local hit, source, why = false, nil, nil
    -- The game binds keyboard keys to the same on-foot actions the pad uses (SHIFT = sprint, E = context, SPACE = jump ...), so a candidate that fires while a keyboard
    -- key is held is the keyboard, not the pad: it is rejected. SHIFT alone is the exception (see AMBIGUOUS_KEYS): a Cross press was seen together with it.
    local hard = {}
    for _, k in ipairs(held) do if not AMBIGUOUS_KEYS[k] then hard[#hard + 1] = k end end
    if #active > 0 then
        if #hard > 0 then why = "keyboard key held: " .. table.concat(hard, ",")
        else hit, source = true, "game-keep:" .. active[1].name; why = nil end
    else why = why or (excluded and ("0xF63A17F9 rejected: " .. excluded .. " is also down") or "no candidate action active") end
    keep_scan.hit, keep_scan.source, keep_scan.why = hit, source, why
    if cfg.diagnostics then
        local parts = {}
        for _, a in ipairs(active) do parts[#parts + 1] = string.format("%s=0x%08X(p=%s u=%.2f)", a.name, a.hash, tostring(a.pressed), a.unbound) end
        local line = string.format("accepted=%s | actions=%s | keys=%s | rejected=%s", tostring(hit), #parts > 0 and table.concat(parts, " ") or "-", #held > 0 and table.concat(held, ",") or "-", why or "-")
        if line ~= keep_scan.last then keep_scan.last = line; say("KEEPDBG | " .. line) end
    end
    return hit, source
end

-- Which device the glyphs show before any genuine press: "AUTO" (keyboard, or pad when a glyph family was forced), "KEYBOARD", "CONTROLLER".
local function start_mode()
    local s = cfg.start
    if s == "CONTROLLER" or s == "PAD" then return "pad" end
    if s == "KEYBOARD" then return "keyboard" end
    if S.connected and not S.virtual then return "pad" end
    if cfg.style ~= "AUTO" then return "pad" end
    return "keyboard"
end

-- New key presses this tick (edges only). No natives: one is_down per listed key, in one protected call.
local function scan_keys()
    kb_edge_tick = false; key_edges = {}
    if not scan_ok then return false end
    local any = false
    local ok = pcall(function()
        local is_down = vise.input.is_down
        for _, k in ipairs(M.KEYBOARD_KEYS) do
            local v = is_down(k) == true
            if v and not key_prev[k] then
                key_edges[#key_edges+1] = k
                if not AMBIGUOUS_KEYS[k] then
                    any = true
                    if not MOUSE[k] then kb_edge_tick = true end
                end
            end
            key_prev[k] = v
        end
    end)
    return ok and any
end

-- Settles a pending keyboard claim one sample after it was made. A pad press that began within one sample of it (either side) makes it ambiguous.
function M.resolve_claim()
    if kb_claim and sample > kb_claim then
        local c = kb_claim; kb_claim = nil
        if pad_raw_sample >= c - 1 and pad_raw_sample <= c + 1 then
            if cfg.diagnostics then say("INPUT346 key claim ignored: a pad press began beside it | mode=" .. mode) end
        elseif not physical_edge_tick and not pad_edge_tick then
            mode = "keyboard"; evidence = true
        end
    end
end

-- Reads keys and pad once. Call at the start of every tick, dt = the tick's dt. Returns changed, backend, name.
-- Outputs: M.pad_now[b] (a held press that started as a genuine pad press) and M.pad_edge[b] (a genuine new pad press this tick).
-- Only ambiguous game-action presses near a keyboard edge are rejected by default. Direct pad reads are never filtered by keyboard activity.
function M.poll(dt)
    local step = tonumber(dt) or 1 / 60
    if step < 0 or step > 0.25 then step = 1 / 60 end
    -- v1.7: the measured time between two polls (vise.perf.now_ms) replaces the host's dt when it is available and sane
    M.given_dt = step
    local ms = perf_ms()
    if ms then
        if last_ms then
            local d = (ms - last_ms) / 1000
            M.gap = d -- raw measured gap, kept even when it is too long to count as one step (a stall)
            if d >= 0 and d <= 0.25 then M.real_dt = d; step = d else M.real_dt = nil end
        end
        last_ms = ms
    else M.real_dt = nil; M.gap = nil end
    clock = clock + step; sample = sample + 1
    physical_edge_tick = false; pad_edge_tick = false
    local raw = info("pad_type", "none")
    if type(raw) ~= "string" then raw = "none" end
    raw = string.lower(raw)
    local connected = direct_api and info("pad_connected", raw ~= "none") == true
    local name = connected and tostring(info("pad_name", "")) or ""
    local backend = connected and tostring(info("pad_backend", "unknown")) or "none"
    local virtual = false
    if not connected then raw = "none"
    else
        if raw == "none" then raw = "generic" end
        raw, virtual = classify(raw, name)
    end
    local fallback = (not connected or virtual) and game_api
    if fallback then
        raw = "unknown"; backend = "game-actions"
        if virtual then name = name .. " (virtual; keyboard echo ignored for family)" else name = "physical family unavailable" end
    end
    local identity = raw .. "|" .. backend .. "|" .. name
    local changed = identity ~= S.identity or connected ~= S.connected
    S.connected, S.fallback, S.raw, S.backend, S.name, S.virtual, S.identity = connected, fallback, raw, backend, name, virtual, identity

    if scan_keys() then key_edge_at = clock; key_sample = sample end
    if kb_edge_tick and not kb_claim then kb_claim = sample end

    for _, b in ipairs(TRACKED) do
        -- A raw physical read is authoritative; do not discard it due to unrelated key activity.
        -- Some runners report no pad identity but still expose a raw read. Known virtual pads are excluded.
        local physical = not virtual and direct_api and direct_read(b)
        local v, source = false, "none"
        if connected and not virtual then v, source = physical, "direct"
        elseif physical then v, source = true, "direct"
        elseif fallback then
            local gv, gsrc = game_read(b)
            v, source = gv == true, gv and gsrc or "game-actions"
        end
        local edge = false
        if v then last_seen[b] = clock end
        local was = pad_prev[b] == true
        if v and not was then pad_raw_sample = sample end
        if changed then
            pending[b] = nil; latch[b] = false
        else
            if pending[b] then
                local began = pending[b]; pending[b] = nil
                -- Only neighbouring samples are ambiguous, not all presses in the previous 250 ms.
                local echo = key_sample >= began - 1
                -- v1.6: a press that was a rising edge and has no key echo is genuine even when it was only one sample long (the game's accept action
                -- is a pulse, not a held state, which the v1.5 "still held next sample" rule rejected: INPUT325 A fallback rejected | raw=false | echo=false).
                -- Only the held-state sources keep the stricter rule for the other buttons.
                local pulse_ok = (b == "A" or b == "B") and not echo
                if (v or pulse_ok) and (not echo or cfg.fallback_priority or source == "direct") then
                    latch[b] = v == true; edge = true
                elseif cfg.diagnostics and b == "A" then
                    say("INPUT325 A fallback rejected | raw="..tostring(v).." | echo="..tostring(echo).." | keys="..table.concat(key_edges,","))
                end
            end
            if v and not was then
                if source == "direct" then latch[b] = true; edge = true
                else pending[b] = sample end
            end
            if not v then latch[b] = false end
        end
        if cfg.diagnostics and (v ~= was) and (b == "A" or b == "B" or string.sub(b,1,5)=="DPAD_") then
            say("INPUT325 raw "..b.."="..tostring(v).." | source="..source.." | keys="..table.concat(key_edges,",").." | mode="..mode)
        end
        sources[b] = source; M.raw_now[b] = v
        pad_prev[b] = v
        edge_now[b] = edge
        M.pad_now[b] = latch[b] == true or (edge and not v) -- a one-sample pulse reads as pressed for that sample
        if edge then last_seen[b] = clock end
        M.pad_edge[b] = edge
        if edge then
            pad_edge_tick = true
            if source == "direct" then physical_edge_tick = true end
        end
    end
    if pad_edge_tick then mode = "pad"; evidence = true end
    M.resolve_claim()
    if not evidence then mode = start_mode() end
    if not S.connected and not S.fallback and not physical_edge_tick then mode = "keyboard" end
    M.changed_now = changed
    return changed, backend, name
end


-- ---------------------------------------------------------------------------------------------------------------------------
-- v1.9: the INVENTORY SHORTCUT chord (R1 / RB held + a new D-pad Left press). The v1.0.0 test was `pad_now.RB and pad_edge.DPAD_LEFT` in the same tick, which
-- needs three things at once: (1) R1 read as a latched game-action press on foot, (2) the D-pad Left edge confirmed (the fallback needs two samples)
-- in the SAME sample R1 is latched, (3) nothing else. vise.log 20261216 (PS5 pad, game-action fallback): D-pad Left read true/false twice, R1 had been seen
-- once earlier, and no shortcut fired. This function keeps the same meaning but is tolerant:
--   * R1 counts as held when the filtered latch is true, or the raw game-action read was true within 0.12 s, or the control's UNBOUND value (the same
--     PAD::GET_CONTROL_UNBOUND_NORMAL read the KEEP hold uses) is above 0.5. Read-only: nothing is enabled, disabled or changed.
--   * the D-pad Left press is the filtered pad edge (as before) or a raw rising edge of the action / unbound value (so a one-sample pulse counts) that
--     no keyboard or mouse edge accompanied (the SAME one-sample-either-side rule as the normal pad pipeline: keyboard echo is never a chord).
--   * the two may arrive in either order within CHORD_WINDOW (0.15 s); a D-pad Left that was pressed long before R1 never fires.
-- Returns fired, how (a short text for the log). One call per tick, after M.poll.
local CHORD_WINDOW = 0.12
-- v2.4: real PS5 probe (vise 20261216-213943): menu RB aliases rose 5/5 on R1 alone
-- but were low for the entire combined phase. ONFOOT cover 0xDE794E3E rose
-- 5/5 on R1 alone, never on isolated Left or L1, and was high for 74% of
-- the combined phase. This is *only* a shortcut modifier fallback. Never
-- add it to GAME_PAD_ACTIONS (would change navigation, detection and other controls).
M.CHORD_R1_COVER = 0xDE794E3E
-- v2.3: the chord's DECISION is exactly v2.2's (same R1 reads, same D-pad Left reads, same 0.12 s window, same echo rule). This version only COUNTS and EXPLAINS:
--   * every reason a D-pad Left press was not turned into a shortcut is counted and the first ones are logged (budgeted, see note_reject);
--   * M.input_state() returns one line with what R1 and D-pad Left read through every source this module has (the filtered latch, the game-action read, the UNBOUND value,
--     VISE's own pad API) and the counters, so a log shows WHICH source failed to see R1.
-- An earlier draft of v2.3 also ignored stuck reads, rearmed on stalls and counted an R1 that was lifted early; those speculative changes were removed again.
local chord_st = { key_prev = false, pend = nil, press_t = nil, press_how = "", diag_n = 0, edge_sample = nil,
    fires = 0, presses = 0, rej = { window = 0, echo = 0 }, rej_logged = 0, rej_last = -100,
    mod_level = false, key_level = false, mod_how = "-", mod_unb = 0, key_unb = 0, mod_ga = false, key_ga = false, mod_ever = 0,
    cover_prev = false, cover_pending = nil, cover_latch = false, cover_raw = false, cover_unb = 0, cover_uses = 0 }
M.CHORD_REJECT_LOG_MAX = 16        -- lines per session (the counters keep counting)
M.CHORD_REJECT_LOG_EVERY = 2.0     -- seconds between two lines
local function note_reject(kind, text)
    local st = chord_st
    st.rej[kind] = (st.rej[kind] or 0) + 1
    if st.rej_logged < M.CHORD_REJECT_LOG_MAX and (clock - st.rej_last) >= M.CHORD_REJECT_LOG_EVERY then
        st.rej_logged = st.rej_logged + 1; st.rej_last = clock
        say("[FISH V240 INPUT] shortcut press not used (" .. kind .. "): " .. text)
    end
end
-- One line: what each source says right now and the counters. For the script to log when the panel toggles and when a press is refused.
function M.input_state()
    local st, u = chord_st, M.unbound_status()
    local okp, pr1 = pcall(function() return vise.input.pad_is_down("R1") == true end)
    return string.format("R1: game-action=%s latched=%s unbound=%.2f | cover raw=%s unbound=%.2f accepted=%s cover fires=%d | pad API R1=%s | seen as held %d times, last via %s | D-pad Left: game-action=%s unbound=%.2f | fires=%d presses=%d | not used: window=%d echo=%d | unbound: resolved=%s paused=%s failed=%d | pad connected=%s fallback=%s direct api=%s",
        tostring(st.mod_ga), tostring(M.pad_now.RB == true), st.mod_unb, tostring(st.cover_raw), st.cover_unb, tostring(st.cover_latch), st.cover_uses, okp and tostring(pr1) or "n/a", st.mod_ever, st.mod_how, tostring(st.key_ga), st.key_unb, st.fires, st.presses,
        st.rej.window, st.rej.echo, tostring(u.resolved), tostring(u.paused), u.failed_total, tostring(S.connected), tostring(S.fallback), tostring(direct_api))
end
function M.chord_stats() local st = chord_st; return { fires = st.fires, presses = st.presses, rej = st.rej, r1_seen = st.mod_ever } end
local function unbound_value(b)
    if not unbound_ready() then return 0 end
    local list = M.GAME_PAD_ACTIONS[b]
    if not list then return 0 end
    local best = 0
    for _, h in ipairs(list) do
        local ok, r = unbound_call(h)
        if not ok then return best
        elseif r > best then best = r end
    end
    return best
end
-- The cover action is shared with keyboard gameplay. Accept a fresh held
-- level only after the same neighbouring-sample keyboard echo check used
-- for pad reads. Q is the usual keyboard cover binding; don't accept a
-- cover-only rise while that key is held. A real direct pad or already
-- accepted RB latch is independent evidence. A released cover level
-- always clears the latch, including after a context change.
local function cover_modifier(st, mod)
    if M.changed_now or not S.fallback or mod ~= "RB" then
        st.cover_prev = false; st.cover_pending = nil; st.cover_latch = false
        st.cover_raw = false; st.cover_unb = 0
    end
    if not S.fallback or mod ~= "RB" then return false end
    local h = M.CHORD_R1_COVER
    local ok, pressed = pcall(vise.native.call, "PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, h)
    local u = 0
    if unbound_ready() then
        local good, value = unbound_call(h)
        if good then u = value end
    end
    local raw = (ok and pressed == true) or u > 0.5
    st.cover_raw = raw; st.cover_unb = u
    if not raw then
        st.cover_latch = false; st.cover_pending = nil
    elseif M.pad_now[mod] == true then
        st.cover_latch = true; st.cover_pending = nil
    elseif key_prev.Q == true then
        st.cover_latch = false; st.cover_pending = nil
    elseif st.cover_pending then
        local began = st.cover_pending; st.cover_pending = nil
        st.cover_latch = key_sample < began - 1
    elseif not st.cover_prev then
        st.cover_pending = sample
    end
    st.cover_prev = raw
    return st.cover_latch
end
function M.chord_update(mod, key)
    local st = chord_st
    if M.changed_now then st.pend = nil; st.press_t = nil; st.key_prev = false; st.edge_sample = nil end
    -- the modifier, read WITHOUT the unbound value first: the latched press or the raw game-action read
    local mod_how = nil
    st.mod_ga = M.raw_now[mod] == true; st.key_ga = M.raw_now[key] == true; st.mod_unb = 0; st.key_unb = 0
    if M.pad_now[mod] then mod_how = "latched" elseif M.raw_now[mod] then mod_how = "game-action"
    elseif S.fallback then
        st.mod_unb = unbound_value(mod)
        -- v2.1 (free roam): the game-action read of the menu aliases is false on foot, so R1 was never seen as held and the D-pad Left press below was never even looked at
        -- (it was only read while R1 was held). The modifier's UNBOUND value (the raw control value, the same documented native the KEEP hold uses) is now read every tick
        -- while the physical pad is unreadable. Same aliases, same native, read-only; nothing new is guessed.
        if st.mod_unb > 0.5 then mod_how = "unbound" end
    end
    -- Read cover even while a menu RB alias is true so the held level
    -- survives the measured transition when the D-pad is pressed.
    local cover = cover_modifier(st, mod)
    if not mod_how and cover then mod_how = "on-foot cover" end
    -- the key press: the filtered pad edge, or a raw rising edge (a one-sample pulse) that no keyboard / mouse edge accompanied.
    -- While the modifier is held its unbound value is also read for the key (a game that disables the D-pad actions while R1 is held still reports it there).
    local how = nil
    if M.pad_edge[key] then how = "pad edge"; st.edge_sample = sample end
    local raw = M.raw_now[key] == true
    -- v2.1: in the game-action fallback the key's unbound value is read every tick too (not only while R1 is held), so a D-pad Left that was already held before R1 is never mistaken for a new press
    if not raw and (mod_how or S.fallback) then st.key_unb = unbound_value(key); raw = st.key_unb > 0.5 end
    st.mod_level = mod_how ~= nil; st.key_level = raw; st.mod_how = mod_how or st.mod_how
    if mod_how then st.mod_ever = st.mod_ever + 1 end
    if raw and not st.key_prev then st.pend = sample end
    st.key_prev = raw
    if st.pend and sample > st.pend then
        local began = st.pend; st.pend = nil
        local same_press = st.edge_sample ~= nil and math.abs(began - st.edge_sample) <= 2
        if key_sample < began - 1 and not same_press then how = how or "raw pulse"
        elseif not same_press then note_reject("echo", string.format("%s rose at sample %d, a keyboard edge was at sample %d (counted as the keyboard's echo)", key, began, key_sample)) end
    end
    if how then st.press_t = clock; st.press_how = how; st.presses = st.presses + 1 end
    if not st.press_t then return false end
    -- the modifier must be held NOW (the old rule); only while a press is waiting is its unbound value read as well (a pad the module can read directly)
    if not mod_how and unbound_value(mod) > 0.5 then mod_how = "unbound" end
    if mod_how and (clock - st.press_t) <= CHORD_WINDOW then
        st.press_t = nil; st.fires = st.fires + 1
        if mod_how == "on-foot cover" then st.cover_uses = st.cover_uses + 1 end
        return true, string.format("%s | %s held via %s", st.press_how, mod, mod_how)
    elseif (clock - st.press_t) > CHORD_WINDOW then
        note_reject("window", string.format("%s press (%s) but %s was not read as held within %.2f s | game-action=%s latched=%s unbound=%.2f | pad API %s=%s", key, st.press_how, mod,
            CHORD_WINDOW, tostring(M.raw_now[mod] == true), tostring(M.pad_now[mod] == true), unbound_value(mod), "R1", tostring((function() local ok, v = pcall(vise.input.pad_is_down, "R1") return ok and v == true end)())))
        if cfg.diagnostics and st.diag_n < 12 then
            st.diag_n = st.diag_n + 1
            say(string.format("CHORD | %s press (%s) but %s was not read as held within %.2f s | raw=%s latched=%s unbound=%.2f", key, st.press_how, mod,
                CHORD_WINDOW, tostring(M.raw_now[mod] == true), tostring(M.pad_now[mod] == true), unbound_value(mod)))
        end
        st.press_t = nil
    end
    return false
end

-- Held-state scan of the listed keys. DIAGNOSTIC ONLY: held keys never decide the device (VODKA can hold keys that are not the player's).
-- ---------------------------------------------------------------------------------------------------------------------------
-- True while button b was read as pressed now or within `grace` seconds (a held button read by a source that drops a sample now and then).
function M.held_recent(b, grace)
    local t = last_seen[b]
    return t ~= nil and (clock - t) <= (tonumber(grace) or 0.12)
end

function M.keys_down()
    if not scan_ok then return false end
    for _, k in ipairs(M.KEYBOARD_KEYS) do
        local ok, v = pcall(vise.input.is_down, k)
        if ok and v == true then return true end
    end
    return false
end

-- Decides keyboard or pad for this tick from genuine presses. keyboard_hint: the script saw a keyboard-only press this tick (an edge,
-- not a held key); pad_hint: it saw a pad-only gesture (e.g. a chord). Returns "keyboard" | "pad".
function M.update(dt, keyboard_hint, pad_hint, changed)
    if physical_edge_tick or pad_hint or pad_edge_tick then mode = "pad"; evidence = true
    elseif keyboard_hint then
        if not kb_claim then kb_claim = sample end
        key_edge_at = clock; key_sample = sample
    elseif changed and S.connected and not S.virtual then mode = "pad"; evidence = true end
    if not evidence then mode = start_mode() end
    if not S.connected and not S.fallback and not physical_edge_tick then mode = "keyboard" end
    return mode
end

-- Legacy recent-key reporting window; not the actual tick-local echo filter.
function M.echo_window() return math.max(0, key_edge_at + ECHO_AFTER - clock) end
function M.keyboard_grace() return M.echo_window() end
-- Forces the device the glyphs show (a script that knows better, e.g. a menu opened with a known device).
function M.force_mode(m) if m == "pad" or m == "keyboard" then mode = m; evidence = true end end
function M.seen_input() return evidence end

function M.mode() return mode end
function M.connected() return S.connected and not S.virtual end
function M.fallback() return S.fallback end
function M.raw_type() return S.raw end
function M.direct_api() return direct_api end
function M.game_api() return game_api end

-- Which glyph family a pad shows: "playstation" or "xbox".
function M.family()
    if cfg.style == "PLAYSTATION" then return "playstation" end
    if cfg.style == "XBOX" then return "xbox" end
    local r = S.raw
    if r == "dualsense" or r == "dualshock" then return "playstation" end
    if r == "xbox" or r == "nintendo" or r == "generic" then return "xbox" end
    return string.lower(cfg.unidentified)
end
function M.is_playstation() return M.family() == "playstation" end

-- Why the family was chosen (for logs): override | detected | unidentified default
function M.family_source()
    if cfg.style ~= "AUTO" then return "override " .. cfg.style end
    local r = S.raw
    if r == "dualsense" or r == "dualshock" or r == "xbox" or r == "nintendo" or r == "generic" then return "detected " .. r end
    return "unidentified default " .. cfg.unidentified
end

function M.status()
    return { connected = M.connected(), fallback = S.fallback, raw = S.raw, backend = S.backend, name = S.name, virtual = S.virtual,
        style = cfg.style, family = M.family(), source = M.family_source(), mode = mode }
end

-- One log line per change (identity or glyph family).
function M.report()
    local r = string.format("Controller: %s | backend=%s | name=%s | glyphs=%s (%s) | native icons=%s", S.raw, S.backend, S.name,
        M.family(), M.family_source(), tostring(M.native_icons()))
    if r ~= report_last then report_last = r; return r end
    return nil
end

-- ---------------------------------------------------------------------------------------------------------------------------
-- Names and actions
local PS_NAME = { A = "CROSS", B = "CIRCLE", X = "SQUARE", Y = "TRIANGLE", LB = "L1", RB = "R1", LT = "L2", RT = "R2", LS = "L3", RS = "R3" }
local XBOX_NAME = { A = "A", B = "B", X = "X", Y = "Y", LB = "LB", RB = "RB", LT = "LT", RT = "RT", LS = "LS", RS = "RS" }
local DPAD_NAME = { DPAD_UP = "D-PAD UP", DPAD_DOWN = "D-PAD DOWN", DPAD_LEFT = "D-PAD LEFT", DPAD_RIGHT = "D-PAD RIGHT",
    DPAD = "D-PAD", DPAD_UD = "D-PAD", DPAD_LR = "D-PAD", VIEW = "VIEW", MENU = "MENU" }

-- Text for a pad button on the current family ("Y" -> TRIANGLE / Y).
function M.pad_name(button)
    local t = M.is_playstation() and PS_NAME or XBOX_NAME
    return t[button] or DPAD_NAME[button] or tostring(button)
end

local actions = {}
function M.define(name, spec) actions[name] = spec end
function M.action(name) return actions[name] end

-- Text name of an action for the device in use (key label on keyboard).
function M.action_name(name, device)
    local a = actions[name]
    if not a then return tostring(name) end
    if (device or mode) == "pad" then return M.pad_name(a.pad) end
    return a.key or tostring(name)
end

-- ---------------------------------------------------------------------------------------------------------------------------
-- Drawing
local INK = { 28, 28, 33, 1 } -- the ink of the game's button hints (ui_kit_draw BUTTON_INK)
local DISC = { 249, 249, 249, 1 } -- the pale disc of the game's hints

local ICON = {
    A = "btn_a", B = "btn_b", X = "btn_x", Y = "btn_y", LB = "btn_lb", RB = "btn_rb", LT = "btn_lt", RT = "btn_rt",
    LS = "btn_ls", RS = "btn_rs", L3 = "btn_l3", R3 = "btn_r3", VIEW = "btn_view", MENU = "btn_menu",
    DPAD = "btn_dpad", DPAD_UP = "btn_dpad_up", DPAD_DOWN = "btn_dpad_down", DPAD_LEFT = "btn_dpad_left", DPAD_RIGHT = "btn_dpad_right",
    DPAD_UD = "btn_dpad_ud", DPAD_LR = "btn_dpad_lr",
}
local PS_FACE = { A = "cross", B = "circle", X = "square", Y = "triangle" }
local PS_PILL = { LB = "L1", RB = "R1", LT = "L2", RT = "R2" }
local PILL_BASE = { LB = "btn_lb", RB = "btn_rb", LT = "btn_lt", RT = "btn_rt" }

-- True when VISE's game atlas supplies the game's own icons (false: kit stand-ins are drawn).
function M.native_icons()
    if not D or type(D.icon_size) ~= "function" then return false end
    local ok, w = pcall(D.icon_size, "btn_a")
    return ok and w ~= nil
end

local function button_size(name, h)
    if D and type(D.button_size) == "function" then
        local ok, w, hh = pcall(D.button_size, name, h)
        if ok and type(w) == "number" and type(hh) == "number" then return w, hh end
    end
    if name == "btn_lb" or name == "btn_rb" or name == "btn_lt" or name == "btn_rt" then return h, h * 0.6 end
    return h, h
end

-- The symbol of a PlayStation face button, centred at cx, cy inside a box of half-size r. col: ink; bg: the colour behind (for outlines).
-- NOTHING here is a turned line. The game's sprite call turns a piece in normalised screen units (width / 1920-ish, height / 1080), so a
-- slanted line is sheared by the screen's aspect ratio: v1.0's Triangle came out badly distorted. The symbols use only upright pieces
-- (discs, rings, rounded squares) and the kit's own triangle shape turned by exactly 180 degrees, which no aspect ratio can distort.
local cross_dots = {} -- r (in quarter units) -> { {dx, dy}, ... }: the cross is a chain of round dots along both diagonals
local function cross_points(r)
    local key = math.floor(r * 4 + 0.5)
    local pts = cross_dots[key]
    if pts then return pts end
    pts = {}
    local k = r * 0.78
    local t = math.max(1, r * 0.28)
    local n = math.max(2, math.ceil(k * 2 / (t * 0.65))) -- steps along one diagonal (dots overlap by about a third)
    for i = 0, n do
        local f = -k + (2 * k) * i / n
        pts[#pts + 1] = { f, f }
        pts[#pts + 1] = { f, -f }
    end
    cross_dots[key] = pts
    return pts
end

-- Hollow triangle with the same stroke width on all three sides, from two upright kit triangles (ink, then the disc colour inside).
local function ps_triangle(cx, cy, r, col, bg)
    local t = math.max(1, r * 0.28)
    local wt, ht = r * 2.0, r * 1.74 -- base and height of the outer triangle (near equilateral)
    local top = cy - ht * 0.52
    local base = top + ht
    -- inner triangle: the outer one scaled about its incentre so the stroke is t on every side
    local leg = math.sqrt((wt / 2) ^ 2 + ht ^ 2)
    local rho = (wt * ht / 2) / ((wt + 2 * leg) / 2)
    local k = math.max(0.15, (rho - t) / rho)
    local iy = base - rho
    local wi, hi = wt * k, ht * k
    local ibase = iy + (base - iy) * k
    -- tri_down fills x 0..32 and y 6..26 of its 32 box with the apex down; turned 180 degrees the apex is up and the box stays centred.
    local function tri(w, h, mx, my, c)
        local bh = h * 32 / 20
        D.shape("tri_down", mx - w / 2, my - bh / 2, w, bh, c, 180)
    end
    tri(wt, ht, cx, top + ht / 2, col)
    tri(wi, hi, cx, ibase - hi / 2, bg)
end

local function ps_symbol(sym, cx, cy, r, col, bg)
    local t = math.max(1, r * 0.28)
    if sym == "cross" then
        for _, p in ipairs(cross_points(r)) do
            D.shape("circle", cx + p[1] - t / 2, cy + p[2] - t / 2, t, t, col)
        end
    elseif sym == "circle" then
        local k = r * 0.95
        D.shape("circle", cx - k, cy - k, k * 2, k * 2, col)
        D.shape("circle", cx - k + t, cy - k + t, (k - t) * 2, (k - t) * 2, bg)
    elseif sym == "square" then
        local k = r * 0.86
        D.round_rect(cx - k, cy - k, k * 2, k * 2, t * 0.7, col)
        D.round_rect(cx - k + t, cy - k + t, (k - t) * 2, (k - t) * 2, t * 0.2, bg)
    elseif sym == "triangle" then
        ps_triangle(cx, cy, r, col, bg)
    end
end

local function ps_disc(sym, x, y, w, h)
    local ring = h / 15 -- the game's dark ring: 2 px round a 26 px disc
    D.shape("circle", x, y, w, h, INK)
    D.shape("circle", x + ring, y + ring, w - ring * 2, h - ring * 2, DISC)
    ps_symbol(sym, x + w / 2, y + h / 2, h * 0.27, INK, DISC)
end

local function pill(label, x, y, w, h)
    local ring = h / 15
    D.round_rect(x, y, w, h, h * 0.3, INK)
    D.round_rect(x + ring, y + ring, w - ring * 2, h - ring * 2, h * 0.25, DISC)
    D.text(label, x + w / 2, y + h * 0.16, { size = h * 0.72, face = "heavy", color = INK, align = "center" })
end

-- Text widths are cached per (label, height); measuring every frame would cost FPS. The cache resets when the font source changes.
local width_cache, width_src, width_n = {}, nil, 0
local function key_width(label, h)
    local src = nil
    if D and type(D.font_source) == "function" then
        local ok, v = pcall(D.font_source); if ok then src = v end
    end
    if src ~= width_src then width_cache = {}; width_src = src; width_n = 0 end
    local row = width_cache[label]
    local w = row and row[h]
    if w then return w end
    w = h
    if D and type(D.measure) == "function" then
        local font_size = D.cap_size and D.cap_size(h * 0.44, "heavy") or h * 0.46
        local ok, tw = pcall(D.measure, label, font_size, "heavy")
        if ok and type(tw) == "number" then w = math.max(h, tw / 0.90 + h * 0.55 + 2) end
    end
    if width_n < 256 then
        if not row then row = {}; width_cache[label] = row end
        row[h] = w; width_n = width_n + 1
    end
    return w
end

-- Optional artwork (1.4): the same shapes rendered once, so a key is 3 sprites instead of 14 and a PlayStation face button 1 instead of 4-22.
-- A script gives the picture with set_keycap_art(pic, uv) (uv.left / mid / right for keys, optional uv.faces = { cross, circle, square, triangle })
-- and switches it on around the footers that are short of drawing budget with use_keycap_art(true). Off, or without a picture, glyphs are drawn as before.
local keycap_art, keycap_on = nil, false
function M.set_keycap_art(pic, uv)
    if pic and type(uv) == "table" and uv.left and uv.mid and uv.right then keycap_art = { pic = pic, uv = uv } else keycap_art = nil end
end
function M.use_keycap_art(on) keycap_on = (on == true) end

local function keycap(label, x, y, w, h)
    local ring = h / 15
    if keycap_on and keycap_art and D.image and w >= h then
        local cw = h * 0.5
        local a, uv = keycap_art.pic, keycap_art.uv
        D.image(a, x + cw - 0.3, y, w - cw * 2 + 0.6, h, nil, uv.mid)
        D.image(a, x, y, cw, h, nil, uv.left)
        D.image(a, x + w - cw, y, cw, h, nil, uv.right)
    else
        D.round_rect(x, y, w, h, h * 0.22, INK)
        D.round_rect(x + ring, y + ring, w - ring * 2, h - ring * 2, h * 0.18, DISC)
    end
    local size = h * 0.46
    if D.cap_size then size = D.cap_size(h * 0.44, "heavy") end
    D.text(label, x + w / 2, y + h * 0.28, { size = size, face = "heavy", color = INK, align = "center", capline = true,
        max_width = w - ring * 2 - 2 })
end

-- Size (w, h) of a glyph. id: a pad button ("Y", "LB", "DPAD_UD"...) when device is "pad", a key label ("DEL") when "keyboard".
function M.size(id, h, device)
    device = device or mode
    if device == "pad" then
        if M.is_playstation() and PS_PILL[id] then return button_size(PILL_BASE[id], h) end
        return button_size(ICON[id] or "btn_a", h)
    end
    return key_width(tostring(id), h), h
end

-- Draws a glyph with its top-left corner at x, y and height h. Returns its width. opts: { device = "pad"|"keyboard" }
function M.draw(id, x, y, h, opts)
    if not D then return 0 end
    local device = (opts and opts.device) or mode
    if device == "pad" then
        local fam = M.family()
        if fam == "playstation" and PS_FACE[id] then
            local fuv = keycap_on and keycap_art and keycap_art.uv.faces and keycap_art.uv.faces[PS_FACE[id]]
            if fuv and D.image then
                D.image(keycap_art.pic, x, y, h, h, nil, fuv); return h
            end
            ps_disc(PS_FACE[id], x, y, h, h); return h
        elseif fam == "playstation" and PS_PILL[id] then
            local w, ph = button_size(PILL_BASE[id], h)
            pill(PS_PILL[id], x, y + (h - ph) / 2, w, ph); return w
        end
        local name = ICON[id] or "btn_a"
        local w, ph = button_size(name, h)
        if D.icon then D.icon(name, x, y + (h - ph) / 2, w, ph) end
        return w
    end
    local label = tostring(id)
    local w = key_width(label, h)
    keycap(label, x, y, w, h)
    return w
end

-- Same, with the right edge at right_x (what hint rows want).
function M.draw_right(id, right_x, y, h, opts)
    local w = M.size(id, h, opts and opts.device)
    return M.draw(id, right_x - w, y, h, opts), w
end

function M.draw_action(name, right_x, y, h)
    local a = actions[name]
    if not a or not D then return 0 end
    if mode == "pad" then return M.draw_right(a.pad, right_x, y, h, { device = "pad" }) end
    return M.draw_right(a.key or name, right_x, y, h, { device = "keyboard" })
end

-- The glyph's face only, centred at cx, cy inside radius r, for a script's own disc (a hold-to-confirm ring, say).
-- Pad: Cross/Circle/Square/Triangle drawn, other pads' letter in heavy text. Keyboard: the key's label. bg: colour behind outlines.
function M.symbol(id, cx, cy, r, col, bg, device)
    if not D then return end
    device = device or mode
    if device == "pad" and M.is_playstation() and PS_FACE[id] then
        ps_symbol(PS_FACE[id], cx, cy, r, col, bg or DISC); return
    end
    local label = (device == "pad") and M.pad_name(id) or tostring(id)
    local size = r * 2
    if D.cap_size then size = D.cap_size(r * 2, "heavy") end
    D.text(label, cx, cy - r, { size = size, face = "heavy", align = "center", capline = true, color = col })
end

M.INK, M.DISC = INK, DISC
return M
