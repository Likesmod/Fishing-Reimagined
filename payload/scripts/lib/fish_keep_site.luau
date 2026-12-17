-- LikesMod Fishing Reimagined v1.0.0: KEEP site planner. Chooses where the cooler stands and where the camera goes, from what is around Jason, BEFORE the camera is made.
-- v0.36.9: the v0.36.8 survey ran as ONE callback and hit VISE's execution limit (120000 steps: the camera search alone made tens of thousands of projections), which stopped the whole script.
--   Now the survey is a bounded state machine: Site.step(planner, units) does at most about `units` of work and returns; the caller steps it once per game tick (a work meter, a hard probe cap and a time guard bound every step).
--   The camera search is also much cheaper: no per-point tables, cheap rejection tests first (the camera must be on the far side of the cooler from Jason; a camera is rejected at the first exposed point), a cheaper tier first, and at most 6 cameras per target are fully evaluated.
--   There is NO fallback that shows the release: when nothing can be verified, a "blind" shot looks AWAY from Jason (geometry only; the hand and the fish arc are checked to be outside the frame), or no cinematic is made at all.
-- Verified natives only (docs/re-shards, docs/luau-cookbook, the SDK's World::raycast and the repo's own scripts/lib/world_nav.luau):
--   SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE  v3,v3,i32,h,i32->i32   (flags -1 and options 4: the SDK's defaults)
--   SHAPETEST::GET_SHAPE_TEST_RESULT                              i32,buf,buf,buf,buf,b->i32   (status 2 = ready; hit, coords, normal, entity; the SDK passes false last)
--   ENTITY::IS_ENTITY_A_VEHICLE h->b      WATER::GET_WATER_HEIGHT v3,buf->b      ENTITY::GET_ENTITY_COORDS / GET_ENTITY_HEADING / DOES_ENTITY_EXIST (the boat's frame)
-- Everything is self-checked: the survey first probes straight down at Jason's own feet and expects the ground a plausible distance below his origin. If that fails, no probe is trusted: no cooler, and the blind shot.
-- Nothing here moves Jason, creates an entity or changes the game: it only asks questions. It produces a plan; fish_keep_scene.luau acts on it.
-- Boats: the plan is made in the boat's frame (the boat at the start of the survey); every probe is mapped to where the boat is NOW, every result mapped back. Pitch and roll are ignored.
-- NOT verified in game: that these probes see every kind of dock, boat, beach or rock; that the probe flags -1 hit water (either way water is treated as "not a surface"); moving-boat behaviour; the real cost of one probe.
local Site = { version = "1.0.0" }
local COOLER_L, COOLER_W, COOLER_H = 1.30, 0.70, 1.05   -- ASSUMED upper bound of the cooler with its lid open (the real size is not known to this script)
local STEP_TOL, NORMAL_MIN = 0.12, 0.85                 -- support: every footprint point within 12 cm of the deck height, surface normal at least 0.85 up
local FEET_CLEAR = 0.55                                 -- metres from Jason's origin to the nearest point of the footprint
local AR_EXCL, AR_FIT = 2.4, 1.6                        -- aspect ratios: the widest (21:9 and a bit) for "must be outside the frame", the narrowest for "must fit in the frame"
local FOV = 36.0
local EXCL_INFLATE = 1.02                               -- a point counts as "in the frame" up to 2% outside it (Jason may shift a few centimetres: see POSE_TOL_M)
local CAM_AIM_Z = 0.40                                 -- unchanged from v0.36.9 (aiming lower made the tall open lid leave the frame in tight places)
local HAND_Z = { 0.95, 1.35, 1.75 }                     -- above the deck: hip height and upwards (the hand that holds the fish)
-- the work meter: estimated Lua VM steps per operation (tests/test_keep_scene.py counts the real ones and fails when these are too low)
local U_PROBE, U_WATER, U_PROJ, U_CAND, U_CAM = 330, 150, 70, 600, 500
local TOTAL_PROBE_CAP = 330                             -- probes per survey, hard
local CAND_PROBE_CAP = 220                              -- of them for the cooler spots
local MAX_VALID, MAX_PASS, MAX_LOS = 6, 6, 5
local SCAN_CHUNK = 48                               -- exclusion points scanned per piece of work
local UNITS_CAP = 1500000                               -- a survey that has used this much work (about 120 ticks) stops searching and takes the blind shot
local RESCUE_UNITS, RESCUE_RESERVE_PROBES, RESCUE_FG_MS = 1000000, 40, 1200   -- v1.0.0 rescue pass: it may use work up to RESCUE_UNITS and leaves 40 probes for the no-cooler points; once the scene has taken the survey over (KEEP is done) it stops after 1.2 s
local STEP_MS_MAX = 4.0                                 -- a step ends at once when it has taken this long (real time)
local POSE_TOL_M, POSE_TOL_DEG = 0.10, 4.0              -- a prepared plan is only used when Jason stands where he stood (and faces the way he faced)
Site.COOLER_L, Site.COOLER_W, Site.COOLER_H, Site.FOV = COOLER_L, COOLER_W, COOLER_H, FOV
Site.POSE_TOL_M, Site.POSE_TOL_DEG = POSE_TOL_M, POSE_TOL_DEG
Site.TOTAL_PROBE_CAP, Site.PROBE_BUDGET = TOTAL_PROBE_CAP, TOTAL_PROBE_CAP
Site.UNITS_BG, Site.UNITS_FG = 6000, 12000              -- work per tick: while the catch is held (background) and after KEEP (foreground)

local function log(m) vise.log("[Fishing KEEP Site v1.0.0] " .. m) end
local function call(name, sig, ...) local ok, a = pcall(vise.native.call, name, sig, ...); if ok then return a end end
local function read3(name, sig, ...) local ok, a, b, c = pcall(vise.native.call, name, sig, ...); if ok then return a, b, c end end
local function valid(h) return type(h) == "string" and #h == 16 and vise.native.handle_valid(h) end
Site.memory = nil                                   -- the last cooler spot and camera that worked, relative to Jason (this script session only): tried first at the next catch
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end
local sqrt, abs, floor, cos, sin, rad, tan, deg = math.sqrt, math.abs, math.floor, math.cos, math.sin, math.rad, math.tan, math.deg

-- ---------- the boat's frame ----------
-- ref0 = the vehicle at the start of the survey; xf = the vehicle now (position and heading change since ref0). plan frame -> world: rotate by the heading change about ref0, then move with the vehicle. Heading is counter-clockwise.
function Site.frame_new(ref, ref0)
    if not valid(ref) then return nil end
    if not ref0 then
        local x, y, z = read3("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ref, true)
        local h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", ref)
        if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" or type(h) ~= "number" then return nil end
        ref0 = { x = x, y = y, z = z, h = h }
    end
    return { ref = ref, ref0 = ref0 }
end
function Site.frame_update(f)
    if not f or not f.ref then return end
    if not (valid(f.ref) and call("ENTITY::DOES_ENTITY_EXIST", "h->b", f.ref) == true) then f.ref = nil; return end
    local x, y, z = read3("ENTITY::GET_ENTITY_COORDS", "h,b->v3", f.ref, true)
    local hd = call("ENTITY::GET_ENTITY_HEADING", "h->f32", f.ref)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" or type(hd) ~= "number" then return end
    local dh = hd - f.ref0.h
    f.xf = { x = x, y = y, z = z, c = cos(rad(dh)), s = sin(rad(dh)), dh = dh }
end
function Site.fw(f, x, y, z)            -- plan frame -> world
    if not (f and f.xf) then return x, y, z end
    local dx, dy = x - f.ref0.x, y - f.ref0.y
    return f.xf.x + dx * f.xf.c - dy * f.xf.s, f.xf.y + dx * f.xf.s + dy * f.xf.c, z - f.ref0.z + f.xf.z
end
function Site.fp(f, x, y, z)            -- world -> plan frame
    if not (f and f.xf) then return x, y, z end
    local ux, uy = x - f.xf.x, y - f.xf.y
    return f.ref0.x + ux * f.xf.c + uy * f.xf.s, f.ref0.y - ux * f.xf.s + uy * f.xf.c, z - f.xf.z + f.ref0.z
end
-- Jason's pose (world: px, py, pz, fx, fy, heading) in the plan frame
function Site.pose_in_frame(f, a)
    if not (f and f.xf) then return { ped = a.ped, px = a.px, py = a.py, pz = a.pz, fx = a.fx, fy = a.fy, heading = a.heading } end
    local x, y, z = Site.fp(f, a.px, a.py, a.pz)
    local c, s = f.xf.c, f.xf.s
    return { ped = a.ped, px = x, py = y, pz = z, fx = a.fx * c + a.fy * s, fy = -a.fx * s + a.fy * c, heading = (a.heading - f.xf.dh) % 360 }
end
function Site.pose_drift(p, q)          -- metres, degrees between two poses in one frame
    local d = sqrt((p.px - q.px) ^ 2 + (p.py - q.py) ^ 2 + (p.pz - q.pz) ^ 2)
    local dh = abs(((p.heading - q.heading) + 180) % 360 - 180)
    return d, dh
end

-- ---------- probes ----------
local function probe(pl, x1, y1, z1, x2, y2, z2, ignore)
    if pl.probes >= TOTAL_PROBE_CAP then pl.cap_hit = true; return nil end
    pl.probes = pl.probes + 1; pl.u = pl.u + U_PROBE
    local f = pl.frame
    if f and f.xf then x1, y1, z1 = Site.fw(f, x1, y1, z1); x2, y2, z2 = Site.fw(f, x2, y2, z2) end
    local h = call("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE", "v3,v3,i32,h,i32->i32", x1, y1, z1, x2, y2, z2, -1, ignore, 4)
    if type(h) ~= "number" or h == 0 then pl.failed = pl.failed + 1; return nil end
    local bh, bc, bn, be = buffer.create(16), buffer.create(16), buffer.create(16), buffer.create(16)
    local st = call("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->i32", h, bh, bc, bn, be, false)
    if st ~= 2 then pl.failed = pl.failed + 1; return nil end
    local r = { hit = buffer.readi32(bh, 0) ~= 0 }
    if r.hit then
        r.x, r.y, r.z = buffer.readf32(bc, 0), buffer.readf32(bc, 4), buffer.readf32(bc, 8)
        r.nz = buffer.readf32(bn, 8)
        if f and f.xf then r.x, r.y, r.z = Site.fp(f, r.x, r.y, r.z) end
        local e = buffer.readstring(be, 0, 16)
        if valid(e) then r.ent = e end
    end
    return r
end
local function water_height(pl, x, y, z)
    pl.u = pl.u + U_WATER
    local f = pl.frame
    if f and f.xf then x, y, z = Site.fw(f, x, y, z) end
    local b = buffer.create(16)
    local ok = call("WATER::GET_WATER_HEIGHT", "v3,buf->b", x, y, z, b)
    if ok == true then local h = buffer.readf32(b, 0); if h == h then return h end end
end
local function is_vehicle(e) return valid(e) and call("ENTITY::IS_ENTITY_A_VEHICLE", "h->b", e) == true end
-- the ground under (x, y): memoised on a 5 cm grid (the edge ring and the footprints overlap)
local function ground_at(pl, x, y)
    local X, Y = floor(x * 20 + 0.5), floor(y * 20 + 0.5)
    local row = pl.gcache[X]
    if not row then row = {}; pl.gcache[X] = row end
    local g = row[Y]
    if g ~= nil then return g end
    local r = probe(pl, x, y, pl.deck + 0.8, x, y, pl.deck - 1.2, pl.a.ped)
    if r == nil then return nil end
    g = { hit = r.hit, z = r.z, nz = r.nz, ent = r.ent }
    if r.hit then g.wh = water_height(pl, x, y, pl.deck) end
    row[Y] = g
    return g
end

-- ---------- geometry (pure; no tables in the inner loops) ----------
local function basis(cx, cy, cz, tx, ty, tz)
    local fx, fy, fz = tx - cx, ty - cy, tz - cz
    local l = sqrt(fx * fx + fy * fy + fz * fz); if l < 1e-9 then l = 1 end
    fx, fy, fz = fx / l, fy / l, fz / l
    local rx, ry = fy, -fx
    local rl = sqrt(rx * rx + ry * ry); if rl < 1e-9 then rl = 1 end
    rx, ry = rx / rl, ry / rl
    local ux, uy, uz = ry * fz, -rx * fz, rx * fy - ry * fx
    return { cx, cy, cz, fx, fy, fz, rx, ry, ux, uy, uz }
end
-- ndc of (px, py, pz) in basis B for tangent tn and aspect ar: nx, ny, or nil when it is behind the camera
local function proj(B, px, py, pz, tn, ar)
    local dx, dy, dz = px - B[1], py - B[2], pz - B[3]
    local depth = dx * B[4] + dy * B[5] + dz * B[6]
    if depth <= 0.05 then return nil end
    return (dx * B[7] + dy * B[8]) / depth / (tn * ar), (dx * B[9] + dy * B[10] + dz * B[11]) / depth / tn
end
-- public wrappers (the tests use them): cam and tgt are {x, y, z}; returns {x, y} or nil
function Site.project(cam, tgt, fov, p, ar)
    local B = basis(cam[1], cam[2], cam[3], tgt[1], tgt[2], tgt[3])
    local nx, ny = proj(B, p[1], p[2], p[3], tan(rad(fov / 2)), ar)
    if nx then return { nx, ny } end
end
-- Jason frame -> world
local function jw(a, ahead, right, z) return { a.px + a.fx * ahead + a.fy * right, a.py + a.fy * ahead - a.fx * right, z } end
-- The points that must stay outside the frame: where the hand that holds the fish can be (ahead 0-1.2 m, 0.3 m to either side, hip height and above), and the thrown fish's arc towards the water (4 m, 41 samples, three lateral lines).
-- slack = the deck height is not verified (probes unavailable): hand heights and the arc are widened by 0.4 m. 159 points; a camera is rejected at the FIRST point inside the frame, so only cameras that really conceal pay for the full scan.
local function exclusion_points(a, deck, slack)
    local pts = {}
    local zs = HAND_Z
    if slack then zs = { 0.55, 0.95, 1.35, 1.75, 2.15 } end
    local dzs = slack and { -0.4, 0.0, 0.4 } or { 0.0 }
    -- the arc first, in an order that spreads out (middle, quarters, eighths ...): a camera that shows any part of it is rejected after a few points. The hand region follows.
    local order, seen = {}, {}
    local step = 40
    while step >= 1 do
        for i = floor(step / 2), 40, step do if not seen[i] then seen[i] = true; order[#order + 1] = i end end
        step = floor(step / 2)
    end
    for i = 0, 40 do if not seen[i] then order[#order + 1] = i end end
    for _, i in ipairs(order) do
        local t = i / 40
        local z = math.max(1.0 - t * t + 0.15 * sin(math.pi * math.min(1, t * 2)), 0)
        for _, rt in ipairs({ 0.0, 0.3, -0.3 }) do for _, dz in ipairs(dzs) do pts[#pts + 1] = jw(a, 0.2 + t * 4.0, rt, deck + z + dz) end end
    end
    for _, ah in ipairs({ 1.2, 0.0, 0.6, 0.4, 0.8 }) do for _, rt in ipairs({ -0.3, 0.3, 0.0 }) do for _, z in ipairs(zs) do pts[#pts + 1] = jw(a, ah, rt, deck + z) end end end
    return pts
end
-- Jason's own body (the blind shot must not show him either)
local function body_points(a, deck)
    local pts = {}
    for _, z in ipairs({ -0.2, 0.2, 0.6, 1.0, 1.4 }) do pts[#pts + 1] = { a.px, a.py, deck + 0.95 + z } end
    return pts
end
local function box_points(cx, cy, ux, uy, deck)
    local wx, wy = -uy, ux
    local pts = {}
    for _, z in ipairs({ COOLER_H, 0 }) do for _, sl in ipairs({ -1, 1 }) do for _, sw in ipairs({ -1, 1 }) do      -- the lid-height corners first: they are the ones that get cropped
        pts[#pts + 1] = { cx + ux * sl * COOLER_L / 2 + wx * sw * COOLER_W / 2, cy + uy * sl * COOLER_L / 2 + wy * sw * COOLER_W / 2, deck + z }
    end end end
    return pts
end
-- margin: how far inside the narrowest frame the farthest cooler corner is (1 = centred, 0 = at the edge, negative = cropped); 'need' lets the loop stop at the first corner that is too far out
local function margin_B(B, tn, box, need)
    local worst = 0
    for i = 1, #box do
        local p = box[i]
        local nx, ny = proj(B, p[1], p[2], p[3], tn, AR_FIT)
        if not nx then return -1, i end
        local w = abs(nx); if abs(ny) > w then w = abs(ny) end
        if w > worst then worst = w; if need and 1 - worst < need then return 1 - worst, i end end
    end
    return 1 - worst, #box
end
-- how many of pts fall inside the frame (stop = true: the first one is enough); returns count and the number of projections made
local function exposed_B(B, tn, pts, inflate, stop)
    local k = 0
    for i = 1, #pts do
        local p = pts[i]
        local nx, ny = proj(B, p[1], p[2], p[3], tn, AR_EXCL)
        if nx and abs(nx) < inflate and abs(ny) < inflate then k = k + 1; if stop then return k, i end end
    end
    return k, #pts
end
-- the same for pts[i0 .. i1] only: returns the number found (stops at the first) and the number of projections made
local function exposed_range(B, tn, pts, inflate, i0, i1)
    if i1 > #pts then i1 = #pts end
    for i = i0, i1 do
        local p = pts[i]
        local nx, ny = proj(B, p[1], p[2], p[3], tn, AR_EXCL)
        if nx and abs(nx) < inflate and abs(ny) < inflate then return 1, i - i0 + 1 end
    end
    return 0, i1 - i0 + 1
end
function Site.cooler_margin(cam, tgt, fov, box)
    local B = basis(cam[1], cam[2], cam[3], tgt[1], tgt[2], tgt[3])
    return (margin_B(B, tan(rad(fov / 2)), box, nil))
end
function Site.exposed(cam, tgt, fov, pts)
    local B = basis(cam[1], cam[2], cam[3], tgt[1], tgt[2], tgt[3])
    return (exposed_B(B, tan(rad(fov / 2)), pts, 1.0, false))
end

-- ---------- cooler placement ----------
-- Candidates in Jason's frame in order of preference: beside him on his right, then his left, then a little behind, 1.1-1.6 m out. along = long axis along his fishing direction (preferred) or across it.
local CANDIDATES = {}
for _, side in ipairs({ 1, -1 }) do
    for _, back in ipairs({ 0.0, -0.5, -1.0 }) do
        for _, out in ipairs({ 1.4, 1.65, 1.15 }) do
            for _, along in ipairs({ true, false }) do CANDIDATES[#CANDIDATES + 1] = { ahead = back, right = side * out, along = along, side = side } end
        end
    end
end
local function rect_distance(cx, cy, ux, uy)   -- distance from (0,0) (Jason) to the footprint rectangle
    local wx, wy = -uy, ux
    local l = abs(-cx * ux - cy * uy) - COOLER_L / 2
    local w = abs(-cx * wx - cy * wy) - COOLER_W / 2
    l, w = math.max(l, 0), math.max(w, 0)
    return sqrt(l * l + w * w)
end
-- the footprint at cw (world-plane centre in the plan frame), long axis (ux, uy): support under five points, nothing standing in it. Returns the mean ground height, or nil and the reason.
local function footprint(pl, cw, ux, uy)
    local a, deck, ref = pl.a, pl.deck, pl.ref
    local wx, wy = -uy, ux
    local pts = { { 0, 0 } }
    for _, sl in ipairs({ -1, 1 }) do for _, sw in ipairs({ -1, 1 }) do pts[#pts + 1] = { sl * (COOLER_L / 2 - 0.1), sw * (COOLER_W / 2 - 0.08) } end end
    local zs = 0
    for i = 1, #pts do
        local o = pts[i]
        local x, y = cw[1] + ux * o[1] + wx * o[2], cw[2] + uy * o[1] + wy * o[2]
        local g = ground_at(pl, x, y)
        if g == nil then return nil, "probe unavailable" end
        if not g.hit then return nil, "no surface (water or an edge) under the footprint" end
        if abs(g.z - deck) > STEP_TOL then return nil, string.format("surface %.2f m off the deck height", g.z - deck) end
        if (g.nz or 1) < NORMAL_MIN then return nil, "slope" end
        if ref and g.ent ~= ref then return nil, "not on the same boat" end
        if (not ref) and g.ent and is_vehicle(g.ent) then return nil, "on a vehicle that Jason is not standing on" end
        if g.wh and g.z < g.wh + 0.12 then return nil, "in the water line" end
        zs = zs + g.z
    end
    -- nothing standing in the footprint: horizontal probes at 0.3 m and 0.9 m above the deck: along the middle of the long axis and across the middle (both heights), and along both long edges (0.3 m): six probes; a rail 10 cm thick is still caught by the cross line
    local function seg(hgt, sl1, sw1, sl2, sw2)
        local x1, y1 = cw[1] + ux * sl1 * COOLER_L / 2 + wx * sw1 * COOLER_W / 2, cw[2] + uy * sl1 * COOLER_L / 2 + wy * sw1 * COOLER_W / 2
        local x2, y2 = cw[1] + ux * sl2 * COOLER_L / 2 + wx * sw2 * COOLER_W / 2, cw[2] + uy * sl2 * COOLER_L / 2 + wy * sw2 * COOLER_W / 2
        return probe(pl, x1, y1, deck + hgt, x2, y2, deck + hgt, a.ped)
    end
    for _, s in ipairs({ { 0.3, -1, 0, 1, 0 }, { 0.3, 0, -1, 0, 1 }, { 0.9, -1, 0, 1, 0 }, { 0.9, 0, -1, 0, 1 }, { 0.3, -1, 1, 1, 1 }, { 0.3, -1, -1, 1, -1 } }) do
        local r = seg(s[1], s[2], s[3], s[4], s[5])
        if r == nil then return nil, "probe unavailable" end
        if r.hit then return nil, string.format("something stands %.2f m above the deck in the footprint", s[1]) end
    end
    return zs / #pts
end
local function hip_line_ok(pl, cw)   -- a rail or wall between him and the cooler
    local a = pl.a
    local r = probe(pl, a.px, a.py, pl.deck + 0.6, cw[1], cw[2], pl.deck + 0.6, a.ped)
    if r == nil then return nil end
    return not (r.hit and sqrt((r.x - a.px) ^ 2 + (r.y - a.py) ^ 2) < sqrt((cw[1] - a.px) ^ 2 + (cw[2] - a.py) ^ 2) - COOLER_W / 2)
end
local function check_candidate(pl, c)
    local a = pl.a
    pl.u = pl.u + U_CAND
    if rect_distance(c.ahead, c.right, c.along and 1 or 0, c.along and 0 or 1) < FEET_CLEAR then return nil, "too close to his feet" end
    local ux, uy = a.fx, a.fy                         -- along
    if not c.along then ux, uy = a.fy, -a.fx end      -- across (his right axis)
    local cw = jw(a, c.ahead, c.right, pl.deck)
    local z, why = footprint(pl, cw, ux, uy)
    if not z then return nil, why end
    local hip = hip_line_ok(pl, cw)
    if hip == nil then return nil, "probe unavailable" end
    if not hip then return nil, "a wall or rail between him and the spot" end
    -- edge margin (a preference, not a rule): is there still deck 0.4 m beyond each of the four sides? A cooler on the very edge of a pier is legal but looks wrong.
    local wx, wy = -uy, ux
    local edge = 0
    for _, o in ipairs({ { COOLER_L / 2 + 0.4, 0 }, { -COOLER_L / 2 - 0.4, 0 }, { 0, COOLER_W / 2 + 0.4 }, { 0, -COOLER_W / 2 - 0.4 } }) do
        local g = ground_at(pl, cw[1] + ux * o[1] + wx * o[2], cw[2] + uy * o[1] + wy * o[2])
        if not (g and g.hit and abs(g.z - pl.deck) <= STEP_TOL) then edge = edge + 1 end
    end
    return { x = cw[1], y = cw[2], z = z, ux = ux, uy = uy, along = c.along, edge = edge }
end

-- ---------- camera ----------
local function camera_dims(cfg)
    -- v1.0.0: the preferred shot is closer to the cooler (1.4 m, was 2.0) and a little higher (2.4 m, was 2.1), so it looks down more steeply (55 degrees, was 40) and Jason, his legs and the release
    -- are above and beside the frame (IMG_3110: the release showed in the top-left corner). The v0.36.9 distances and heights (1.8 / 2.0 m, 2.1 / 2.4 m) are still tried when the preferred one does not fit.
    local d0 = math.min(2.2, math.max(1.2, (cfg and cfg.cam_distance) or 1.4))
    local h0 = math.min(2.4, math.max(1.6, (cfg and cfg.cam_height) or 2.4))
    local dists, hs = { d0 }, { h0 }
    for _, d in ipairs({ 1.8, 2.0 }) do if d ~= d0 then dists[#dists + 1] = d end end
    for _, h in ipairs({ 2.1, 2.3 }) do if h ~= h0 then hs[#hs + 1] = h end end
    return d0, h0, dists, hs
end
-- tier 1: the default distance and height, every 15 degrees; tier 2 (only when tier 1 gives nothing): the other distances and heights, every 30 degrees
local function make_specs(cfg, tier, T)
    local d0, h0, dists, hs = camera_dims(cfg)
    local specs = {}
    if tier == 1 then
        if T and T.mem_spec then specs[1] = T.mem_spec end        -- the camera that worked last time (relative to the line from Jason through the spot) goes first
        for th = 0, 345, 15 do specs[#specs + 1] = { d0, h0, th } end
    else
        for _, d in ipairs(dists) do for _, h in ipairs(hs) do
            if not (d == d0 and h == h0) then for th = 0, 330, 30 do specs[#specs + 1] = { d, h, th } end end
        end end
    end
    return specs
end
-- v1.0.0 rescue pass (tier 3): only for a cooler spot where tiers 1 and 2 found no camera. Angles every 10 degrees within 70 degrees of the line from Jason through the spot (the cheap test below rejects the rest),
-- more distances (1.2 to 2.2 m, the range camera_dims allows), more heights (1.8 to 2.4 m) and two other aim heights (0.25 m and 0.55 above the deck). Every camera still has to pass the same checks as before:
-- the hand, the fish arc and the throw outside the 21:9 frame, the whole cooler inside the 16:9 frame, a clear line of sight to the cooler's top and base, and the sea share in frame.
local function rescue_specs(T, a)
    local phi = deg(atan2(T.y - a.py, T.x - a.px))
    local rels = { 0 }
    for r = 10, 70, 10 do rels[#rels + 1] = -r; rels[#rels + 1] = r end
    local specs = {}
    for _, aim in ipairs({ CAM_AIM_Z, 0.25, 0.55 }) do
        for _, h in ipairs({ 2.4, 2.1, 1.8 }) do
            for _, d in ipairs({ 1.2, 1.6, 2.0, 2.2 }) do
                for _, r in ipairs(rels) do specs[#specs + 1] = { d, h, floor(phi + r + 0.5) % 360, aim } end
            end
        end
    end
    return specs
end
local TN = tan(rad(FOV / 2))
-- water in frame: a grid of rays through the frame meets the deck plane; a point is "sea" if no surface is under it (or the ray never meets the deck within 12 m: the far sea / horizon)
local function water_exposure(pl, cam, tgt)
    local B = basis(cam[1], cam[2], cam[3], tgt[1], tgt[2], tgt[3])
    local f1, f2, f3, r1, r2, u1, u2, u3 = B[4], B[5], B[6], B[7], B[8], B[9], B[10], B[11]
    local sea, n = 0, 0
    for _, nx in ipairs({ -0.7, 0, 0.7 }) do for _, ny in ipairs({ -0.7, 0, 0.7 }) do
        n = n + 1
        local d1, d2, d3 = f1 + nx * TN * 1.78 * r1 + ny * TN * u1, f2 + nx * TN * 1.78 * r2 + ny * TN * u2, f3 + ny * TN * u3
        if d3 > -0.05 then sea = sea + 1
        else
            local s = (pl.deck - cam[3]) / d3
            if s > 12 then sea = sea + 1
            else
                local x, y = cam[1] + d1 * s, cam[2] + d2 * s
                local g = ground_at(pl, x, y)
                if g and not (g.hit and abs(g.z - pl.deck) < 0.4) then sea = sea + 1 end
            end
        end
    end end
    return sea / n
end
-- one camera spec for a target: nil when it fails the cheap tests (the cooler must fit, the hand and the fish arc must be outside), else a screened camera
local function screen(pl, T, spec)
    local d, h, th = spec[1], spec[2], spec[3]
    local cx, cy = T.x + d * cos(rad(th)), T.y + d * sin(rad(th))
    -- the camera must stand on the far side of the target from Jason, within 70 degrees of the line from him through the target (110 for a no-cooler point): a camera that looks across him cannot hide his hands.
    -- Checked offline for every heading: every camera that conceals AND frames the cooler lies within 40 degrees of that line. A cheap test before any projection.
    local a = pl.a
    pl.u = pl.u + 60
    local k = pl.cnt; k.screens = k.screens + 1
    if not T.dist then T.dist = sqrt((T.x - a.px) ^ 2 + (T.y - a.py) ^ 2) end
    if (cx - T.x) * (T.x - a.px) + (cy - T.y) * (T.y - a.py) < (T.box and 0.342 or -0.342) * d * T.dist then k.prefilter = k.prefilter + 1; return nil end
    local cam = { cx, cy, pl.deck + h }
    local tgt = { T.x, T.y, pl.deck + (spec[4] or CAM_AIM_Z) }
    local B = basis(cam[1], cam[2], cam[3], tgt[1], tgt[2], tgt[3])
    pl.u = pl.u + U_CAM
    local mg = 0.5
    if T.box then
        local m, n = margin_B(B, TN, T.box, 0.03)
        pl.u = pl.u + n * U_PROJ; k.proj = k.proj + n
        if m < 0.03 then k.margin_fail = k.margin_fail + 1; return nil end
        mg = m
    end
    local k, n = exposed_range(B, TN, pl.excl, EXCL_INFLATE, 1, SCAN_CHUNK)
    pl.u = pl.u + n * U_PROJ; pl.cnt.proj = pl.cnt.proj + n
    if k > 0 then pl.cnt.exp_fail = pl.cnt.exp_fail + 1; return nil end
    return { cam = cam, tgt = tgt, margin = mg, d = d, h = h, th = th, aim = spec[4] or CAM_AIM_Z, B = B, i = SCAN_CHUNK + 1 }
end
-- a camera that passed the first SCAN_CHUNK exclusion points is scanned on, one chunk per piece of work (a camera that really conceals needs all 159 points, which would be one big piece)
local function scan_more(pl, c)
    local k, n = exposed_range(c.B, TN, pl.excl, EXCL_INFLATE, c.i, c.i + SCAN_CHUNK - 1)
    pl.u = pl.u + n * U_PROJ + U_CAM; pl.cnt.proj = pl.cnt.proj + n
    c.i = c.i + SCAN_CHUNK
    if k > 0 then pl.cnt.exp_fail = pl.cnt.exp_fail + 1; return false end
    if c.i > #pl.excl then pl.cnt.pass = pl.cnt.pass + 1; c.B = nil; return true end
end

-- ---------- the blind shot (no probes; geometry only) ----------
-- A camera 1 m from Jason looking AWAY from him: his hands, the fish arc and his body are checked to be outside the frame. It is what is used when nothing better can be verified; it shows deck and sky, not the cooler.
function Site.blind(a, deck, slack, pl)
    local excl = exclusion_points(a, deck, slack)
    local body = body_points(a, deck)
    local fwd = atan2(a.fy, a.fx)
    local order = { 180, 150, -150, 120, -120, 90, -90, 60, -60, 30, -30, 0 }
    for pass = 1, 2 do
        for _, rel in ipairs(order) do
            local th = fwd + rad(rel)
            local dx, dy = cos(th), sin(th)
            for _, pitch in ipairs({ -10, 5, 20, 35 }) do
                local cam = { a.px + dx * 1.0, a.py + dy * 1.0, a.pz + 0.2 }
                local tgt = { cam[1] + dx * 8, cam[2] + dy * 8, cam[3] + 8 * tan(rad(pitch)) }
                local B = basis(cam[1], cam[2], cam[3], tgt[1], tgt[2], tgt[3])
                if exposed_B(B, TN, excl, EXCL_INFLATE, true) == 0 and exposed_B(B, TN, body, EXCL_INFLATE, true) == 0 then
                    local free = true
                    if pass == 1 and pl then
                        local r = probe(pl, cam[1], cam[2], cam[3], cam[1] + dx * 1.5, cam[2] + dy * 1.5, cam[3] + 1.5 * tan(rad(pitch)), a.ped)
                        if r and r.hit then free = false end
                    end
                    if free or pass == 2 then return { cam = cam, tgt = tgt, bearing = rel, pitch = pitch, los = pass == 1 and pl ~= nil } end
                end
            end
        end
    end
end

-- ---------- the planner: a bounded state machine ----------
-- a: { ped, px, py, pz, fx, fy, heading } (world pose when the survey starts). Site.new(a, cfg) -> planner. Site.step(planner, units) does about `units` of work and returns "working" or "done"; planner.plan is the result once done.
-- Phases: ground (self-check) -> cands (cooler spots) -> cams (for each target: screen the cheap tier, then LOS + sea, then the other tier) -> blind. The result is always one of: cooler, nocooler, blind.
function Site.candidate_order()      -- the standard list, with the spot that worked last time (relative to Jason) tried first
    local m, list = Site.memory, {}
    local mc = m and m.cand
    if mc then list[1] = { ahead = mc.ahead, right = mc.right, along = mc.along, side = mc.side, mem = true } end
    for _, c in ipairs(CANDIDATES) do
        if not (mc and abs(c.ahead - mc.ahead) < 1e-6 and abs(c.right - mc.right) < 1e-6 and c.along == mc.along) then list[#list + 1] = c end
    end
    return list
end
function Site.to_foreground(pl) if pl and not pl.fg_ms then pl.fg_ms = vise.perf.now_ms() end end   -- the scene took the survey over (KEEP is done): the rescue pass gets at most RESCUE_FG_MS more
function Site.new(a, cfg)
    return { a = a, cfg = cfg, phase = "ground", probes = 0, failed = 0, u = 0, total_u = 0, max_u = 0, steps = 0, t0 = vise.perf.now_ms(), cands = Site.candidate_order(), gcache = {}, valid = {}, why = {}, ci = 1, notes = {}, targets = {}, ti = 0, blocked = 0, ms_work = 0, ms_max = 0, pu = {}, cnt = { screens = 0, prefilter = 0, margin_fail = 0, exp_fail = 0, pass = 0, proj = 0 } }
end
local function finish(pl, plan)
    plan.probes, plan.ticks, plan.units, plan.max_units, plan.ms, plan.ms_work, plan.ms_max = pl.probes, pl.steps, pl.total_u, pl.max_u, vise.perf.now_ms() - pl.t0, pl.ms_work, pl.ms_max
    plan.pose = { px = pl.a.px, py = pl.a.py, pz = pl.a.pz, fx = pl.a.fx, fy = pl.a.fy, heading = pl.a.heading }
    plan.ref, plan.ref0 = pl.ref, pl.frame and pl.frame.ref0 or nil
    plan.deck = plan.deck or pl.deck
    pl.plan, pl.phase = plan, "done"
end
-- the blind shot is its own piece of work: go_blind only schedules it, and Site.step runs it as the first thing of a step (never on top of other work)
local function go_blind(pl, why)
    if pl.phase ~= "blind" then pl.phase, pl.blind_why = "blind", why end
end
local function do_blind(pl)
    local a, why = pl.a, pl.blind_why or "?"
    pl.u = pl.u + 14000
    local deck, slack = pl.deck, false
    if not deck then deck, slack = a.pz - 0.95, true end
    local b = Site.blind(a, deck, slack, (not slack and pl.failed < 3) and pl or nil)
    if b then
        log(string.format("SURVEY | BLIND SHOT (%s): the camera looks away from Jason (bearing %d deg from his facing, pitch %d deg); his hands, the fish arc and his body are outside the frame by the geometry check%s | no cooler | %d probes", why, b.bearing, b.pitch, slack and " (the deck height is NOT verified: the check is widened by 0.4 m)" or "", pl.probes))
        finish(pl, { mode = "blind", cam = b.cam, tgt = b.tgt, deck = deck, sea = nil, margin = nil, slack = slack, reason = why })
    else
        log(string.format("SURVEY | no camera could be verified to hide the release (%s), not even a blind shot: NO cinematic will be made", why))
        finish(pl, { mode = "none", deck = deck, reason = why })
    end
end
local function add_targets(pl)
    -- cooler spots first (best first), then the two no-cooler points beside him
    table.sort(pl.valid, function(p, q) if p.edge ~= q.edge then return p.edge < q.edge end; return p.pref > q.pref end)
    for _, v in ipairs(pl.valid) do
        pl.targets[#pl.targets + 1] = { x = v.x, y = v.y, v = v, box = box_points(v.x, v.y, v.ux, v.uy, pl.deck) }
    end
    local n_cooler = #pl.targets
    for i = 1, n_cooler do                                     -- the rescue pass (tier 3): the same spots again, after every spot has had tiers 1 and 2, only when none gave a camera
        local t = pl.targets[i]
        pl.targets[#pl.targets + 1] = { x = t.x, y = t.y, v = t.v, box = t.box, rescue = true }
    end
    for _, side in ipairs({ 1, -1 }) do
        local p = jw(pl.a, -0.3, side * 1.4, pl.deck)
        pl.targets[#pl.targets + 1] = { x = p[1], y = p[2], nocooler = true }
    end
    local ws = {}
    for k, v in pairs(pl.why) do ws[#ws + 1] = k .. " x" .. v end
    table.sort(ws)
    log(string.format("SURVEY | %d valid cooler spot(s) after %d probes in %d tick(s) | rejected: %s", #pl.valid, pl.probes, pl.steps, #ws > 0 and table.concat(ws, "; ") or "none"))
end
local function phase_ground(pl)
    local a = pl.a
    local g = probe(pl, a.px, a.py, a.pz + 0.3, a.px, a.py, a.pz - 2.5, a.ped)
    if not (g and g.hit and g.z < a.pz - 0.5 and g.z > a.pz - 1.6) then
        log(string.format("SURVEY | probe self-check FAILED (ground under Jason: %s): no probe is trusted; no cooler", g and (g.hit and string.format("%.2f m below his origin", a.pz - g.z) or "no hit") or "probe unavailable"))
        return go_blind(pl, "probe self-check failed")
    end
    pl.deck = g.z
    pl.ref = (g.ent and is_vehicle(g.ent)) and g.ent or nil
    if pl.ref then
        pl.frame = Site.frame_new(pl.ref)
        if not pl.frame then pl.ref = nil end
    end
    local wh = water_height(pl, a.px, a.py, pl.deck)
    log(string.format("SURVEY | self-check ok: ground %.2f m below his origin | standing on %s | water height at his feet %s", a.pz - pl.deck, pl.ref and "a VEHICLE (boat): the plan is made in its frame and the cooler and camera follow it" or "static ground", tostring(wh)))
    pl.excl = exclusion_points(a, pl.deck, false)
    pl.u = pl.u + 8000
    pl.phase = "cands"
end
local function phase_cands(pl)
    if pl.ci > #pl.cands or #pl.valid >= MAX_VALID or pl.probes >= CAND_PROBE_CAP or pl.failed >= 6 then
        add_targets(pl); pl.phase = "cams"; return
    end
    local c = pl.cands[pl.ci]
    local res, reason = check_candidate(pl, c)
    if res then
        res.pref = (#pl.cands - pl.ci) / #pl.cands + (c.mem and 1 or 0)         -- the spot that worked last time sorts first among spots with the same edge margin
        res.cand = c
        pl.valid[#pl.valid + 1] = res
    else pl.why[reason or "?"] = (pl.why[reason or "?"] or 0) + 1 end
    pl.ci = pl.ci + 1
end
local function target_done(pl, T, best)
    local a = pl.a
    local plan = { deck = pl.deck }
    if T.nocooler then
        plan.mode, plan.cam, plan.tgt, plan.sea = "nocooler", best.cam, best.tgt, best.sea
        log(string.format("SURVEY | NO COOLER (%s) | concealment-only camera %.1f m from a deck point beside him, bearing %d deg | sea in frame %.0f%% | hands/fish/throw outside the frame: yes | %d probes, %d tick(s)", #pl.valid == 0 and "no suitable spot" or "no camera could show it and hide the release", best.d, best.th, best.sea * 100, pl.probes, pl.steps))
    else
        local v = T.v
        plan.mode = "cooler"
        plan.cooler = { x = v.x, y = v.y, z = v.z, along = v.along, ahead = v.cand.ahead, right = v.cand.right }
        plan.cam, plan.tgt, plan.margin, plan.sea = best.cam, best.tgt, best.margin, best.sea
        plan.rescue = T.rescue and true or nil
        local phi = deg(atan2(T.y - a.py, T.x - a.px))
        Site.memory = { cand = { ahead = v.cand.ahead, right = v.cand.right, along = v.along, side = v.cand.side }, d = best.d, h = best.h, rel = ((best.th - phi + 180) % 360) - 180, aim = best.aim }
        log(string.format("SURVEY | cooler spot %.2f ahead / %.2f right (%s, %d of 4 sides near an edge) | camera %.1f m away, %.1f m up, bearing %d deg | cooler margin %.2f | sea in frame %.0f%% | hands/fish/throw outside the frame: yes | %d probes, %d tick(s)", v.cand.ahead, v.cand.right, v.along and "long axis along his fishing direction" or "across it", v.edge, best.d, best.h, best.th, best.margin, best.sea * 100, pl.probes, pl.steps))
    end
    if plan.rescue then log("SURVEY | the camera came from the rescue pass (more angles, distances, heights and aim heights; every check is the same as for the first cameras)") end
    if T.nocooler and #pl.valid > 0 then log(string.format("SURVEY | %d cooler spot(s) were tried with every camera of the first two passes%s", #pl.valid, pl.rescue_skipped and " and a rescue pass that ran out of time or work" or " and the rescue pass")) end
    finish(pl, plan)
end
local function phase_cams(pl)
    local T = pl.targets[pl.ti]
    if not T or pl.ti == 0 or T.done then
        pl.ti = pl.ti + 1
        -- three targets in a row whose every line of sight was blocked mean an enclosed place (a roof, a cabin): the remaining cooler spots would be blocked too, go straight to the no-cooler points
        if pl.blocked >= 3 then
            while pl.targets[pl.ti] and not pl.targets[pl.ti].nocooler do pl.ti = pl.ti + 1 end
        end
        if pl.blocked >= 5 then pl.ti = #pl.targets + 1 end
        T = pl.targets[pl.ti]
        if not T then return go_blind(pl, "no camera could show the cooler or conceal the release from any spot") end
        T.tier, T.stage, T.cams, T.los_tests, T.los_clear = 1, "screen", {}, 0, 0
        if T.rescue and (pl.total_u + pl.u > RESCUE_UNITS or pl.probes > TOTAL_PROBE_CAP - RESCUE_RESERVE_PROBES or (pl.fg_ms and vise.perf.now_ms() - pl.fg_ms > RESCUE_FG_MS)) then
            T.done = true; pl.rescue_skipped = true; return
        end
        T.max_pass, T.max_los = T.box and MAX_PASS or 3, T.box and MAX_LOS or 3   -- a concealment-only camera needs fewer candidates than a camera that must also frame the cooler
        T.max_tier = T.rescue and 3 or 2                                         -- v1.0.0: every cooler spot gets the other distances and heights (was: the three best), then the rescue pass
        if T.rescue then
            T.tier, T.max_pass, T.max_los = 3, 4, 3
            T.specs, T.si = rescue_specs(T, pl.a), 1
            return
        end
        local m = Site.memory
        if m and T.box then          -- the camera that worked last time, relative to the line from Jason through this spot, is screened first
            local phi = deg(atan2(T.y - pl.a.py, T.x - pl.a.px))
            T.mem_spec = { m.d, m.h, floor(phi + m.rel + 0.5) % 360, m.aim }
        end
        T.specs, T.si = make_specs(pl.cfg, 1, T), 1
        return
    end
    if T.stage == "screen" then
        if T.rescue and T.si <= #T.specs and (pl.total_u + pl.u > RESCUE_UNITS or (pl.fg_ms and vise.perf.now_ms() - pl.fg_ms > RESCUE_FG_MS)) then
            T.si = #T.specs + 1; pl.rescue_skipped = true               -- out of rescue time: evaluate what has passed so far, then the next spot
        end
        if (T.si > #T.specs and not T.pend) or #T.cams >= T.max_pass then
            T.pend = nil
            table.sort(T.cams, function(p, q) if abs(p.margin - q.margin) > 0.02 then return p.margin > q.margin end; return (p.d + p.h * 0.1) < (q.d + q.h * 0.1) end)
            T.stage, T.li, T.tried = "los", 1, 0
            return
        end
        if T.pend then                                   -- a camera that is still being scanned goes first
            local c = T.pend
            local r = scan_more(pl, c)
            if r == true then T.cams[#T.cams + 1] = c; T.pend = nil elseif r == false then T.pend = nil end
            return
        end
        local c = screen(pl, T, T.specs[T.si])
        T.si = T.si + 1
        if c then T.pend = c end
    elseif T.stage == "los" then
        if T.li > #T.cams or T.tried >= T.max_los or pl.cap_hit then
            if T.best then return target_done(pl, T, T.best) end
            if T.tier < T.max_tier then
                T.tier, T.stage, T.cams = 2, "screen", {}
                T.specs, T.si = make_specs(pl.cfg, 2, T), 1
            else
                T.done = true
                if T.los_tests > 0 and T.los_clear == 0 then pl.blocked = pl.blocked + 1 end
            end
            return
        end
        local c = T.cams[T.li]; T.li = T.li + 1
        local top = { T.x, T.y, pl.deck + (T.box and COOLER_H or 0.5) }
        local r = probe(pl, c.cam[1], c.cam[2], c.cam[3], top[1], top[2], top[3], pl.a.ped)
        if r == nil then pl.failed = pl.failed + 1; return end
        T.los_tests = T.los_tests + 1
        local los = not r.hit
        if los then
            local r2 = probe(pl, c.cam[1], c.cam[2], c.cam[3], T.x, T.y, pl.deck + 0.15, pl.a.ped)
            if r2 and r2.hit then los = false end
        end
        if los then
            T.tried, T.los_clear = T.tried + 1, T.los_clear + 1
            c.sea = water_exposure(pl, c.cam, c.tgt)
            if not T.best or c.sea < T.best.sea - 0.05 or (abs(c.sea - T.best.sea) <= 0.05 and c.margin > T.best.margin) then T.best = c end
        end
    end
end
-- Does about `limit` units of work (never more than one atomic piece beyond it). Returns "done" or "working".
function Site.step(pl, limit)
    if pl.phase == "done" then return "done" end
    pl.u = 0; pl.steps = pl.steps + 1
    if pl.frame then Site.frame_update(pl.frame) end
    local t0 = vise.perf.now_ms()
    while pl.phase ~= "done" and pl.u < limit do
        if pl.phase == "blind" then
            if pl.u > 0 then break end                  -- the blind shot is the only work of its step
            do_blind(pl); break
        end
        if pl.total_u + pl.u > UNITS_CAP then go_blind(pl, "the survey used up its work allowance"); break end
        if pl.failed >= 6 and pl.phase ~= "ground" then go_blind(pl, "too many probes failed"); break end
        local ph, u0 = pl.phase, pl.u
        if ph == "ground" then phase_ground(pl)
        elseif ph == "cands" then phase_cands(pl)
        elseif ph == "cams" then
            local T = pl.targets[pl.ti]
            ph = (T and T.stage) or "cams"
            phase_cams(pl)
        end
        pl.pu[ph] = (pl.pu[ph] or 0) + (pl.u - u0)
        if vise.perf.now_ms() - t0 > STEP_MS_MAX and pl.phase ~= "done" then pl.time_stops = (pl.time_stops or 0) + 1; break end
    end
    pl.total_u = pl.total_u + pl.u
    if pl.u > pl.max_u then pl.max_u = pl.u end
    local dt = vise.perf.now_ms() - t0
    pl.ms_work = pl.ms_work + dt
    if dt > pl.ms_max then pl.ms_max = dt end
    return pl.phase == "done" and "done" or "working"
end
-- runs a survey to the end with no tick limit (tests only: in the game the scene steps it once per tick)
function Site.run(a, cfg, limit)
    local pl = Site.new(a, cfg)
    local n = 0
    while Site.step(pl, limit or 11000) ~= "done" and n < 5000 do n = n + 1 end
    return pl.plan, pl
end

-- ---------- revalidating a prepared plan ----------
-- The plan is older than the moment of use: the ground under Jason and under the cooler and the line of sight to the cooler are probed again (about 14 probes: bounded, done at once). a = Jason's pose in the plan frame.
function Site.revalidate(plan, a, frame)
    local pl = { a = a, probes = 0, failed = 0, u = 0, gcache = {}, deck = plan.deck, ref = plan.ref, frame = frame }
    if plan.mode == "blind" then
        local d, dh = Site.pose_drift(plan.pose, a)
        return d <= POSE_TOL_M and dh <= POSE_TOL_DEG, "pose", 0
    end
    local d, dh = Site.pose_drift(plan.pose, a)
    if d > POSE_TOL_M or dh > POSE_TOL_DEG then return false, string.format("Jason moved %.2f m / turned %.1f deg since the survey", d, dh), 0 end
    local g = probe(pl, a.px, a.py, a.pz + 0.3, a.px, a.py, a.pz - 2.5, a.ped)
    if not (g and g.hit and abs(g.z - plan.deck) <= 0.10) then return false, "the ground under him is not what it was", pl.probes end
    if plan.ref then
        if g.ent ~= plan.ref then return false, "he is no longer on the same boat", pl.probes end
    elseif g.ent and is_vehicle(g.ent) then return false, "he now stands on a vehicle", pl.probes end
    if plan.cooler then
        local c = plan.cooler
        local ux, uy = a.fx, a.fy
        if not c.along then ux, uy = a.fy, -a.fx end
        local cw = { c.x, c.y, c.z }
        local z, why = footprint(pl, cw, ux, uy)
        if not z then return false, "the cooler spot: " .. tostring(why), pl.probes end
        local hip = hip_line_ok(pl, cw)
        if hip ~= true then return false, "the cooler spot: a wall or rail between him and it", pl.probes end
    end
    local cam, tgt = plan.cam, plan.tgt
    local top = plan.cooler and COOLER_H or 0.5
    local r = probe(pl, cam[1], cam[2], cam[3], tgt[1], tgt[2], plan.deck + top, a.ped)
    if r == nil or r.hit then return false, "the camera's line of sight to the target is blocked", pl.probes end
    return true, "ok", pl.probes
end
Site.exclusion_points = function(a, deck) return exclusion_points(a, deck, false) end
Site.camera_lists = function(cfg) local d0, h0, dists, hs = camera_dims(cfg); return { d = dists, h = hs } end
Site.box_points = box_points
Site.CANDIDATE_COUNT = #CANDIDATES
return Site
