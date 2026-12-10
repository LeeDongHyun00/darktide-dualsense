-- Tests for the trigger feature as a whole (core/trigger_feature.lua): game event in, USB report
-- out, with a stand-in game, a stand-in DMF and a scripted HID module.
-- Run: luajit tests/trigger_feature_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("trigger_feature")
local MOD_DIR = t.root .. "/mod/darktide_dualsense/scripts/mods/darktide_dualsense/"
local Effects = dofile(t.root .. "/shared/effects.lua")
local make_game = dofile(t.root .. "/tests/support/fake_game.lua")
local make_fake_hid = dofile(t.root .. "/tests/support/fake_hid.lua")
local make_dmf = dofile(t.root .. "/tests/support/fake_dmf.lua")
local PadReport = dofile(t.root .. "/tests/support/pad_report.lua")
local make_feature = dofile(MOD_DIR .. "core/trigger_feature.lua")

local MODULES = {
	effects = Effects,
	trigger_capture = dofile(t.root .. "/shared/trigger_capture.lua"),
	class_scan = dofile(t.root .. "/shared/class_scan.lua"),
	pad_finder = dofile(t.root .. "/shared/pad_finder.lua"),
	sound_guard = dofile(t.root .. "/shared/sound_guard.lua"),
	notices = dofile(MOD_DIR .. "core/notices.lua"),
	output = dofile(MOD_DIR .. "core/output.lua"),
	device_link = dofile(MOD_DIR .. "core/device_link.lua"),
	class_hooks = dofile(MOD_DIR .. "core/class_hooks.lua"),
	derived = dofile(MOD_DIR .. "core/derived.lua"),
	options = dofile(MOD_DIR .. "core/options.lua"),
	settings = dofile(MOD_DIR .. "core/settings.lua"),
}

local FRAME = 1 / 60
local SECOND = 60 -- frames
local OFF = "05 00 00 00 00 00 00 00 00 00 00"
local FEEDBACK_3_4 = "21 F8 03 00 B6 6D 1B 00 00 00 00"
local WEAPON_2_5_6 = "25 24 00 05 00 00 00 00 00 00 00"
local RUMBLE_SOUND = "wwise/events/weapon/play_ps5_rumble_dual_stub_right"

local LASGUN = {
	haptic_trigger_template = {
		right = { weapon = { 2, 5, 6 }, vibration = { position = 2, amplitude = 8 } },
		left = { feedback = { 3, 4 } },
	},
}
local DUAL_STUB = {
	haptic_trigger_template = {
		right = { weapon = { 2, 5, 6 }, vibration = { position = 2, amplitude = 8 }, sound = RUMBLE_SOUND },
	},
}

local function vibration_hex(frequency)
	local _, bytes = Effects.encode(Effects.MODE.vibration, { 2, 8, frequency })

	return Effects.hex(bytes)
end

