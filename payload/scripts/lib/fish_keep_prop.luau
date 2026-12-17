-- LikesMod Fishing Reimagined v1.0.0: temporary props for the KEEP cinematic.
--   CONTAINER (default on; keep_scene.prop = false turns it off; the internal kind is still called "bag"): an existing Rockstar fishing cooler on the deck to Jason's right, clear of his feet. v0.36.6 walks a list
--        of original Rockstar models and uses the first one this game build reports as present (STREAMING::IS_MODEL_IN_CDIMAGE) and valid (STREAMING::IS_MODEL_VALID) AND that finishes loading; the last entry is
--        the duffel of v0.36.5, so the scene never runs worse than before. keep_scene.container_model = "<model name>" puts one model of your choice first. It fades in, stays through the whole close-up AND the
--        blended return, then fades out and is deleted.
--   FISH (EXPERIMENTAL, OFF unless keep_scene.fish_prop_model = "<model name>"): a temporary fish that starts at Jason's right hand when the native release is confirmed and drops into the bag along a short
--        arc, then is deleted inside the bag. VISE's docs give no fish model name or 64-bit key, and the game's fish species are known here only by 32-bit hashes, so a model name must be supplied by you.
-- Cosmetic only: no inventory, no animation, no task call, no attachment. One bag and one fish at most; a spawn is refused while a previous one still exists; everything is deleted on abort and on unload.
-- Pattern from fish_animprobe's bag test: VISE::_CREATE_OBJECT is asynchronous (the handle is found afterwards with GET_CLOSEST_OBJECT_OF_TYPE); deletion is OBJECT::DELETE_OBJECT with a handle buffer, verified by DOES_ENTITY_EXIST.
-- Confirmed in game (v0.36.4 video): the bag appears and the scene runs. NOT verified: the new bag position, the fade (SET_ENTITY_ALPHA), any fish model, the fish arc.
local M = { version = "1.0.0" }
-- Container candidates in order. All names come from the SixNG model export of this game build; the key (MurmurHash3-64 of the lowercase name) is computed in game by vise.mm3_64 and checked offline by tests/mm3_ref.py.
-- 'solid' = a hard cooler: it gets its heading set and is frozen. The duffel keeps the v0.36.5 behaviour exactly.
-- NOT verified: which of these the original fishing mission uses (its script holds no model name). Only the duffel and the fish cooler BAG have been confirmed present in game so far (v0.35.1 probe).
local CONTAINERS = {
    { name = "prop_am_coolbox_fish_01a", solid = true },
    { name = "prop_am_con_bag_player_fish_cooler_01a", solid = false },
    { name = "prop_am_ice_cooler_01a", solid = true },
    { name = "prop_am_con_bag_player_duffle_01a", solid = false, fallback = true },
}
local LOAD_LIMIT_S = 6.0                                                   -- a candidate that has not loaded after this long is skipped
local FIND_RADIUS, REFUSE_RADIUS = 1.0, 2.0
local LATE_S, DELETE_RETRY_S, DELETE_GIVE_UP_S = 8.0, 2.0, 6.0
local FADE_IN_S, FADE_OUT_S = 0.25, 0.35
local FISH_FLIGHT_S, FISH_INSIDE_DZ = 0.60, 0.18   -- the fish reaches the inside of the bag (0.18 m above the deck) after this long
local models = { bag = { state = "idle", idx = 1 }, fish = { state = "idle" } }   -- model loading state per kind
local ents = { bag = nil, fish = nil }                                    -- live records: { kind, state, obj, pos, t0, rm_at, fade, del }
local override = nil

local function log(m) vise.log("[Fishing KEEP Prop v1.0.0] " .. m) end
local function call(name, sig, ...)
    local ok, a = pcall(vise.native.call, name, sig, ...)
    if not ok then log(name .. " failed: " .. tostring(a)); return false, nil end
    return true, a
end
local function read(name, sig, ...) local ok, a = call(name, sig, ...); if ok then return a end end
local function clock() return vise.perf.now_ms() / 1000 end
local function valid(h) return type(h) == "string" and #h == 16 and vise.native.handle_valid(h) end
local function exists(h) return valid(h) and read("ENTITY::DOES_ENTITY_EXIST", "h->b", h) == true end
local function key_of(name) if type(name) ~= "string" or name == "" then return nil end; local ok, k = pcall(vise.mm3_64, name); if ok and type(k) == "string" then return k end end
local function settings()
    local ok, mod = pcall(require, "fishing_business_settings")
    if ok and type(mod) == "table" and type(mod.keep_scene) == "table" then return mod.keep_scene end
    return {}
