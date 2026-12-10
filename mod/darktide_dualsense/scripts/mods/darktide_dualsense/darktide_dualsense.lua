-- Darktide DualSense: the PS5 version's adaptive triggers on PC, for a DualSense on USB.
--
-- This file only wires things together. It loads the modules, gives the trigger feature
-- (core/trigger_feature.lua) what it needs from DMF and the game, and passes DMF's events on.
-- Everything it writes to the console log starts with "DTDS|".
local mod = get_mod("darktide_dualsense")

local VERSION = "0.2.0"
local MOD_DIR = "darktide_dualsense/scripts/mods/darktide_dualsense/"
local CORE_DIR = MOD_DIR .. "core/"
-- Modules this mod shares with the stage 0 probe. The build copies them in from the
-- repository's shared/ folder.
local SHARED_DIR = MOD_DIR .. "shared/"
local SHARED_MODULES = { "effects", "trigger_capture", "class_scan", "pad_finder", "sound_guard" }
local CORE_MODULES = { "options", "settings", "notices", "output", "device_link", "class_hooks", "derived", "trigger_feature" }
local LOG_PREFIX = "DTDS|"
local COMMAND = "dualsense"
-- Investigation tools for stage 2 (core/haptics_scout.lua). Not needed for the triggers.
local DEV_COMMAND = "dualsense_dev"

local raw_print = rawget(_G, "__print") or print
local lua_lib = rawget(_G, "Mods") and Mods.lua or {}
local ffi, debug_lib = lua_lib.ffi, lua_lib.debug

local function log(tag, fmt, ...)
	local ok, text = pcall(string.format, fmt, ...)

	raw_print(LOG_PREFIX .. tag .. "|" .. (ok and text or ("bad log format " .. tostring(fmt))))
end

local function echo_notice(message_id)
	mod:echo("%s", mod:localize(message_id))
end

-- A chat notice is never worth an error: one that fails is logged, and the caller goes on.
local function notify(message_id)
	log("CHAT", "%s", message_id)

	local ok, err = pcall(echo_notice, message_id)

	if not ok then
		log("CHAT", "could not show %s: %s", tostring(message_id), tostring(err))
	end
end

local modules, failed_modules = {}, {}