local function make_world(options)
	options = options or {}

	local world = { clock = 0, logs = {}, notes = {}, values = options.values or {} }
	local game, fake = make_game(), make_fake_hid()
	local dmf = make_dmf({ resolve = function (path) return path end })
	local mod = dmf.bare_mod("darktide_dualsense")
	local modules = {}

	for name, value in pairs(MODULES) do
		modules[name] = value
	end

	modules.hid = fake.hid

	if options.no_hid then
		modules.hid = nil
	end

	world.game, world.fake, world.dmf, world.mod = game, fake, dmf, mod
	world.services = {
		log = function (tag, fmt, ...)
			world.logs[#world.logs + 1] = tag .. "|" .. string.format(fmt, ...)
		end,
		notify = function (message_id)
			world.notes[#world.notes + 1] = message_id
		end,
		now_ms = function ()
			return world.clock
		end,
		get_setting = function (id)
			return world.values[id]
		end,
		hook = function (object, method, handler)
			mod:hook(object, method, handler)
		end,
		game_require = game.require,
		classes = function ()
			return game.classes
		end,
		managers = function ()
			return game.Managers
		end,
		is_playstation = function ()
			return options.playstation or false
		end,
		debug = debug,
		globals = {},
		leak_table = {},
		hid_reason = options.hid_reason or "ffi",
		hid_error = "no ffi",
	}

	if options.no_debug then
		world.services.debug = false
	end

	world.feature = make_feature({ modules = modules, services = world.services })

	world.frames = function (count, dt)
		for _ = 1, count or 1 do
			world.clock = world.clock + (dt or FRAME) * 1000

			world.feature.update(dt or FRAME)
		end
	end

	-- The effect each trigger was last given, from the reports written so far.
	world.pad = function ()
		return PadReport.last(fake.reports, fake.pad, "none")
	end

	world.find_log = function (fragment)
		for _, line in ipairs(world.logs) do
			if line:find(fragment, 1, true) then
				return line
			end
		end

		return nil
	end

	world.count_notes = function (message_id)
		local n = 0

		for _, note in ipairs(world.notes) do
			n = n + (note == message_id and 1 or 0)
		end

		return n
	end

	return world
end

local function started_world(options)
	local world = make_world(options)

	world.feature.start()
	world.frames(1)

	return world
end

-- Start: running, hooks in place, pad connected and both triggers Off.
do
	local world = started_world()
	local right, left = world.pad()

	t.eq(world.feature.state, "running", "start: running")
	t.eq(world.fake.opens, 1, "start: pad opened")
	t.eq(right, OFF, "start: right Off")
	t.eq(left, OFF, "start: left Off")
	t.eq(#world.notes, 0, "start: nothing is told while the connection is unproven")

	world.frames(4 * SECOND)

	t.eq(table.concat(world.notes, " "), "msg_connected", "start: the player is told once the connection has lasted")
	t.check(world.find_log("CAPTURE|method=upvalue") ~= nil, "start: capture by upvalue")
	t.check(world.find_log("HOOKS|scan=1") ~= nil, "start: hook scan logged")
	t.check(world.find_log("missing_bases=none") ~= nil, "start: the scan says no call-site class is missing")
	t.eq(#world.dmf.errors, 0, "start: no DMF errors")
	t.eq(#world.dmf.warnings, 0, "start: no DMF warnings")
	t.eq(#world.game.effects_instances, 1, "start: one HapticTriggerEffects instance of the mod's own")
	t.check(rawget(world.game.Managers.input, "haptic_trigger_effects") == nil, "start: Managers.input is left alone")

	local strengths = world.game.effects_instances[1].strengths

	t.eq(strengths.melee_resistance .. strengths.ranged_resistance .. strengths.melee_vibration .. strengths.ranged_vibration,
		"strongstrongstrongstrong", "start: default strengths are applied")
end

-- A weapon action sets the template; firing vibrates; the stop timer brings the template back.
do
	local world = started_world()
	local action = world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN })

	action:start({})
	world.frames(1)

	local right, left = world.pad()

	t.eq(right, WEAPON_2_5_6, "template: right trigger")
	t.eq(left, FEEDBACK_3_4, "template: left trigger")
	t.eq(#world.game.engine_calls, 0, "template: nothing reached the game's own device")

	action:fixed_update(FRAME, 1)
	world.frames(1)

	t.eq(action.shots, 1, "shoot: the game's method ran")
	t.eq((world.pad()), vibration_hex(10), "shoot: fire vibration at the rate of fire")

	action:_set_fire_state(1, "shot")
	world.frames(3)

	t.eq((world.pad()), vibration_hex(10), "stop: still vibrating inside the stop time")

	world.frames(6)

	t.eq((world.pad()), WEAPON_2_5_6, "stop: the template is back after 1 / frequency")

	action:fixed_update(FRAME, 2)
	action:finish("done")
	world.frames(1)

	t.check(action.finished, "finish: the game's method ran")

	world.frames(8)

	t.eq((world.pad()), WEAPON_2_5_6, "finish: the template is back")

	local writes = #world.fake.reports

	world.frames(30)

	t.eq(#world.fake.reports, writes, "idle: no writes without a change")
end

-- Unwield clears both triggers; ammo is forwarded; chain weapons vibrate.
do
	local world = started_world()
	local instance = world.game.effects_instances[1]
	local action = world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN })

	action:start({})
	world.game.new_action("ActionUnwieldToPrevious"):start({})
	world.frames(1)

	local right, left = world.pad()

	t.eq(right .. left, OFF .. OFF, "unwield: both triggers Off")

	local ammo = world.game.classes.MeltagunAmmoCountEffects:new({ _is_local_unit = true, _ammo_percentage = 100 })

	ammo.next_percentage = 40

	ammo:update()

	t.eq(instance.ammo, 40, "ammo: a subclass's copied update forwards the percentage")

	local chain = world.game.classes.ChainWeaponEffects:new({
		_is_local_unit = true,
		_chain_speed_template = { haptic_vibration_intensity = { min = 10, max = 30 } },
		next_intensity = 0.5,
	})

	action:start({})
	chain:_update_intensity(FRAME, 1)
	world.frames(1)

	t.eq((world.pad()), vibration_hex(20), "chain: vibration frequency from the intensity")
end

-- Menus and disabling character states suppress the effects, as the game's update decides.
do
	local world = started_world()

	world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN }):start({})
	world.frames(1)
	world.game.menu_open = true
	world.frames(1)

	t.eq((world.pad()), OFF, "menu: suppressed")

	world.game.menu_open = false
	world.frames(1)

	t.eq((world.pad()), WEAPON_2_5_6, "menu closed: restored")

	local netted = world.game.classes.PlayerCharacterStateNetted:new({ disabled = true })

	netted:on_enter()
	world.frames(1)

	t.eq((world.pad()), OFF, "disabled state: suppressed")

	netted:on_exit()
	world.frames(1)

	t.eq((world.pad()), WEAPON_2_5_6, "disabled state left: restored")
end

-- Bots and other players' units never reach the triggers.
do
	local world = started_world()

	world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN, _is_human_controlled = false }):start({})
	world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN, _is_local_unit = false }):start({})
	world.frames(1)

	t.eq((world.pad()), OFF, "not the local human: nothing changes")