end
local function candidates()
    local list, first = {}, settings().container_model
    if type(first) == "string" and first ~= "" then list[#list + 1] = { name = first, solid = true, custom = true } end
    for _, c in ipairs(CONTAINERS) do if c.name ~= first then list[#list + 1] = c end end
    return list
end
local function current_candidate() local m = models.bag; return m.list and m.list[m.idx] end
local function name_of(kind)
    if kind == "bag" then local c = current_candidate(); if c then return c.name end; local l = candidates(); return l[1] and l[1].name end
    local n = settings().fish_prop_model; if type(n) == "string" and n ~= "" then return n end end

function M.enabled() if override ~= nil then return override end; return settings().prop ~= false end
function M.container_solid() local c = ents.bag and ents.bag.solid; return c == true end
function M.fish_enabled() return name_of("fish") ~= nil end
function M.toggle() override = not M.enabled(); log("BAG PROP " .. (override and "ON" or "OFF") .. " for this session"); return override end
function M.label() return M.enabled() and "ON" or "OFF" end
function M.status() return ents.bag and ents.bag.state or "none", ents.fish and ents.fish.state or "none" end

local function delete_now(h) local b = buffer.create(16); buffer.writestring(b, 0, h); call("OBJECT::DELETE_OBJECT", "buf->", b) end
local function alpha(e, v) if e.obj and not e.no_alpha then local ok = call("ENTITY::SET_ENTITY_ALPHA", "h,i32,b->", e.obj, v, false); if not ok then e.no_alpha = true end end end

-- Requests a model once. Called every frame; does its work once per kind. The container walks its candidate list: a name that is absent, invalid or that does not load in LOAD_LIMIT_S is skipped.
local function next_candidate(m, why)
    local c = current_candidate()
    log(string.format("CONTAINER MODEL SKIPPED | %s | %s", c and c.name or "?", why))
    if c and m.key then call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", m.key) end
    m.idx, m.key, m.state = m.idx + 1, nil, "idle"
end
local function ensure_model(kind)
    local m = models[kind]
    if m.state ~= "idle" then return end
    if kind == "bag" and not m.list then m.list = candidates(); m.idx = 1 end
    while true do
        local c = kind == "bag" and current_candidate() or nil
        if kind == "bag" and not c then m.state = "missing"; log("CONTAINER | no candidate model could be used: this scene runs without a container"); return end
        local name = name_of(kind)
        local k = key_of(name)
        local incd = k and read("STREAMING::IS_MODEL_IN_CDIMAGE", "u64->b", k)
        local val = k and read("STREAMING::IS_MODEL_VALID", "u64->b", k)
        if not k then
            if kind == "bag" then next_candidate(m, "model key unavailable") else m.state = "missing"; log(kind .. " model key unavailable: skipped"); return end
        elseif incd ~= true or val ~= true then
            local why = string.format("not usable in this game build (in_cdimage=%s, valid=%s)", tostring(incd), tostring(val))
            if kind == "bag" then next_candidate(m, why) else m.state = "missing"; log(kind .. " model '" .. tostring(name) .. "' is not in the game data: skipped"); return end
        else
            call("STREAMING::REQUEST_MODEL", "u64->", k)
            m.state, m.key, m.req_t = "requested", k, clock()
            log(string.format("%s model requested (%s) | key=%s | in_cdimage=true, valid=true%s", kind == "bag" and "CONTAINER" or kind, name, tostring(k), (c and c.fallback) and " | FALLBACK duffel" or ""))
            return
        end
    end
end
local function model_ready(kind)
    ensure_model(kind)
    local m = models[kind]
    if m.state ~= "requested" and m.state ~= "loaded" then return nil, m.state end
    if m.state == "loaded" then return m.key end
    if read("STREAMING::HAS_MODEL_LOADED", "u64->b", m.key) == true then
        m.state = "loaded"
        if kind == "bag" then local c = current_candidate(); log(string.format("CONTAINER MODEL LOADED | %s | %.2f s after the request%s", c and c.name or "?", clock() - m.req_t, (c and c.fallback) and " | this is the duffel fallback" or "")) end
        return m.key
    end
    if kind == "bag" and clock() - m.req_t > LOAD_LIMIT_S then next_candidate(m, string.format("did not load within %.0f s", LOAD_LIMIT_S)) end
    return nil, "still loading"
end

local function create(kind, x, y, z, heading)
    local k, why = model_ready(kind)
    if not k then log(string.upper(kind) .. " SPAWN SKIPPED | model " .. tostring(why) .. (kind == "bag" and ": this scene runs without the bag" or "")); return false end
    if ents[kind] then log(string.upper(kind) .. " SPAWN SKIPPED | the previous one is still being removed (" .. ents[kind].state .. ")"); return false end
    local near = read("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,b,b->h", x, y, z, REFUSE_RADIUS, k, false, false)
    if valid(near) and exists(near) then log(string.upper(kind) .. " SPAWN REFUSED | an object of this model is already within 2 m and is not ours"); return false end
    local r = read("VISE::_CREATE_OBJECT", "u64,v3,b->i32", k, x, y, z, false)
    if r ~= 1 then log(string.upper(kind) .. " SPAWN REFUSED by the game: " .. tostring(r)); return false end
    local c = kind == "bag" and current_candidate() or nil
    ents[kind] = { kind = kind, state = "waiting", pos = { x, y, z }, t0 = clock(), key = k, model = c and c.name, solid = c and c.solid, heading = heading }
    log(string.format("%s SPAWN REQUESTED | %.2f %.2f %.2f", string.upper(kind), x, y, z))
    return true
end

-- Creates the container at the spot the survey chose (a.plan.cooler: world x, y, z of the ground under it; along = long axis along Jason's fishing direction). Returns true if a creation was requested.
function M.spawn(a)
    if not M.enabled() then return false end
    local c = a.plan and a.plan.cooler
    if not c then log("CONTAINER | no spot was planned: this scene runs without one"); return false end
    local yaw = c.along and 90 or 0                      -- the model's long axis is its local X: +90 on Jason's heading lays it along his fishing direction
    local extra = settings().container_yaw
    if type(extra) == "number" then yaw = yaw + extra end
    local hd = a.heading; if type(hd) == "number" then hd = (hd + yaw) % 360 end
    return create("bag", c.x, c.y, c.z, hd)
end
-- A boat under Jason moves: the scene tells the container where its spot is now (world x, y, z and the heading change since the start).
function M.follow(x, y, z, dh)
    local e = ents.bag
    if not (e and e.obj) or e.del then return end
    if not exists(e.obj) then return end
    call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", e.obj, x, y, z, false, false, false, 0.0)
    if e.solid and type(e.heading) == "number" then call("ENTITY::SET_ENTITY_HEADING", "h,f32->", e.obj, (e.heading + (dh or 0)) % 360) end
end

-- The native release was confirmed: a temporary fish leaves Jason's right hand (hx, hy, hz; nil = above the bag) and drops into the bag. Only with a configured fish model and a present bag.
function M.fish_throw(hx, hy, hz)
    if not M.fish_enabled() then return false end
    local bag = ents.bag
    if not (bag and bag.state == "present") then log("FISH SKIPPED | no bag is present"); return false end
    local bx, by, bz = bag.pos[1], bag.pos[2], bag.pos[3]
    if not hx then hx, hy, hz = bx, by, bz + 1.0 end
    if not create("fish", hx, hy, hz) then return false end
    local f = ents.fish
    f.from, f.to = { hx, hy, hz }, { bx, by, bz + FISH_INSIDE_DZ }
    return true
end

-- The scene is over: remove the props after hold_s (so the bag stays until the camera has finished returning), fading out first when fade is true.
function M.release(reason, hold_s, fade)
    local now = clock()
    for _, e in pairs(ents) do
        if e.state == "waiting" or e.state == "present" or e.state == "moving" then
            e.state, e.rm_at, e.fade = "removing", now + (hold_s or 0), fade == true
            log(string.format("%s REMOVE SCHEDULED | %s | in %.2f s%s", string.upper(e.kind), tostring(reason), hold_s or 0, fade and ", with a fade" or ""))
        end
    end
end

local function step(e, now)
    if e.state == "waiting" or (e.state == "removing" and not e.obj and e.pos) then
        local h = read("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,b,b->h", e.pos[1], e.pos[2], e.pos[3], FIND_RADIUS, e.key, false, false)
        if valid(h) and exists(h) then
            e.obj = h
            call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", h, true, true)
            alpha(e, 0)
            e.ready_t = now
            if e.kind == "bag" and e.solid then
                -- a hard cooler: face it along Jason's heading and keep it where it was placed (the soft bags keep the v0.36.5 behaviour)
                if type(e.heading) == "number" then call("ENTITY::SET_ENTITY_HEADING", "h,f32->", h, e.heading) end
                call("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", h, true)
            end
            if e.kind == "fish" then
                call("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", h, true)
                call("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", h, false, false, false)
            end
            if e.state == "waiting" then e.state = e.kind == "fish" and "moving" or "present"; e.move_t = now end
            log(string.format("%s READY | %.2f s after the request%s", string.upper(e.kind), now - e.t0, e.model and (" | model " .. e.model) or ""))
        elseif e.state == "removing" and now - e.rm_at > LATE_S then
            log(string.upper(e.kind) .. " NEVER APPEARED | nothing to delete after " .. LATE_S .. " s"); ents[e.kind] = nil; return
        end
    end
    if e.obj and (e.state == "present" or e.state == "moving") and e.ready_t and e.kind == "bag" then
        local u = (now - e.ready_t) / FADE_IN_S
        if u < 1 then alpha(e, math.floor(255 * u)) elseif not e.shown then e.shown = true; alpha(e, 255) end
    end
    if e.state == "moving" and e.obj then
        local u = (now - e.move_t) / FISH_FLIGHT_S
        if u >= 1 then
            log(string.format("FISH IN THE BAG | %.2f s flight; deleting it inside the bag", now - e.move_t))
            e.state, e.rm_at, e.fade = "removing", now, false
        else
            local p0, p1 = e.from, e.to
            local x, y = p0[1] + (p1[1] - p0[1]) * u, p0[2] + (p1[2] - p0[2]) * u
            local z = p0[3] + (p1[3] - p0[3]) * u * u            -- gravity-like: slow start, quick finish
            call("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", e.obj, x, y, z, false, false, false, 0.0)
            if not e.shown then e.shown = true; alpha(e, 255) end
        end
    end
    if e.state == "removing" and e.obj and not e.del and now >= e.rm_at then
        if e.fade and not e.no_alpha then
            e.fading = e.fading or now
            local u = (now - e.fading) / FADE_OUT_S
            if u < 1 then alpha(e, math.floor(255 * (1 - u))); return end
            alpha(e, 0)
        end
        delete_now(e.obj)
        e.del = { t0 = now, retried = false }
    end
    if e.del then
        local w = now - e.del.t0
        if not exists(e.obj) then
            log(string.format("%s GONE | %.2f s after the delete request", string.upper(e.kind), w)); ents[e.kind] = nil
        elseif w > DELETE_RETRY_S and not e.del.retried then
            e.del.retried = true; delete_now(e.obj); log(string.upper(e.kind) .. " STILL EXISTS | delete requested again")
        elseif w > DELETE_GIVE_UP_S then
            log(string.upper(e.kind) .. " STILL EXISTS after " .. DELETE_GIVE_UP_S .. " s: report this (an object is left on the deck)"); ents[e.kind] = nil
        end
    end
end

function M.tick()
    local now = clock()
    if M.enabled() then model_ready("bag") end   -- also advances the candidate list (a model that does not load in time is skipped)
    for _, kind in ipairs({ "bag", "fish" }) do local e = ents[kind]; if e then step(e, now) end end
end
function M.shutdown()
    for _, e in pairs(ents) do
        -- an object still being created has no handle yet: one last look at its spot (an object that appears after an unload cannot be deleted by this script any more)
        local h = e.obj
        if not h and e.pos and e.key then h = read("OBJECT::GET_CLOSEST_OBJECT_OF_TYPE", "v3,f32,u64,b,b->h", e.pos[1], e.pos[2], e.pos[3], FIND_RADIUS, e.key, false, false) end
        if valid(h) and exists(h) then delete_now(h) end
    end
    for kind, m in pairs(models) do
        if m.key and (m.state == "loaded" or m.state == "requested") then call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", m.key) end
        models[kind] = kind == "bag" and { state = "idle", idx = 1 } or { state = "idle" }
    end
    ents = { bag = nil, fish = nil }
end
return M
