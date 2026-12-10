-- Darktide DualSense: the PS5 version's adaptive triggers on PC, for a DualSense on USB.
--
-- This file only wires things together. It loads the modules, gives the trigger feature
-- (core/trigger_feature.lua) what it needs from DMF and the game, and passes DMF's events on.
-- Everything it writes to the console log starts with "DTDS|".
local mod = get_mod("darktide_dualsense")

local VERSION = "0.1.0"
local MOD_DIR = "darktide_dualsense/scripts/mods/darktide_dualsense/"
local CORE_DIR = MOD_DIR .. "core/"
-- Modules this mod shares with the stage 0 probe. The build copies them in from the
-- repository's shared/ folder.
local SHARED_DIR = MOD_DIR .. "shared/"
local SHARED_MODULES = { "effects", "trigger_capture", "class_scan", "pad_finder", "sound_guard" }
local CORE_MODULES = { "options", "settings", "notices", "output", "device_link", "class_hooks", "derived", "trigger_feature" }
local LOG_PREFIX = "DTDS|"
local COMMAND = "dualsense"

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
end

mod.on_enabled = function ()
	if feature then
		feature.set_mod_enabled(true)
	end
end

mod.on_disabled = function ()
	if feature then
		feature.set_mod_enabled(false)
	end
end

mod.on_unload = function (exit_game)
	log("MOD", "unload exit_game=%s", tostring(exit_game))

	if feature then
		feature.stop(exit_game and "exit" or "unload")
	end
end

mod:command(COMMAND, mod:localize("cmd_description"), function ()
	local lines = feature and feature.status() or { "state=not loaded, failed modules: " .. table.concat(failed_modules, ",") }

	table.insert(lines, 1, "Darktide DualSense " .. VERSION)

	for _, line in ipairs(lines) do
		log("STATUS", "%s", line)
		mod:echo("%s", line)
	end
end)