end

-- The PS5 rumble sound is dropped only when the mod's own call asked for it.
do
	local world = started_world()
	local action = world.game.new_action("ActionShootHitScan", { _weapon_template = DUAL_STUB })

	action:start({})
	action:fixed_update(FRAME, 1)

	t.eq(#world.game.sounds, 0, "rumble sound: dropped inside the mod's call")

	world.game.Managers.ui:play_2d_sound(RUMBLE_SOUND)
	world.game.Managers.ui:play_2d_sound("wwise/events/ui/play_click")

	t.eq(#world.game.sounds, 2, "rumble sound: the game's own calls pass through")
	t.check(table.concat(world.feature.status(), "\n"):find("rumble_sounds_dropped=1", 1, true) ~= nil, "rumble sound: counted")
end

-- Options: switching off sends Off and closes the pad; switching on brings the template back.
do
	local world = started_world()

	world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN }):start({})
	world.frames(1)
	world.values.trigger_effects_enabled = false
	world.feature.on_setting_changed("trigger_effects_enabled")

	t.eq(world.fake.closes, 1, "option off: pad closed")
	t.eq(PadReport.right(world.fake.final_reports[1]), OFF, "option off: final Off report")

	local searches = world.fake.enumerations

	world.frames(600)

	t.eq(world.fake.enumerations, searches, "option off: the pad is not looked for")

	world.values.trigger_effects_enabled = true
	world.feature.on_setting_changed("trigger_effects_enabled")
	world.frames(1)

	t.eq(world.fake.opens, 2, "option on: reconnected")
	t.eq((world.pad()), WEAPON_2_5_6, "option on: the current template is written")
end

-- Strength options reach the game's class; the layout flag is polled.
do
	local world = started_world({ values = { melee_resistance_strength = "full", ranged_vibration_strength = "off" } })
	local instance = world.game.effects_instances[1]

	t.eq(instance.strengths.melee_resistance, "full", "strength: stored value applied at start")
	t.eq(instance.strengths.ranged_vibration, "off", "strength: second stored value applied")

	world.values.melee_resistance_strength = "subtle"
	world.feature.on_setting_changed("melee_resistance_strength")

	t.eq(instance.strengths.melee_resistance, "subtle", "strength: a change is applied at once")

	world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN }):start({})
	world.frames(1)
	world.game.save_data.input_settings.controller_layout = "BumperAttackerBlocker"
	world.frames(70)

	t.eq(world.fake.closes, 1, "layout: a layout that forbids the effects switches them off within about a second")

	world.game.save_data.input_settings.controller_layout = "default"
	world.frames(70)

	t.eq((world.pad()), WEAPON_2_5_6, "layout: allowed again, the template is back")
