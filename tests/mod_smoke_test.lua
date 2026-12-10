-- Whole-mod test. Loads darktide_dualsense through its .mod file into the stand-in DMF and runs
-- it against the game's real HapticTriggerEffects and HapticTrigger code and the real trigger
-- templates from a source mirror. The call-site classes, the engine and the save data are
-- stand-ins. Expected effects are worked out by hand from the templates at the PS5 default
-- strength ("strong": resistance x0.5, vibration x0.75).
--
-- The pad is the scripted stand-in by default, so every report is checked byte for byte.
-- With --real-pad the mod talks to the DualSense on this PC's USB instead (never while the game
-- runs), the pad's own status is read back after each step, and both triggers are Off at the end.
--
-- With --dist the mod is loaded from dist/mods, as tools/build.ps1 assembles it for installing,
-- instead of from the repository's mod/ and shared/ folders.
--
-- Run: luajit tests/mod_smoke_test.lua <mirror_root> [--real-pad] [--dist] [--verbose]

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("mod_smoke")

local REAL_PAD, DIST, VERBOSE = t.has_flag("--real-pad"), t.has_flag("--dist"), t.verbose

if not t.mirror then
	t.skip("no source mirror: pass its root as the first argument or set DTDS_MIRROR")
	t.finish()
end

local ffi = require("ffi")
local Effects = dofile(t.root .. "/shared/effects.lua")
local make_game = dofile(t.root .. "/tests/support/fake_game.lua")
local make_fake_hid = dofile(t.root .. "/tests/support/fake_hid.lua")
local make_dmf = dofile(t.root .. "/tests/support/fake_dmf.lua")
local PadReport = dofile(t.root .. "/tests/support/pad_report.lua")
local install_mirror = dofile(t.root .. "/tests/support/mirror_env.lua")

local MOD_NAME = "darktide_dualsense"
local MOD_ROOT = t.root .. (DIST and "/dist/mods/" or "/mod/")
local SHARED_IN_MOD = "^" .. MOD_NAME .. "/scripts/mods/" .. MOD_NAME .. "/shared/"
local FRAME = 1 / 60
local REAL_FRAME_MS = 2
-- Longer than the link's one-second status read, so the pad's answer is newer than the write.
local REAL_SETTLE_MS = 1400
-- Longer than the time a connection has to work before the mod calls the pad connected.
local PROVEN_MS = 3500
local SCRIPTED_STEP_MS = 100
local STUB_SOUND = "wwise/events/weapon/play_ps5_rumble_dual_stub_right"

-- The game as the mod sees it ------------------------------------------------------------------------

local env = install_mirror(t.mirror)
local game = make_game({ class = class, classes = CLASSES, haptics = false })

for path, module in pairs(game.modules) do
	env.loaded[path] = module
end

-- The real module reads the character state's name; the stand-in keeps the same call shape.
env.loaded["scripts/utilities/attack/player_unit_status"] = {
	is_disabled = function (character_state_component)
		return character_state_component.state_name == "netted"
	end,
}

Managers = game.Managers
Mods = { lua = { ffi = ffi, debug = debug } }

local log_lines, fake, clock_ms = {}, nil, 0
local hid_load_error = nil -- set: the HID module raises this when the mod builds it
local scout_broken = false -- set: the investigation tools' file returns a factory that raises