local function load_module(directory, name)
	local value = mod:io_dofile(directory .. name)

	if not value then
		failed_modules[#failed_modules + 1] = name
	end

	return value or nil
end

for _, name in ipairs(SHARED_MODULES) do
	modules[name] = load_module(SHARED_DIR, name)
end

for _, name in ipairs(CORE_MODULES) do
	modules[name] = load_module(CORE_DIR, name)
end

-- The clock and the HID layer need the FFI. Without them the feature reports itself unavailable:
-- "ffi" when the loader gives mods none, "hid" when the Windows functions did not load.
local now_ms = function ()
	return 0
end
local hid_reason, hid_error = "ffi", "the mod loader provides no FFI"

if ffi then
	local make_clock, make_hid = load_module(SHARED_DIR, "clock"), load_module(SHARED_DIR, "hid")
	local ok, value = pcall(make_clock, ffi)

	if ok and value then
		now_ms = value
		ok, value = pcall(make_hid, ffi, now_ms)
	end

	if ok and value then
		modules.hid = value
	else
		hid_reason, hid_error = "hid", ok and "the clock or the HID module returned nothing" or tostring(value)
	end
end

local state = mod:persistent_table("state")

-- Windows I/O that was still in flight when a handle was closed; kept alive across mod reloads.
state.leaked_io = state.leaked_io or {}

local feature
-- Stage 2, set further down: the sound engine calls (core/wwise_output.lua) and the grip haptics
-- option that uses them (core/haptics_route.lua).
local wwise_output, haptics_route

if #failed_modules == 0 then
	feature = modules.trigger_feature({
		modules = modules,
		services = {
			log = log,
			notify = notify,
			now_ms = now_ms,
			debug = debug_lib,
			globals = _G,
			leak_table = state.leaked_io,
			hid_reason = hid_reason,
			hid_error = hid_error,
			get_setting = function (setting_id)
				return mod:get(setting_id)
			end,
			hook = function (object, method, handler)
				mod:hook(object, method, handler)
			end,
			game_require = function (path)
				local ok, value = pcall(require, path)

				if not ok then
					log("LOAD", "require %s failed: %s", path, tostring(value))
				end

				return ok and value or nil
			end,
			classes = function ()
				return rawget(_G, "CLASSES")
			end,
			managers = function ()
				return rawget(_G, "Managers")
			end,
			is_playstation = function ()
				return rawget(_G, "IS_PLAYSTATION") == true
			end,
		},
	})
end

log("MOD", "load version=%s ffi=%s debug=%s failed_modules=%s", VERSION, tostring(ffi ~= nil), tostring(debug_lib ~= nil),
	table.concat(failed_modules, ","))

local load_failure_told = false

mod.update = function (dt)
	if feature then
		feature.update(dt)
	elseif not load_failure_told then
		load_failure_told = true

		notify("msg_load_failed")
	end

	if haptics_route then
		haptics_route.update(dt)
	end
end

mod.on_game_state_changed = function (status, state_name)
	if feature then
		feature.on_game_state_changed(status, state_name)
	end
end

mod.on_setting_changed = function ()
	if feature then
		feature.on_setting_changed()
	end

	if haptics_route then
		haptics_route.on_setting_changed()
	end
end

mod.on_enabled = function ()
	if feature then
		feature.set_mod_enabled(true)
	end

	if haptics_route then
		haptics_route.set_mod_enabled(true)
	end
end

mod.on_disabled = function ()
	if feature then
		feature.set_mod_enabled(false)
	end

	if haptics_route then
		haptics_route.set_mod_enabled(false)
	end

	if wwise_output then
		wwise_output.remove()
	end
end

mod.on_unload = function (exit_game)
	log("MOD", "unload exit_game=%s", tostring(exit_game))

	if feature then
		feature.stop(exit_game and "exit" or "unload")
	end

	if haptics_route then
		haptics_route.stop(exit_game)
	end

	-- Not while the game exits: the sound engine may already be gone, and the process is ending.
	if wwise_output and not exit_game then
		wwise_output.remove()
	end
end

mod:command(COMMAND, mod:localize("cmd_description"), function ()
	local lines = feature and feature.status() or { "state=not loaded, failed modules: " .. table.concat(failed_modules, ",") }

	table.insert(lines, 1, "Darktide DualSense " .. VERSION)

	if haptics_route then
		lines[#lines + 1] = haptics_route.status()
	end

	for _, line in ipairs(lines) do
		log("STATUS", "%s", line)
		mod:echo("%s", line)
	end
end)

-- The scout is optional: when its file fails to load, the command says so and the triggers go on.
local make_scout = mod:io_dofile(CORE_DIR .. "haptics_scout")
local scout_ok, scout = pcall(type(make_scout) == "function" and make_scout or error, {
	log = log,
	globals = _G,
	managers = function ()
		return rawget(_G, "Managers")
	end,
	hook_safe = function (object, method, handler)
		mod:hook_safe(object, method, handler)
	end,
})

if not scout_ok then
	log("MOD", "investigation tools did not load: %s", tostring(scout))

	scout = nil
end

-- The stage 2 experiment that adds a vibration output to the game's sound engine
-- (core/wwise_output.lua). Optional in the same way.
local make_wwise_output = mod:io_dofile(CORE_DIR .. "wwise_output")
local wwise_id = mod:io_dofile(SHARED_DIR .. "wwise_id")

state.wwise_output = state.wwise_output or {}

local wwise_ok, wwise_value = pcall(type(make_wwise_output) == "function" and make_wwise_output or error, {
	ffi = ffi,
	log = log,
	wwise_id = wwise_id,
	state = state.wwise_output,
	-- The game's own switch for closing its vibration output (InputManager).
	suppress = function (enabled)
		local input = rawget(_G, "Managers") and Managers.input
		local switch = input and (enabled and input.start_suppress_wwise_rumble or input.stop_suppress_wwise_rumble)

		if not switch then
			return nil, "the input manager has no such switch"
		end

		switch(input)

		return true
	end,
})

if wwise_ok and type(wwise_id) == "function" then
	wwise_output = wwise_value
else
	log("MOD", "the sound engine experiment did not load: %s", wwise_ok and "no wwise_id module" or tostring(wwise_value))
end

-- The grip haptics option. It needs the sound engine calls; without them the option does nothing
-- and the status line is missing.
local make_haptics_route = wwise_output and mod:io_dofile(CORE_DIR .. "haptics_route")

if type(make_haptics_route) == "function" then
	haptics_route = make_haptics_route({
		output = wwise_output,
		log = log,
		enabled = function ()
			return mod:get(modules.options and modules.options.HAPTICS or "grip_haptics_enabled") == true
		end,
		gain = function ()
			local options = modules.options

			return options and options.HAPTICS_GAIN[mod:get(options.HAPTICS_STRENGTH)] or 1
		end,
	})
elseif wwise_output then
	log("MOD", "the grip haptics option did not load")
end

mod:command(DEV_COMMAND, mod:localize("cmd_dev_description"), function (subcommand, ...)
	local lines

	if subcommand == "wwise" then
		lines = wwise_output and wwise_output.command(...) or { "the sound engine experiment did not load" }
	else
		lines = scout and scout.command(subcommand, (...)) or { "the investigation tools did not load" }
	end

	for _, line in ipairs(lines) do
		mod:echo("%s", line)
	end
end)