end

-- The debug option logs each effect change.
do
	local world = started_world({ values = { debug_log = true } })

	world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN }):start({})

	t.check(world.find_log("FX|right weapon(2,5,6)") ~= nil, "debug log: right effect logged")
	t.check(world.find_log("FX|left feedback(3,4)") ~= nil, "debug log: left effect logged")

	local quiet = started_world()

	quiet.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN }):start({})

	t.check(quiet.find_log("FX|") == nil, "debug log off: nothing logged")
end

-- An error inside a handler: feature off, triggers Off, one notice, and the game call unharmed.
do
	local world = started_world()
	local action = world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN })

	action:start({})
	world.frames(1)
	world.game.condition_error = "condition params broke"

	local ok = pcall(action.start, action, {})

	t.check(ok, "handler error: the game's call does not fail")
	t.eq(world.feature.state, "failed", "handler error: feature failed")
	t.check(world.feature.reason:find("condition params broke", 1, true) ~= nil, "handler error: reason kept", world.feature.reason)
	t.eq(world.fake.closes, 1, "handler error: pad closed")
	t.eq(PadReport.right(world.fake.final_reports[1]), OFF, "handler error: final Off report")
	t.eq(world.count_notes("msg_failed"), 1, "handler error: the player is told")

	world.game.condition_error = nil

	local calls = world.game.effects_instances[1]._template

	action:start({ haptic_trigger_template = {} })
	action:fixed_update(FRAME, 1)
	world.frames(10)

	t.eq(action.shots, 1, "after a failure: the game's methods still run")
	t.check(world.game.effects_instances[1]._template == calls, "after a failure: the hooks pass through")
	t.eq(world.count_notes("msg_failed"), 1, "after a failure: no second notice")
	t.eq(world.fake.opens, 1, "after a failure: the pad is not reopened")
end

-- An error in the game's update: same outcome.
do
	local world = started_world()

	world.game.update_error = "update broke"
	world.frames(1)

	t.eq(world.feature.state, "failed", "update error: feature failed")
	t.eq(world.fake.closes, 1, "update error: pad closed")
end