__print = function (text)
	log_lines[#log_lines + 1] = text

	if VERBOSE then
		print(text)
	end
end

local templates = require("scripts/settings/equipment/haptic_trigger_templates")

-- The stand-in DMF --------------------------------------------------------------------------------------

local dmf = make_dmf({
	resolve = function (path)
		-- The build copies shared/ into the mod; in the repository it is one folder for all mods.
		if not DIST and path:find(SHARED_IN_MOD) then
			return t.root .. "/shared/" .. path:gsub(SHARED_IN_MOD, "") .. ".lua"
		end

		return MOD_ROOT .. path .. ".lua"
	end,
	-- The scripted pad and a clock the test moves, in place of the two FFI modules.
	replace = function (path)
		if REAL_PAD then
			return nil
		elseif path:find("/shared/hid$") then
			return function ()
				if hid_load_error then
					error(hid_load_error, 0)
				end

				return fake.hid
			end
		elseif scout_broken and path:find("/core/haptics_scout$") then
			return function ()
				error("scout broken", 0)
			end
		elseif path:find("/shared/clock$") then
			return function ()
				return function ()
					return clock_ms
				end
			end
		end

		return nil
	end,
})

dmf.install_globals(_G)

if REAL_PAD then
	ffi.cdef("void Sleep(uint32_t milliseconds);")
end

local mod

if DIST and not io.open(MOD_ROOT .. MOD_NAME .. "/" .. MOD_NAME .. ".mod", "r") then
	t.check(false, "dist/mods/" .. MOD_NAME .. " exists; run tools/build.ps1 first")
	t.finish()
end

local function load_mod(settings, enabled)
	fake = make_fake_hid()
	dmf.next_settings, dmf.next_enabled = settings, enabled

	dofile(MOD_ROOT .. MOD_NAME .. "/" .. MOD_NAME .. ".mod").run()

	mod = dmf.get_mod(MOD_NAME)

	return mod
end

local function frames(count, dt)
	for _ = 1, count or 1 do
		if REAL_PAD then
			ffi.C.Sleep(REAL_FRAME_MS)
		else
			clock_ms = clock_ms + (dt or FRAME) * 1000
		end

		dmf.run_event(mod, "update", dt or FRAME)
	end
end

local function status_text()
	local first = #dmf.chat + 1

	dmf.commands.dualsense()

	return table.concat(dmf.chat, "\n", first)
end

-- Lets the mod's own clock run without moving game time.
local function wait_ms(ms)
	local waited = 0

	while waited < ms do
		if REAL_PAD then
			frames(1, 0)

			waited = waited + REAL_FRAME_MS
		else
			clock_ms = clock_ms + SCRIPTED_STEP_MS
			waited = waited + SCRIPTED_STEP_MS

			dmf.run_event(mod, "update", 0)
		end
	end
end

-- Lets the pad catch up without moving game time: one frame for the scripted pad; for the real
-- one, long enough for the mod's next status read.
local function settle()
	if REAL_PAD then
		wait_ms(REAL_SETTLE_MS)
	else
		frames(1, 0)
	end
end

local function find_log(fragment, from)
	for i = from or 1, #log_lines do
		if log_lines[i]:find(fragment, 1, true) then
			return log_lines[i]
		end
	end

	return nil
end

local function chat_has(fragment)
	return table.concat(dmf.chat, "\n"):find(fragment, 1, true) ~= nil
end

-- An effect the test expects on a trigger: fx("weapon", 2, 4, 3), fx("vibration", 2, 5, 10),
-- fx("multi_position_feedback", { ten strengths }).
local EFFECT_NAMES = { [0] = "none", [1] = "feedback", [2] = "weapon", [3] = "vibration" }

local function fx(mode_name, ...)
	local params = type(...) == "table" and ... or { ... }
	local status, bytes = Effects.encode(Effects.MODE[mode_name], params)

	assert(status == "effect", "the test expects an effect the encoder rejects: " .. mode_name)

	return { hex = Effects.hex(bytes), kind = EFFECT_NAMES[Effects.status_effect(bytes)], text = Effects.describe(Effects.MODE[mode_name], params) }
end

local OFF = { hex = Effects.hex(Effects.off()), kind = "none", text = "off" }

-- What the scripted pad was last told, per trigger.
local function written()
	return PadReport.last(fake.reports, fake.pad, "nothing written")
end

local function expect_pad(right, left, what)
	settle()

	if REAL_PAD then
		local text = status_text()

		t.eq(text:match("R2 effect=(%w+)"), right.kind, what .. ": R2 as the pad reports it")
		t.eq(text:match("L2 effect=(%w+)"), left.kind, what .. ": L2 as the pad reports it")
	else
		local got_right, got_left = written()

		t.eq(got_right, right.hex, what .. ": R2 " .. right.text)
		t.eq(got_left, left.hex, what .. ": L2 " .. left.text)
	end
end

local function weapon_action(template, overrides)
	local fields = { _weapon_template = { haptic_trigger_template = template } }

	for key, value in pairs(overrides or {}) do
		fields[key] = value
	end

	return game.new_action("ActionShootHitScan", fields)
end

-- Hand-worked expectations ------------------------------------------------------------------------

-- ranged.assault: weapon 2..4 strength 5; left zones 0,1,1,1,2,0,0,2,3,0; vibration amplitude 7.
local ASSAULT_RIGHT = fx("weapon", 2, 4, 3) -- 5 x 0.5 = 2.5 -> 3
local ASSAULT_LEFT = fx("multi_position_feedback", { 0, 1, 1, 1, 1, 0, 0, 1, 2, 0 })
local ASSAULT_FIRE = fx("vibration", 2, 5, 10) -- 7 x 0.75 = 5.25 -> 5, at 1 / 0.1 s
local ASSAULT_FIRE_LOW_AMMO = fx("vibration", 2, 6, 10) -- min(7 + 2.25, 8) x 0.75 = 6
local ASSAULT_RIGHT_FULL = fx("weapon", 2, 4, 4) -- 5 x 0.75 = 3.75 -> 4
-- melee.chainsword: right 0,0,0,1,0,0,0,0,0,1; left 0,0,0,0,1,0,0,1,1,1; vibration 7 at zone 4.
local CHAIN_RIGHT = fx("multi_position_feedback", { 0, 0, 0, 1, 0, 0, 0, 0, 0, 1 })
local CHAIN_LEFT = fx("multi_position_feedback", { 0, 0, 0, 0, 1, 0, 0, 1, 1, 1 })
local CHAIN_REV = fx("vibration", 4, 5, 20) -- halfway between 10 and 30 Hz
-- ranged.dual_stubpistol_right: weapon 2..3 strength 5; left 0,0,0,1,1,2,2,2,3,4; vibration 8 at
-- the template's own 2 Hz, with a PS5 rumble sound event.
local STUB_RIGHT = fx("weapon", 2, 3, 3)
local STUB_LEFT = fx("multi_position_feedback", { 0, 0, 0, 1, 1, 1, 1, 1, 2, 2 })
local STUB_FIRE = fx("vibration", 2, 6, 2)
-- ranged.crossbow: slope 3..5 strength 8 -> 3; left 0,0,0,1,3,1,2,1,0,0.
local CROSSBOW_RIGHT = fx("slope_feedback", 3, 5, 4, 2)
local CROSSBOW_LEFT = fx("multi_position_feedback", { 0, 0, 0, 1, 2, 1, 1, 1, 0, 0 })

-- Load and start ------------------------------------------------------------------------------------

load_mod()

t.eq(#dmf.errors, 0, "load: no DMF errors")
t.eq(mod:get("trigger_effects_enabled"), true, "load: option defaults are applied")
t.eq(mod:get("ranged_vibration_strength"), "strong", "load: strength defaults are applied")
t.eq(mod._data.is_togglable, true, "load: the mod can be switched off in DMF")
t.eq(mod._data.name, "Darktide DualSense", "load: readable name")
t.check(find_log("DTDS|MOD|load version=") ~= nil, "load: version logged")

frames(1)

t.check(find_log("DTDS|CAPTURE|method=upvalue") ~= nil, "start: the real output function is found by its upvalue",
	find_log("DTDS|CAPTURE|") or find_log("DTDS|FEATURE|"))
t.check(find_log("DTDS|HOOKS|scan=1") ~= nil, "start: call sites hooked")
t.check((find_log("DTDS|HOOKS|scan=1") or ""):find("missing_bases=none", 1, true) ~= nil, "start: no call-site class is missing",
	find_log("DTDS|HOOKS|scan=1"))
t.check(find_log("DTDS|LINK|connect ok") ~= nil, "start: pad connected", find_log("DTDS|LINK|"))
t.check(not chat_has("DualSense connected by USB"), "start: not announced before the connection has proven itself")
t.check(status_text():find("pad=connecting", 1, true) ~= nil, "start: status says connecting")
wait_ms(PROVEN_MS)
t.check(chat_has("DualSense connected by USB"), "start: the player is told once the connection has lasted")
t.check(rawget(Managers.input, "haptic_trigger_effects") == nil, "start: Managers.input is left alone")
t.eq(IS_PLAYSTATION, false, "start: the platform flag is left alone")
expect_pad(OFF, OFF, "start")

-- What the game does on its own still goes to the game's device.
do
	CLASSES.HapticTrigger:new("right"):_set_no_effect()

	t.eq(#game.engine_calls, 1, "outside the mod: the game's own trigger call reaches the game's device")
	expect_pad(OFF, OFF, "outside the mod")
end

-- An automatic gun: template, fire vibration, stop, low ammo.
do
	local action = weapon_action(templates.ranged.assault)
	local ammo = CLASSES.MeltagunAmmoCountEffects:new({ _is_local_unit = true, _ammo_percentage = 100 })

	action:start({})
	expect_pad(ASSAULT_RIGHT, ASSAULT_LEFT, "assault template")

	action:fixed_update(FRAME, 1)
	expect_pad(ASSAULT_FIRE, ASSAULT_LEFT, "assault firing")

	action:_set_fire_state(1, "shot")
	frames(3)
	expect_pad(ASSAULT_FIRE, ASSAULT_LEFT, "inside the stop time")

	frames(4)
	expect_pad(ASSAULT_RIGHT, ASSAULT_LEFT, "after the stop time")

	ammo.next_percentage = 5

	ammo:update()
	action:fixed_update(FRAME, 2)
	expect_pad(ASSAULT_FIRE_LOW_AMMO, ASSAULT_LEFT, "firing on low ammo")

	action:finish("done")
	frames(7)
	expect_pad(ASSAULT_RIGHT, ASSAULT_LEFT, "action finished")
	t.eq(#game.engine_calls, 1, "assault: nothing more reached the game's device")
end

-- Unwield clears both triggers and the ammo scaling.
do
	game.new_action("ActionUnwieldToPrevious"):start({})
	expect_pad(OFF, OFF, "unwield")

	local action = weapon_action(templates.ranged.assault)

	action:start({})
	action:fixed_update(FRAME, 3)
	expect_pad(ASSAULT_FIRE, ASSAULT_LEFT, "after unwield the low-ammo boost is gone")
	action:finish("done")
	frames(7)
end

-- A chain weapon revving.
do
	local chain = CLASSES.ChainWeaponEffects:new({
		_is_local_unit = true,
		_chain_speed_template = { haptic_vibration_intensity = { min = 10, max = 30 } },
		next_intensity = 0.5,
	})

	game.new_action("ActionWeaponBase", { _weapon_template = { haptic_trigger_template = templates.melee.chainsword } }):start({})
	expect_pad(CHAIN_RIGHT, CHAIN_LEFT, "chainsword template")

	chain:_update_intensity(FRAME, 4)
	expect_pad(CHAIN_REV, CHAIN_LEFT, "chainsword revving")
end

-- The dual stub pistol: template frequency, and a PS5 rumble sound the PC build cannot play.
do
	local action = weapon_action(templates.ranged.dual_stubpistol_right)

	action:start({})
	expect_pad(STUB_RIGHT, STUB_LEFT, "dual stub template")

	action:fixed_update(FRAME, 5)
	expect_pad(STUB_FIRE, STUB_LEFT, "dual stub firing")
	t.eq(#game.sounds, 0, "dual stub: the PS5 rumble sound is not played")
	t.check(status_text():find("rumble_sounds_dropped=1", 1, true) ~= nil, "dual stub: the dropped sound is counted")

	Managers.ui:play_2d_sound(STUB_SOUND)

	t.eq(#game.sounds, 1, "dual stub: the same sound from the game itself passes")
end

-- A condition function picks the template from the weapon's state.
do
	local seen
	local action = weapon_action(templates.ranged.assault, {
		_weapon_extension = {
			condition_func_params = function (_, slot)
				return { slot = slot, charged = true }
			end,
		},
	})

	action:start({
		haptic_trigger_template_condition_func = function (_, params)
			seen = params

			return params.charged and templates.ranged.crossbow or templates.ranged.assault
		end,
	})
	expect_pad(CROSSBOW_RIGHT, CROSSBOW_LEFT, "template from a condition function")
	t.eq(seen and seen.slot, "slot_primary", "condition function: it gets the wielded slot's parameters")
end

-- Menus and disabling character states, as the game's update decides.
do
	game.menu_open = true

	frames(1)
	expect_pad(OFF, OFF, "menu open")

	game.menu_open = false

	frames(1)
	expect_pad(CROSSBOW_RIGHT, CROSSBOW_LEFT, "menu closed")

	local netted = CLASSES.PlayerCharacterStateNetted:new({ state_name = "netted" })

	netted:on_enter()
	frames(1)
	expect_pad(OFF, OFF, "netted")

	netted:on_exit()
	frames(1)
	expect_pad(CROSSBOW_RIGHT, CROSSBOW_LEFT, "freed")

	CLASSES.PlayerCharacterStateNetted:new({ state_name = "walking" }):on_enter()
	frames(1)
	expect_pad(CROSSBOW_RIGHT, CROSSBOW_LEFT, "an ordinary character state")
end

-- The status command, and nothing that identifies the device in chat or log.
do
	local text = status_text()

	for _, fragment in ipairs({ "Darktide DualSense 0.", "state=running", "capture=upvalue", "pad=connected", "sound_guard=true" }) do
		t.check(text:find(fragment, 1, true) ~= nil, "status mentions " .. fragment, text)
	end

	local everything = (table.concat(log_lines, "\n") .. "\n" .. table.concat(dmf.chat, "\n")):lower()

	for _, fragment in ipairs({ "\\\\?\\", "hid#", "vid_", "pid_", "{" }) do
		t.check(everything:find(fragment, 1, true) == nil, "log and chat hold no device path fragment " .. fragment)
	end
end

-- The investigation command is wired in and answers in chat.
do
	local before = #dmf.chat

	dmf.commands.dualsense_dev()

	t.check(table.concat(dmf.chat, "\n", before + 1):find("usage: rec on|off", 1, true) ~= nil, "dualsense_dev without arguments shows its usage")
end

if not REAL_PAD then
	-- Strength options reach the game's own multipliers; like on PS5 they show at the next effect.
	do
		mod:set("ranged_resistance_strength", "full", true)
		expect_pad(CROSSBOW_RIGHT, CROSSBOW_LEFT, "strength changed, effect not yet re-applied")

		local action = weapon_action(templates.ranged.assault)

		action:start({})
		expect_pad(ASSAULT_RIGHT_FULL, fx("multi_position_feedback", { 0, 1, 1, 1, 2, 0, 0, 2, 2, 0 }), "full resistance")

		mod:set("ranged_vibration_strength", "off", true)
		action:fixed_update(FRAME, 6)
		expect_pad(ASSAULT_RIGHT_FULL, fx("multi_position_feedback", { 0, 1, 1, 1, 2, 0, 0, 2, 2, 0 }), "vibration off: firing changes nothing")

		mod:set("ranged_resistance_strength", "off", true)
		action:start({})
		expect_pad(OFF, OFF, "resistance off")

		mod:set("ranged_resistance_strength", "strong", true)
		mod:set("ranged_vibration_strength", "strong", true)
		action:start({})
		expect_pad(ASSAULT_RIGHT, ASSAULT_LEFT, "back to the defaults")
	end

	-- The on/off option, and the layout rule with its override.
	do
		mod:set("trigger_effects_enabled", false, true)

		t.eq(fake.closes, 1, "option off: pad closed")
		t.eq(PadReport.right(fake.final_reports[1]) .. PadReport.left(fake.final_reports[1]), OFF.hex .. OFF.hex,
			"option off: both triggers Off in the closing report")

		mod:set("trigger_effects_enabled", true, true)
		expect_pad(ASSAULT_RIGHT, ASSAULT_LEFT, "option on: the current template returns")

		game.save_data.input_settings.controller_layout = "BumperAttackerBlocker"

		frames(70)

		t.eq(fake.closes, 2, "bumper layout: effects off, as on PS5")

		mod:set("respect_controller_layout", false, true)
		expect_pad(ASSAULT_RIGHT, ASSAULT_LEFT, "layout rule switched off")

		mod:set("respect_controller_layout", true, true)

		t.eq(fake.closes, 3, "layout rule back on: effects off again")

		game.save_data.input_settings.controller_layout = "default"

		frames(70)
		expect_pad(ASSAULT_RIGHT, ASSAULT_LEFT, "default layout again")
	end

	-- The debug option logs effect changes.
	do
		local from = #log_lines + 1

		mod:set("debug_log", true, true)
		weapon_action(templates.ranged.crossbow):start({})

		t.check(find_log("DTDS|FX|right slope_feedback(3,5,4,2)", from) ~= nil, "debug log: right effect", find_log("DTDS|FX|", from))
		t.check(find_log("DTDS|FX|left multi_position_feedback(0,0,0,1,2,1,1,1,0,0)", from) ~= nil, "debug log: left effect")

		mod:set("debug_log", false, true)

		from = #log_lines + 1

		weapon_action(templates.ranged.assault):start({})

		t.check(find_log("DTDS|FX|", from) == nil, "debug log off: quiet")
	end

	-- A class that appears later is hooked at the next game state change.
	do
		local Late = class("ActionShootLate", "ActionShoot")

		Late._shoot = function (self)
			self.shots = (self.shots or 0) + 1
		end

		dmf.run_event(mod, "on_game_state_changed", "enter", "GameplayInitStepExtensions")

		local action = game.new_action("ActionShootLate", { _weapon_template = { haptic_trigger_template = templates.ranged.assault } })

		action:start({})
		action:fixed_update(FRAME, 7)
		expect_pad(ASSAULT_FIRE, ASSAULT_LEFT, "a late class's own method is hooked")
		t.eq(action.shots, 1, "late class: the game's method ran")
		action:finish("done")
		frames(7)
	end

	-- DMF's own enable switch.
	do
		local closes, opens = fake.closes, fake.opens

		dmf.set_enabled(mod, false)

		t.eq(fake.closes, closes + 1, "mod disabled: pad closed")

		weapon_action(templates.ranged.crossbow):start({})
		frames(30)

		t.eq(fake.opens, opens, "mod disabled: the pad stays closed")

		dmf.set_enabled(mod, true)
		expect_pad(OFF, OFF, "mod enabled: no stale template")

		weapon_action(templates.ranged.assault):start({})
		expect_pad(ASSAULT_RIGHT, ASSAULT_LEFT, "mod enabled: the next game event sets the template")
	end

	t.eq(#dmf.errors, 0, "so far: no DMF errors", dmf.errors[1])
	t.eq(#dmf.warnings, 0, "so far: no DMF warnings", dmf.warnings[1])
end

-- Unload: both triggers Off, every game method back to the original.
do
	local hooked = rawget(CLASSES.ActionShoot, "_shoot")

	dmf.unload(false)

	t.check(rawget(CLASSES.ActionShoot, "_shoot") ~= hooked, "unload: DMF removed the hooks")
	t.check(find_log("DTDS|MOD|unload exit_game=false") ~= nil, "unload: logged")

	if REAL_PAD then
		local now_ms = dofile(t.root .. "/shared/clock.lua")(ffi)
		local Hid = dofile(t.root .. "/shared/hid.lua")(ffi, now_ms)
		local finder = dofile(t.root .. "/shared/pad_finder.lua")(Hid)
		local pad = finder.open()
		local answer, reads = nil, 0

		-- The pad's status follows a write by a few input reports, so read until it says Off.
		if pad then
			local deadline = now_ms() + REAL_SETTLE_MS

			while now_ms() < deadline and not (answer and answer.right_effect == 0 and answer.left_effect == 0) do
				if Hid.request_status(pad, 1, function (status)
					answer = status or answer
				end) then
					reads = reads + 1
				end

				Hid.poll(pad)
				ffi.C.Sleep(REAL_FRAME_MS)
			end

			Hid.close(pad)
		end

		if VERBOSE then
			print(string.format("status reads until Off: %d", reads))
		end

		t.check(pad ~= nil, "unload: the handle was released, the pad opens again")
		t.eq(answer and answer.right_effect, 0, "unload: the pad reports R2 off")
		t.eq(answer and answer.left_effect, 0, "unload: the pad reports L2 off")
	else
		local final = fake.final_reports[#fake.final_reports]

		t.eq(PadReport.right(final) .. PadReport.left(final), OFF.hex .. OFF.hex, "unload: both triggers Off in the closing report")
	end
end

if not REAL_PAD then
	-- A reload: the capture is reused, the hooks go back in, and effects flow again.
	do
		local from = #log_lines + 1

		load_mod()
		frames(1)

		t.check(find_log("DTDS|CAPTURE|method=upvalue reused", from) ~= nil, "reload: capture reused", find_log("DTDS|CAPTURE|", from))

		weapon_action(templates.ranged.assault):start({})
		expect_pad(ASSAULT_RIGHT, ASSAULT_LEFT, "reload: effects flow again")
		t.eq(#dmf.warnings, 0, "reload: no rehook warnings", dmf.warnings[1])
	end

	-- Every real template at every strength: the only effects the encoder turns down are the two
	-- stage 0 already listed, the crossbow's slope at "off" and at "subtle", where a strength
	-- rounds to 0 and Sony's format has no slope from or to 0. What the PS5 does with them is
	-- unknown; the mod sends Off.
	do
		local from = #log_lines + 1
		local count = 0

		for _, strength in ipairs({ "off", "subtle", "strong", "full" }) do
			for _, id in ipairs({ "melee_resistance_strength", "ranged_resistance_strength", "melee_vibration_strength", "ranged_vibration_strength" }) do
				mod:set(id, strength, true)
			end

			for _, group in ipairs({ "melee", "ranged" }) do
				for _, template in pairs(templates[group]) do
					local action = weapon_action(template)

					action:start({})
					action:fixed_update(FRAME, 8)
					action:_set_fire_state(8, "shot")
					frames(1)

					count = count + 1
				end
			end
		end

		local invalid = {}

		for i = from, #log_lines do
			local text = log_lines[i]:match("DTDS|OUTPUT|invalid effect, sent Off instead: (.*)")

			if text then
				invalid[#invalid + 1] = text
			end
		end

		table.sort(invalid)

		t.eq(count, 144, "sweep: 36 templates at 4 strengths")
		t.eq(table.concat(invalid, " | "), "slope_feedback(3,5,0,0) rejected: start_strength | slope_feedback(3,5,1,0) rejected: end_strength",
			"sweep: only the known slope cases are turned down")
		t.eq(mod._data and #dmf.errors, 0, "sweep: no DMF errors", dmf.errors[1])
		t.check(find_log("DTDS|FEATURE|failed", from) == nil, "sweep: the feature kept running")

		for _, id in ipairs({ "melee_resistance_strength", "ranged_resistance_strength", "melee_vibration_strength", "ranged_vibration_strength" }) do
			mod:set(id, "strong", true)
		end
	end

	-- Cost of a frame with nothing to do: time, and garbage made. Not while coverage is being
	-- measured: the line hook is slow and makes garbage of its own.
	if not rawget(_G, "DTDS_COVERAGE_OUT") then
		weapon_action(templates.ranged.assault):start({})
		frames(120)
		collectgarbage("collect")
		collectgarbage("stop")

		local before, started = collectgarbage("count"), os.clock()
		local count = 20000

		for _ = 1, count do
			clock_ms = clock_ms + FRAME * 1000

			mod.update(FRAME)
		end

		local micros = (os.clock() - started) * 1e6 / count
		local bytes = (collectgarbage("count") - before) * 1024 / count

		collectgarbage("restart")

		if VERBOSE then
			print(string.format("idle frame: %.2f us, %.1f bytes of garbage", micros, bytes))
		end

		t.check(micros < 50, "idle frame costs under 50 microseconds", string.format("%.2f us", micros))
		t.check(bytes < 64, "idle frame makes almost no garbage", string.format("%.1f bytes", bytes))
	end

	-- An error inside the game's code: the feature stops, the game call does not fail.
	do
		local action = weapon_action(templates.ranged.assault)
		local ok = pcall(action.start, action, {
			haptic_trigger_template_condition_func = function ()
				error("condition function broke", 0)
			end,
		})

		t.check(ok, "game error: the game's call survives")
		t.check(find_log("DTDS|FEATURE|failed: hook ActionWeaponBase._set_haptic_trigger_template: condition function broke") ~= nil,
			"game error: logged with the call site", find_log("DTDS|FEATURE|failed"))
		t.check(chat_has("Adaptive triggers stopped after an error"), "game error: the player is told")
		t.check(status_text():find("state=failed", 1, true) ~= nil, "game error: status says failed")

		local final = fake.final_reports[#fake.final_reports]

		t.eq(final and PadReport.right(final), OFF.hex, "game error: R2 Off in the closing report")
		dmf.unload(false)
	end

	-- A chat notice that fails (DMF's echo raises) is logged and changes nothing else. Here it is
	-- the notice of a feature that stops inside a game call: the game's call must still survive.
	do
		local from = #log_lines + 1

		load_mod()
		frames(1)

		mod.echo = function ()
			error("chat broke", 0)
		end

		local action = weapon_action(templates.ranged.assault)
		local ok, err = pcall(action.start, action, {
			haptic_trigger_template_condition_func = function ()
				error("condition function broke", 0)
			end,
		})

		mod.echo = nil

		t.check(ok, "failing notice: the game's call survives", err)
		t.check(find_log("DTDS|CHAT|could not show msg_failed: chat broke", from) ~= nil, "failing notice: logged",
			find_log("DTDS|CHAT|", from))
		t.check(status_text():find("state=failed", 1, true) ~= nil, "failing notice: the feature stopped all the same")
		dmf.unload(false)
	end

	-- A loader with FFI whose Windows HID functions do not load: the player is told that, not
	-- that the loader has no FFI.
	do
		local from, chat_lines = #log_lines + 1, #dmf.chat

		hid_load_error = "cannot load module hid"
		load_mod()
		hid_load_error = nil
		frames(1)

		local told = table.concat(dmf.chat, "\n", chat_lines + 1)

		t.check(find_log("DTDS|FEATURE|unavailable reason=hid detail=cannot load module hid", from) ~= nil,
			"HID not loaded: unavailable, with the reason and the error", find_log("DTDS|FEATURE|", from))
		t.check(told:find("did not load", 1, true) ~= nil and told:find("no FFI", 1, true) == nil,
			"HID not loaded: the player is told the Windows functions did not load", told)
		dmf.unload(false)
	end

	-- Investigation tools that fail to load leave the triggers running; the command says so.
	do
		local from, chat_lines = #log_lines + 1, #dmf.chat

		scout_broken = true
		load_mod()
		scout_broken = false
		frames(1)
		dmf.commands.dualsense_dev("rumble")

		t.check(find_log("DTDS|MOD|investigation tools did not load: scout broken", from) ~= nil, "broken scout: logged")
		t.check(table.concat(dmf.chat, "\n", chat_lines + 1):find("investigation tools did not load", 1, true) ~= nil,
			"broken scout: the command says it did not load")
		t.check(status_text():find("state=running", 1, true) ~= nil, "broken scout: the trigger feature still runs")
		dmf.unload(false)
	end

	-- The sound engine experiment is reached through the same command. Outside the game its
	-- plug-in is not there to load, and the command says so instead of raising.
	do
		local chat_lines = #dmf.chat

		load_mod()
		frames(1)
		dmf.commands.dualsense_dev("wwise", "list")
		dmf.commands.dualsense_dev("wwise", "on")
		dmf.commands.dualsense_dev("wwise", "on", "2", "listener")
		dmf.commands.dualsense_dev("wwise", "status")
		dmf.commands.dualsense_dev("wwise")

		local said = table.concat(dmf.chat, "\n", chat_lines + 1)

		t.check(said:find("sound plug-in is not loaded", 1, true) ~= nil or said:find("no FFI", 1, true) ~= nil,
			"wwise experiment: without the game's plug-in the command says why", said)
		t.check(said:find("usage: wwise list", 1, true) ~= nil, "wwise experiment: no action shows the usage", said)
		t.check(status_text():find("state=running", 1, true) ~= nil, "wwise experiment: the trigger feature still runs")
		t.check(status_text():find("grip haptics: off", 1, true) ~= nil, "grip haptics: off by default", status_text())

		-- Switched on outside the game there is no plug-in to ask: it says failed and goes on.
		get_mod("darktide_dualsense"):set("grip_haptics_enabled", true, true)
		frames(1)

		t.check(status_text():find("grip haptics: failed", 1, true) ~= nil, "grip haptics: no plug-in is a failure, not an error", status_text())
		t.check(status_text():find("state=running", 1, true) ~= nil, "grip haptics: the trigger feature still runs")
		get_mod("darktide_dualsense"):set("grip_haptics_enabled", false, true)
		dmf.unload(false)
	end

	-- A mod that DMF starts disabled does nothing until it is enabled.
	do
		local from, chat_lines = #log_lines + 1, #dmf.chat

		load_mod(nil, false)
		frames(60)
		dmf.run_event(mod, "on_game_state_changed", "enter", "StateMainMenu")

		t.eq(fake.opens, 0, "disabled at start: the pad is not opened")
		t.eq(fake.enumerations, 0, "disabled at start: the pad is not looked for")
		t.check(find_log("DTDS|HOOKS|", from) == nil and find_log("DTDS|CAPTURE|", from) == nil,
			"disabled at start: no hooks, no capture", find_log("DTDS|HOOKS|", from) or find_log("DTDS|CAPTURE|", from))
		t.eq(#dmf.chat, chat_lines, "disabled at start: nothing in chat")

		weapon_action(templates.ranged.assault):start({})
		dmf.set_enabled(mod, true)
		expect_pad(OFF, OFF, "enabled later: connected, nothing stale")
		t.check(find_log("DTDS|HOOKS|scan=", from) ~= nil, "enabled later: hooks go in", find_log("DTDS|HOOKS|", from))

		weapon_action(templates.ranged.assault):start({})
		expect_pad(ASSAULT_RIGHT, ASSAULT_LEFT, "enabled later: effects flow")
		dmf.unload(true)
	end

	t.eq(#dmf.errors, 0, "end: no DMF errors", dmf.errors[1])
end

t.finish()
