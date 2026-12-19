-- Fishing Reimagined SETTINGS (v1.0.0). Optional: the mod works exactly as installed. You never need to open or change this file.
--
-- To change something, edit the value after the = sign, keep the quotes where they are, save the file and restart the game (or reload scripts).
-- A value that is not valid is ignored (the log says so) and the default is used. Lines starting with -- are notes only.
-- When you update the mod, keep your own copy of this file: new versions would put the defaults back.

return {
    -- Initial prices before the player makes a choice in the inventory. DEFAULT keeps the original economy.
    -- MARKET uses US dockside rates per pound. In the inventory use P / Xbox X / PS Square to switch and save.
    initial_price_mode = "DEFAULT",

    -- ---- Selling to Kenton ------------------------------------------------------------------------------------------------------------
    -- SELL FISH always shows as the game's own prompt when you walk up to Kenton with fish. (v0.34.4 / v0.34.5 had prompt_mode and hud_option_rows here:
    -- they are retired; if your copy of this file still has them they are ignored.)
    prompt_anchor = "position",    -- where the game's SELL FISH prompt is placed: "position" (default: at Kenton's spot, shows as you walk up) or "entity" (on Kenton himself:
                                   -- the v0.34.6 way, which only showed after targeting him). Change only if the default prompt does not show for you.
    kenton_radius = 2.5,           -- metres: how close you must be for the game's own prompt (2 to 5)
    prompt_text = "SELL FISH",     -- the words on the prompt
    shop_x = -2009.0,              -- where Kenton's counter is. The prompt is placed here, so it does not depend on finding Kenton as a ped.
    shop_y = -5707.2,              -- Change these three only if the shop is somewhere else in your game.
    shop_z = 2.2,
    prompt_height = 0.5,           -- metres above the counter spot the prompt floats at (0 to 3)
    require_kenton = false,        -- false (default): the prompt shows at the counter even if Kenton cannot be detected, but not when he was seen earlier and is gone.
                                   -- true: the prompt only shows while Kenton is positively detected.
    pay_bucket = "WALLET",         -- "WALLET" pays sales into your on-hand cash (default), "BANK" into your bank account

    -- ---- The FISH SOLD card (shown for 4 seconds after a sale) ----------------------------------------------------------------------
    card_width = 350,              -- size in screen units (the screen is 1080 units high); 240 to 400. v1.0.0 final was 290, v0.34.4 was 400
    card_top = 108,                -- distance from the top edge: just under the money display
    card_right = 40,               -- distance from the right edge
    card_seconds = 4.2,            -- how long it stays

    -- ---- Controller buttons -----------------------------------------------------------------------------------------------------------
    -- The button pictures follow the device you used last. Change these only if a PlayStation controller shows Xbox buttons or the other way round.
    controller_glyphs = "AUTO",                  -- "AUTO", "PLAYSTATION" or "XBOX"
    unidentified_controller_glyphs = "PLAYSTATION", -- used when the game cannot tell which controller it is
    initial_input_device = "AUTO",               -- "AUTO", "KEYBOARD" or "CONTROLLER": what the pictures show before your first button press

    -- ---- Advanced (leave alone unless asked to change it) ---------------------------------------------------------------------------
    -- KEEP scene (v0.36.9). While a caught fish is held the script LOOKS at the surroundings in small steps (probes only), picks a spot for the cooler beside Jason and a camera that hides the release; when KEEP completes it checks the plan again, makes that camera, and only then sends the
    -- release. The camera returns only after the release movement has finished (at least three seconds in all). On a boat the cooler and camera follow the boat. If no safe spot exists there is no cooler, but the release is still hidden; if no hiding camera can be verified at all, nothing is sent and the fish stays in his hand (THROW BACK).
    -- cam_distance = 1.4 (1.2-2.2) and cam_height = 2.4 (1.6-2.4) (v1.0.0; v0.36.9 was 2.0 and 2.1) are the preferred camera distance from the cooler and height above the deck (the survey may choose others in those ranges). container_yaw = 0 adds degrees to the cooler's turn.
    -- prop = true (default) puts a fishing cooler (an original Rockstar model; the duffel if none can be used) on the deck for the shot; container_model = "<model name>" tries that model first; it stays until the camera has finished returning, then fades and is deleted. prop = false turns it off. sound = false mutes its rustle.
    -- fish_prop_model = "<model name>" is EXPERIMENTAL and OFF unless you set it: a temporary fish of that model drops from his right hand into the bag when the release is confirmed. No fish model name is known
    -- to this mod; use a prop model name from your own exports. motion = false keeps the camera still. blend_out_ms = 0 returns with a hard cut (default 300, up to 1500).
    -- mode = "B" is an EXPERIMENT for developers only: it asks for the kneel scenario and Jason drops the rod. enabled = false turns the scene off (KEEP then only saves the fish).
    -- reequip_rod = true asks for the rod again after the scene (off: both requests failed in v0.36.2).
    -- Uncomment to change: keep_scene = { enabled = true, mode = "A", motion = true, blend_out_ms = 300, prop = true, sound = true, cam_distance = 1.4, cam_height = 2.1, container_yaw = 0, fish_prop_model = nil, reequip_rod = false },
}