-- The game runs its own trigger effects: the mod stays out.
do
	local world = make_world()

	world.game.Managers.input.haptic_trigger_effects = {}
	world.feature.start()
	world.frames(2)

	t.eq(world.feature.state, "unavailable", "native at start: unavailable")
	t.eq(world.feature.reason, "native", "native at start: reason")
	t.eq(world.fake.opens, 0, "native at start: pad untouched")
	t.eq(#world.game.effects_instances, 0, "native at start: no instance created")
	t.eq(world.count_notes("msg_unavailable_native"), 1, "native at start: the player is told once")

	local late = make_world()

	late.game.Managers.input = nil
	late.feature.start()
	late.frames(1)

	t.eq(late.feature.state, "running", "no input manager yet: running")

	late.game.Managers.input = { haptic_trigger_effects = {} }
	late.frames(1)

	t.eq(late.feature.state, "unavailable", "native appears later: unavailable")
	t.eq(late.fake.closes, 1, "native appears later: pad closed")

	local ps = make_world({ playstation = true })

	ps.feature.start()

	t.eq(ps.feature.reason, "native", "platform flag: unavailable")
end

-- Missing prerequisites.
do
	local world = make_world({ no_hid = true })

	world.feature.start()
	world.frames(2)

	t.eq(world.feature.state .. ":" .. world.feature.reason, "unavailable:ffi", "no FFI: unavailable")
	t.eq(world.notes[1], "msg_unavailable_ffi", "no FFI: the player is told")

	world = make_world({ no_hid = true, hid_reason = "hid" })
	world.feature.start()
	world.frames(2)

	t.eq(world.feature.state .. ":" .. world.feature.reason, "unavailable:hid", "HID functions not loaded: unavailable")
	t.eq(world.notes[1], "msg_unavailable_hid", "HID functions not loaded: the player is told that, not that there is no FFI")

	world = make_world()
	world.game.modules["scripts/managers/input/haptic_trigger_effects"] = nil
	world.feature.start()

	t.eq(world.feature.state .. ":" .. world.feature.reason, "unavailable:game", "missing game module: unavailable")
	t.check(world.find_log("detail=haptic_trigger_effects") ~= nil, "missing game module: named in the log")

	world = make_world()
	world.game.modules["scripts/settings/equipment/haptic_trigger_settings"].trigger_index = nil
	world.feature.start()

	t.eq(world.feature.reason, "game", "changed settings module: unavailable")

	world = make_world()
	world.game.modules["scripts/managers/input/haptic_trigger"]._set_no_effect = nil
	world.game.modules["scripts/managers/input/haptic_trigger"]._set_weapon_effect = nil
	world.game.modules["scripts/managers/input/haptic_trigger"]._set_feedback_effect = nil
	world.game.modules["scripts/managers/input/haptic_trigger"]._set_vibration_effect = nil
	world.services.hook = function ()
		error("no hook either", 0)
	end

	local ok = pcall(world.feature.start)

	t.check(not ok or world.feature.state ~= "running", "no capture possible: not running")
end

-- An error while starting: failed, told once, and never retried.
do
	local world = make_world()

	world.services.classes = function ()
		error("class registry broke", 0)
	end

	world.feature.start()
	world.feature.start()
	world.frames(3)

	t.eq(world.feature.state, "failed", "start error: failed")
	t.check(world.feature.reason:find("class registry broke", 1, true) ~= nil, "start error: reason kept", world.feature.reason)
	t.eq(world.count_notes("msg_failed"), 1, "start error: the player is told once")
	t.eq(world.fake.opens, 0, "start error: the pad is never opened")
end

-- Without the debug library the capture falls back to a hook, and everything still works.
do
	local world = started_world({ no_debug = true })

	t.check(world.find_log("CAPTURE|method=fallback") ~= nil, "fallback: used")

	world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN }):start({})
	world.frames(1)

	t.eq((world.pad()), WEAPON_2_5_6, "fallback: template reaches the pad")
	t.eq(#world.game.engine_calls, 0, "fallback: nothing reached the game's own device")
end

-- DMF's enable switch: off sends Off and closes; on starts from a clean instance.
do
	local world = started_world()

	world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN }):start({})
	world.frames(1)
	world.dmf.set_enabled(world.mod, false)
	world.feature.set_mod_enabled(false)

	t.eq(world.fake.closes, 1, "mod disabled: pad closed")
	t.eq(PadReport.right(world.fake.final_reports[1]), OFF, "mod disabled: final Off")

	world.game.new_action("ActionShootHitScan", { _weapon_template = DUAL_STUB }):start({})
	world.frames(30)

	t.eq(world.fake.opens, 1, "mod disabled: nothing is opened")

	world.dmf.set_enabled(world.mod, true)
	world.feature.set_mod_enabled(true)
	world.frames(1)

	t.eq(#world.game.effects_instances, 2, "mod enabled: a fresh instance")
	t.eq((world.pad()), OFF, "mod enabled: no stale template")

	world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN }):start({})
	world.frames(1)

	t.eq((world.pad()), WEAPON_2_5_6, "mod enabled: the next game event sets the template")
end

-- Classes that appear later are hooked at the next game state change.
do
	local world = started_world()
	local Late = world.game.class("ActionShootLate", "ActionShoot")

	Late._shoot = function (self)
		self.shots = (self.shots or 0) + 1
	end

	world.feature.on_game_state_changed("exit", "StateLoading")

	t.check(world.find_log("why=state") == nil, "state exit: no scan")

	world.feature.on_game_state_changed("enter", "GameplayInitStepExtensions")

	t.check(world.find_log("why=state GameplayInitStepExtensions") ~= nil, "state enter: scan logged")

	local action = world.game.new_action("ActionShootLate", { _weapon_template = LASGUN })

	action:start({})
	action:fixed_update(FRAME, 1)
	world.frames(1)

	t.eq((world.pad()), vibration_hex(10), "late class: its own _shoot is hooked")
	t.eq(#world.dmf.warnings, 0, "late class: no rehook warnings")
end

-- Unload: Off, closed, and the old hooks do nothing more.
do
	local world = started_world()
	local action = world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN })

	action:start({})
	world.frames(1)
	world.feature.stop("unload")

	t.eq(world.feature.state, "stopped", "unload: stopped")
	t.eq(world.fake.closes, 1, "unload: pad closed")
	t.eq(PadReport.right(world.fake.final_reports[1]) .. PadReport.left(world.fake.final_reports[1]), OFF .. OFF,
		"unload: final Off on both triggers")

	local template = world.game.effects_instances[1]._template

	action:start({ haptic_trigger_template = {} })
	world.frames(5)

	t.check(world.game.effects_instances[1]._template == template, "unload: a hook that is still installed passes through")
	t.eq(world.fake.opens, 1, "unload: nothing is reopened")
