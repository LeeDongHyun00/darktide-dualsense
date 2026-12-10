-- Tests for the capture of the game's trigger output (shared/trigger_capture.lua), against a
-- stand-in for the game's haptic_trigger module: a local output function that looks up
-- InputUtils.platform_device_list() on every call and writes to the first active device.
-- Run: luajit tests/trigger_capture_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("trigger_capture")
local make_capture = dofile(t.root .. "/shared/trigger_capture.lua")

local function recording_device(log, name)
	return {
		active = function ()
			return true
		end,
		set_trigger_effect = function (index, mask, mode, params)
			log[#log + 1] = { device = name, index = index, mask = mask, mode = mode, params = params }
		end,
	}
end

-- The stand-in game: its device list holds one "engine" device.
local function make_game()
	local game = { engine_log = {} }
	local engine_device = recording_device(game.engine_log, "engine")
	local InputUtils = {
		marker = "input utils",
		platform_device_list = function ()
			return { engine_device }
		end,
	}

	local function set_trigger_effect(index, mask, mode, params)
		local list = InputUtils.platform_device_list()

		for i = 1, #list do
			local device = list[i]

			if device.active() then
				device.set_trigger_effect(index, mask, mode, params)

				break
			end
		end
	end

	local HapticTrigger = {}

	HapticTrigger._set_no_effect = function (self)
		set_trigger_effect(self.index, self.mask, 0)
	end

	HapticTrigger._set_weapon_effect = function (self, params)
		set_trigger_effect(self.index, self.mask, 2, params)
	end

	game.InputUtils = InputUtils
	game.HapticTrigger = HapticTrigger
	game.trigger = { index = 1, mask = 2 }

	return game
end

-- A hook installer like DMF's mod:hook(InputUtils, "platform_device_list", handler).
local function fallback_installer(game, installs)
	return function (handler)
		local original = game.InputUtils.platform_device_list

		installs[#installs + 1] = handler
		game.InputUtils.platform_device_list = function (...)
			return handler(original, ...)
		end
	end
end

local function new_capture(game, globals, overrides)
	local deps = {
		debug = debug,
		InputUtils = game.InputUtils,
		HapticTrigger = game.HapticTrigger,
		globals = globals,
	}

	for key, value in pairs(overrides or {}) do
		deps[key] = value
	end

	return make_capture(deps)
end

local function fire(game)
	game.HapticTrigger._set_weapon_effect(game.trigger, { 2, 5, 6 })
end

-- Upvalue method: calls made through capture.call reach the proxy, everything else passes through.
do
	local game, log = make_game(), {}
	local capture = new_capture(game, {})

	t.eq(capture.install(recording_device(log, "mod")), "upvalue", "upvalue: method")
	t.check(capture.detail:find("upvalue %d+") ~= nil, "upvalue: detail names the upvalue", capture.detail)

	fire(game)

	t.eq(#game.engine_log, 1, "upvalue: a call from outside passes through to the game's device")
	t.eq(#log, 0, "upvalue: a call from outside does not reach the proxy")

	local ok, err = capture.call(fire, game)

	t.check(ok and err == nil, "upvalue: call reports success")
	t.eq(#log, 1, "upvalue: a guarded call reaches the proxy")
	t.eq(#game.engine_log, 1, "upvalue: a guarded call does not reach the game's device")
	t.check(log[1].index == 1 and log[1].mask == 2 and log[1].mode == 2 and log[1].params[3] == 6,
		"upvalue: the proxy gets index, mask, mode and params")

	fire(game)

	t.eq(#game.engine_log, 2, "upvalue: pass-through again after the guarded call")
end

-- active() is true only inside this capture's own guarded call.
do
	local game = make_game()
	local capture = new_capture(game, {})
	local inside

	capture.install(recording_device({}, "mod"))

	t.check(not capture.active(), "active: false outside")

	capture.call(function ()
		inside = capture.active()
	end)

	t.check(inside == true, "active: true inside")
	t.check(not capture.active(), "active: false afterwards")
end

-- An error inside a guarded call is returned, and the capture stops answering.
do
	local game, log = make_game(), {}
	local capture = new_capture(game, {})

	capture.install(recording_device(log, "mod"))

	local ok, err = capture.call(function ()
		error("boom", 0)
	end)

	t.check(ok == false and err == "boom", "error: returned to the caller")
	t.check(not capture.active(), "error: no longer active")

	fire(game)

	t.eq(#game.engine_log, 1, "error: later calls pass through")
	t.eq(#log, 0, "error: the proxy got nothing")
end

-- The other InputUtils fields stay visible through the capture table.
do
	local game = make_game()
	local globals = {}
	local capture = new_capture(game, globals)

	capture.install(recording_device({}, "mod"))

	local record = globals.DTDS_TRIGGER_CAPTURE

	t.check(type(record) == "table" and type(record.table) == "table", "record: kept in the globals table")
	t.eq(record.table.marker, "input utils", "record: capture table falls back to InputUtils")
end

-- Two users of the same Lua state (a mod reload, or the probe next to the mod) share one capture
-- table: each one's guarded calls reach its own proxy, also when nested.
do
	local game, log = make_game(), {}
	local globals = {}
	local first = new_capture(game, globals)
	local second = new_capture(game, globals)

	t.eq(first.install(recording_device(log, "first")), "upvalue", "shared: first installs")
	t.eq(second.install(recording_device(log, "second")), "upvalue", "shared: second reuses")
	t.check(second.detail:find("reused", 1, true) ~= nil, "shared: detail says reused", second.detail)

	first.call(function ()
		fire(game)
		second.call(fire, game)
		fire(game)
	end)

	t.eq(#log, 3, "shared: three guarded calls")
	t.eq(log[1].device .. "," .. log[2].device .. "," .. log[3].device, "first,second,first",
		"shared: nested calls reach their own proxies")
	t.eq(#game.engine_log, 0, "shared: nothing reached the game's device")
end

-- Reuse is checked, not assumed: when the output function no longer holds the capture table
-- (another mod put the game's table back, or the game module was loaded again), it is installed
-- again instead of reporting a capture that captures nothing.
do
	local game, log = make_game(), {}
	local globals = {}
	local first = new_capture(game, globals)

	first.install(recording_device({}, "first"))

	local restored = 0

	for i = 1, 10 do
		local name, value = debug.getupvalue(game.HapticTrigger._set_weapon_effect, i)

		if name == nil then
			break
		elseif type(value) == "function" then
			for j = 1, 10 do
				local inner_name, inner_value = debug.getupvalue(value, j)

				if inner_name == nil then
					break
				elseif inner_value == globals.DTDS_TRIGGER_CAPTURE.table then
					debug.setupvalue(value, j, game.InputUtils)

					restored = restored + 1
				end
			end
		end
	end

	t.eq(restored, 1, "undone install: the test put the game's table back")

	local second = new_capture(game, globals)

	t.eq(second.install(recording_device(log, "second")), "upvalue", "undone install: installed again")
	t.check(second.detail:find("reused", 1, true) == nil, "undone install: not reported as reused", second.detail)

	second.call(fire, game)

	t.eq(#log, 1, "undone install: a guarded call reaches the proxy")
	t.eq(#game.engine_log, 0, "undone install: and not the game's device")
end

-- A debug library whose setupvalue does not take effect is noticed: the capture does not claim
-- an upvalue it does not have.
do
	local game, log, installs = make_game(), {}, {}
	local inert_debug = {
		getupvalue = debug.getupvalue,
		setupvalue = function () end,
	}
	local capture = new_capture(game, {}, { debug = inert_debug, install_fallback = fallback_installer(game, installs) })

	t.eq(capture.install(recording_device(log, "mod")), "fallback", "inert setupvalue: falls back to the hook")
	t.check(capture.detail:find("not replaced", 1, true) ~= nil, "inert setupvalue: detail says why", capture.detail)

	capture.call(fire, game)

	t.eq(#log, 1, "inert setupvalue: a guarded call still reaches the proxy, through the hook")

	local globals = {}
	local alone = new_capture(make_game(), globals, { debug = inert_debug })

	t.eq(alone.install(recording_device({}, "mod")), "failed", "inert setupvalue, no fallback: failed")

	local again = new_capture(make_game(), globals, { debug = inert_debug })

	t.eq(again.install(recording_device({}, "mod")), "failed", "inert setupvalue: a later install does not report a reuse")
end

-- A reload installs a new proxy: the old one gets nothing more.
do
	local game, old_log, new_log = make_game(), {}, {}
	local globals = {}
	local before = new_capture(game, globals)

	before.install(recording_device(old_log, "old"))

	local after = new_capture(game, globals)

	after.install(recording_device(new_log, "new"))
	after.call(fire, game)

	t.eq(#old_log, 0, "reload: old proxy gets nothing")
	t.eq(#new_log, 1, "reload: new proxy gets the call")
end

-- Without the debug library the capture falls back to a hook on platform_device_list.
do
	local game, log, installs = make_game(), {}, {}
	local capture = new_capture(game, {}, { debug = false, install_fallback = fallback_installer(game, installs) })

	t.eq(capture.install(recording_device(log, "mod")), "fallback", "fallback: method")
	t.eq(#installs, 1, "fallback: hook installed")

	fire(game)

	t.eq(#game.engine_log, 1, "fallback: a call from outside passes through")

	capture.call(fire, game)

	t.eq(#log, 1, "fallback: a guarded call reaches the proxy")
	t.eq(#game.engine_log, 1, "fallback: a guarded call does not reach the game's device")
end

-- An older probe may have put its own table into the upvalue. That table passes through to
-- InputUtils, so the fallback hook still sees the calls.
do
	local game, log, installs = make_game(), {}, {}
	local foreign = setmetatable({}, { __index = game.InputUtils })

	for i = 1, 10 do
		local name, value = debug.getupvalue(game.HapticTrigger._set_weapon_effect, i)

		if name == nil then
			break
		elseif type(value) == "function" then
			for j = 1, 10 do
				local inner_name, inner_value = debug.getupvalue(value, j)

				if inner_name == nil then
					break
				elseif inner_value == game.InputUtils then
					debug.setupvalue(value, j, foreign)
				end
			end
		end
	end

	local capture = new_capture(game, {}, { install_fallback = fallback_installer(game, installs) })

	t.eq(capture.install(recording_device(log, "mod")), "fallback", "foreign table: falls back")

	capture.call(fire, game)

	t.eq(#log, 1, "foreign table: a guarded call reaches the proxy")
end

-- Neither method available: install reports failure and guarded calls reach nothing of ours.
do
	local game, log = make_game(), {}
	local capture = new_capture(game, {}, { debug = false })

	t.eq(capture.install(recording_device(log, "mod")), "failed", "failed: method")
	t.check(capture.detail ~= "", "failed: detail gives a reason", capture.detail)
	t.eq(#log, 0, "failed: proxy untouched")
end

-- When the first anchor method was wrapped by someone else, another one is used.
do
	local game, log = make_game(), {}
	local original = game.HapticTrigger._set_no_effect

	game.HapticTrigger._set_no_effect = function (...)
		return original(...)
	end

	local capture = new_capture(game, {})

	t.eq(capture.install(recording_device(log, "mod")), "upvalue", "wrapped anchor: another anchor is used")

	capture.call(fire, game)

	t.eq(#log, 1, "wrapped anchor: a guarded call reaches the proxy")
end

-- The game's module shape changed: no anchor method at all.
do
	local game = make_game()

	game.HapticTrigger = {}

	local capture = new_capture(game, {})

	t.eq(capture.install(recording_device({}, "mod")), "failed", "no anchors: failed")
end

t.finish()
