-- Fishing Reimagined v1.0.0 (LikesMod) | VISE build 1.0.2.1 | story mode / single player only
-- Fish inventory (hold X / H to KEEP, THROW BACK unchanged), genuine catch weights (weight-tap plugin), weight-based pricing, Kenton's SELL FISH panel and payment,
-- FISH CAUGHT / FISH SOLD cards, PlayStation / Xbox / keyboard glyphs (lib/input_glyphs.luau), and the KEEP cinematic (lib/fish_keep_scene.luau, fish_keep_site.luau,
-- fish_keep_prop.luau): a cut to a cooler camera while Jason releases the fish, then straight back to fishing with the rod still equipped.
-- Every optional setting lives in lib/fishing_business_settings.luau (documented, never required). The script's file name must never change: VISE stores the inventory by script name.
-- Version history: CHANGELOG.txt. Development tools (test inventory, animation probe, input lab, trace keys) are not part of this build; they ship in the Developer Extras.
local SETTINGS = (function()
    local d = {initial_price_mode="DEFAULT", prompt_anchor="position", kenton_radius=2.5, prompt_text="SELL FISH", pay_bucket="WALLET", card_width=350, card_top=108, card_right=40, card_seconds=4.2,
        controller_glyphs="AUTO", unidentified_controller_glyphs="PLAYSTATION", initial_input_device="AUTO",
        require_kenton=false, prompt_height=0.5, shop_x=-2009.0, shop_y=-5707.2, shop_z=2.2}
    local enum = {initial_price_mode={DEFAULT=1,MARKET=1}, prompt_anchor={position=1,entity=1}, pay_bucket={WALLET=1,BANK=1}, controller_glyphs={AUTO=1,PLAYSTATION=1,XBOX=1},
        unidentified_controller_glyphs={PLAYSTATION=1,XBOX=1}, initial_input_device={AUTO=1,KEYBOARD=1,CONTROLLER=1}}
    local range = {kenton_radius={2,5}, card_width={240,400}, card_top={0,400}, card_right={0,200}, card_seconds={2,10}, prompt_height={0,3}, shop_x={-20000,20000}, shop_y={-20000,20000}, shop_z={-500,2000}}
    local notes = {}
    -- v0.34.6: the L2 / HUD interaction is gone and proximity is permanent. A settings file written by v0.34.4 / v0.34.5 may still carry these keys
    -- (prompt_mode "auto" / "target" / "hud" / "facing" / "near", hud_option_rows): they are retired quietly and never cause an error.
    local retired = {prompt_mode=true, hud_option_rows=true}
    -- developer_mode and the developer-only settings (anim_method, carry_probe) belong to the Developer Extras build: an old settings file that still has them is ignored without a note.
    local quiet = {developer_mode=true, anim_method=true, carry_probe=true}
    local ok, user = pcall(require, "fishing_business_settings")
    if not ok or type(user) ~= "table" then
        notes[#notes+1] = "settings file not found or not readable: the built-in defaults are used"
    else
        for k, v in pairs(user) do
            local def = d[k]
            if quiet[k] then -- ignored silently
            elseif retired[k] then notes[#notes+1] = "setting '"..k.."' is retired (v0.34.6): SELL FISH always shows when you walk up to Kenton; the old value is ignored"
            elseif def == nil then notes[#notes+1] = "unknown setting '"..tostring(k).."' ignored"
            elseif type(v) ~= type(def) then notes[#notes+1] = "setting '"..k.."' must be a "..type(def).."; the default is used"
            elseif enum[k] and not enum[k][v] then notes[#notes+1] = "setting '"..k.."' has an invalid value '"..tostring(v).."'; the default is used"
            elseif range[k] and (v < range[k][1] or v > range[k][2]) then notes[#notes+1] = "setting '"..k.."' must be from "..range[k][1].." to "..range[k][2].."; the default is used"
            else d[k] = v end
        end
    end
    d.notes = notes
    return d
end)()
local Selling -- v0.33 fish_selling module (assigned near the end of the script); declared here because the panel drawing above it uses it
local RIGHT_INSET, CAP_Y, CAP_HEIGHT = 36, 995, 18
local KEY_WIDTH, KEY_HEIGHT = 36, 36 -- align label with native Throw Back (the 8-unit gap is written inline: the script is at Luau's 200 top-level local limit)
local FLASH_SECONDS = 0.14 -- completion glow; video shows ~0.14 s between the lit disc and the prompt going
local HOLD_SECONDS = 1.5 -- approximate mission-video hold duration; not native timing
local hold_elapsed, h_previous, holding, flash = 0, false, false, 0
local hold_source=nil
local hold_api = type(vise.input.is_down)=="function" or type(vise.input.is_key_down)=="function"
local function down(key, vk)
    if type(vise.input.is_down)=="function" then return vise.input.is_down(key)==true end
    if type(vise.input.is_key_down)=="function" then return vise.input.is_key_down(vk)==true end
    return false
end
-- v0.32.3: input detection and button glyphs live in the shared module scripts/lib/input_glyphs.luau.
-- AUTO is recommended. If Steam Input/DS4Windows exposes a PlayStation pad only as a virtual Xbox controller, or VISE cannot see the
-- physical pad at all (log line "Controller: unknown | backend=game-actions"), set this to "PLAYSTATION" or "XBOX".
-- This changes glyphs only, not bindings or keyboard support.
-- CONTROLLER_GLYPHS / UNIDENTIFIED_CONTROLLER_GLYPHS / INITIAL_INPUT_DEVICE now come from scripts/lib/fishing_business_settings.luau (controller_glyphs, unidentified_controller_glyphs, initial_input_device).
-- Used while the physical family cannot be read (game actions only, or a virtual pad). It never overrides a detected pad.
-- Which device the glyphs show before the first genuine key or controller press of a session. AUTO = keyboard, or controller when
-- CONTROLLER_GLYPHS is PLAYSTATION/XBOX or VISE sees a real pad. After that the glyphs follow the last genuine press. Glyphs only:
-- every controller and keyboard control works in all cases.
local input_test={diagnostics=false, fallback_priority=false, lure_safe_footer=true, rod_equipped=false, last=nil} -- test-only settings and state
do
    local ok,mod=pcall(require,"fish_keep_scene")
    if ok and type(mod)=="table" then input_test.keep_scene=mod else vise.log("[Fishing KEEP Scene] module unavailable: "..tostring(mod)) end
end
-- The KEEP prompt (and hold-to-keep) wait this many script ticks (60 per second) after the held fish is first confirmed, so they appear
-- with the native THROW BACK prompt instead of seconds before it. Measured on three catches in the v0.9.1 timing logs: THROW BACK was
-- marked 134, 138 and 134 ticks after the keep prompt first appeared (the mark includes your reaction time). 0 = old behaviour (immediately).
local KEEP_PROMPT_DELAY_TICKS=120
local ok_ig, IG = pcall(require, "input_glyphs")
if not (ok_ig and type(IG)=="table" and type(IG.poll)=="function") then
    vise.log("[Fishing Reimagined] INPUT MODULE MISSING (scripts/lib/input_glyphs.luau): keyboard only, no controller or glyph support | "..tostring(IG))
    local labels={prices="P",drop="DEL",close="F11",select="UP/DN",fish="< >",keep="H",release="R"}
    IG={GAME_PAD_ACTIONS={},pad_now={},pad_edge={},
        configure=function() end,define=function() end,poll=function() return false,"none","" end,
        update=function() return "keyboard" end,keys_down=function() return false end,keyboard_grace=function() return 0 end,
        connected=function() return false end,fallback=function() return false end,raw_type=function() return "none" end,
        direct_api=function() return false end,watch=function() end,held_recent=function() return false end,chord_update=function() return false end,
        game_api=function() return vise.native~=nil and type(vise.native.call)=="function" end,
        is_playstation=function() return false end,report=function() return nil end,
        action_name=function(n) return labels[n] or tostring(n) end,draw_action=function() return 0 end,symbol=function() end}
end
IG.configure({style=SETTINGS.controller_glyphs,unidentified=SETTINGS.unidentified_controller_glyphs,start=SETTINGS.initial_input_device,diagnostics=input_test.diagnostics,fallback_priority=input_test.fallback_priority,log=function(s) vise.log("[Fishing Reimagined] "..s) end})
-- v0.35.2: before the first genuine press of a session the glyphs follow the device used last time (remembered in its own small storage key), when initial_input_device is AUTO
if SETTINGS.initial_input_device=="AUTO" and type(vise.storage)=="table" and type(vise.storage.get)=="function" and IG.configure then
    local okp,pref=pcall(vise.storage.get,"fishing_input_pref_v1")
    if okp and type(pref)=="table" and pref.version==1 and (pref.device=="pad" or pref.device=="keyboard") then
        IG.configure({start=pref.device=="pad" and "CONTROLLER" or "KEYBOARD"}); input_test.pref_saved=pref.device
        vise.log("[Fishing Reimagined v1.0.0] INPUT | starting device from last session: "..pref.device)
    end
end
IG.define("prices",{pad="X",key="P"})
IG.define("keep",{pad="A",key="H"}); IG.define("release",{pad="B",key="R"}); IG.define("drop",{pad="Y",key="DEL"})
IG.define("close",{pad="B",key="F11"}); IG.define("sell",{pad="A",key="ENTER"}); IG.define("pick",{pad="Y",key="TAB"}); IG.define("back",{pad="B",key="BKSP"}); IG.define("select",{pad="DPAD_UD",key="UP/DN"}); IG.define("fish",{pad="DPAD_LR",key="< >"})
local GAME_PAD_ACTIONS=IG.GAME_PAD_ACTIONS
local direct_pad_api=IG.direct_api and IG.direct_api() or false
local game_pad_api=IG.game_api()
local pad_api=direct_pad_api or game_pad_api
local pad_now,pad_edge=IG.pad_now,IG.pad_edge
local input_device="keyboard"
local game_pad_fallback=false
local pad_family="none"
local pad_connected=false
local function cancel_hold() hold_elapsed=0; holding=false; hold_source=nil end
local function cancel_flash() flash=0 end
-- Hold H to keep a verified catch, R original release, F11 inventory.
-- Inventory is stored by VISE under this script filename; original release animation remains unchanged.
-- No experimental flag writes; physical keep and exact sync are not implemented.
-- Generic fallback is experimental, requiring a stable held entity, rod and active fishing task.
local MAX_FISH = 50
local ROD, WEAPON = 0x32AB3961, 0xCCCA787D
local known = {
    [0x66A12B8F] = "Atlantic Spadefish",
    [0x53EA7AF1] = "Northern Red Snapper",
    [0x7F81E808] = "Common Snook",
}
-- Catalogued animal models are secondary aliases, NOT verified held-fish IDs.
-- Source: https://six.mics.dev/characters/all/1 and /extras/fishing
-- JOAAT model-name hashes computed offline; three observed held IDs above take precedence.
local catalog = {
    [0xAD2CE506] = "American Eel", -- crf_eel_american_m_00
    [0xA1013290] = "Atlantic Spadefish", -- crf_spadefish_atlantic_m_00
    [0xF7E09991] = "Atlantic Spanish Mackerel", -- crf_mackerel_spanishatlantic_m_00
    [0x89FE1A94] = "Atlantic Tarpon", -- crf_tarpon_atlantic_m_00
    [0x48C236A1] = "Atlantic Thread Herring", -- crf_herring_threadatlantic_m_00
    [0xA09E6236] = "Black Drum", -- crf_drum_black_m_00
    [0x1C8EE74F] = "Black Grouper", -- crf_grouper_black_m_00
    [0x951E74E3] = "Bluegill", -- crf_bluegill_generic_m_00
    [0x5E9FC945] = "Bluestriped Grunt", -- crf_grunt_bluestriped_m_00
    [0xEBDA3D2B] = "Candy Fish", -- crf_fish_sugar_m_00
    [0xFAEA3A24] = "Channel Catfish", -- crf_catfish_channel_m_00
    [0x2F18D82B] = "Cobia", -- crf_cobia_generic_m_00
    [0xBD72C83F] = "Common Snook", -- crf_snook_common_m_00
    [0xED612CDC] = "Great Barracuda", -- crf_barracuda_great_m_00
    [0x0765ACBA] = "Greater Amberjack", -- crf_jack_ambergreater_m_00
    [0x31C5F8E4] = "Green Moray Eel", -- crf_eel_moraygreen_m_00
    [0x2ECF608E] = "Hogfish", -- crf_hogfish_generic_m_00
    [0x827ACE37] = "Lake Chubsucker", -- crf_chubsucker_lake_m_00
    [0x71F9E2BB] = "Largemouth Bass", -- crf_bass_largemouth_m_00
    [0xE418B355] = "Leonida Gar", -- crf_gar_florida_m_00
    [0x2EB797C3] = "Littlehead Porgy", -- crf_porgy_littlehead_m_00
    [0x94E6D719] = "Mahi-Mahi", -- crf_dolphinfish_common_m_00
    [0x3B93B6BF] = "Northern Red Snapper", -- crf_snapper_rednorthern_m_00
    [0x21C0B154] = "Permit", -- crf_permit_generic_m_00
    [0x8DA20C92] = "Red Lionfish", -- crf_lionfish_red_m_00
    [0x1491CBC1] = "Redbreast Sunfish", -- crf_sunfish_redbreast_m_00
    [0x3EEB60D8] = "Redfin Pickerel", -- crf_pickeral_redfin_m_00
    [0x6F9A0E98] = "Rock Sea Bass", -- crf_bass_searock_m_00
    [0xC1F7F4A5] = "Salt Fish", -- crf_fish_salt_m_00
    [0x14973A10] = "Spotted Moray Eel", -- crf_eel_morayspotted_m_00
    [0xB5EBBC8C] = "Stoplight Parrotfish", -- crf_parrotfish_stoplight_m_00
    [0x1F32189A] = "Striped Bass", -- crf_bass_striped_m_00
    [0x412C219F] = "Tiger Grouper", -- crf_grouper_tiger_m_00
    [0x83CF588E] = "Yellowfin Tuna", -- crf_tuna_yellowfin_m_00
    [0x0ED3F3EC] = "Yellowtail Snapper", -- crf_snapper_yellowtail_m_00
}
-- Held model IDs from shared.txt f_452628, f_452781 and f_452C85.
-- All 40 indices cross-checked against inverse mapping; 35 non-shark species enabled.
local script_models = {
    [0xFBEB1D09] = "Greater Amberjack", -- index 0
    [0x448B095E] = "Great Barracuda", -- index 1
    [0xFEF02612] = "Largemouth Bass", -- index 2
    [0x078711DB] = "Rock Sea Bass", -- index 3
    [0x4EE06CFC] = "Striped Bass", -- index 4
    [0x28B8A025] = "Bluegill", -- index 5
    [0x42816BCB] = "Candy Fish", -- index 6
    [0xBA896E37] = "Channel Catfish", -- index 7
    [0x3DADC788] = "Lake Chubsucker", -- index 8
    [0x8894DBED] = "Cobia", -- index 9
    [0x573771A1] = "Black Drum", -- index 10
    [0x0FE0CD06] = "American Eel", -- index 11
    [0x545EB8C3] = "Green Moray Eel", -- index 12
    [0x2483A78F] = "Spotted Moray Eel", -- index 13
    [0xCA5A44DB] = "Leonida Gar", -- index 14
    [0xA050F086] = "Black Grouper", -- index 15
    [0x5A48CBAF] = "Tiger Grouper", -- index 16
    [0x3DFB74DF] = "Bluestriped Grunt", -- index 17
    [0xE65A59E4] = "Atlantic Thread Herring", -- index 18
    [0x0315F95F] = "Hogfish", -- index 19
    [0x5A4CAEE5] = "Red Lionfish", -- index 20
    [0xADB2F360] = "Atlantic Spanish Mackerel", -- index 21
    [0x27844EB4] = "Mahi-Mahi", -- index 22
    [0x6F7F4F4D] = "Stoplight Parrotfish", -- index 23
    [0x0CC63D76] = "Permit", -- index 24
    [0x5782A9C9] = "Redfin Pickerel", -- index 25
    [0xC43F914B] = "Littlehead Porgy", -- index 26
    [0x0FF80B2A] = "Salt Fish", -- index 27
    [0x53EA7AF1] = "Northern Red Snapper", -- index 33
    [0x327AB1AF] = "Yellowtail Snapper", -- index 34
    [0x7F81E808] = "Common Snook", -- index 35
    [0x66A12B8F] = "Atlantic Spadefish", -- index 36
    [0x0F0C474F] = "Redbreast Sunfish", -- index 37
    [0x2D95CF65] = "Atlantic Tarpon", -- index 38
    [0xEE19E020] = "Yellowfin Tuna", -- index 39
}
local function species(m)
    return known[m] or script_models[m] or catalog[m] or "Unidentified fish"
end
local function named(m)
    return known[m] ~= nil or script_models[m] ~= nil or catalog[m] ~= nil
end
-- price is the original game balance. cents_per_lb is the optional US dockside rate.
-- See docs/PRICING.md for the source year, group rates and gameplay proxies.
local economy = {
    ["American Eel"] = {price=1250, cents_per_lb=149, rarity="Uncommon"},
    ["Atlantic Spadefish"] = {price=600, cents_per_lb=103, rarity="Common"},
    ["Atlantic Spanish Mackerel"] = {price=850, cents_per_lb=158, rarity="Common"},
    ["Atlantic Tarpon"] = {price=6500, cents_per_lb=97, rarity="Very rare"},
    ["Atlantic Thread Herring"] = {price=500, cents_per_lb=29, rarity="Common"},
    ["Black Drum"] = {price=1800, cents_per_lb=138, rarity="Uncommon"},
    ["Black Grouper"] = {price=8000, cents_per_lb=730, rarity="Very rare"},
    ["Bluegill"] = {price=500, cents_per_lb=117, rarity="Common"},
    ["Bluestriped Grunt"] = {price=650, cents_per_lb=193, rarity="Common"},
    ["Candy Fish"] = {price=3500, cents_per_lb=193, rarity="Rare"},
    ["Channel Catfish"] = {price=1400, cents_per_lb=59, rarity="Uncommon"},
    ["Cobia"] = {price=4200, cents_per_lb=367, rarity="Rare"},
    ["Common Snook"] = {price=1500, cents_per_lb=356, rarity="Uncommon"},
    ["Great Barracuda"] = {price=5000, cents_per_lb=194, rarity="Very rare"},
    ["Greater Amberjack"] = {price=4500, cents_per_lb=207, rarity="Rare"},
    ["Green Moray Eel"] = {price=3000, cents_per_lb=88, rarity="Rare"},
    ["Hogfish"] = {price=2200, cents_per_lb=572, rarity="Uncommon"},
    ["Lake Chubsucker"] = {price=550, cents_per_lb=27, rarity="Common"},
    ["Largemouth Bass"] = {price=1100, cents_per_lb=300, rarity="Uncommon"},
    ["Leonida Gar"] = {price=2800, cents_per_lb=120, rarity="Rare"},
    ["Littlehead Porgy"] = {price=700, cents_per_lb=202, rarity="Common"},
    ["Mahi-Mahi"] = {price=6000, cents_per_lb=351, rarity="Very rare"},
    ["Northern Red Snapper"] = {price=2000, cents_per_lb=542, rarity="Uncommon"},
    ["Permit"] = {price=3500, cents_per_lb=241, rarity="Rare"},
    ["Red Lionfish"] = {price=2400, cents_per_lb=493, rarity="Uncommon"},
    ["Redbreast Sunfish"] = {price=550, cents_per_lb=117, rarity="Common"},
    ["Redfin Pickerel"] = {price=900, cents_per_lb=224, rarity="Common"},
    ["Rock Sea Bass"] = {price=950, cents_per_lb=150, rarity="Common"},
    ["Salt Fish"] = {price=1800, cents_per_lb=163, rarity="Uncommon"},
    ["Spotted Moray Eel"] = {price=2500, cents_per_lb=88, rarity="Rare"},
    ["Stoplight Parrotfish"] = {price=3000, cents_per_lb=612, rarity="Rare"},
    ["Striped Bass"] = {price=1900, cents_per_lb=356, rarity="Uncommon"},
    ["Tiger Grouper"] = {price=9000, cents_per_lb=601, rarity="Very rare"},
    ["Yellowfin Tuna"] = {price=12500, cents_per_lb=378, rarity="Legendary"},
    ["Yellowtail Snapper"] = {price=1750, cents_per_lb=434, rarity="Uncommon"},
}
local unknown_economy = {price=500, cents_per_lb=100, rarity="Unclassified"}
local function fish_info(m) return economy[species(m)] or unknown_economy end
local function money(n)
    local text=tostring(math.floor(n))
    local a=text:reverse():gsub("(%d%d%d)","%1,"):reverse():gsub("^,", "")
    return "$"..a
end
local weights = {} -- weights[key] = list of pounds for some or all fish of that model; never longer than stock[key]
-- v0.31: weights are stored in pounds (the game's own float32). nil / invalid = N/A, never estimated.
local WEIGHT_MAX_LB = 100000
local function valid_lb(v) return type(v)=="number" and v==v and v>0 and v<WEIGHT_MAX_LB end
local function format_weight(lb)
    if not valid_lb(lb) then return "N/A" end
    local total_oz=math.floor(lb*16) -- the game truncates ounces (matched 3 of 3 in-game screenshots)
    return string.format("%dLB %dOZ",total_oz//16,total_oz%16)
end
local pricing = {mode=SETTINGS.initial_price_mode, key="fishing_price_mode_v1"}
function pricing.rate_text(info)
    return string.format("$%d.%02d",info.cents_per_lb//100,info.cents_per_lb%100)
end

-- Original weight pricing, using whole ounces as displayed.
-- price = base * (1 + min(BONUS_CAP_PERCENT, whole_pounds_as_shown * BONUS_PERCENT_PER_LB) / 100), rounded to the nearest dollar.
local WEIGHT_BONUS_PERCENT_PER_LB = 5
local WEIGHT_BONUS_CAP_PERCENT = 100
local function weight_oz(lb) if not valid_lb(lb) then return nil end return math.floor(lb*16) end
local function bonus_percent(lb)
    local oz=weight_oz(lb)
    if not oz then return nil end
    return math.min(WEIGHT_BONUS_CAP_PERCENT, oz*WEIGHT_BONUS_PERCENT_PER_LB/16)
end
local function price_for(info,lb)
    local oz=weight_oz(lb)
    if pricing.mode=="MARKET" then
        -- Round each fish to whole dollars. A missing weight gets a one-pound quote, never a saved weight.
        -- The wallet requires a positive payment, even for one small fish.
        return math.max(1,math.floor((info.cents_per_lb*(oz or 16)+800)/1600))
    end
    local base=info.price
    if not oz then return base end -- unknown weight: original base price, never estimated
    local units=math.min(oz*WEIGHT_BONUS_PERCENT_PER_LB, WEIGHT_BONUS_CAP_PERCENT*16) -- percent x 16
    return math.floor((base*(1600+units)+800)/1600)
end
-- Total value of a stock table: every fish individually. w[key] lists weights of some fish of that model; the rest are unweighed.
local function stock_value(t,w)
    w=w or weights
    local total=0
    for k,count in pairs(t) do
        local info=fish_info(tonumber(k,16))
        local list=w[k] or {}
        local n=math.min(#list,count)
        for i=1,n do total=total+price_for(info,list[i]) end
        total=total+price_for(info,nil)*(count-n)
    end
    return total
end
local candidate_model = nil
local fish, locked, ticks = 0, false, 0
local stock = {}
local storage_ok = false
local STOCK_KEY = "fishing_inventory_v1"
local active, candidate, stable, misses, decided = nil, nil, 0, 0, false
local last = nil
local prompt_tick
local function timestamp()
    if type(os)=="table" and type(os.clock)=="function" then return os.clock() end
    return nil
end
local active_model, confirmed, outcome = nil, false, nil
local hud_ready = false
local keep_notified = false -- the fallback toast for the keep prompt has been shown for this catch
local errors = {}
local ok_ui, GameUI = pcall(require, "game_ui")
local function log(s) vise.log("[Fishing Reimagined v1.0.0] " .. s) end
if not ok_ui then log("UI unavailable: " .. tostring(GameUI)); return end
-- Notifications only: never open a list menu or inject game input.
local function notice(s, seconds)
    log(s)
    local ok, id = pcall(GameUI.notice, "toast", "FISHING BUSINESS", s, {seconds=seconds or 4})
    if not ok or type(id) ~= "number" or id == 0 then
        pcall(GameUI.hint, "FISHING BUSINESS", s, seconds or 4)
    end
end
-- Persist before accepting a catch. A pending payment is never automatically retried.
-- The VISE store is per script stem, not per game save or character.
local function persist(next_stock, pending, next_weights)
    if not storage_ok then return false end
    local payload={version=1, stock=next_stock, pending=pending}
    -- v0.34.1: an unfinished sale's journal travels with every inventory write until it is resolved (never dropped, never invented).
    local txn=(Selling and Selling.journal and Selling.journal()) or input_test.pending_txn
    if txn~=nil then payload.txn=txn end
    local w=next_weights or weights
    if next(w)~=nil then payload.weights=w end -- omitted when empty so unweighed saves stay byte-compatible with v0.30
    local ok, result = pcall(vise.storage.set, STOCK_KEY, payload)
    if not ok or result~=true then
        storage_ok=false
        log("Inventory storage write failed; keeping disabled")
        return false
    end
    return true
end
local function copy_stock()
    local result={}
    for k,v in pairs(stock) do result[k]=v end
    return result
end
local function copy_weights()
    local result={}
    for k,list in pairs(weights) do
        local c={}
        for i,v in ipairs(list) do c[i]=v end
        result[k]=c
    end
    return result
end
local function load_stock()
    if type(vise.storage)~="table" or type(vise.storage.get)~="function" or type(vise.storage.set)~="function" then
        log("Inventory storage unavailable; keeping disabled")
        return
    end
    local ok, saved=pcall(vise.storage.get, STOCK_KEY)
    if not ok then log("Inventory read failed; keeping disabled"); return end
    if saved==nil then storage_ok=true; persist({},false); return end
    if type(saved)~="table" or saved.version~=1 or type(saved.stock)~="table" or type(saved.pending)~="boolean" then
        log("Inventory data invalid; no overwrite attempted"); return
    end
    local total=0
    for k,v in pairs(saved.stock) do
        if type(k)~="string" or not k:match("^%x%x%x%x%x%x%x%x$") or type(v)~="number" or v<1 or v%1~=0 or v>MAX_FISH then
            log("Inventory entry invalid; no overwrite attempted"); return
        end
        total=total+v
    end
    if total>MAX_FISH then log("Inventory exceeds capacity; no overwrite attempted"); return end
    stock=saved.stock; fish=total; storage_ok=true; locked=saved.pending
    if saved.txn~=nil then
        input_test.pending_txn=saved.txn
        if type(saved.txn)=="table" and saved.txn.late==true then
            -- an unpaid sale still watched for a late credit: nothing to lock, the selling module only makes the next sale wait for it
            log("EARLIER UNPAID SALE found in the saved inventory; kept until its late-credit watch ends")
        else
            locked=true -- selling recovery (fish_selling.luau) decides from the wallet; nothing is kept or dropped meanwhile
            log("UNFINISHED SALE found in the saved inventory; inventory locked until the wallet balance settles it")
        end
    end
    weights={}
    if saved.weights~=nil then
        if type(saved.weights)~="table" then log("Weight data invalid; all weights ignored (N/A)")
        else
            local kept,dropped=0,0
            for k,list in pairs(saved.weights) do
                local count=type(k)=="string" and stock[k] or nil
                if count and type(list)=="table" then
                    local clean={}
                    for _,v in ipairs(list) do
                        if #clean<count and valid_lb(v) then clean[#clean+1]=v; kept=kept+1 else dropped=dropped+1 end
                    end
                    if #clean>0 then weights[k]=clean end
                else dropped=dropped+1 end
            end
            log(string.format("Weights loaded: %d recorded | %d invalid or surplus dropped",kept,dropped))
        end
    end
    log(string.format("Inventory loaded: %d fish | $%d | payment_pending=%s",fish,stock_value(stock),tostring(locked)))
end
local inventory_open, inventory_selection = false, 1
local fish_cursor = 1 -- which individual fish of the selected stack is shown
local INVENTORY_BOTTOM_MARGIN = 24 -- UI units from the screen bottom (the original bottom-right position)
local confirm_drop=nil
local PAGE_SIZE = 4
local function build_rows()
    local by_name={}
    for k,count in pairs(stock) do
        local m=tonumber(k,16)
        local name=species(m)
        -- Keep internal model IDs distinct without displaying them to the player.
        local id=named(m) and name or "unknown:"..k
        local info=fish_info(m)
        if not by_name[id] then by_name[id]={name=name,display=named(m) and name or "Unknown fish",count=0,keys={},fish={},total=0,id=id,price=price_for(info,nil),rate_text=pricing.rate_text(info),rarity=info.rarity} end
        local row=by_name[id]
        row.count=row.count+count; row.keys[#row.keys+1]=k
        local list=weights[k] or {}
        local n=math.min(#list,count)
        for i=1,n do
            local e={key=k,idx=i,lb=list[i],price=price_for(info,list[i])}
            row.fish[#row.fish+1]=e; row.total=row.total+e.price
        end
        for _=n+1,count do
            row.fish[#row.fish+1]={key=k,lb=nil,price=row.price}; row.total=row.total+row.price
        end
    end
    local rows={}
    for _,row in pairs(by_name) do
        table.sort(row.keys)
        -- Heaviest first, unweighed last; ties keep a stable order.
        table.sort(row.fish,function(a,b)
            if (a.lb~=nil)~=(b.lb~=nil) then return a.lb~=nil end
            if a.lb and b.lb and a.lb~=b.lb then return a.lb>b.lb end
            if a.key~=b.key then return a.key<b.key end
            return (a.idx or 0)<(b.idx or 0)
        end)
        row.weighed=0
        for _,e in ipairs(row.fish) do if e.lb then row.weighed=row.weighed+1 end end
        rows[#rows+1]=row
    end
    table.sort(rows,function(a,b) if a.display==b.display then return a.id<b.id end return a.display<b.display end)
    return rows
end
-- Reuse priced rows until stock changes or a price switch invalidates them.
local rows_cache, rows_stock, rows_weights, rows_fish, total_cache
local function stock_rows()
    if rows_cache and rows_stock==stock and rows_weights==weights and rows_fish==fish then return rows_cache end
    rows_cache=build_rows(); rows_stock=stock; rows_weights=weights; rows_fish=fish; total_cache=nil
    return rows_cache
end
local function stock_total()
    stock_rows() -- refreshes the cache and clears total_cache if anything changed
    if not total_cache then total_cache=stock_value(stock) end
    return total_cache
end
-- Store only the preference. Never rewrite inventory, saved weights or pending payments on a toggle.
function pricing.load()
    if type(vise.storage)=="table" and type(vise.storage.get)=="function" then
        local ok,saved=pcall(vise.storage.get,pricing.key)
        if ok and type(saved)=="table" and saved.version==1 and (saved.mode=="DEFAULT" or saved.mode=="MARKET") then
            pricing.mode=saved.mode
        end
    end
    log("PRICES | "..pricing.mode)
end

function pricing.toggle()
    if not inventory_open or locked or not storage_ok or input_test.pending_txn
        or (Selling and (Selling.busy() or (Selling.journal and Selling.journal()))) then return end
    local mode=pricing.mode=="MARKET" and "DEFAULT" or "MARKET"
    local ok,saved=pcall(vise.storage.set,pricing.key,{version=1,mode=mode})
    if not ok or saved~=true then
        notice("Could not save price mode. Prices unchanged.")
        return
    end
    pricing.mode=mode
    rows_cache=nil -- stock_rows rebuilds all entry amounts and invalidates the total on the next read
    confirm_drop=nil
    log("PRICES | "..mode)
end

pricing.load()
load_stock()
local out = type(buffer) == "table" and buffer.create(64) or nil
local function call(name, sig, ...)
    if errors[name] then return nil end
    local ok, result = pcall(vise.native.call, name, sig, ...)
    if not ok then errors[name] = true; log("Native disabled: " .. name .. " | " .. tostring(result)); return nil end
    return result
end
local function valid(h)
    return type(h) == "string" and #h == 16 and vise.native.handle_valid(h)
end
local function held(ped, side)
    local h = call("ENTITY::_GET_ENTITY_ATTACHED_TO_PED_" .. side .. "_HAND", "h->h", ped)
    if h == nil then
        return nil, nil, not errors["ENTITY::_GET_ENTITY_ATTACHED_TO_PED_" .. side .. "_HAND"]
    end
    if not valid(h) then return nil, nil, true end
    local exists = call("ENTITY::DOES_ENTITY_EXIST", "h->b", h)
    if exists == nil then return nil, nil, false end
    if not exists then return nil, nil, true end
    local model = call("ENTITY::GET_ENTITY_MODEL", "h->u32", h)
    return h, model, type(model) == "number"
end
-- Returns observed fish handle/model, and whether this observation is reliable.
local function observe()
    if not out or not vise.native.available() then return nil,nil,false,"unavailable" end
    local ped = call("PLAYER::PLAYER_PED_ID", "->h")
    if not valid(ped) then return nil,nil,false,"player unavailable" end
    local w = call("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", ped)
    if w == nil then return nil,nil,false,"weapon unavailable" end
    input_test.rod_equipped = w == WEAPON
    if w ~= WEAPON then return nil,nil,true,"rod not equipped" end
    local h, m, l_ok = held(ped,"LEFT")
    local _, r, r_ok = held(ped,"RIGHT")
    if not l_ok or not r_ok then return nil,nil,false,"attachment unavailable" end
    if not h or r ~= ROD or m == ROD or h == ped or type(m) ~= "number" or m == 0 or m == WEAPON then return nil,nil,true,"no held fish" end
    for i=0,60,4 do buffer.writei32(out,i,-1234567) end
    local task = call("TASK::_GET_HOOKED_FISH_STATE", "h,buf->b", ped, out)
    for i=4,60,4 do
        if buffer.readi32(out,i) ~= -1234567 then
            errors["TASK::_GET_HOOKED_FISH_STATE"] = true
            return nil,nil,false,"unexpected task buffer output"
        end
    end
    if task == nil then return nil,nil,false,"task unavailable" end
    if task ~= true then return nil,nil,true,"no fishing task" end
    -- Unknown IDs must match the observed catch-state value as well as all
    -- the attachment/rod/task checks above. This is a heuristic, not a species ID.
    if not named(m) then
        if buffer.readi32(out,0) ~= 0 then return nil,nil,true,string.format("UNKNOWN MODEL NOT IN OBSERVED CATCH STATE 0x%08X",m) end
        return h,m,true,string.format("UNIDENTIFIED CATCH CANDIDATE 0x%08X",m)
    end
    return h,m,true,string.format("named candidate 0x%08X",m)
end
-- v0.31 weight bridge. weight-tap.asi (optional) sends one "weight_tap:caught" event per STATS::_STAT_FISH_CAUGHT call:
-- {seq=n, argc=4, a={{lo,hi},{lo,hi},{lo,hi},{lo,hi}}} with raw 64-bit cells split into 32-bit halves.
-- Cell 3 low 32 bits = float pounds (handler disassembly + 3 matching screenshots). Cell 2 low 32 bits is a stable per-species key.
-- Observed order in the v0.30.3 log (4 of 4 catches): the call comes BEFORE this script's AUTO CATCH for that fish.
-- So a weight waits as "pending" and is claimed once, by the next AUTO CATCH. Late, stale or duplicate weights are dropped.
local WT_MAX_AGE_TICKS = 1000 -- script ticks (about 20-30 s) a pending weight may wait for its catch; os.clock is not available in the game's Luau, so ticks are the clock
local wt = {ready=false, hook=nil, pending=nil, last_seq=0, seen={}, seen_order={}, pings=0, last_ping=-1000,
    stats={received=0, claimed=0, stale=0, late=0, dup=0, invalid=0, none=0}}
local active_weight, active_weight_seq = nil, nil
local wt_buf = buffer.create(8)
local function wt_f32(lo) buffer.writeu32(wt_buf,0,lo); return buffer.readf32(wt_buf,0) end
local function wt_bump(name) wt.stats[name]=wt.stats[name]+1 end
local function wt_cell(c) return type(c)=="table" and type(c[1])=="number" and type(c[2])=="number" and c[1]>=0 and c[1]<4294967296 and c[1]%1==0 and c[2]>=0 and c[2]<4294967296 and c[2]%1==0 end
local function wt_remember(sig)
    wt.seen[sig]=true; wt.seen_order[#wt.seen_order+1]=sig
    if #wt.seen_order>32 then wt.seen[table.remove(wt.seen_order,1)]=nil end
end
local function wt_on_caught(p)
    wt_bump("received")
    if type(p)~="table" or p.argc~=4 or type(p.a)~="table" or #p.a~=4 or type(p.seq)~="number" or p.seq%1~=0 or p.seq<1
        or not (wt_cell(p.a[1]) and wt_cell(p.a[2]) and wt_cell(p.a[3]) and wt_cell(p.a[4])) then
        wt_bump("invalid"); log("WEIGHT: malformed event ignored"); return
    end
    if p.seq<=wt.last_seq then wt_bump("dup"); log("WEIGHT: repeated sequence "..p.seq.." ignored"); return end
    wt.last_seq=p.seq
    local sig=string.format("%d:%d:%d",p.a[2][1],p.a[2][2],p.a[4][1])
    if wt.seen[sig] then wt_bump("dup"); log("WEIGHT: duplicate call content ignored (seq "..p.seq..")"); return end
    wt_remember(sig)
    local lb=wt_f32(p.a[4][1])
    if not valid_lb(lb) then wt_bump("invalid"); log(string.format("WEIGHT: implausible value rejected (seq %d, bits 0x%08X)",p.seq,p.a[4][1])); return end
    if active then
        -- The fish is already confirmed; order observed so far is weight first, so this one cannot be tied to it safely.
        wt_bump("late"); log(string.format("WEIGHT: arrived after AUTO CATCH, not associated (seq %d, %s)",p.seq,format_weight(lb))); return
    end
    if wt.pending then wt_bump("stale"); log(string.format("WEIGHT: unclaimed weight seq %d replaced by seq %d",wt.pending.seq,p.seq)) end
    wt.pending={lb=lb,key=p.a[3][1],seq=p.seq,t=timestamp(),tick=ticks}
    log(string.format("WEIGHT PENDING | seq=%d | %.6f lb (%s) | species_key=0x%08X",p.seq,lb,format_weight(lb),p.a[3][1]))
end
-- Called once per confirmed catch. Never invents a weight: any doubt leaves it nil (N/A).
local function wt_claim(m)
    active_weight=nil; active_weight_seq=nil
    local p=wt.pending; wt.pending=nil
    if not p then wt_bump("none"); log("WEIGHT: none pending for this catch -> unweighed price"); return end
    local age=ticks-p.tick
    if age>WT_MAX_AGE_TICKS then wt_bump("stale"); log(string.format("WEIGHT: pending seq %d too old (%d ticks) -> unweighed price",p.seq,age)); return end
    -- The game's species_key argument (cell 2) is NOT a species identifier (the same value was seen for Spadefish, Red Snapper and
    -- Common Snook), so it is only logged. Association rests on order, age, uniqueness and the observed fish model.
    active_weight=p.lb; active_weight_seq=p.seq; wt_bump("claimed")
    log(string.format("WEIGHT ASSOCIATED | %s | model=0x%08X | seq=%d | %.6f lb = %s | age_ticks=%d | value=%s",species(m),m,p.seq,p.lb,format_weight(p.lb),age,money(price_for(fish_info(m),p.lb))))
end
local function wt_summary(why)
    local s=wt.stats
    log(string.format("CATCH SUMMARY | outcome=%s | weight=%s | totals: received=%d claimed=%d none=%d late=%d stale=%d dup=%d invalid=%d%s",
        tostring(why),active_weight and format_weight(active_weight) or "N/A",s.received,s.claimed,s.none,s.late,s.stale,s.dup,s.invalid,
        wt.ready and "" or " | BRIDGE NOT READY"))
end
local function wt_on_status(p)
    if type(p)~="table" then return end
    wt.ready=(p.ready==true); wt.hook=p.hook
    log(string.format("WEIGHT BRIDGE STATUS | hook=%s enabled=%s calls=%s pushed=%s dropped=%s bad_shape=%s read_fail=%s",tostring(p.hook),tostring(p.enabled),tostring(p.calls),tostring(p.pushed),tostring(p.dropped),tostring(p.bad_shape),tostring(p.read_fail)))
    if p.hook~=true then log("WEIGHT BRIDGE: game hook not installed; weights stay N/A") end
end
local wt_token_caught=vise.events.on("weight_tap:caught",wt_on_caught)
local wt_token_status=vise.events.on("weight_tap:status",wt_on_status)
vise.events.emit("weight_tap:ping",{})
local function keep()
    -- v0.36.9: while the cinematic is being prepared or is running, a second KEEP is ignored (the fish was already saved once; keep_scene.blocks() also refuses the same fish)
    if input_test.keep_scene and input_test.keep_scene.busy() then log("KEEP ignored | the cinematic for the first KEEP is still being prepared or is running: no second inventory entry"); return end
    if not active or decided then
        return
    end
    local h,m,good = observe()
    if not good or h ~= active or m ~= active_model then
        return
    end
    if input_test.keep_scene and input_test.keep_scene.blocks(h) then notice("This fish was already kept"); return end
    if fish >= MAX_FISH then notice("Inventory full; throw back the fish"); return end
    if not storage_ok or locked then notice("Inventory unavailable; throw back the fish"); return end
    local next_stock=copy_stock()
    local key=string.format("%08X",m)
    next_stock[key]=(next_stock[key] or 0)+1
    local next_weights=copy_weights()
    local kept_weight=valid_lb(active_weight) and active_weight or nil
    if kept_weight then
        next_weights[key]=next_weights[key] or {}
        table.insert(next_weights[key],kept_weight)
    end
    if not persist(next_stock,false,next_weights) then notice("Keep cancelled: inventory save failed"); return end
    stock=next_stock; weights=next_weights
    decided=true; outcome="kept"
    fish=fish+1
    local kept_price=price_for(fish_info(m),kept_weight)
    -- v0.34.8: no "kept" text notice any more; the FISH CAUGHT card (fish_ui_art.luau) disappears the moment the keep completes. The details stay in vise.log:
    log(string.format("KEPT | %s | %s | %d in stock | stock value %s",species(m),kept_weight and format_weight(kept_weight) or "N/A",fish,money(stock_value(stock))))
    log(string.format("KEPT SPECIES: %s | model=0x%08X | value=%d | weight=%s",species(m),m,kept_price,kept_weight and string.format("%.6f lb (%s) seq=%s",kept_weight,format_weight(kept_weight),tostring(active_weight_seq)) or "N/A (unweighed price)"))
    if input_test.keep_scene then input_test.keep_scene.start(h,observe) else log("Virtual keep only; scene unavailable") end
end
local function reset_catch()
    cancel_hold(); cancel_flash()
    wt_summary(outcome)
    active_weight=nil; active_weight_seq=nil
    active=nil; candidate=nil; candidate_model=nil; stable=0; misses=0; decided=false
    active_model=nil; confirmed=false; outcome=nil
    prompt_tick=nil; keep_notified=false
    log("Catch ended; ready for next fish")
end
local function poll()
    local h,m,good,status=observe()
    if not wt.ready and ticks-wt.last_ping>=600 and wt.pings<5 then
        wt.last_ping=ticks; wt.pings=wt.pings+1; vise.events.emit("weight_tap:ping",{})
        if wt.pings==5 then log("WEIGHT BRIDGE: plugin did not answer; weights stay N/A (script otherwise unchanged)") end
    end
    if status=="rod not equipped" and wt.pending then wt_bump("stale"); log("WEIGHT: pending weight cleared (rod put away)"); wt.pending=nil end
    if status~=last then
        if h or status:find("UNKNOWN",1,true) then log("OBS "..status) end
        last=status
    end
    confirmed = good and h ~= nil and h == active and m == active_model
    if not confirmed then cancel_hold() end
    if not good then candidate=nil; candidate_model=nil; stable=0; return end
    if active then
        if h==active and m==active_model then misses=0; return end
        misses=misses+1
        if misses<3 then return end
        reset_catch()
    end
    if not h then candidate=nil; candidate_model=nil; stable=0; return end
    if h==candidate and m==candidate_model then stable=stable+1 else
        candidate=h; candidate_model=m; stable=1
    end
    if stable >= (named(m) and 2 or 4) then
        active=h; active_model=m; confirmed=true; decided=false; misses=0; outcome=nil
        log(string.format("AUTO CATCH: %s | model=0x%08X | source=%s",species(m),m,known[m] and "observed" or script_models[m] and "game script table" or catalog[m] and "catalog" or "experimental generic"))
        log(string.format("CATCH RESEARCH: model=0x%08X | species=%s | task_state=%s | actual_weight=unavailable",m,species(m),tostring(buffer.readi32(out,0))))
        wt_claim(m)
        prompt_tick=ticks
    end
end
-- The keep prompt and hold-to-keep open KEEP_PROMPT_DELAY_TICKS after the held fish is confirmed (see the setting at the top).
local function keep_ready()
    if not (active and confirmed) then return false end
    if KEEP_PROMPT_DELAY_TICKS<=0 then return true end
    return prompt_tick~=nil and ticks-prompt_tick>=KEEP_PROMPT_DELAY_TICKS
end
-- Inventory management only; future NPC markets will handle sales.
local function selected_row()
    local rows=stock_rows()
    inventory_selection=math.max(1,math.min(inventory_selection,#rows))
    return rows[inventory_selection]
end
local function remove_fish(row, e)
    if not row or not e or locked or not storage_ok then return end
    local k=e.key
    if not k or not stock[k] or stock[k]<1 then return end
    local next_stock=copy_stock()
    local next_weights=copy_weights()
    next_stock[k]=next_stock[k]-1
    local list=next_weights[k]
    if e.lb then
        -- Remove this fish's own weight, after checking that slot still holds it.
        if not list or list[e.idx]~=e.lb then notice("Drop cancelled: inventory changed"); return end
        table.remove(list,e.idx)
    end
    -- An unweighed fish leaves the weights alone; a spare unweighed fish exists, so #list <= new count still holds.
    if list and #list>next_stock[k] then notice("Drop cancelled: inventory changed"); return end
    if list and #list==0 then next_weights[k]=nil end
    if next_stock[k]==0 then next_stock[k]=nil; next_weights[k]=nil end
    if not persist(next_stock,false,next_weights) then notice("Drop cancelled"); return end
    stock=next_stock; weights=next_weights; fish=fish-1; locked=false
    notice(string.format("%s dropped | %s | %s",row.display,format_weight(e.lb),money(e.price)))
    log(string.format("DROPPED: %s | key=%s | weight=%s | value=%d | %d fish, $%d left",row.display,k,e.lb and string.format("%.6f lb",e.lb) or "N/A",e.price,fish,stock_value(stock)))
end
-- Use the VISE UI kit's game-atlas font (heavy = game button hints).
-- The kit is optional in runner bundles. No new unverified game-native calls.
local ok_draw, Draw = pcall(require, "ui_kit_draw")
local kit = ok_draw and type(Draw)=="table" and type(Draw.begin_frame)=="function"
    and type(Draw.end_frame)=="function" and type(Draw.text)=="function"
    and type(Draw.font_source)=="function" and type(Draw.cap_size)=="function"
    and type(Draw.width)=="function" and type(Draw.round_rect)=="function"
    and type(Draw.shape)=="function" and type(Draw.line)=="function"
if kit then IG.configure({draw=Draw}) end -- the shared module draws with the same kit (game atlas icons, fonts)
local font_logged = nil
local function prompt_text()
    if not active or not confirmed or not active_model then return nil,false,false end
    if outcome=="released" then return nil,false,false end
    if outcome==nil and not keep_ready() then return nil,false,false end
    -- The original prompt goes as soon as the hold completes: show the lit disc
    -- briefly, then nothing. The toast reports the kept fish.
    if outcome=="kept" then
        if flash>0 then return "KEEP",true,true end
        return nil,false,false
    end
    if not storage_ok or locked then return "INVENTORY UNAVAILABLE",false,false end
    if fish>=MAX_FISH then return "INVENTORY FULL",false,false end
    if not hold_api and not pad_api then return "KEEP UNAVAILABLE",false,false end
    return "KEEP",true,false
end
local TAU=2*math.pi
-- Arc of a circle as short chords, from 12 o'clock clockwise; `fraction` 0..1.
local function arc(cx,cy,r,fraction,thick,col)
    if fraction<=0 then return end
    local segs=48
    local total=math.min(1,fraction)*segs
    local full=math.floor(total)
    for i=0,full do
        local f0=i
        local f1=math.min(i+1,total)
        if f1>f0 then
            local a=-math.pi/2+TAU*f0/segs
            local b=-math.pi/2+TAU*f1/segs
            Draw.line(cx+r*math.cos(a),cy+r*math.sin(a),cx+r*math.cos(b),cy+r*math.sin(b),thick,col)
        end
    end
end
-- Inventory layout: the selected sunset concept, 1556 x 790 design units.
-- One original PNG atlas for static artwork; all counts/names/values are live.
local atlas_regions = {
    title={0,0,880,99}, ribbon={900,0,364,58}, list={0,110,978,408},
    detail={1000,110,558,418}, stats={0,536,978,76}, highlight={0,630,920,80},
    footer={0,728,970,75}, mackerel={1000,550,415,107}, fish={1440,550,108,44}, line={1000,680,500,8},
}
-- Species artwork (v0.26). One 2048x1024 atlas, fishing_ui/fish_species_atlas.png:
--   detail art: 416x112 cells, 4 columns, index i -> (i%4*416, i//4*112)
--   thumbnails: 120x48 cells, 3 columns in the strip from x=1664, index i -> (1664+i%3*120, i//3*48)
-- Species are matched by the exact names already used by the `known` and `catalog` tables, so
-- no model hash is added or assumed here. Anything not listed uses the generic fish (index 35).
local SPECIES_ART = { ["American Eel"]=0, ["Atlantic Spadefish"]=1, ["Atlantic Spanish Mackerel"]=2, ["Atlantic Tarpon"]=3, ["Atlantic Thread Herring"]=4, ["Black Drum"]=5, ["Black Grouper"]=6, ["Bluegill"]=7, ["Bluestriped Grunt"]=8, ["Candy Fish"]=9, ["Channel Catfish"]=10, ["Cobia"]=11, ["Common Snook"]=12, ["Great Barracuda"]=13, ["Greater Amberjack"]=14, ["Green Moray Eel"]=15, ["Hogfish"]=16, ["Lake Chubsucker"]=17, ["Largemouth Bass"]=18, ["Leonida Gar"]=19, ["Littlehead Porgy"]=20, ["Mahi-Mahi"]=21, ["Northern Red Snapper"]=22, ["Permit"]=23, ["Red Lionfish"]=24, ["Redbreast Sunfish"]=25, ["Redfin Pickerel"]=26, ["Rock Sea Bass"]=27, ["Salt Fish"]=28, ["Spotted Moray Eel"]=29, ["Stoplight Parrotfish"]=30, ["Striped Bass"]=31, ["Tiger Grouper"]=32, ["Yellowfin Tuna"]=33, ["Yellowtail Snapper"]=34, ["Unknown fish"]=35 }
local GENERIC_ART = SPECIES_ART["Unknown fish"]
local function species_art_index(display)
    return SPECIES_ART[display] or GENERIC_ART
end
local function detail_cell(i) return {(i%4)*416,(i//4)*112,416,112} end
local function thumb_cell(i) return {1664+(i%3)*120,(i//3)*48,120,48} end
local fish_atlas=nil
local menu_atlas=nil
local rarity_atlas=nil
local RARITY_STYLE={
    ["Common"]={0,{172,184,198,1}}, ["Uncommon"]={1,{67,230,160,1}},
    ["Rare"]={2,{57,186,255,1}}, ["Very rare"]={3,{209,106,255,1}},
    ["Legendary"]={4,{255,208,90,1}}, ["Unclassified"]={5,{133,145,157,1}},
}
local function rarity_style(r) return RARITY_STYLE[r] or RARITY_STYLE.Unclassified end
local menu_attempted=false
local menu_error=false
-- Fitted text sizes depend only on the string, size, box, UI scale and font, so measure each once instead of every frame.
local fit_cache, fit_count, fit_font, fit_scale = {}, 0, nil, nil
local total_text_cache, total_text_value
local function total_text()
    local v=stock_total()
    if total_text_value~=v then total_text_value=v; total_text_cache=money(v) end
    return total_text_cache
end
local function draw_inventory_panel()
    -- v0.33: the same renderer draws the SELL FISH panel (Selling.view()): same layout, fonts, colours, artwork and footer.
    local sv=Selling and Selling.view()
    if not (inventory_open or sv) or not kit then return end
    if not menu_attempted then
        menu_attempted=true
        if type(Draw.picture)=="function" and type(Draw.image)=="function" then
            local ok,p=pcall(Draw.picture,"fishing_ui/vice_inventory_atlas.png","fishing_vice_inventory_v021")
            if ok then menu_atlas=p end
        end
        log("VICE INVENTORY ART: "..(menu_atlas and "loaded" or "unavailable"))
        if type(Draw.picture)=="function" and type(Draw.image)=="function" then
            local ok2,p2=pcall(Draw.picture,"fishing_ui/fish_species_atlas.png","fishing_fish_species_v028")
            if ok2 then fish_atlas=p2 end
        end
        log("FISH SPECIES ART: "..(fish_atlas and "loaded" or "unavailable; generic fish art in use"))
        if type(Draw.picture)=="function" and type(Draw.image)=="function" then
            local ok3,p3=pcall(Draw.picture,"fishing_ui/fish_rarity_atlas.png","fishing_rarity_only_v0272")
            if ok3 then rarity_atlas=p3 end
        end
        if type(Draw.picture)=="function" and type(Draw.image)=="function" then
            -- Title ribbon without the baked "FISHING INVENTORY" text. Kept in atlas_regions (the script is at Luau's 200-local limit).
            local ok4,p4=pcall(Draw.picture,"fishing_ui/sell_title.png","fishing_sell_title_v033")
            if ok4 then atlas_regions._sell_title=p4 end
        end
        if Selling and Selling.card and IG.set_keycap_art then
            -- One picture (scripts/fishing_ui/ui_art.png) holds the footer keycaps, the PlayStation face buttons and the FISH SOLD card art: 1-3 sprites a piece instead of 4-22
            -- (the game draws at most 360 script sprites a frame). Absent: the footer is drawn with shapes and the sale is shown as a plain notice.
            local p5=Selling.card.picture()
            if p5 then IG.set_keycap_art(p5,Selling.card.uv) end
        end
    end
    local rows=sv and sv.rows or stock_rows()
    local font_now=Draw.font_source()
    if font_now~=fit_font then fit_cache={}; fit_count=0; fit_font=font_now end
    local sel
    if sv then sel=sv.sel else inventory_selection=math.max(1,math.min(inventory_selection,#rows)); sel=inventory_selection end
    local first=math.floor((sel-1)/PAGE_SIZE)*PAGE_SIZE+1
    local lastrow=math.min(#rows,first+PAGE_SIZE-1)
    local selected=rows[sel]
    local scale=math.min(0.44,(Draw.width()-56)/1556)
    if scale<=0 then return end
    local X=Draw.width()-28-1556*scale
    local Y=1080-INVENTORY_BOTTOM_MARGIN-790*scale
    local white={245,245,247,1}; local muted={182,182,190,1}; local orange={255,166,90,1}; local green={108,222,132,1}
    local dark={16,20,27,0.94}; local pink={238,71,120,1}; local cyan={43,231,244,1}
    local function rect(x,y,w,h,c) Draw.rect(X+x*scale,Y+y*scale,w*scale,h*scale,c) end
    local function line(x,y,w,c) rect(x,y,w,2,c) end
    if scale~=fit_scale then fit_cache={}; fit_count=0; fit_scale=scale end
    local function text(t,x,y,cap,c,align,maxw)
        t=tostring(t)
        local face="condensed"
        local size
        if maxw and type(Draw.measure)=="function" then
            local key=cap..":"..maxw..":"..t
            size=fit_cache[key]
            if not size then
                size=Draw.cap_size(cap*scale,face)
                local measured=Draw.measure(t,size,face)
                -- Fit to 96% of the box: shrinking to exactly the limit let the game ellipsise prices ("$4,8...").
                if measured>maxw*scale*0.96 and measured>0 then size=size*maxw*scale*0.96/measured end
                if fit_count>600 then fit_cache={}; fit_count=0 end
                fit_cache[key]=size; fit_count=fit_count+1
            end
        else
            size=Draw.cap_size(cap*scale,face)
        end
        Draw.text(t,X+x*scale,Y+y*scale,{size=size,face=face,align=align or "left",capline=true,color=c or white,max_width=maxw and maxw*scale or nil})
    end
    local function market_details(unweighed)
        text("PRICE / LB",1041,561,23,muted)
        text(selected.rate_text or "MIXED",1510,561,23,white,"right",230)
        text("US MARKET",1041,589,23,muted)
        text(unweighed and "1 LB PER N/A" or "BY WEIGHT",1510,589,23,green,"right",230)
    end
    local function art(name,x,y,w,h)
        local a=atlas_regions[name]
        if menu_atlas and a and Draw.backend()=="game" then
            -- Half-texel inset avoids bleeding from neighbouring sprites.
            Draw.image(menu_atlas,X+x*scale,Y+y*scale,w*scale,h*scale,nil,{(a[1]+0.5)/2048,(a[2]+0.5)/1024,(a[1]+a[3]-0.5)/2048,(a[2]+a[4]-0.5)/1024})
            return true
        end
        return false
    end
    -- Species artwork from the second atlas; false when it is unavailable so the caller can
    -- fall back to the v0.25 artwork.
    local function species_art(cell,x,y,w,h)
        if fish_atlas and Draw.backend()=="game" then
            Draw.image(fish_atlas,X+x*scale,Y+y*scale,w*scale,h*scale,nil,{(cell[1]+0.5)/2048,(cell[2]+0.5)/1024,(cell[1]+cell[3]-0.5)/2048,(cell[2]+cell[4]-0.5)/1024})
            return true
        end
        return false
    end
    local function panel(name,x,y,w,h)
        if not art(name,x,y,w,h) then
            Draw.round_rect(X+x*scale,Y+y*scale,w*scale,h*scale,12*scale,name=="highlight" and {87,35,58,0.95} or dark)
            line(x+8,y+1,w-16,name=="highlight" and orange or pink)
            line(x+8,y+h-3,w-16,cyan)
        end
    end
    if not art("ribbon",18,0,364,58) then panel("ribbon",18,0,364,58); text("INTERACTION MENU",42,15,25,white) end
    if sv then
        local tp=atlas_regions._sell_title
        if tp and Draw.backend()=="game" then Draw.image(tp,X+0*scale,Y+70*scale,880*scale,99*scale,nil,{0.5/880,0.5/99,879.5/880,98.5/99})
        else rect(0,70,880,99,pink); text("SELL FISH",40,91,52,white) end
    elseif not art("title",0,70,880,99) then rect(0,70,880,99,pink); text("FISHING INVENTORY",40,91,52,white) end
    panel("stats",0,186,978,76)
    panel("list",0,280,978,408)
    panel("detail",998,270,558,418)
    local footer_y = input_test.lure_safe_footer and input_test.rod_equipped and -86 or 714
    panel("footer",0,footer_y,970,75)
    -- Drawn right after the panels, before the texts: the game shows at most 360 script sprites a frame and drops the LAST ones, so the footer and the
    -- confirmation line must never be what is left out.
    if not storage_ok or locked then text("INVENTORY UNAVAILABLE",490,661,21,orange,"center",850)
    elseif sv then
        if sv.confirm then text(sv.confirm,490,661,21,orange,"center",850) end
    elseif confirm_drop then text("PRESS "..IG.action_name("drop",input_device).." AGAIN TO DROP THIS FISH",490,661,21,orange,"center",850) end
    -- Icons come from the shared module: the game's own Xbox/D-pad icons, drawn PlayStation symbols, drawn key caps (input_glyphs.luau).
    local controls={{24,"SELECT","select"},{264,"FISH","fish"},{504,"DROP","drop"},{744,"CLOSE","close"}}
    local iconoff,sepoff,lblw,dis=215,228,nil,nil
    if sv then
        -- SELL FISH footer from the module: 3 items (confirm step) use the wide layout, 4 (choosing fish) and 5 (browsing) are spread over the same footer.
        local f=sv.footer
        controls={}; dis={}
        if #f==3 then
            for i,it in ipairs(f) do controls[i]={24+(i-1)*323,it[1],it[2]} end
            iconoff,sepoff=240,291
        elseif #f==4 then
            for i,it in ipairs(f) do controls[i]={24+(i-1)*235,it[1],it[2]}; dis[i]=not it[3] end
            iconoff,sepoff,lblw=215,222,150
        else
            for i,it in ipairs(f) do controls[i]={24+(i-1)*188,it[1],it[2]}; dis[i]=not it[3] end
            iconoff,sepoff,lblw=172,178,118
        end
    end
    if sv and IG.use_keycap_art then IG.use_keycap_art(true) end
    for i,c in ipairs(controls) do
        text(c[2],c[1],footer_y+25,25,(dis and dis[i]) and muted or white,nil,lblw)
        IG.draw_action(c[3],X+(c[1]+iconoff)*scale,Y+(footer_y+17)*scale,38*scale)
        if i<#controls then rect(c[1]+sepoff,footer_y+19,2,38,muted) end
    end
    if sv and IG.use_keycap_art then IG.use_keycap_art(false) end
    text("STOCK:",42,207,30); text(string.format("%d / %d",fish,MAX_FISH),170,207,30,orange)
    rect(510,204,2,37,muted)
    text("TOTAL VALUE:",733,207,30,white,"right",205); text(total_text(),929,205,34,orange,"right",190)
    if not sv and storage_ok and not locked then
        local key=IG.action_name("prices",input_device)
        rect(998,186,558,76,dark)
        text(pricing.mode=="MARKET" and "US MARKET" or "DEFAULT",1028,210,25,cyan,nil,220)
        text("["..key.."] SWITCH PRICES",1526,212,21,white,"right",265)
    end
    if #rows==0 then
        text("NO FISH IN STOCK",489,445,32,muted,"center",860)
        text("CATCH FISH TO FILL YOUR INVENTORY",1277,430,25,muted,"center",500)
    else
        for i=first,lastrow do
            local row=rows[i]; local ry=310+(i-first)*86
            if i==sel then
                local style=rarity_style(row.rarity)
                local c=style[2]
                if rarity_atlas and Draw.backend()=="game" then
                    local ay=style[1]*100
                    Draw.image(rarity_atlas,X+28*scale,Y+ry*scale,920*scale,80*scale,nil,{0.5/1024,(ay+0.5)/1024,919.5/1024,(ay+79.5)/1024})
                else
                    Draw.round_rect(X+28*scale,Y+ry*scale,920*scale,80*scale,12*scale,c)
                    Draw.round_rect(X+31*scale,Y+(ry+3)*scale,914*scale,74*scale,9*scale,{c[1]*0.22,c[2]*0.22,c[3]*0.22,1})
                end
            end
            if not row.art_i then row.art_i=species_art_index(row.display); row.up=string.upper(row.display); row.qty_text="x"..row.count; row.total_text=money(row.total) end
            if not species_art(thumb_cell(row.art_i),46,ry+19,104,42) then art("fish",50,ry+22,96,39) end
            text(row.up,174,ry+22,31,white,"left",440)
            text(row.qty_text,676,ry+22,31,white,"right",52)
            rect(690,ry+20,2,38,muted)
            text(row.total_text,936,ry+22,32,orange,"right",230)
        end
        if not selected.up then selected.up=string.upper(selected.display) end
        text(selected.up,1277,294,31,white,"center",500)
        if not art("line",1025,351,500,8) then line(1025,351,500,pink) end
        -- v0.28: prefer species atlas for every fish, including Atlantic Spanish Mackerel.
        -- Artwork drawn at 86% of its old size (same aspect) to make room for the extra rows.
        if species_art(detail_cell(selected.art_i),1099,366,357,96) then
        elseif selected.display=="Atlantic Spanish Mackerel" and art("mackerel",1099,368,356,92) then
        elseif selected.display=="Atlantic Spanish Mackerel" then text("FISH",1277,404,36,muted,"center")
        elseif not art("fish",1159,366,236,96) then text("FISH",1277,404,36,muted,"center") end
        local sd=sv and selected.sell
        if sd then
            -- SELL FISH detail: the whole stack (or every fish), same rows as the inventory detail.
            if not selected.rarity_up then selected.rarity_up=selected.is_all and "ALL SPECIES" or string.upper(selected.rarity) end
            local rc=selected.is_all and muted or rarity_style(selected.rarity)[2]
            if sd.label~="" and type(Draw.measure)=="function" then
                -- rarity + quantity/pick note on one line, as the inventory draws "RARITY | FISH n OF m".
                local face="condensed"
                local rkey="S:"..selected.rarity_up..sd.label
                local fit=fit_cache[rkey]
                if not fit then
                    local size=Draw.cap_size(20*scale,face)
                    local rw=Draw.measure(selected.rarity_up,size,face)
                    local tw=Draw.measure(selected.rarity_up..sd.label,size,face)
                    if tw>490*scale and tw>0 then
                        size=size*490*scale/tw
                        rw=Draw.measure(selected.rarity_up,size,face); tw=Draw.measure(selected.rarity_up..sd.label,size,face)
                    end
                    fit={size,rw,tw}
                    if fit_count>600 then fit_cache={}; fit_count=0 end
                    fit_cache[rkey]=fit; fit_count=fit_count+1
                end
                local tx=X+1277*scale-fit[3]/2
                Draw.text(selected.rarity_up,tx,Y+470*scale,{size=fit[1],face=face,align="left",capline=true,color=rc})
                Draw.text(sd.label,tx+fit[2],Y+470*scale,{size=fit[1],face=face,align="left",capline=true,color=(sd.label_on==true) and green or muted})
            else
                text(selected.rarity_up,1277,470,20,rc,"center",490)
            end
            line(1032,494,490,muted)
            text(sd.qty_label or "QUANTITY",1041,505,23,muted); text(sd.qty_text,1510,505,23,white,"right",160)
            text("WEIGHT",1041,533,23,muted); text(sd.weight_text,1510,533,23,sd.weight_known and white or muted,"right",300)
            if pricing.mode=="MARKET" then
                market_details((sd.unweighed or 0) > 0)
            else
                text("BASE PRICE",1041,561,23,muted); text(sd.base_text,1510,561,23,white,"right",230)
                text("WEIGHT BONUS",1041,589,23,muted); text(sd.bonus_text,1510,589,23,sd.bonus_known and green or muted,"right",230)
            end
            line(1032,624,490,muted)
            text(sd.total_label or "TOTAL VALUE",1041,648,26,white,"left",220); text(sd.total_text,1510,636,38,orange,"right",250)
        else
        fish_cursor=math.max(1,math.min(fish_cursor,#selected.fish))
        local entry=selected.fish[fish_cursor]
        if not selected.rarity_up then selected.rarity_up=string.upper(selected.rarity); selected.qty_text="x"..selected.count end
        if not entry.weight_text then
            entry.weight_text=format_weight(entry.lb); entry.price_text=money(entry.price)
            entry.base_text=money(selected.price)
            entry.bonus_text=entry.lb and string.format("+%.1f%%",bonus_percent(entry.lb)) or "N/A"
            entry.of_text=selected.count>1 and string.format("  |  FISH %d OF %d",fish_cursor,selected.count) or ""
            entry.of_cursor=fish_cursor
        end
        local rarity_label=selected.rarity_up
        local weight_label=entry.of_text
        local rarity_color=rarity_style(selected.rarity)[2]
        if type(Draw.measure)=="function" then
            local face="condensed"
            local rkey="R:"..rarity_label..weight_label
            local fit=fit_cache[rkey]
            if not fit then
                local size=Draw.cap_size(20*scale,face)
                local rw=Draw.measure(rarity_label,size,face)
                local tw=Draw.measure(rarity_label..weight_label,size,face)
                if tw>490*scale and tw>0 then
                    size=size*490*scale/tw
                    rw=Draw.measure(rarity_label,size,face)
                    tw=Draw.measure(rarity_label..weight_label,size,face)
                end
                fit={size,rw,tw}; fit_cache[rkey]=fit; fit_count=fit_count+1
            end
            local size,rw,tw=fit[1],fit[2],fit[3]
            local tx=X+1277*scale-tw/2
            Draw.text(rarity_label,tx,Y+470*scale,{size=size,face=face,align="left",capline=true,color=rarity_color})
            Draw.text(weight_label,tx+rw,Y+470*scale,{size=size,face=face,align="left",capline=true,color=muted})
        else
            text(rarity_label..weight_label,1277,470,20,rarity_color,"center",490)
        end
        line(1032,494,490,muted)
        text("QUANTITY",1041,505,23,muted); text(selected.qty_text,1510,505,23,white,"right",120)
        text("WEIGHT",1041,533,23,muted); text(entry.weight_text,1510,533,23,entry.lb and white or muted,"right",300)
        if pricing.mode=="MARKET" then
            market_details(not entry.lb)
        else
            text("BASE PRICE",1041,561,23,muted); text(entry.base_text,1510,561,23,white,"right",230)
            text("WEIGHT BONUS",1041,589,23,muted); text(entry.bonus_text,1510,589,23,entry.lb and green or muted,"right",230)
        end
        line(1032,624,490,muted)
        text("TOTAL VALUE",1041,648,26,white,"left",220); text(entry.price_text,1510,636,38,orange,"right",250)
        end
        if #rows>PAGE_SIZE then text(string.format("%d / %d",sel,#rows),930,657,18,muted,"right") end
    end
end

local function draw_game_prompt(dt)
    if not kit then return end
    -- Always begin a frame so the kit clears any previous overlay pieces.
    local ok, err=pcall(function()
        Draw.begin_frame(dt)
        local source=Draw.font_source()
        if source~=font_logged then font_logged=source; log("HUD font source: "..tostring(source)) end
        if inventory_open and Draw.backend()~="game" then inventory_open=false; log("Inventory closed: game renderer unavailable") end
        if Selling and Selling.busy() and Draw.backend()~="game" then Selling.shutdown(); log("SELL FISH closed: game renderer unavailable") end
        if inventory_open or (Selling and Selling.busy()) then
            local good,why=pcall(draw_inventory_panel)
            if not good then
                inventory_open=false; menu_error=true; log("Inventory display failed: "..tostring(why))
                if Selling and Selling.busy() then Selling.shutdown() end
            end
        end
        local text,key,done=prompt_text()
        -- v0.36.9: no KEEP prompt over the cinematic (the scene owns the screen until it ends)
        if text and input_test.keep_scene and input_test.keep_scene.busy() then text=nil end
        if text then
            local right=Draw.width()-RIGHT_INSET
            local size=Draw.cap_size(CAP_HEIGHT,"heavy")
            local x=key and right-KEY_WIDTH-8 or right
            local opts={size=size,face="heavy",align="right",capline=true,color={255,255,255,1}}
            -- Thin dark edge, as on the original white-on-scene text.
            local black={size=size,face="heavy",align="right",capline=true,color={0,0,0,0.75}}
            for _,d in ipairs({{-1,0},{1,0},{0,-1},{0,1}}) do
                Draw.text(text,x+d[1],CAP_Y+d[2],black)
            end
            Draw.text(text,x,CAP_Y,opts)
            if key then
                local kx,ky=right-KEY_WIDTH,CAP_Y-(KEY_HEIGHT-CAP_HEIGHT)/2
                local cx,cy=kx+KEY_WIDTH/2,ky+KEY_HEIGHT/2
                if done then
                    -- Completion: solid light disc with a soft glow, glyph gone.
                    local t=math.max(0,math.min(1,flash/FLASH_SECONDS))
                    Draw.shape("soft",cx-30,cy-30,60,60,{255,255,255,0.55*t})
                    Draw.shape("circle",cx-19,cy-19,38,38,{255,255,255,1})
                    Draw.shape("circle",cx-16,cy-16,32,32,{236,236,240,1})
                else
                    -- Reference: dark outer outline, pale ring, dark separation,
                    -- pale centre disc and dark glyph (H retained for keyboard).
                    Draw.shape("circle",cx-18,cy-18,36,36,{23,27,27,1})
                    Draw.shape("circle",cx-16,cy-16,32,32,{181,193,192,1})
                    Draw.shape("circle",cx-13.5,cy-13.5,27,27,{32,37,37,1})
                    Draw.shape("circle",cx-11.5,cy-11.5,23,23,{238,242,240,1})
                    local on_pad=hold_source=="pad" or (hold_source==nil and input_device=="pad")
                    IG.symbol(on_pad and "A" or "H",cx,cy,7.5,{24,28,28,1},{238,242,240,1},on_pad and "pad" or "keyboard")
                    arc(cx,cy,14.8,math.min(1,hold_elapsed/HOLD_SECONDS),2.5,{255,255,255,1})
                end
            end
        end
        if Selling and Selling.card and Selling.card.caught then
            -- v0.34.8: the FISH CAUGHT card, for exactly as long as KEEP / THROW BACK are available (not timed): gone the frame the keep completes, the fish is thrown back or the catch ends
            local show=active and confirmed and active_model and outcome==nil and not decided and keep_ready() and not inventory_open and not Selling.busy() and not Selling.card.active()
            if show then
                local m=active_model; local nm=species(m); local ec=fish_info(m)
                local w=valid_lb(active_weight) and active_weight or nil
                Selling.card.caught(dt,{name=nm,art=species_art_index(nm),badge=rarity_style(ec.rarity)[1],weight_text=w and format_weight(w) or "N/A",
                    value_text=money(price_for(ec,w)),stock_text=string.format("%d in stock",fish)})
            elseif Selling.card.caught_active() then
                Selling.card.caught(dt,nil,outcome=="kept" and "kept" or outcome=="released" and "thrown back" or (not active or not confirmed) and "catch ended or interrupted" or "menu or another card open")
            end
        end
        if Selling and Selling.card then Selling.card.draw(dt) end -- last: it only draws when the frame has room (otherwise the sale shows as a plain notice)
        Draw.end_frame()
    end)
    if not ok then
        pcall(Draw.end_frame)
        kit=false
        log("Native-look HUD disabled: "..tostring(err))
        if active and not decided then notice("H / A HOLD TO KEEP | THROW BACK",7) end
    end
end
-- Fallback: plain overlay beside the original prompt if the kit is missing.
-- This does NOT have the native game font. Never capture input here.
local overlay_ready=false
if type(vise.ui)=="table" and type(vise.ui.on_hud)=="function" and type(vise.ui.draw_text)=="function" then
    local ok,err=pcall(vise.ui.on_hud,function()
        if kit then return end
        local text,key=prompt_text()
        if not text then return end
        local w,h=2560,1440
        if type(vise.ui.viewport_size)=="function" then
            local good,vw,vh=pcall(vise.ui.viewport_size)
            if good and type(vw)=="number" and type(vh)=="number" and vw>0 and vh>0 then w,h=vw,vh end
        end
        local scale=h/1080
        local x,y=w-(RIGHT_INSET+125)*scale,(CAP_Y-1)*scale
        local label=key and (text..(" [HOLD "..IG.action_name("keep",input_device).."] ")..string.format("%d%%",math.floor(100*hold_elapsed/HOLD_SECONDS))) or text
        vise.ui.draw_text(x+1,y+1,label,0,0,0,1)
        vise.ui.draw_text(x,y,label,1,1,1,1)
    end)
    overlay_ready=ok and err~=false
end
hud_ready=kit or overlay_ready
log(kit and "Native-look HUD kit available" or ("Native-look HUD unavailable: "..tostring(Draw)))
-- Same build-1.0.2.1 action hashes and signature as VISE's ui_kit_game.luau.
-- Per-frame disable only; no permanent game control changes. Includes phone.
local MENU_BLOCK={0x4CF871D0,0x0F39B3D4,0x972F8D1E,0xE8342FF2,0x580C4473,
    0xF1301666,0xAC4BD4F1,0xD9D0E1C0,0x8FFC75D6,0xCEFD9220,0x07CE1E61,
    0xF84FA74F,0xB2F377E8,0xE30CD707,0xDE794E3E,0xDB096B85,0x06052D11,
    0x7DCA9C75,0xB73BCA77,0xF19BE385,0x9469BE68,0xCEE12B50,0xD0842EDF,
    0xF78D7337,0x7F8D09B8,0x9959A6F0,0xF8982F00,0xF63A17F9,0x26A18F47,
    0x09A92B8B,0xF6BB7378,0x424BD2D2,0xFEFAB9B4,0x63A0D258,0x65D24C98,
    0x22E0F7E7,0x9785CE13,0x889A626F,0x4D8FB4C1,0xFDA83190}
-- v0.32.2: while the inventory is open, ALSO switch off every game-pad action VISE's UI kit knows (all aliases of D-pad, A, B, X, Y, LB, RB;
-- ui_kit_game.luau, build 1.0.2.1), because lure switching and similar fishing actions share them. Only verified VISE hashes and the verified
-- PAD::DISABLE_CONTROL_ACTION / ENABLE_CONTROL_ACTION / IS_CONTROL_PRESSED natives are used. It stops the moment the inventory closes.
local EXT_BLOCK={}
local PAD_READ_HASHES={}
-- v0.32.3: the game's own lure-switch / cast / reel control action hashes, once learned. EMPTY on purpose: none is named anywhere in VISE and
-- none is guessed here. The native_watch diagnostic (tools/lure_watch.py, see INSTALL.txt) logs the game's prompt set-up, which includes the
-- control action of the lure prompt. Paste the value(s) here, e.g. {0x12345678}. They are disabled ONLY while the inventory is open (same
-- DISABLE_CONTROL_ACTION as the rest) and released on the next tick after it closes. Nothing else is blocked on their account.
local LURE_BLOCK_ACTIONS={}
local LURE_CONFIGURED={}
do
    local seen={}
    for _,h in ipairs(MENU_BLOCK) do seen[h]=true end
    for _,b in ipairs({"DPAD_UP","DPAD_DOWN","DPAD_LEFT","DPAD_RIGHT","A","B","X","Y","LB","RB"}) do
        for _,h in ipairs(GAME_PAD_ACTIONS[b] or {}) do
            PAD_READ_HASHES[#PAD_READ_HASHES+1]=h
            if not seen[h] then seen[h]=true; EXT_BLOCK[#EXT_BLOCK+1]=h end
        end
    end
    -- v1.0.0 / input 2.4: cover is already in MENU_BLOCK; re-enable it
    -- for the short read window just like RB/D-pad aliases, then block
    -- it again on the same tick. No new gameplay action is blocked.
    if type(IG.CHORD_R1_COVER)=="number" and seen[IG.CHORD_R1_COVER] then
        PAD_READ_HASHES[#PAD_READ_HASHES+1]=IG.CHORD_R1_COVER
    end
    for _,h in ipairs(LURE_BLOCK_ACTIONS) do
        if type(h)=="number" and h>=0 and h<=0xFFFFFFFF and h==math.floor(h) then
            if not seen[h] then seen[h]=true; EXT_BLOCK[#EXT_BLOCK+1]=h; LURE_CONFIGURED[#LURE_CONFIGURED+1]=h end
        else vise.log("[Fishing Reimagined v1.0.0] LURE_BLOCK_ACTIONS: ignored invalid entry "..tostring(h)) end
    end
end
local ext_active, ext_failed, ext_logged = false, false, false
local close_guard=0
-- Disabling is per frame. Our own pad reads happen at the start of the tick, so re-enable the actions we read first, then read, then disable again.
-- v1.0.0 (input recovery): this also applies during the close guard (the ticks after the inventory closes, when the menu actions are still disabled each frame): before, the reads were only
-- re-enabled while the panel was open, so R1 / D-pad Left could not be read for those ticks after closing.
local function ext_enable_reads()
    if not (ext_active or close_guard>0) or ext_failed or not game_pad_api or IG.connected() then return end
    for _,h in ipairs(PAD_READ_HASHES) do pcall(vise.native.call,"PAD::ENABLE_CONTROL_ACTION","i32,u32->",0,h) end
end
local block_failed=false
local block_logged=false
local function block_menu_controls(extended)
    if extended and not ext_failed then
        for _,h in ipairs(EXT_BLOCK) do
            local ok,err=pcall(vise.native.call,"PAD::DISABLE_CONTROL_ACTION","i32,u32,b->",0,h,false)
            if not ok then ext_failed=true; log("INVENTORY INPUT BLOCK FAILED: "..tostring(err)); break end
        end
        ext_active=not ext_failed
        if ext_active and not ext_logged then
            ext_logged=true
            log(string.format("INVENTORY INPUT BLOCK: %d menu/gameplay actions + %d more actions (%d configured lure/fishing) while the inventory is open (released on close)",#MENU_BLOCK,#EXT_BLOCK,#LURE_CONFIGURED))
        end
    end
    if block_failed then return end
    for _,h in ipairs(MENU_BLOCK) do
        local ok,err=pcall(vise.native.call,"PAD::DISABLE_CONTROL_ACTION","i32,u32,b->",0,h,false)
        if not ok then
            block_failed=true; log("MENU CONTROL BLOCK FAILED: "..tostring(err)); return
        end
    end
    if not block_logged then block_logged=true; log("MENU CONTROL BLOCK: active (phone included)") end
end
-- v1.0.0 (shortcut diagnostics): every open / close says WHY, and the input state is written for the first dozen toggles and then every tenth (never more than 60 lines
-- in a session), so a shortcut that stops answering shows what the buttons were reading. State lives in input_test (the main chunk is near its local limit).
input_test.inv={opens=0,closes=0,notes=0,lines=0,swallowed=0,by={}}
input_test.inv_swallow=function(why)
    local iv=input_test.inv; iv.swallowed=iv.swallowed+1
    if iv.swallowed<=8 or iv.swallowed%20==0 then log("INVENTORY SHORTCUT seen but not used: "..why.." (count "..iv.swallowed..")") end
end
input_test.inv_note=function(tag)
    local iv=input_test.inv
    iv.notes=iv.notes+1
    if not (IG.input_state and iv.lines<60 and (iv.notes<=12 or iv.notes%10==0)) then return end
    iv.lines=iv.lines+1
    log("INVENTORY INPUT STATE ("..tag..") | "..IG.input_state())
end
local function close_inventory(why)
    inventory_open=false; confirm_drop=nil; close_guard=10
    why=why or "unspecified"
    local iv=input_test.inv; iv.closes=iv.closes+1; iv.by[why]=(iv.by[why] or 0)+1
    log("INVENTORY PANEL CLOSED ("..why..")")
    input_test.inv_note("closed: "..why)
end
local function toggle_inventory(via)
    if inventory_open then close_inventory(via or "toggle")
    elseif active and confirmed then notice("Finish fishing before opening inventory")
    elseif kit and not menu_error and type(Draw.backend)=="function" and Draw.backend()=="game" then
        inventory_open=true; inventory_selection=1; fish_cursor=1; confirm_drop=nil; close_guard=0; log("INVENTORY PANEL OPEN ("..input_device..")")
        input_test.inv.opens=input_test.inv.opens+1
        input_test.inv_note("opened via "..(via or "toggle"))
    else notice(string.format("Fish: %d/%d | Value: $%d",fish,MAX_FISH,stock_value(stock))) end
end
-- v0.33 Kenton fish selling (scripts/lib/fish_selling.luau). The world prompt is the game's own (VISE's shared prompt module); the panel is drawn by this script.
-- The settings live here, inside a block, so the script's top-level local count does not grow.
;(function() -- its own function: block locals would count against the main chunk's 200-local limit
    local ok_sell, mod = pcall(require, "fish_selling")
    if ok_sell and type(mod)=="table" then Selling=mod else log("Selling module unavailable: "..tostring(mod)) end
    -- KENTON_MODEL: model hash of the shop Kenton: VISE's catalogue entry cs_kenton_rees, confirmed in game (v0.34.3 log: the interaction target matched it). Players need set nothing.
    local KENTON_MODEL = {"0xA27C3730945B0C1C"}
    local KENTON_POS = nil           -- optional: {x=..., y=..., z=..., r=3.0}: a ped that is not a fish standing there counts as Kenton whatever its model
    local KENTON_RADIUS = SETTINGS.kenton_radius -- metres on the ground (verified in game at 2.5; a ped more than 3 m above or below you does not count)
    local KENTON_PROMPT_HEIGHT = 0.0 -- metres above Kenton's origin the prompt floats at
    local SELL_PROMPT_TEXT = SETTINGS.prompt_text
    local PAY_BUCKET = SETTINGS.pay_bucket -- "WALLET" (on-hand cash) or "BANK": where sales are paid
    local RESOLVE_PENDING_SALE = nil   -- only if recovery says the balance matches neither case: "PAID" or "UNPAID" (once you know which)
    if Selling then
        local function plan(list)
            local by_key={}
            for _,e in ipairs(list) do
                local g=by_key[e.key]
                if not g then g={weighed={},plain=0}; by_key[e.key]=g end
                if e.lb then g.weighed[#g.weighed+1]=e else g.plain=g.plain+1 end
            end
            local next_stock=copy_stock(); local next_weights=copy_weights()
            local removed=0
            for k,g in pairs(by_key) do
                local have=next_stock[k] or 0
                local n=#g.weighed+g.plain
                if n>have then return nil,"INVENTORY CHANGED" end
                local w=next_weights[k]
                if #g.weighed>0 then
                    if not w then return nil,"INVENTORY CHANGED" end
                    local seen={}
                    table.sort(g.weighed,function(a,b) return a.idx>b.idx end) -- highest slot first keeps lower slots valid
                    for _,e in ipairs(g.weighed) do
                        if seen[e.idx] or w[e.idx]~=e.lb then return nil,"INVENTORY CHANGED" end
                        seen[e.idx]=true
                        table.remove(w,e.idx)
                    end
                end
                local left=have-n
                if w and #w>left then return nil,"INVENTORY CHANGED" end
                if w and #w==0 then next_weights[k]=nil end
                next_stock[k]=left>0 and left or nil
                if left==0 then next_weights[k]=nil end
                removed=removed+n
            end
            return {stock=next_stock,weights=next_weights,removed=removed}
        end
        Selling.configure({
            kenton_model=KENTON_MODEL, radius=KENTON_RADIUS, prompt_height=KENTON_PROMPT_HEIGHT, prompt_text=SELL_PROMPT_TEXT,
            kenton_pos=KENTON_POS or false, prompt_anchor=SETTINGS.prompt_anchor,
            shop_pos={x=SETTINGS.shop_x, y=SETTINGS.shop_y, z=SETTINGS.shop_z}, prompt_lift=SETTINGS.prompt_height, require_kenton=SETTINGS.require_kenton,
            pay_bucket=PAY_BUCKET, resolve_pending=RESOLVE_PENDING_SALE or false,
            api={
                log=log, notice=notice, money=money, format_weight=format_weight, draw=kit and Draw or nil,
                -- the FISH SOLD card: a sold fish's species name (from its model key), and a species' artwork cell and rarity badge (the inventory's own tables)
                glyphs=IG,
                card_cfg={width=SETTINGS.card_width, top=SETTINGS.card_top, right=SETTINGS.card_right, seconds=SETTINGS.card_seconds},
                entry_name=function(e) local m=tonumber(e.key,16); return named(m) and species(m) or "Unknown fish" end,
                species_info=function(name) local ec=economy[name] or unknown_economy; return {art=species_art_index(name), rarity=rarity_style(ec.rarity)[1]} end,
                rows=function() return stock_rows() end,
                plan=plan,
                apply=function(pl)
                    if not persist(pl.stock,false,pl.weights) then return false end
                    stock=pl.stock; weights=pl.weights; fish=fish-pl.removed
                    return true
                end,
                lock=function(why) locked=true; log("SELLING LOCKED: "..tostring(why)) end,
                unlock=function() locked=false; log("SELLING UNLOCKED: the unfinished sale is settled") end,
                save_now=function() return persist(stock,false,weights) end,
                is_fish_model=function(lo) return known[lo]~=nil end,
                available=function(busy)
                    if locked then return false,(Selling and Selling.recovery_text and Selling.recovery_text()) or "SELLING LOCKED: RESTART THE SCRIPT" end
                    if not storage_ok then return false,"INVENTORY STORAGE UNAVAILABLE" end
                    if active and confirmed then return false,"FINISH FISHING FIRST" end
                    if inventory_open and not busy then return false,"CLOSE THE INVENTORY FIRST" end
                    return true
                end,
                before_open=function() cancel_hold(); log("SELL FISH panel opened ("..input_device..")") end,
                after_close=function() close_guard=10; cancel_hold() end,
            },
        })
        if input_test.pending_txn~=nil then Selling.restore(input_test.pending_txn); input_test.pending_txn=nil end
    end
end)()
log("Loaded | H or A/X hold 1.5s keep | R or B/Circle native release | F11 or RB+D-pad Left inventory | arrows/D-pad select | Del or Y/Triangle twice drop | SELL FISH prompt when you walk up to Kenton ("..SETTINGS.kenton_radius.." m)")
;(function() for _,n in ipairs(SETTINGS.notes) do log("SETTINGS: "..n) end end)()
log("Controller polling: direct="..tostring(direct_pad_api).." game-action fallback="..tostring(game_pad_api))
log("Input module: "..tostring(IG.VERSION or "fallback"))
if not hold_api and not pad_api then log("Held input API unavailable; keeping disabled") end
-- v0.35.2: why KEEP is not available right now (diagnostics only) and the remembered input device (a small separate storage key; the inventory and payment keys are untouched).
input_test.why=function()
    if not active then return "no active catch" elseif not confirmed then return "catch not confirmed yet"
    elseif not keep_ready() then return "KEEP not ready (prompt delay)" elseif decided then return "already decided ("..tostring(outcome)..")"
    elseif fish>=MAX_FISH then return "inventory full" elseif not storage_ok then return "storage unavailable" elseif locked then return "selling locked"
    elseif inventory_open then return "inventory open" end
    return nil
end
input_test.pref_key="fishing_input_pref_v1"
input_test.pref_saved=nil
input_test.pref_cand,input_test.pref_since=nil,0
-- v0.35.3: the device is written only after it has stayed the same for 400 ticks (about 10 s). The v0.35.3 log wrote on every flip (a stray key press, a D-pad edge): 8 writes in 5 minutes.
input_test.save_pref=function(dev)
    if dev~="pad" and dev~="keyboard" then return end
    if input_test.pref_cand~=dev then input_test.pref_cand=dev; input_test.pref_since=ticks; return end
    if ticks-input_test.pref_since<400 or input_test.pref_saved==dev then return end
    -- keyboard is the default start: with nothing stored, a keyboard session writes nothing (storage stays untouched unless a pad was used)
    if input_test.pref_saved==nil and dev=="keyboard" then input_test.pref_saved=dev; return end
    input_test.pref_saved=dev
    if type(vise.storage)=="table" and type(vise.storage.set)=="function" then
        local ok=pcall(vise.storage.set,input_test.pref_key,{version=1,device=dev})
        if ok then log("INPUT | remembered device: "..dev) end
    end
end
vise.on_tick(function(_dt)
    ticks=ticks+1
    local dt=type(_dt)=="number" and _dt or 0
    local h_now=down("H",0x48)
    local h_edge=h_now and not h_previous
    h_previous=h_now
    ext_enable_reads(); ext_active=false
    local pad_changed=IG.poll(dt)
    pad_connected=IG.connected(); game_pad_fallback=IG.fallback(); pad_family=IG.raw_type()
    if pad_changed then
        if hold_source=="pad" then cancel_hold() end
        local report=IG.report()
        if report then log(report) end
    end
    local function press(k) return vise.input.just_pressed(k)==true end
    local f11=press("F11")
    local up=press("UP") or press("PAGEUP")
    local dn=press("DOWN") or press("PAGEDOWN")
    local drop=press("DELETE")
    local back=press("BACKSPACE")
    local release=press("R")
    -- v1.0.0 fix: R1/RB held + a NEW D-pad Left press. input_glyphs decides it (R1 from the game action or its unbound read, either order within 0.15 s, keyboard echo never counts).
    local chord_edge,chord_how=false,nil
    if IG.chord_update then chord_edge,chord_how=IG.chord_update("RB","DPAD_LEFT") end
    -- The game binds keys and the mouse to the same actions the pad uses, and VODKA may mirror keys onto a virtual pad. The module therefore
    -- drops only a pad press that starts together with a key or mouse press (its echo); held keys decide nothing, and a genuine
    -- controller press is never refused. pad_now/pad_edge are already filtered that way.
    local switch_prices=inventory_open and press("P")
    local keyboard_hint=switch_prices or h_edge or release or f11 or up or dn or drop or back or press("LEFT") or press("RIGHT")
    input_device=IG.update(dt,keyboard_hint,chord_edge,pad_changed)
    if IG.seen_input and IG.seen_input() then input_test.save_pref(input_device) end
    if ticks%8==0 then poll() end
    if input_test.keep_scene then
        input_test.keep_scene.watch_tick()
        -- v0.36.9: while a held catch waits for its decision the surroundings are surveyed in small steps (nothing is created, nothing moves); the plan is revalidated when KEEP completes
        if input_test.keep_scene.prepare_tick then input_test.keep_scene.prepare_tick(active and confirmed and not decided and true or false) end
    end
    if input_test.keep_scene and input_test.keep_scene.busy() then
        if chord_edge or f11 then input_test.inv_swallow("the KEEP cinematic is running") end
        input_test.keep_scene.tick(); cancel_hold(); draw_game_prompt(dt); return
    end
    if Selling then
        local sbusy=Selling.busy()
        local sin=nil
        if sbusy then
            sin={up=up or pad_edge.DPAD_UP, dn=dn or pad_edge.DPAD_DOWN, accept=press("RETURN") or pad_edge.A, back=back or f11 or pad_edge.B,
                left=press("LEFT") or pad_edge.DPAD_LEFT, right=press("RIGHT") or pad_edge.DPAD_RIGHT, mark=press("TAB") or pad_edge.Y}
            -- v0.34.6: the device is never decided from the confirm press here (a mirrored RETURN beside a pad A flashed keyboard hints); input_glyphs decides it
        end
        if Selling.tick(dt,sin) then
            if chord_edge or f11 then input_test.inv_swallow("the SELL FISH panel is open") end
            block_menu_controls(true); cancel_hold(); draw_game_prompt(dt); return
        end
    end
    if inventory_open and active and confirmed then close_inventory("a catch started"); close_guard=0 end
    local was_open=inventory_open
    if f11 or chord_edge then
        if not f11 then input_device="pad"; log("INVENTORY SHORTCUT: RB/R1 + LEFT directional arrow | "..tostring(chord_how)) end
        toggle_inventory(f11 and "F11" or "controller shortcut")
    elseif inventory_open then
        if back or (pad_edge.B) then close_inventory(back and "BACKSPACE" or "controller B / Circle")
        elseif switch_prices or pad_edge.X then pricing.toggle()
        elseif up or (pad_edge.DPAD_UP) then inventory_selection=math.max(1,inventory_selection-1); fish_cursor=1; confirm_drop=nil
        elseif dn or (pad_edge.DPAD_DOWN) then inventory_selection=math.min(math.max(1,#stock_rows()),inventory_selection+1); fish_cursor=1; confirm_drop=nil
        elseif press("LEFT") or (pad_edge.DPAD_LEFT) then
            local row=selected_row(); local n=row and #row.fish or 0
            if n>0 then fish_cursor=(math.min(fish_cursor,n)-2)%n+1 end
            confirm_drop=nil
        elseif press("RIGHT") or (pad_edge.DPAD_RIGHT) then
            local row=selected_row(); local n=row and #row.fish or 0
            if n>0 then fish_cursor=math.min(fish_cursor,n)%n+1 end
            confirm_drop=nil
        elseif drop or (pad_edge.Y) then
            local row=selected_row()
            if row then
                local at=math.min(fish_cursor,#row.fish)
                local token=row.id..":"..tostring(at)
                if confirm_drop==token then confirm_drop=nil; remove_fish(row,row.fish[at]); fish_cursor=1
                else confirm_drop=token end
            end
        end
    elseif release or (pad_edge.B) then
        -- Observe native throw back, do not inject or block it during fishing.
        cancel_hold()
        if active and not decided then
            local h,m,good=observe()
            if good and h==active and m==active_model then
                decided=true; outcome="released"; log("Release observed; catch not kept; waiting for disappearance")
            end
        end
    end
    if inventory_open or (close_guard>0 and not (active and confirmed)) then
        block_menu_controls(inventory_open)
        if not inventory_open then
            close_guard=close_guard-1
            -- The final guard tick also blocked cover (in MENU_BLOCK).
            -- Let the next tick re-enable the read actions once, even
            -- though the guard has ended. This avoids a sticky cover
            -- disable while preserving all ten guarded ticks.
            if close_guard==0 then ext_active=true end
        end
    else close_guard=0 end
    local eligible=active and confirmed and keep_ready() and not decided and fish<MAX_FISH and storage_ok and not locked and not inventory_open and not was_open
    IG.watch("A",not not eligible); IG.watch("B",not not (active and confirmed))
    local a_now=pad_now.A
    local a_edge=a_now and pad_edge.A
    local releasing=down("R",0x52) or pad_now.B
    if input_test.diagnostics and (active or inventory_open) then
        local state=string.format("mode=%s raw_A=%s accepted_A=%s edge_A=%s raw_B=%s eligible=%s holding=%s releasing=%s menu=%s rod=%s backend=%s",input_device,tostring(IG.raw_now and IG.raw_now.A),tostring(a_now),tostring(a_edge),tostring(IG.raw_now and IG.raw_now.B),tostring(not not eligible),tostring(holding),tostring(not not releasing),tostring(inventory_open),tostring(input_test.rod_equipped),tostring(pad_family))
        if state~=input_test.last then log("INPUT325 "..state); input_test.last=state end
    else input_test.last=nil end
    -- v0.35.2: the hold runs on measured time. hdt is the time between two polls from vise.perf.now_ms (clamped to 0.25 s by input_glyphs); the host dt is the fallback.
    -- Both are summed for the log, so a host dt that disagrees with the clock shows up as KEEPHOLD real= vs host=.
    local hdt=(IG.real_dt and IG.real_dt>0 and IG.real_dt<=0.25) and IG.real_dt or ((IG.gap and IG.gap>0.25) and IG.gap or dt)
    if holding then input_test.hold_host=(input_test.hold_host or 0)+dt end
    if not eligible or releasing or hdt<=0 or hdt>0.25 then
        if holding and input_test.diagnostics then
            local why=not eligible and ("not eligible: "..tostring(input_test.why())) or releasing and "THROW BACK pressed" or "tick gap "..string.format("%.3f",hdt).." s"
            log(string.format("KEEPHOLD | cancelled (%s) | source=%s | real=%.3f s host=%.3f s of %.1f s",why,tostring(hold_source),hold_elapsed,input_test.hold_host or 0,HOLD_SECONDS))
        end
        cancel_hold(); input_test.hold_host=nil
    else
        -- a pad hold survives a 0.12 s gap in the read (a game-action read can drop a sample) but ends as soon as the button is let go
        if holding and ((hold_source=="keyboard" and not h_now) or (hold_source=="pad" and not (a_now or IG.held_recent("A",0.12)))) then
            if input_test.diagnostics then log(string.format("KEEPHOLD | released early | source=%s | real=%.3f s host=%.3f s of %.1f s",tostring(hold_source),hold_elapsed,input_test.hold_host or 0,HOLD_SECONDS)) end
            cancel_hold(); input_test.hold_host=nil
        end
        local started=false
        if not holding and ((hold_api and h_edge) or (pad_api and a_edge)) then
            hold_source=h_edge and "keyboard" or "pad"; input_device=hold_source
            holding=true; hold_elapsed=0; started=true; input_test.hold_host=0
            if input_test.diagnostics then log(string.format("KEEPHOLD | started | source=%s | via=%s",hold_source,tostring(IG.raw_source and IG.raw_source.A or "?"))) end
        end
        if holding then
            if not started then hold_elapsed=hold_elapsed+hdt end
            if hold_elapsed>=HOLD_SECONDS then
                if input_test.diagnostics then log(string.format("KEEPHOLD | complete | source=%s | real=%.3f s host=%.3f s",tostring(hold_source),hold_elapsed,input_test.hold_host or 0)) end
                local was_decided=decided
                keep(); cancel_hold(); input_test.hold_host=nil
                if decided and not was_decided and outcome=="kept" then flash=FLASH_SECONDS end
            end
        end
    end
    if flash>0 then flash=math.max(0,flash-((dt>0 and dt<0.25) and dt or 0.016)) end
    if not hud_ready and not keep_notified and not decided and keep_ready() and active_model then
        keep_notified=true
        notice(species(active_model).." | HOLD "..IG.action_name("keep",input_device).." TO KEEP ("..money(price_for(fish_info(active_model),active_weight))..") | THROW BACK",7)
    end
    draw_game_prompt(_dt)
end)