end

-- Pad notices: disconnect and reconnect are told each time, "not found" once.
do
	local world = make_world()

	world.fake.setupapi = {}
	world.feature.start()
	world.frames(1)

	t.eq(world.notes[1], "msg_missing_absent", "no pad: told once")

	world.frames(60 * 30)

	t.eq(world.count_notes("msg_missing_absent"), 1, "no pad: not repeated")

	world.fake.replug()
	world.frames(60 * 12)

	t.eq(world.count_notes("msg_connected"), 1, "plugged in: told")

	world.fake.unplug()
	world.frames(60 * 4)

	t.eq(world.count_notes("msg_lost"), 1, "unplugged: told")
	t.eq(world.count_notes("msg_missing_absent"), 1, "unplugged: no extra not-found notice")

	world.fake.replug()
	world.frames(60 * 12)

	t.eq(world.count_notes("msg_connected"), 2, "plugged in again: told")

	local bluetooth = make_world()

	bluetooth.fake.setupapi = { { bluetooth = true } }
	bluetooth.feature.start()
	bluetooth.frames(1)

	t.eq(bluetooth.notes[1], "msg_missing_bluetooth", "bluetooth only: told to use USB")
end

-- A pad that opens but does not work is told once, and never as connected or disconnected.
do
	local world = make_world()

	world.fake.write_mode = "failed"
	world.feature.start()
	world.frames(60 * SECOND)

	t.eq(table.concat(world.notes, " "), "msg_missing_unstable", "unstable pad: one notice in a minute")
	t.check(world.fake.opens >= 3, "unstable pad: it is still retried", world.fake.opens)
end

-- A proven connection ends the "told once" of pad problems.
do
	local world = make_world()

	world.fake.setupapi = { { bluetooth = true } }
	world.feature.start()
	world.frames(1)
	world.fake.replug()
	world.frames(16 * SECOND)

	t.eq(table.concat(world.notes, " "), "msg_missing_bluetooth msg_connected", "bluetooth, then USB: told")

	world.fake.unplug()
	world.fake.setupapi = { { bluetooth = true } }
	world.frames(4 * SECOND)

	t.eq(table.concat(world.notes, " "), "msg_missing_bluetooth msg_connected msg_lost msg_missing_bluetooth",
		"back on Bluetooth after a USB connection: told again")
end

