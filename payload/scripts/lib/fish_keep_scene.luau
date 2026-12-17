-- LikesMod Fishing Reimagined v1.0.0 KEEP scene. Mode A is the default and the foundation (confirmed in game in v0.36.3: the native fishing task is untouched and Jason keeps the rod).
--   Mode A "concealed release": a low deck camera is made and CONFIRMED -> R is sent (native release) -> the camera drifts slowly in while the release plays out of frame -> the release movement settles ->
--                               the camera blends back to the gameplay camera. No scenario, no task call, no rod request. v0.36.4 adds the slow camera move, the blended return and an optional deck prop.
--   Mode B "experimental kneel": developer option only. v0.36.3 showed that the kneel scenario makes Jason drop the rod and ends fishing; it is kept for research, not for play.
-- v0.36.5: a wider shot (more of Jason's lower body and the bag), the bag stays until the camera has finished returning, an optional fish prop drops into it when the release is confirmed, a short bag rustle,
-- and a three-second target length. No inventory writes. The props (fish_keep_prop.luau) are the only things this module may create, and they are deleted again.
-- v0.36.9: the survey is a BOUNDED STATE MACHINE (fish_keep_site.luau: Site.step) stepped once per tick with a work cap; v0.36.8 ran it in one callback and hit VISE's 120000-step limit, which stopped the whole script.
--   It is PREPARED while the catch is held (prepare_tick: before KEEP is confirmed) and REVALIDATED (about 12 probes, at once) when KEEP completes; without a usable prepared plan the survey runs in the first ticks after KEEP, with the gameplay camera still on and R NOT sent.
--   No fallback shows the release: cooler camera -> concealment-only camera -> a blind shot looking away from Jason -> no cinematic at all (R is never sent without a verified concealing camera).
-- v0.36.8: ADAPTIVE. fish_keep_site.luau surveys the surroundings with verified shape-test probes BEFORE the camera is made and plans the cooler spot and the camera from what is there (see that file); a boat is followed;
-- no cooler and a concealment-only camera when nothing suitable exists; the release must have fully finished (fish hand still) before the camera returns; the mod's own KEEP prompt is hidden during the scene.
-- v0.36.7: cooler and camera redesigned together (see the shot comment below); no zoom; the camera returns only after the release has settled, however long it takes.
-- v0.36.6: the container is an existing Rockstar fishing cooler (fish_keep_prop.luau, duffel fallback) and the camera is lower and closer: the top of the frame is at about knee height at Jason, so only his lower legs
-- and the container are shown; the hand, the fish and the throw stay above the frame, and the water is not framed. The camera returns only after the release movement has settled (never before SETTLE_MIN after the release).
local M = { version = "1.0.0" }
local s, last_kept, serial, watch, mode_override, tail = nil, nil, 0, nil, nil, nil
local prep, next_prep, prep_logs = nil, 0, 0     -- the pre-survey (see prepare_tick)
local do_release_effects
local SCENARIO = 0x173F7AA1       -- kneel_browse_box (VISE scenario catalogue; confirmed on the player in game)
local ROD_WEAPON = 0xCCCA787D     -- the selected-weapon hash the main script's observe() requires for "rod equipped"

-- Timings in seconds. Limits are safety nets: each stage ends on its own signal when that signal comes.
local CAM_CONFIRM_POLLS, CAM_CONFIRM_LIMIT = 2, 1.0   -- R is only sent after the camera is confirmed active and the gameplay camera is not rendering
local REL_POLL, REL_ABSENT, REL_DETACH = 0.05, 0.20, 0.15
local REL_TIMEOUT = 4.5           -- measured from the R request
local SETTLE_MIN, SETTLE_STABLE, SETTLE_SPEED, SETTLE_LIMIT, SETTLE_NO_HAND = 0.9, 0.5, 0.30, 5.0, 1.5   -- Mode A: right-hand speed (m/s) under SETTLE_SPEED for SETTLE_STABLE
local ENTRY_TIMEOUT = 8.0         -- Mode B: from the scenario request to measured kneeling (v0.36.2 saw the scenario flag at 2.4 s and the body at about 4 s)
local KNEEL_DOWN_STABLE = 0.25    -- the head must stay this low this long to count as kneeling
local KNEEL_HOLD = 1.65           -- kneeling time from the confirmed kneel, then the scenario is asked to end
local STAND_STABLE = 0.25
local STAND_SETTLE, STAND_SETTLE_MOVE = 0.4, 0.03     -- or: head risen from its lowest point and not moving more than 3 cm for 0.4 s
local STAND_TIMEOUT = 8.0         -- v0.36.2's 3.5 s ended the scene while he was still crouched: the video shows he stood about 5-6 s after the exit request
local HARD_TIMEOUT = 25.0
local POSE_TOL = 0.15             -- metres: head within this of its standing height
local POSE_MIN_DROP = 0.25        -- metres: kneeling is a head at least this much lower than standing
local REASSERT_MAX = 12
local ROD_POLL, SAMPLE_POLL = 0.1, 0.05
local POSE_LOG, POSE_LOG_MAX = 0.25, 90
local WATCH_S, WATCH_POLL, POSE_AFTER_S = 8.0, 0.25, 4.0
local ROD_STABLE = 1.0
-- v0.36.4 camera director (mode A). Poses are in Jason's frame: metres ahead of him, to his right, and height relative to his origin. K0 is the deck close-up that hid the release in v0.36.3.
local TARGET_S = 3.0                -- mode A: the minimum scene length; the scene then ends when the release has settled (SETTLE_LIMIT after the release at the latest)
-- v0.36.7/8 background (IMG_3108/IMG_3109): the cooler and the camera are designed together by fish_keep_site.luau: the whole cooler incl. an open lid is in frame, the camera is 1.8-2.2 m from it, high and looking down
-- diagonally, no zoom, while Jason's hands (hip height and above), the fish and the throw towards the water are outside the frame. v0.36.9 REMOVED the fixed v0.36.7 shot: it was the fallback when the survey failed, and it
-- did not hide the release. tests/test_keep_scene.py recomputes every plan's framing from its own numbers. NOT verified: the real cooler size (1.3 x 0.7 x 1.05 m assumed), the dock around it, how it looks in game.
-- v0.36.9 planning: PLAN_TIMEOUT is the longest the survey may run after KEEP before the blind shot is taken; PREP_* govern the pre-survey while the catch is held.
local PLAN_TIMEOUT = 3.0            -- seconds from KEEP to a camera (a survey that is not done by then is replaced by the blind shot)
local PLAN_POLL = 0.1               -- seconds between the fish and pose checks while planning
local PLAN_RESTARTS = 2             -- how often Jason may move during planning before the blind shot is taken from where he stands
local PREP_POLL, PREP_RETRY = 0.1, 0.6   -- pre-survey: pose check interval; wait after a plan was thrown away (he moved)
local SWAY_M = 0.006                -- hand-held sway, metres
local BLEND_CHECK = 0.15            -- s after the blend ends before the scripted camera is destroyed and the return is verified
local REEQUIP_AFTER, REEQUIP_RETRY, REEQUIP_MAX = 0.5, 1.5, 2

local function log(msg) vise.log("[Fishing KEEP Scene v1.0.0] " .. msg) end
local function call(name, sig, ...)
    local ok, a, b, c = pcall(vise.native.call, name, sig, ...)
    if not ok then log(name .. " failed: " .. tostring(a)); return false, nil end
    return true, a, b, c
end
local function read(name, sig, ...)
    local ok, a, b, c = call(name, sig, ...)
    if ok then return a, b, c end
end
local function valid(h) return type(h) == "string" and #h == 16 and vise.native.handle_valid(h) end
local function exists(h) return valid(h) and read("ENTITY::DOES_ENTITY_EXIST", "h->b", h) == true end
local function clock() return vise.perf.now_ms() / 1000 end
local function using(ped) return read("PED::IS_PED_USING_SCENARIO_HASH", "h,u32->b", ped, SCENARIO) end
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end -- Luau has atan2; stock Lua 5.4+ (the offline test host) only atan(y, x)
local function signed(v) if v > 2147483647 then return v - 4294967296 end return v end

-- Settings (fishing_business_settings.luau): keep_scene = { enabled = true, mode = "A", reequip_rod = false, motion = true, blend_out_ms = 300, prop = false }
local function config()
    local c = { enabled = true, mode = "A", reequip_rod = false, motion = true, blend_out_ms = 300, sound = true }
    c.cam_distance, c.cam_height = nil, nil
    local ok, mod = pcall(require, "fishing_business_settings")
    if ok and type(mod) == "table" and type(mod.keep_scene) == "table" then
        local k = mod.keep_scene
        if k.enabled == false then c.enabled = false end
        if k.mode == "A" or k.mode == "B" then c.mode = k.mode end
        if k.reequip_rod == true then c.reequip_rod = true end
        if k.motion == false then c.motion = false end
        if k.sound == false then c.sound = false end
        if type(k.cam_distance) == "number" then c.cam_distance = k.cam_distance end
        if type(k.cam_height) == "number" then c.cam_height = k.cam_height end
        if type(k.blend_out_ms) == "number" and k.blend_out_ms >= 0 and k.blend_out_ms <= 1500 then c.blend_out_ms = math.floor(k.blend_out_ms) end
    end
    return c
end
function M.get_mode() return mode_override or config().mode end
function M.set_mode(m) if m == "A" or m == "B" then mode_override = m; log("MODE set to " .. m .. " for this session") end; return M.get_mode() end
function M.mode_label() return M.get_mode() == "B" and "B: EXPERIMENTAL KNEEL (DROPS ROD)" or "A: CINEMATIC RELEASE" end
function M.toggle_mode() return M.set_mode(M.get_mode() == "A" and "B" or "A") end

-- bones: head height above the body origin (kneeling is clearly lower) and the right hand (still when the release movement is over)
local function bone_pos(ped, name, cache)
    local idx = cache[name]
    if idx == nil then
        local i = read("PED::GET_PED_BONE_INDEX", "h,i32->i32", ped, signed(vise.joaat(name)))
        idx = (type(i) == "number" and i >= 0) and i or false
        cache[name] = idx
    end
    if not idx then return nil end
    local x, y, z = read("ENTITY::GET_WORLD_POSITION_OF_ENTITY_BONE", "h,i32->v3", ped, idx)
    if type(z) ~= "number" then return nil end
    return x, y, z
end
local function head_rel(ped, cache)
    local _, _, hz = bone_pos(ped, "SKEL_Head", cache)
    local _, _, rz = read("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
    if type(hz) ~= "number" or type(rz) ~= "number" then return nil end
    return hz - rz
end

local function aim(cx, cy, cz, tx, ty, tz)
    local dx, dy, dz = tx - cx, ty - cy, tz - cz
    return atan2(dz, math.sqrt(dx * dx + dy * dy)), atan2(-dx, dy)
end
-- position and look-at point of a shot, in Jason's frame (his heading and origin are fixed at the start of the scene)
local function shot_xyz(a, ahead, right, dz, tdz, tahead, tright)
    tahead, tright = tahead or 0, tright or 0
    return a.px + a.fx * ahead + a.fy * right, a.py + a.fy * ahead - a.fx * right, a.pz + dz,
        a.px + a.fx * tahead + a.fy * tright, a.py + a.fy * tahead - a.fx * tright, a.pz + tdz
end
-- A camera `ahead` metres in front of Jason and `right` metres to his right, `dz` above his origin, looking at `tdz` above his origin.
local function make_cam(a, ahead, right, dz, tdz, fov, tahead, tright)
    local cx, cy, cz, tx, ty, tz = shot_xyz(a, ahead, right, dz, tdz, tahead, tright)
    local pitch, yaw = aim(cx, cy, cz, tx, ty, tz)
    local ok, cam = call("CAMERA::CREATE_CAMERA_WITH_PARAMS", "u32,v3,v3,f32,b,i32->i32", vise.joaat("DEFAULT_SCRIPTED_CAMERA"), cx, cy, cz, pitch, 0, yaw, fov, true, 2)
    if not ok or type(cam) ~= "number" or cam == 0 then return nil end
    return cam
end

-- a camera at world coordinates (the survey's plan)
local function make_cam_world(cx, cy, cz, tx, ty, tz, fov)
    local pitch, yaw = aim(cx, cy, cz, tx, ty, tz)
    local ok, cam = call("CAMERA::CREATE_CAMERA_WITH_PARAMS", "u32,v3,v3,f32,b,i32->i32", vise.joaat("DEFAULT_SCRIPTED_CAMERA"), cx, cy, cz, pitch, 0, yaw, fov, true, 2)
    if not ok or type(cam) ~= "number" or cam == 0 then return nil end
    return cam
end

function M.busy() return s ~= nil end
-- diagnostics (also used by the tests): the mode of the plan prepared before KEEP, whether a pre-survey is running, and the stage of the running scene
function M.prepared() return prep and prep.plan and prep.plan.mode or nil end
function M.preparing() return prep ~= nil and prep.pl ~= nil end
function M.stage() return s and s.stage or nil end
function M.blocks(h)
    -- Guard against the same game-owned fish reappearing if the scenario temporarily interrupts the fishing task.
    if last_kept and read("ENTITY::DOES_ENTITY_EXIST", "h->b", last_kept) == false then last_kept = nil end
    return h ~= nil and h == last_kept
end

local function prop() local ok, P = pcall(require, "fish_keep_prop"); if ok and type(P) == "table" then return P end end
local function site() local ok, S = pcall(require, "fish_keep_site"); if ok and type(S) == "table" then return S end end
-- Boat following: the plan is in the plan frame (the boat when the survey started); Site.fw maps it to the boat's place NOW: rotation by its heading change, then its movement. Pitch and roll are ignored (waves): a limitation.
local follow = nil
local function xf(f, p)
    local S = site()
    if not (f and f.xf and S) then return p[1], p[2], p[3] end
    return S.fw(f, p[1], p[2], p[3])
end
local function follow_tick()
    local f = follow
    if not f then return end
    local P = prop()
    if not P then follow = nil; return end
    local b = P.status()
    if b == "none" then follow = nil; return end
    if f.ref and f.cooler then
        local S = site()
        if S then S.frame_update(f) end
        local x, y, z = xf(f, { f.cooler.x, f.cooler.y, f.cooler.z })
        if P.follow then P.follow(x, y, z, f.xf and f.xf.dh or 0) end
    end
end
local function destroy_cams(cams)
    for _, cam in ipairs(cams) do
        if cam ~= 0 then
            call("CAMERA::SET_CAM_ACTIVE", "i32,b->", cam, false)
            call("CAMERA::DESTROY_CAM", "i32,b->", cam, false)
        end
    end
end
-- After a blended return the scripted camera must live until the blend is over; then it is destroyed and the return is verified (a hard return is forced if the gameplay camera is not back).
local function tail_tick()
    local t = tail
    if not t then return end
    local now = clock()
    if now < t.end_t + BLEND_CHECK then return end
    tail = nil
    destroy_cams(t.cams)
    local gp = read("CAMERA::IS_GAMEPLAY_CAM_RENDERING", "->b")
    if gp == true then
        log(string.format("CAMERA BLEND | the gameplay camera is back %.2f s after the return was requested (blend %d ms)", now - t.t0, t.ms))
    else
        call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", false, false, 0, true, false, 0)
        log(string.format("CAMERA BLEND | the gameplay camera was NOT rendering %.2f s after the blended return (query=%s): a hard return was forced", now - t.t0, tostring(gp)))
    end
end
local function start_watch(a, reason)
    watch = { t0 = clock(), next = clock() + 0.2, next_pose = clock(), observe = a.observe, ped = a.ped, reason = reason, cfg = a.cfg, rod_start = a.rod_start, reequips = 0, cache = {}, base = a.base, mode = a.mode }
end

function M.finish(reason, nowatch)
    local a = s
    if not a then return end
    s = nil
    -- Only clear our exact scenario, and never force-clear a fishing task.
    pcall(function()
        if a.requested and exists(a.ped) and using(a.ped) == true then
            call("TASK::CLEAR_PED_TASKS", "h,b,b->", a.ped, true, true)
        end
    end)
    -- Mode A with a confirmed release returns with a short blend (the gameplay camera it returns to is a different, wider fishing camera: a hard cut looked abrupt in the v0.36.3 video).
    local blend = 0
    if a.render and a.mode == "A" and a.released and not nowatch and a.cfg and a.cfg.blend_out_ms then blend = a.cfg.blend_out_ms end
    if blend > 0 then
        local ok = call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", false, true, blend, true, false, 0)
        if ok then
            tail = { t0 = clock(), end_t = clock() + blend / 1000, ms = blend, cams = { a.cam_b or 0, a.cam or 0 } }
        else
            blend = 0; call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", false, false, 0, true, false, 0); destroy_cams({ a.cam_b or 0, a.cam or 0 })
        end
    else
        if a.render then call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", false, false, 0, true, false, 0) end
        destroy_cams({ a.cam_b or 0, a.cam or 0 })
    end
    -- the bag stays until the camera has finished returning (blend + check), then fades and is deleted; after a hard return or an abort it goes at once
    if a.prop_on then
        local P = prop()
        if P then
            if blend > 0 then P.release("scene ended: " .. tostring(reason), blend / 1000 + BLEND_CHECK + 0.05, true) else P.release("scene ended: " .. tostring(reason), 0, false) end
        end
    end
    log(string.format("END | mode %s | %s | %.2f s in total | kneel confirmed=%s | camera lost and re-asserted %d time(s) | camera move frames %d | return %s | %s", a.mode or "?", reason, clock() - a.t0, tostring(a.seen == true), a.lost or 0, a.move_n or 0, blend > 0 and (blend .. " ms blend") or "hard cut", a.cam and "camera restoration requested" or "no camera had been made (planning stage): nothing to restore"))
    if a.mode == "A" and a.released then log("MODE A | the camera is back; the native fishing task was never touched: try to cast now and tell me whether you could") end
    if not nowatch and a.released then start_watch(a, reason) end
end

local function reassert(a, why)
    a.lost = (a.lost or 0) + 1
    if a.lost <= REASSERT_MAX then
        log(string.format("CAMERA LOST | stage=%s | %.2f s | %s: re-asserting the scripted camera (#%d)", a.stage, clock() - a.t0, why, a.lost))
        call("CAMERA::SET_CAM_ACTIVE", "i32,b->", a.cur, true)
        call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", true, false, 0, true, false, 0)
    elseif a.lost == REASSERT_MAX + 1 then
        log("CAMERA LOST | the game keeps taking the camera back; no more re-asserts")
    end
end

-- Jason's pose now (world), or nil and why
local function read_pose(ped)
    local x, y, z = read("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
    local fx, fy = read("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", ped)
    local heading = read("ENTITY::GET_ENTITY_HEADING", "h->f32", ped)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" or type(fx) ~= "number" or type(fy) ~= "number" or type(heading) ~= "number" then return nil, "pose unavailable" end
    local length = math.sqrt(fx * fx + fy * fy)
    if length < 0.1 then return nil, "invalid direction" end
    return { ped = ped, px = x, py = y, pz = z, fx = fx / length, fy = fy / length, heading = heading }
end

-- ---------- the pre-survey (before KEEP is confirmed) ----------
-- While a held catch waits for its decision the main script calls prepare_tick(true) every tick: the survey runs in the background in small steps (Site.UNITS_BG per tick), creates nothing and moves nothing, and is thrown away
-- when Jason moves or turns. When KEEP completes the plan is revalidated (about 12 probes) and used at once. prepare_tick(false) drops it.
function M.prepare_tick(want)
    if s then return end
    local S = site()
    if not want or tail or not S then prep = nil; if not want then prep_logs = 0 end; return end
    local now = clock()
    if not prep then
        if now < next_prep then return end
        local cfg = config()
        if not cfg.enabled then next_prep = now + 5; return end
        local ped = read("PLAYER::PLAYER_PED_ID", "->h")
        if not exists(ped) or using(ped) ~= false or read("CAMERA::IS_GAMEPLAY_CAM_RENDERING", "->b") ~= true then next_prep = now + 0.5; return end
        local pose = read_pose(ped)
        if not pose then next_prep = now + 0.5; return end
        prep = { pl = S.new(pose, cfg), t0 = now, pose = pose, next_chk = now + PREP_POLL }
        log(string.format("PREP | a catch is held: surveying the surroundings in the background (at most %d work units per tick; nothing is created, nothing moves)", S.UNITS_BG))
    end
    local p = prep
    if now >= p.next_chk then
        p.next_chk = now + PREP_POLL
        local cur = read_pose(p.pose.ped)
        local frame = (p.pl and p.pl.frame) or p.frame
        if frame then S.frame_update(frame) end
        if cur then
            local base = p.pl and p.pl.a or p.pose
            local d, dh = S.pose_drift(S.pose_in_frame(frame, cur), base)
            if d > S.POSE_TOL_M or dh > S.POSE_TOL_DEG then
                if prep_logs < 3 then prep_logs = prep_logs + 1; log(string.format("PREP | Jason moved %.2f m / turned %.1f deg: the pre-survey is thrown away and will be redone", d, dh)) end
                prep = nil; next_prep = now + PREP_RETRY; return
            end
        end
    end
    if p.pl then
        local ok, st = pcall(S.step, p.pl, S.UNITS_BG)
        if not ok then log("PREP | survey error: " .. tostring(st) .. " (the pre-survey is dropped; the survey will run after KEEP)"); prep = nil; next_prep = now + 5; return end
        if st == "done" then
            p.plan, p.frame, p.t_ready = p.pl.plan, p.pl.frame, now
            log(string.format("PREP | ready after %.2f s (%d ticks of work, %d probes, busiest tick %d work units and %.1f ms; %.1f ms of work in all): %s", now - p.t0, p.pl.steps, p.pl.probes, p.pl.max_u, p.pl.ms_max, p.pl.ms_work, tostring(p.plan.mode)))
            p.pose, p.pl = p.pl.a, nil
        end
    end
end

-- ---------- making the camera (after a plan exists) ----------
local function begin_camera(a, plan, frame)
    local S = site()
    if plan.mode ~= "cooler" and plan.mode ~= "nocooler" and plan.mode ~= "blind" then
        M.finish("no concealment camera could be verified (" .. tostring(plan.reason or plan.mode) .. "): R was NOT sent, use THROW BACK", true); return false
    end
    a.plan, a.world_cam = plan, true
    a.K = { plan.cam, plan.tgt, S.FOV }
    follow = nil
    if plan.ref and plan.ref0 then
        local f = frame or S.frame_new(plan.ref, plan.ref0)
        if f then S.frame_update(f); follow = f; a.follow = f end
    end
    local cx, cy, cz = xf(a.follow, plan.cam)
    local tx, ty, tz = xf(a.follow, plan.tgt)
    local cam = make_cam_world(cx, cy, cz, tx, ty, tz, S.FOV)
    if not cam then M.finish("camera create failed", true); return false end
    a.cam, a.cur = cam, cam
    if not call("CAMERA::SET_CAM_ACTIVE", "i32,b->", cam, true) then M.finish("camera activation failed", true); return false end
    a.render = true -- attempt restoration even if rendering throws
    if not call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", true, false, 0, true, false, 0) then M.finish("camera render failed", true); return false end
    local planned = clock() - a.t_start
    a.stage, a.t0, a.cam_ok = "arm", clock(), 0       -- the scene's own clock starts with the camera
    if a.mode == "A" then
        local P = prop()
        if P and P.enabled() and plan.cooler then
            local c = plan.cooler
            local wx, wy, wz = xf(a.follow, { c.x, c.y, c.z })
            a.prop_on = P.spawn({ plan = { cooler = { x = wx, y = wy, z = wz, along = c.along } }, heading = a.heading })
            if a.prop_on and follow then follow.cooler = c end
        end
    end
    log(string.format("START | mode %s | camera move %s, blended return %s | container prop %s | site plan: %s (ready %.2f s after KEEP) | planned shot, no zoom, fish already saved by KEEP | standing head height %s | R is NOT sent until the camera is confirmed", a.mode, (a.cfg.motion and a.mode == "A") and "on" or "off", (a.cfg.blend_out_ms or 0) > 0 and (a.cfg.blend_out_ms .. " ms") or "off (hard cut)", a.prop_on and "requested" or "off", tostring(plan.mode), planned, a.base and string.format("%.2f", a.base) or "unavailable"))
    return true
end

-- the blind shot, taken from where Jason stands now (geometry only, no probes): used when planning times out, Jason keeps moving, or nothing else could be verified
local function plan_blind(a, why)
    local S = site()
    local cur = read_pose(a.ped) or a
    local pl = a.planner
    local frame = pl and pl.frame
    if frame then S.frame_update(frame) end
    local ap = S.pose_in_frame(frame, cur)
    local deck, slack = pl and pl.deck, false
    if not deck then deck, slack = ap.pz - 0.95, true end
    local b = S.blind(ap, deck, slack, nil)
    if not b then M.finish("no concealment camera could be verified, not even a blind shot (" .. why .. "): R was NOT sent, use THROW BACK", true); return end
    log(string.format("PLAN | BLIND SHOT (%s): the camera looks away from Jason (bearing %d deg, pitch %d deg); his hands, the fish arc and his body are outside the frame by the geometry check%s", why, b.bearing, b.pitch, slack and " (deck height NOT verified: widened by 0.4 m)" or ""))
    begin_camera(a, { mode = "blind", cam = b.cam, tgt = b.tgt, deck = deck, slack = slack, ref = frame and frame.ref, ref0 = frame and frame.ref0, reason = why }, frame)
end

local function restart_plan(a, cur, why)
    local S = site()
    a.restarts = (a.restarts or 0) + 1
    if a.restarts > PLAN_RESTARTS then plan_blind(a, "Jason kept moving during the survey"); return end
    log(string.format("PLAN | %s: the survey starts again from where he stands (restart %d of %d)", why, a.restarts, PLAN_RESTARTS))
    a.planner = S.new(cur, a.cfg)
    if S.to_foreground then S.to_foreground(a.planner) end
end

-- one tick of the planning stage: the gameplay camera is still on, R has NOT been sent, the fish is still in his hand
local function plan_tick(a, now)
    local S = site()
    if not S then M.finish("the site planner is unavailable: no cinematic, R was NOT sent", true); return end
    if now >= (a.next_chk or 0) then
        a.next_chk = now + PLAN_POLL
        local h, _, good = a.observe()
        if not good then M.finish("catch observation unavailable during planning: R was NOT sent", true); return end
        if h == nil then M.finish("the fish was released during planning: no cinematic", true); return end
        if h ~= a.fish then M.finish("different fish during planning: no cinematic", true); return end
        local cur = read_pose(a.ped)
        if cur then
            local frame = a.planner.frame
            if frame then S.frame_update(frame) end
            local d, dh = S.pose_drift(S.pose_in_frame(frame, cur), a.planner.a)
            if d > S.POSE_TOL_M or dh > S.POSE_TOL_DEG then restart_plan(a, cur, string.format("Jason moved %.2f m / turned %.1f deg", d, dh)); return end
        end
    end
    if now - a.t_start >= PLAN_TIMEOUT then plan_blind(a, string.format("the survey was not finished %.1f s after KEEP", PLAN_TIMEOUT)); return end
    local ok, st = pcall(S.step, a.planner, S.UNITS_FG)
    if not ok then log("PLAN | survey error: " .. tostring(st)); plan_blind(a, "survey error"); return end
    if st ~= "done" then return end
    local pl = a.planner
    -- the plan must still fit where he stands NOW
    local cur = read_pose(a.ped)
    if cur and pl.plan.mode ~= "blind" then
        local frame = pl.frame
        if frame then S.frame_update(frame) end
        local d, dh = S.pose_drift(S.pose_in_frame(frame, cur), pl.a)
        if d > S.POSE_TOL_M or dh > S.POSE_TOL_DEG then restart_plan(a, cur, string.format("Jason moved %.2f m / turned %.1f deg while the survey finished", d, dh)); return end
    end
    log(string.format("PLAN | survey done %.2f s after KEEP: %s (%d ticks, %d probes, busiest tick %d work units and %.1f ms; %.1f ms of work in all)", now - a.t_start, tostring(pl.plan.mode), pl.steps, pl.probes, pl.max_u, pl.ms_max, pl.ms_work))
    begin_camera(a, pl.plan, pl.frame)
end

local function start_inner(h, observe)
    last_kept = h      -- from this moment the same fish cannot be kept again (M.blocks), and the scene is busy: a second KEEP hold is ignored while the survey runs
    if s then return end
    follow = nil
    if tail then log("SKIP | the previous camera blend is still finishing"); return end
    local cfg = config()
    if not cfg.enabled then log("SKIP | keep_scene.enabled = false in the settings file"); return end
    local ped = read("PLAYER::PLAYER_PED_ID", "->h")
    if not exists(ped) then log("SKIP | no player"); return end
    if using(ped) ~= false then log("SKIP | scenario state unavailable or already active"); return end
    if read("CAMERA::IS_GAMEPLAY_CAM_RENDERING", "->b") ~= true then log("SKIP | another camera active or query unavailable"); return end
    local pose, why = read_pose(ped)
    if not pose then log("SKIP | " .. why); return end
    serial = serial + 1
    s = { ped = ped, fish = h, observe = observe, t0 = clock(), t_start = clock(), heading = pose.heading, px = pose.px, py = pose.py, pz = pose.pz, fx = pose.fx, fy = pose.fy, id = serial, stage = "plan", cfg = cfg, cache = {}, hist = {}, mode = M.get_mode(), restarts = 0 }
    s.base = head_rel(ped, s.cache)
    s.rod_start = read("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", ped) == ROD_WEAPON
    s.rod_now = s.rod_start
    if s.mode == "B" and s.base == nil then
        log("MODE B | the head bone cannot be read, so kneeling could not be verified: running mode A instead")
        s.mode = "A"
    end
    local S = site()
    local pp = prep; prep = nil          -- the scene takes over whatever was prepared
    if not S then M.finish("the site planner is unavailable: no cinematic, R was NOT sent", true); return end
    -- 1. a plan prepared while the catch was held: revalidate it (about 12 probes, at once) and use it
    if pp and pp.plan then
        local frame = (pp.plan.ref and pp.plan.ref0) and S.frame_new(pp.plan.ref, pp.plan.ref0) or nil
        if frame then S.frame_update(frame) end
        local okr, ok, rwhy, n = pcall(S.revalidate, pp.plan, S.pose_in_frame(frame, s), frame)
        if not okr then rwhy = tostring(ok); ok = false; n = 0 end
        log(string.format("PLAN | prepared plan (%s, ready %.1f s before KEEP) %s | %s | %d revalidation probe(s)", tostring(pp.plan.mode), clock() - (pp.t_ready or clock()), ok and "REVALIDATED: used now" or "REJECTED", tostring(rwhy), n or 0))
        if ok then begin_camera(s, pp.plan, frame); return end
    end
    -- 2. the pre-survey was still running: it continues in the foreground (if Jason has not moved)
    if pp and pp.pl then
        local frame = pp.pl.frame
        if frame then S.frame_update(frame) end
        local d, dh = S.pose_drift(S.pose_in_frame(frame, s), pp.pl.a)
        if d <= S.POSE_TOL_M and dh <= S.POSE_TOL_DEG then
            s.planner = pp.pl
            if S.to_foreground then S.to_foreground(pp.pl) end
            log(string.format("PLAN | the pre-survey was still running (%d ticks done): it continues now, %d work units per tick; the gameplay camera stays on and R is NOT sent until a camera is confirmed", pp.pl.steps, S.UNITS_FG))
        end
    end
    -- 3. nothing usable: survey now
    if not s.planner then
        s.planner = S.new({ ped = ped, px = pose.px, py = pose.py, pz = pose.pz, fx = pose.fx, fy = pose.fy, heading = pose.heading }, cfg)
        if S.to_foreground then S.to_foreground(s.planner) end
        log(string.format("PLAN | no usable prepared plan: surveying now, at most %d work units per tick, for at most %.1f s; the gameplay camera stays on and R is NOT sent until a camera is confirmed", S.UNITS_FG, PLAN_TIMEOUT))
    end
end
function M.start(h, observe)
    local ok, err = pcall(start_inner, h, observe)
    if not ok then log("start error: " .. tostring(err)); M.finish("start error", true) end
end

-- v0.36.4 camera director (mode A): every frame the camera eases from K0 to K1 (a slow push-in and a slightly lower, tighter frame) with a tiny hand-held sway. The shot never rises toward the arm:
-- both keyframes keep the top of the frame well below the hand, so the release stays out of shot. A failing native turns the move off and the static K0 shot (the v0.36.3 shot) stays.
local function drive_cam(a, now)
    local sway = a.cfg and a.cfg.motion
    if a.move_off or a.mode ~= "A" or not (sway or a.follow) then return end   -- on a boat the camera is driven even with motion = false (it must stay with the boat)
    if now < (a.next_move or 0) then return end
    a.next_move = now + 0.012
    local el = now - a.t0
    -- the planned camera, in the vehicle's frame when Jason stands on one; fixed otherwise
    local cx, cy, cz = xf(a.follow, a.K[1])
    local tx, ty, tz = xf(a.follow, a.K[2])
    local fov = a.K[3]
    -- tiny hand-held sway (6 mm), the only movement: no zoom, no dolly
    if sway then
        cx = cx + SWAY_M * math.sin(el * 4.4) * a.fy
        cy = cy - SWAY_M * math.sin(el * 4.4) * a.fx
        cz = cz + SWAY_M * 0.7 * math.sin(el * 6.9 + 1.0)
    end
    local ok1 = call("CAMERA::SET_CAM_COORD", "i32,v3,b->", a.cam, cx, cy, cz, false)
    local ok2 = ok1 and call("CAMERA::POINT_CAM_AT_COORD", "i32,v3->", a.cam, tx, ty, tz)
    local ok3 = ok2 and call("CAMERA::SET_CAM_FOV", "i32,f32->", a.cam, fov)
    if not (ok1 and ok2 and ok3) then a.move_off = true; log("CAMERA MOVE | a camera native failed: the move is off, the static shot stays"); return end
    a.move_n = (a.move_n or 0) + 1
end

-- the kneel shot: made when Jason is MEASURED kneeling (never on the scenario flag alone)
local function cut_to_kneel(a)
    local cam = make_cam(a, 1.7, 2.3, -0.1, -0.15, 45.0)
    if not cam then log("CAMERA CUT | kneel camera could not be created; keeping the release shot"); return end
    local ok = call("CAMERA::SET_CAM_ACTIVE", "i32,b->", cam, true)
    if not ok then log("CAMERA CUT | kneel camera could not be activated; keeping the release shot"); call("CAMERA::DESTROY_CAM", "i32,b->", cam, false); return end
    call("CAMERA::SET_CAM_ACTIVE", "i32,b->", a.cam, false)
    call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", true, false, 0, true, false, 0)
    a.cam_b, a.cur = cam, cam
    local active = read("CAMERA::IS_CAM_ACTIVE", "i32->b", cam)
    log("CAMERA CUT | kneel shot active=" .. tostring(active))
    if active == false then
        call("CAMERA::SET_CAM_ACTIVE", "i32,b->", a.cam, true); a.cur = a.cam
        log("CAMERA CUT | the switch did not take; the release shot stays")
    end
end

-- The native release is confirmed (mode A): the container sounds and, when a fish model is configured, a temporary fish leaves the right hand and drops into the bag.
local SOUND_FILE = "fishing_business_sounds/bag_rustle.wav"
function do_release_effects(a)
    if not a.prop_on then return end
    local P0 = prop()
    if a.cfg and a.cfg.sound and not (P0 and P0.container_solid and P0.container_solid()) then   -- the sound is a soft-bag rustle: not played for a hard cooler
        local ok, played = pcall(function() return type(vise.audio) == "table" and type(vise.audio.play) == "function" and vise.audio.play(SOUND_FILE) end)
        log(string.format("SOUND | bag rustle %s (%s)", (ok and played == true) and "started" or "NOT played", ok and tostring(played) or tostring(played)))
    end
    local P = prop()
    if P and P.fish_throw then
        local hx, hy, hz = bone_pos(a.ped, a.fish_hand or "SKEL_R_Hand", a.cache)
        local started = P.fish_throw(hx, hy, hz)
        if P.fish_enabled and P.fish_enabled() then log("FISH PROP | " .. (started and "started at the right hand" or "not started (see the PROP lines)")) end
    end
end

-- one sample of the body every SAMPLE_POLL: head height, right-hand speed, scenario flag; logged every POSE_LOG s (this is what tells us why a stage did not end)
local function sample(a, now)
    local hr = head_rel(a.ped, a.cache)
    local hx, hy, hz = bone_pos(a.ped, a.fish_hand or "SKEL_R_Hand", a.cache)
    local flag = nil -- (not "x and y or nil": that turns false into nil)
    if a.stage == "enter" or a.stage == "kneel" or a.stage == "stand" then flag = using(a.ped) end
    a.hr, a.flag = hr, flag
    a.drop = (a.base and hr) and (a.base - hr) or nil
    if hr and (not a.low or hr < a.low) then a.low = hr end
    a.hist[#a.hist + 1] = { t = now, hr = hr, x = hx, y = hy, z = hz }
    while #a.hist > 0 and now - a.hist[1].t > 1.0 do table.remove(a.hist, 1) end
    -- hand speed over about 0.4 s; head movement over STAND_SETTLE
    a.hand_speed, a.head_move = nil, nil
    for _, e in ipairs(a.hist) do
        if now - e.t >= 0.4 and hx and e.x then
            local d = math.sqrt((hx - e.x) ^ 2 + (hy - e.y) ^ 2 + (hz - e.z) ^ 2)
            a.hand_speed = d / (now - e.t)
        end
    end
    local lo, hi, n = nil, nil, 0
    for _, e in ipairs(a.hist) do
        if now - e.t <= STAND_SETTLE and e.hr then lo = math.min(lo or e.hr, e.hr); hi = math.max(hi or e.hr, e.hr); n = n + 1 end
    end
    if n >= 4 and hi then a.head_move = hi - lo end
    if now >= (a.next_pose or 0) and (a.pose_lines or 0) < POSE_LOG_MAX then
        a.next_pose = now + POSE_LOG; a.pose_lines = (a.pose_lines or 0) + 1
        log(string.format("POSE | %.2f s | stage=%s | head %s (drop %s, lowest %s) | hand speed %s m/s | scenario flag=%s | rod=%s", now - a.t0, a.stage,
            hr and string.format("%.2f", hr) or "n/a", a.drop and string.format("%.2f", a.drop) or "n/a", a.low and string.format("%.2f", a.low) or "n/a",
            a.hand_speed and string.format("%.2f", a.hand_speed) or "n/a", tostring(flag), tostring(a.rod_now)))
    end
end

local function request_kneel(a, now, by)
    a.stage = "enter"; a.requested = true; a.request_t = now
    log(string.format("RELEASE CONFIRMED | by=%s | %.2f s after the R request; requesting kneel (mode B)", by, now - a.req_t))
    if not call("TASK::TASK_START_SCENARIO_IN_PLACE_HASH", "h,u32,i32,b,u32,f32,b->", a.ped, SCENARIO, 1800, true, 0, a.heading, false) then M.finish("scenario call failed"); return end
    log("SCENARIO REQUEST | kneel_browse_box | the deck close-up stays on until kneeling is measured; the scenario flag alone will not reveal Jason")
end

local function tick_inner()
    local a = s
    if not a then return end
    local now = clock()
    local elapsed = now - a.t0
    if vise.input.just_pressed("F10") or vise.input.just_pressed("ESCAPE") then M.finish("manual abort", true); return end
    if read("PLAYER::PLAYER_PED_ID", "->h") ~= a.ped or not exists(a.ped) then M.finish("player changed", true); return end
    if elapsed >= HARD_TIMEOUT then M.finish("hard timeout; check native fishing state"); return end
    if a.stage == "plan" then plan_tick(a, now); return end
    follow_tick()
    drive_cam(a, now)
    if a.prop_on then local P = prop(); if P then P.tick() end end
    -- 1. camera: confirmed before anything is sent; afterwards kept
    if a.stage == "arm" then
        local active = read("CAMERA::IS_CAM_ACTIVE", "i32->b", a.cur)
        local gp = read("CAMERA::IS_GAMEPLAY_CAM_RENDERING", "->b")
        if active == true and gp == false then a.cam_ok = (a.cam_ok or 0) + 1 else a.cam_ok = 0 end
        if a.cam_ok >= CAM_CONFIRM_POLLS then
            a.cam_ready = true; a.stage = "release"
            log(string.format("CAMERA CONFIRMED | active=true, gameplay camera not rendering | %.2f s after the start; sending R now", elapsed))
        elseif elapsed >= CAM_CONFIRM_LIMIT then
            M.finish(string.format("camera not confirmed after %.1f s (camera active=%s, gameplay camera rendering=%s): R was NOT sent, use THROW BACK", CAM_CONFIRM_LIMIT, tostring(active), tostring(gp)), true); return
        elseif gp == true and now >= (a.next_try or 0) then
            a.next_try = now + 0.2
            call("CAMERA::SET_CAM_ACTIVE", "i32,b->", a.cur, true)
            call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", true, false, 0, true, false, 0)
        end
        return
    end
    if a.cam_ready and now >= (a.next_cam or 0) then
        a.next_cam = now + 0.1
        if read("CAMERA::IS_GAMEPLAY_CAM_RENDERING", "->b") == true then reassert(a, "gameplay camera is rendering") end
    end
    -- 2. why does anything take seconds? log when the rod leaves the hand (and comes back)
    if now >= (a.next_rod or 0) then
        a.next_rod = now + ROD_POLL
        local rod = read("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", a.ped) == ROD_WEAPON
        if rod ~= a.rod_now then
            a.rod_now = rod
            if not rod and not a.rod_off_t then a.rod_off_t = now - (a.request_t or a.req_t or a.t0) end
            log(string.format("ROD | %s | %.2f s into the scene, stage=%s%s", rod and "selected again" or "put away", elapsed, a.stage, a.request_t and string.format(" (%.2f s after the kneel request)", now - a.request_t) or ""))
        end
    end
    if now >= (a.next_sample or 0) then a.next_sample = now + SAMPLE_POLL; sample(a, now) else return end
    -- 3. stages
    if a.stage == "release" then
        if not a.sent then
            a.sent = true; a.req_t = now; log("RELEASE_R_REQUEST | id=" .. a.id)
            -- v0.36.8: the hand that holds the fish is the one whose stillness ends the scene: the one nearest the fish
            local fx0, fy0, fz0 = read("ENTITY::GET_ENTITY_COORDS", "h,b->v3", a.fish, true)
            local best, bd = nil, nil
            for _, nm in ipairs({ "SKEL_R_Hand", "SKEL_L_Hand" }) do
                local bx, by, bz = bone_pos(a.ped, nm, a.cache)
                if bx and type(fx0) == "number" then
                    local d = math.sqrt((bx - fx0) ^ 2 + (by - fy0) ^ 2 + (bz - fz0) ^ 2)
                    if not bd or d < bd then best, bd = nm, d end
                end
            end
            a.fish_hand = best or "SKEL_R_Hand"; a.hist = {}
            log(string.format("FISH HAND | %s (%.2f m from the fish): its stillness decides when the release has finished", a.fish_hand, bd or -1))
        end
        local h, _, good = a.observe()
        if not good then M.finish("catch observation unavailable; no scenario"); return end
        if h ~= nil and h ~= a.fish then M.finish("different fish; no scenario"); return end
        local gone, by = false, nil
        if h == nil then gone, by = true, "held catch absent"
        else
            local att = read("ENTITY::IS_ENTITY_ATTACHED_TO_ENTITY", "h,h->b", a.fish, a.ped)
            if att == true then a.att_seen = true
            elseif att == false and a.att_seen then gone, by = true, "fish left the hand" end
        end
        if gone then
            if a.gone_by ~= by then a.gone_by, a.gone_t = by, now end
            if now - a.gone_t >= (by == "held catch absent" and REL_ABSENT or REL_DETACH) then
                a.released = true; a.release_t = now
                if a.mode == "A" then
                    a.stage = "settle"
                    do_release_effects(a)
                    log(string.format("RELEASE CONFIRMED | by=%s | %.2f s after the R request | mode A: no scenario; waiting for the release movement to settle", by, now - a.req_t))
                else request_kneel(a, now, by) end
                return
            end
        else a.gone_by, a.gone_t = nil, nil end
        if now - a.req_t >= REL_TIMEOUT then M.finish("release not confirmed; use normal THROW BACK if needed", true); return end
    elseif a.stage == "settle" then
        -- v0.36.7: the camera stays until the release movement has settled, however long the release takes (a slow release is not cut short by a clock). TARGET_S is a minimum scene length, SETTLE_LIMIT the safety net.
        local since = now - a.release_t
        local long_enough = elapsed >= TARGET_S
        if since >= SETTLE_MIN and a.hand_speed ~= nil then
            if a.hand_speed < SETTLE_SPEED then a.calm_t = a.calm_t or now else a.calm_t = nil end
            if a.calm_t and now - a.calm_t >= SETTLE_STABLE and long_enough then M.finish(string.format("release movement settled (right-hand speed %.2f m/s for %.1f s, %.2f s after the release)", a.hand_speed, SETTLE_STABLE, since)); return end
        elseif a.hand_speed == nil and since >= SETTLE_NO_HAND and long_enough then
            M.finish(string.format("no hand signal: ended %.1f s after the release", since)); return
        end
        if since >= SETTLE_LIMIT then M.finish(string.format("settle limit %.0f s after the release (right-hand speed %s)", SETTLE_LIMIT, tostring(a.hand_speed))); return end
    elseif a.stage == "enter" then
        if a.flag == true and not a.flag_seen then
            a.flag_seen = true
            log(string.format("SCENARIO FLAG | true %.2f s after the request (logged only: Jason is not revealed until his body is measured kneeling; head drop now %s)", now - a.request_t, a.drop and string.format("%.2f", a.drop) or "n/a"))
        end
        if a.drop and a.drop >= POSE_MIN_DROP then a.down_t = a.down_t or now else a.down_t = nil end
        if a.down_t and now - a.down_t >= KNEEL_DOWN_STABLE then
            a.seen = true; a.seen_t = now; a.stage = "kneel"
            log(string.format("KNEEL CONFIRMED | physical: head %.2f m below standing for %.2f s | %.2f s after the request | scenario flag=%s%s", a.drop, KNEEL_DOWN_STABLE, now - a.request_t, tostring(a.flag), a.rod_off_t and string.format(" | the rod was put away %.2f s after the request", a.rod_off_t) or ""))
            cut_to_kneel(a)
        elseif now - a.request_t >= ENTRY_TIMEOUT then
            M.finish(string.format("kneeling not measured within %.0f s (scenario flag %s, head drop %s)", ENTRY_TIMEOUT, tostring(a.flag), a.drop and string.format("%.2f", a.drop) or "n/a")); return
        end
    elseif a.stage == "kneel" then
        if a.flag == true then a.flag_seen = true end
        if a.flag_seen and a.flag == false then a.stage = "stand"; a.stand_t = now; log("SCENARIO EXIT | the scenario flag went false by itself; waiting for physical standing")
        elseif now - a.seen_t >= KNEEL_HOLD then
            call("TASK::CLEAR_PED_TASKS", "h,b,b->", a.ped, true, true)
            a.stage = "stand"; a.stand_t = now; log("SCENARIO EXIT REQUEST | the scenario is asked to end; the camera stays on until physical standing is measured")
        end
    elseif a.stage == "stand" then
        local hr = a.hr
        local by
        if a.base and hr and hr >= a.base - POSE_TOL then
            a.up_t = a.up_t or now
            if now - a.up_t >= STAND_STABLE then by = string.format("head back at standing height (%.2f vs %.2f)", hr, a.base) end
        else a.up_t = nil end
        if not by and hr and a.low and (hr - a.low) >= POSE_MIN_DROP and a.head_move and a.head_move <= STAND_SETTLE_MOVE then
            a.rest_t = a.rest_t or now
            if now - a.rest_t >= 0.1 then by = string.format("head risen %.2f m from its lowest point and still (standing height was %.2f, now %.2f)", hr - a.low, a.base or 0, hr) end
        else a.rest_t = nil end
        if by then M.finish("stand-up confirmed: " .. by .. string.format(" | %.2f s after the exit request", now - a.stand_t)); return end
        if now - a.stand_t >= STAND_TIMEOUT then M.finish(string.format("standing not measured within %.0f s of the exit request (head %s, lowest %s, standing %s)", STAND_TIMEOUT, hr and string.format("%.2f", hr) or "n/a", a.low and string.format("%.2f", a.low) or "n/a", a.base and string.format("%.2f", a.base) or "n/a")); return end
    end
end
function M.tick()
    local ok, err = pcall(tick_inner)
    if not ok then log("tick error: " .. tostring(err)); M.finish("tick error", true) end
end

-- After the scene: is the rod in Jason's hand and staying there? (rod selected for ROD_STABLE s in a row; a rod put away again is not a success.)
-- Re-equipping the rod is OFF by default (v0.36.2: both requests failed); keep_scene.reequip_rod = true brings it back for experiments.
-- For the first POSE_AFTER_S s the head height is logged too, to show whether Jason was still standing up when the camera returned.
function M.watch_tick()
    if tail then local ok, err = pcall(tail_tick); if not ok then log("blend error: " .. tostring(err)); tail = nil end end
    local P = prop(); if P and (s == nil or not s.prop_on) then pcall(P.tick) end
    if s == nil and follow then pcall(follow_tick) end
    local w = watch
    if not w then return end
    local ok, err = pcall(function()
        local now = clock()
        local el = now - w.t0
        if now >= w.next then
            w.next = now + WATCH_POLL
            if s then watch = nil; return end -- another scene started
            local ped = read("PLAYER::PLAYER_PED_ID", "->h")
            if ped ~= w.ped or not exists(ped) then watch = nil; return end
            local rod = read("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", ped) == ROD_WEAPON
            local h, _, _, status = w.observe()
            if rod then w.rod_since = w.rod_since or now; w.gone_since = nil else
                if w.rod_since and not w.done then
                    log(string.format("RESUME | the rod was selected for only %.2f s and then put away (%.1f s after the scene): not counted as resumed", now - w.rod_since, el))
                end
                w.rod_since = nil; w.gone_since = w.gone_since or now
            end
            local key = tostring(rod) .. "|" .. tostring(status) .. "|" .. tostring(h ~= nil)
            if key ~= w.key then
                w.key = key
                log(string.format("RESUME WATCH | %.1f s after the scene | rod selected=%s | fishing state=%s%s", el, tostring(rod), tostring(status), h ~= nil and " (a catch is held)" or ""))
            end
            if rod and not w.done and now - w.rod_since >= ROD_STABLE then
                w.done = true
                log(string.format("RESUME RESULT | the rod has stayed selected for %.1f s (%.1f s after the scene)%s | fishing state=%s | cast to confirm that fishing works", ROD_STABLE, el, w.reequips > 0 and (" after " .. w.reequips .. " re-equip request(s)") or " without any request", tostring(status)))
            end
            if el <= POSE_AFTER_S and now >= (w.next_pose or 0) then
                w.next_pose = now + 0.5
                local hr = head_rel(ped, w.cache)
                log(string.format("POSE AFTER | %.1f s after the scene | head %s (standing height %s) | scenario flag=%s", el, hr and string.format("%.2f", hr) or "n/a", w.base and string.format("%.2f", w.base) or "n/a", tostring(using(ped))))
            end
            if (not rod) and not w.done and w.cfg and w.cfg.reequip_rod and w.rod_start and w.reequips < REEQUIP_MAX and w.gone_since
                and now - w.gone_since >= REEQUIP_AFTER and now - (w.last_req or -99) >= REEQUIP_RETRY and using(ped) ~= true then
                w.reequips = w.reequips + 1; w.last_req = now
                log(string.format("RESUME | the rod has been missing for %.1f s: asking for it (request %d of %d)", now - w.gone_since, w.reequips, REEQUIP_MAX))
                call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", ped, ROD_WEAPON, true, 0, false, false, 0)
            end
        end
        if el >= WATCH_S then
            log(string.format("RESUME WATCH END | rod stable=%s | re-equip requests=%d | a log line alone cannot show that fishing works: cast to check", tostring(w.done == true), w.reequips))
            watch = nil
        end
    end)
    if not ok then log("watch error: " .. tostring(err)); watch = nil end
end
function M.watching() return watch ~= nil end

-- On unload only clean up what this module owns; no save changes.
if type(vise.on_unload) == "function" then vise.on_unload(function()
    M.finish("unload", true); watch = nil; prep = nil
    if tail then destroy_cams(tail.cams); call("CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", false, false, 0, true, false, 0); tail = nil end
    local P = prop(); if P then pcall(P.shutdown) end
    follow = nil
end) end
return M