-- A mod that DMF loads disabled does nothing at all until it is enabled.
do
	local world = make_world({ no_hid = true })

	world.feature.set_mod_enabled(false)
	world.frames(10)
	world.feature.on_game_state_changed("enter", "StateMainMenu")
	world.feature.on_setting_changed("debug_log")

	t.eq(world.feature.state, "init", "loaded disabled: not started")
	t.eq(#world.notes, 0, "loaded disabled: no notice, not even that the feature is unavailable")
	t.check(world.find_log("HOOKS|") == nil and world.find_log("CAPTURE|") == nil, "loaded disabled: no hooks, no capture")
	t.check(world.find_log("FEATURE|mod enabled=false") ~= nil, "loaded disabled: the switch is logged")

	world.feature.set_mod_enabled(true)
	world.frames(1)

	t.eq(world.feature.state .. ":" .. tostring(world.feature.reason), "unavailable:ffi", "enabled later: started by the next update")
	t.eq(world.count_notes("msg_unavailable_ffi"), 1, "enabled later: the notice comes now")

	local working = make_world()

	working.feature.set_mod_enabled(false)
	working.frames(10)

	t.eq(#working.game.effects_instances, 0, "loaded disabled: no HapticTriggerEffects instance")
	t.eq(working.fake.enumerations, 0, "loaded disabled: the pad is not looked for")

	working.feature.set_mod_enabled(true)
	working.frames(1)

	t.eq(working.feature.state, "running", "enabled later: running")
	t.eq(working.fake.opens, 1, "enabled later: pad opened")
	t.check(working.find_log("FEATURE|mod enabled=true") ~= nil, "enabled later: the switch is logged")
end

-- A call-site class the game no longer has: logged, shown in the status, and told once when a
-- mission starts. The rest keeps working.
do
	local world = make_world()

	world.game.classes.ChainWeaponEffects = nil
	world.feature.start()
	world.frames(1)

	t.eq(world.feature.state, "running", "missing class: still running")
	t.check(world.find_log("missing_bases=ChainWeaponEffects") ~= nil, "missing class: named in the scan log")
	t.check(table.concat(world.feature.status(), "\n"):find("missing_bases=ChainWeaponEffects", 1, true) ~= nil,
		"missing class: named in the status")
	t.eq(world.count_notes("msg_hooks_missing"), 0, "missing class: not told before a mission starts (classes load late)")

	world.feature.on_game_state_changed("enter", "StateLoading")

	t.eq(world.count_notes("msg_hooks_missing"), 0, "missing class: not told in other states")

	world.feature.on_game_state_changed("enter", "GameplayStateRun")
	world.feature.on_game_state_changed("enter", "GameplayStateRun")

	t.eq(world.count_notes("msg_hooks_missing"), 1, "missing class: told once when gameplay runs")

	world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN }):start({})
	world.frames(1)

	t.eq((world.pad()), WEAPON_2_5_6, "missing class: the other call sites still work")

	local complete = started_world()

	complete.feature.on_game_state_changed("enter", "GameplayStateRun")

	t.eq(complete.count_notes("msg_hooks_missing"), 0, "nothing missing: no notice")
end

-- The scan log is written when the set of missing classes changes, not at every state change.
do
	local world = make_world()
	local kept = {}

	for _, name in ipairs({ "ActionWeaponBase", "ActionShoot", "ActionUnwield", "ChainWeaponEffects", "AmmoCountEffects" }) do
		kept[name] = world.game.classes[name]
	end

	local function scan_logs()
		local count = 0

		for _, line in ipairs(world.logs) do
			count = count + (line:find("HOOKS|scan=", 1, true) and 1 or 0)
		end

		return count
	end

	-- As at the title screen: only the character state classes exist.
	local hidden = {}

	for name, class_table in pairs(world.game.classes) do
		local ancestor = class_table

		while type(ancestor) == "table" do
			for base in pairs(kept) do
				if ancestor == kept[base] then
					hidden[name] = class_table
				end
			end

			ancestor = rawget(ancestor, "super")
		end
	end

	for name in pairs(hidden) do
		world.game.classes[name] = nil
	end

	world.feature.start()

	t.eq(scan_logs(), 1, "partial registry: the first scan is logged")
	t.check(world.find_log("missing_bases=ActionShoot,ActionUnwield,ActionWeaponBase,AmmoCountEffects,ChainWeaponEffects") ~= nil,
		"partial registry: the missing classes are named, sorted", table.concat(world.logs, " / "))

	world.feature.on_game_state_changed("enter", "StateLoading")
	world.feature.on_game_state_changed("enter", "GameplayInitStepFrameRate")

	t.eq(scan_logs(), 1, "partial registry: nothing new, nothing logged")

	for name, class_table in pairs(hidden) do
		world.game.classes[name] = class_table
	end

	world.feature.on_game_state_changed("enter", "GameplayInitStepExtensions")

	t.eq(scan_logs(), 2, "registry complete: logged")
	t.check(world.find_log("why=state GameplayInitStepExtensions") ~= nil and world.logs[#world.logs]:find("missing_bases=none", 1, true) ~= nil,
		"registry complete: nothing missing any more", world.logs[#world.logs])

	local no_registry = make_world()

	no_registry.services.classes = function ()
		return nil
	end

	no_registry.feature.start()
	no_registry.feature.on_game_state_changed("enter", "StateLoading")

	local mentions = 0

	for _, line in ipairs(no_registry.logs) do
		mentions = mentions + (line:find("class registry", 1, true) and 1 or 0)
	end

	t.eq(mentions, 1, "no class registry: logged once")
	t.check(table.concat(no_registry.feature.status(), "\n"):find("missing_bases=the class registry", 1, true) ~= nil,
		"no class registry: shown in the status")

	no_registry.feature.on_game_state_changed("enter", "GameplayStateRun")

	t.eq(no_registry.count_notes("msg_hooks_missing"), 1, "no class registry: told when gameplay runs")
end

-- An error in an event DMF sends does not reach DMF: the feature fails like for any other error.
do
	local broken_store = setmetatable({}, {
		__index = function ()
			error("settings store broke", 0)
		end,
	})
	local world = started_world()

	world.values = broken_store

	local ok = pcall(world.feature.on_setting_changed, "debug_log")

	t.check(ok, "setting change error: not raised to DMF")
	t.eq(world.feature.state, "failed", "setting change error: feature failed")
	t.check(world.feature.reason:find("settings store broke", 1, true) ~= nil, "setting change error: reason kept", world.feature.reason)
	t.eq(world.fake.closes, 1, "setting change error: pad closed with the final Off")
	t.eq(world.count_notes("msg_failed"), 1, "setting change error: the player is told")

	local toggled = started_world()

	toggled.feature.set_mod_enabled(false)
	toggled.values = broken_store

	ok = pcall(toggled.feature.set_mod_enabled, true)

	t.check(ok, "enable switch error: not raised to DMF")
	t.eq(toggled.feature.state, "failed", "enable switch error: feature failed")

	local changing = started_world()

	changing.services.classes = function ()
		error("class registry broke", 0)
	end

	ok = pcall(changing.feature.on_game_state_changed, "enter", "StateLoading")

	t.check(ok, "state change error: not raised to DMF")
	t.eq(changing.feature.state, "failed", "state change error: feature failed")
end

-- An error raised inside an I/O callback fails the feature instead of looking like a lost pad.
do
	local world = started_world()

	world.fake.hid.last_callback_error = "callback exploded"
	world.frames(1)

	t.eq(world.feature.state, "failed", "I/O callback error: feature failed")
	t.check(world.feature.reason:find("callback exploded", 1, true) ~= nil, "I/O callback error: reason kept", world.feature.reason)
	t.eq(world.count_notes("msg_lost"), 0, "I/O callback error: not told as a disconnect")
end

-- A controller layout that cannot be read is not hidden: the settings line says why.
do
	local world = make_world()

	world.game.Managers.save = nil
	world.feature.start()
	world.frames(1)

	t.eq(world.feature.state, "running", "unreadable layout: running")
	t.check(world.find_log("SETTINGS|enabled=true") ~= nil, "unreadable layout: the effects stay on")
	t.check(world.find_log("layout_error=") ~= nil, "unreadable layout: the error is in the settings log", table.concat(world.logs, " / "))
	t.check(table.concat(world.feature.status(), "\n"):find("layout_error=", 1, true) ~= nil, "unreadable layout: and in the status")
	t.check(started_world().find_log("layout_error=") == nil, "readable layout: no error text")
end

-- The status lines for the chat command.
do
	local world = started_world()

	world.game.new_action("ActionShootHitScan", { _weapon_template = LASGUN }):start({})

	t.check(table.concat(world.feature.status(), "\n"):find("pad=connecting", 1, true) ~= nil, "status: connecting while unproven")

	world.frames(4 * SECOND)

	local text = table.concat(world.feature.status(), "\n")

	for _, fragment in ipairs({
		"state=running", "capture=upvalue", "hooks=", "missing_bases=none", "sound_guard=true", "settings enabled=true",
		"layout=default", "wanted R2=[" .. WEAPON_2_5_6 .. "]", "pad=connected", "found_by=setupapi", "pad reports:",
	}) do
		t.check(text:find(fragment, 1, true) ~= nil, "status mentions " .. fragment, text)
	end

	t.check(#make_world().feature.status() >= 1, "status before start: at least the state")
end

t.finish()
