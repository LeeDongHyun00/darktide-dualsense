-- Tests for the stage 2 investigation tools (core/haptics_scout.lua): the sound event recorder,
-- the play command and the rumble state line.
-- Run: luajit tests/haptics_scout_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("haptics_scout")
local make_scout = dofile(t.root .. "/mod/darktide_dualsense/scripts/mods/darktide_dualsense/core/haptics_scout.lua")

-- A game with a sound table, a UI manager that plays 2D sounds through it, and an input manager.
local function setup(options)
	options = options or {}

	local world = { logs = {}, played = {}, hooks = 0 }
	local wwise = {
		trigger_resource_event = function (_, name)
			world.played[#world.played + 1] = name

			return 7, 8
		end,
	}
	local observers = {}
	local globals = { WwiseWorld = not options.no_wwise and wwise or nil, Application = options.application }
	local managers = {
		ui = {
			play_2d_sound = function (_, name)
				if options.play_error then
					error(options.play_error, 0)
				end

				-- As the game does: through the table, so observers see it.
				local id = globals.WwiseWorld.trigger_resource_event("ui world", name)

				for _, observer in ipairs(observers) do
					observer("ui world", name)
				end

				return id
			end,
		},
		input = options.input,
	}
	local scout = make_scout({
		log = function (tag, fmt, ...)
			world.logs[#world.logs + 1] = tag .. "|" .. string.format(fmt, ...)
		end,
		globals = globals,
		managers = function ()
			return not options.no_managers and managers or nil
		end,
		hook_safe = function (object, method, handler)
			if options.hook_error then
				error(options.hook_error, 0)
			end

			world.hooks = world.hooks + 1
			world.hooked = { object = object, method = method }
			observers[#observers + 1] = handler
		end,
	})

	-- A game call of the hooked function, as DMF would deliver it to a hook_safe handler.
	world.game_plays = function (...)
		for _, observer in ipairs(observers) do
			observer(...)
		end
	end

	world.log_text = function ()
		return table.concat(world.logs, "\n")
	end

	return scout, world
end

local function joined(lines)
	return table.concat(lines, "\n")
end

-- Nothing is hooked until recording is first turned on, and then only once.
do
	local scout, world = setup()

	t.eq(world.hooks, 0, "no hook before recording")

	local lines = scout.command("rec", "on")

	t.eq(world.hooks, 1, "recording on: one hook")
	t.eq(world.hooked.method, "trigger_resource_event", "the hooked function")
	t.check(joined(lines):find("recording on", 1, true), "recording on is reported")

	scout.command("rec", "off")
	scout.command("rec", "on")

	t.eq(world.hooks, 1, "recording on again: no second hook")
end

-- Events are counted by name only while recording; a new name is logged once.
do
	local scout, world = setup()

	scout.command("rec", "on")
	world.game_plays("world", "wwise/events/weapon/play_a")
	world.game_plays("world", "wwise/events/weapon/play_a", "a unit", 3)
	world.game_plays("world", "wwise/events/player/play_b")
	scout.command("rec", "off")
	world.game_plays("world", "wwise/events/player/play_c")

	local text = world.log_text()
	local _, first_logs = text:gsub("TAP|new wwise/events/weapon/play_a", "")

	t.eq(first_logs, 1, "a new event name is logged once")
	t.check(not text:find("play_c", 1, true), "events while not recording are ignored")

	local lines = joined(scout.command("sum"))

	t.check(lines:find("2 names, 3 plays", 1, true), "summary: totals", lines)
	t.check(world.log_text():find("TAP|sum wwise/events/weapon/play_a plays=2 with_source=1", 1, true),
		"summary: per-event counts and how many had a source", world.log_text())
	t.check(world.log_text():find("TAP|sum wwise/events/player/play_b plays=1 with_source=0", 1, true), "summary: a 2D event")
end

-- Odd arguments from the game never raise: the recorder is an observer.
do
	local scout, world = setup()

	scout.command("rec", "on")
	world.game_plays()
	world.game_plays("world", nil)
	world.game_plays("world", 42)

	t.check(joined(scout.command("sum")):find("0 names, 0 plays", 1, true), "non-string event names are skipped")
end

-- play: the event goes through the game's own 2D sound function, with the folder prefix added
-- when it is left out.
do
	local scout, world = setup()
	local lines = joined(scout.command("play", "player/play_2d_rumble_05s"))

	t.eq(world.played[1], "wwise/events/player/play_2d_rumble_05s", "play: prefix added")
	t.check(lines:find("played", 1, true), "play: reported", lines)

	scout.command("play", "wwise/events/player/play_x")

	t.eq(world.played[2], "wwise/events/player/play_x", "play: a full name is used as it is")
end

-- play: a missing name, a game that is not ready and a failing call are answered, not raised.
do
	local scout = setup()

	t.check(joined(scout.command("play")):find("usage", 1, true), "play without a name: usage")

	local not_ready = setup({ no_managers = true })

	t.check(joined(not_ready.command("play", "player/play_x")):find("not ready", 1, true), "play before the game is ready")

	local failing = setup({ play_error = "no such event" })

	t.check(joined(failing.command("play", "player/play_x")):find("no such event", 1, true), "play: the game's error is shown")
end

-- Event names are limited to what a resource path can hold.
do
	local scout, world = setup()
	local lines = joined(scout.command("play", "player/play x;--"))

	t.check(lines:find("not an event name", 1, true), "play: a name with other characters is refused", lines)
	t.eq(#world.played, 0, "play: nothing played for a refused name")
end

-- rumble: what the game's input manager thinks about rumble right now.
do
	local scout = setup({
		input = {
			_user_rumble_state = true,
			_device_wwise_rumble_state = false,
			_wwise_rumble_state = false,
			_rumble_device = nil,
		},
	})
	local lines = joined(scout.command("rumble"))

	t.check(lines:find("user=true device=false suppressed=false wwise=false rumble_device=none", 1, true), "rumble state line", lines)

	local with_device = setup({
		input = {
			_user_rumble_state = true,
			_device_wwise_rumble_state = true,
			_wwise_rumble_suppression = true,
			_wwise_rumble_state = false,
			_rumble_device = { device_type = "xbox_controller" },
		},
	})

	lines = joined(with_device.command("rumble"))

	t.check(lines:find("user=true device=true suppressed=true wwise=false rumble_device=xbox_controller", 1, true),
		"rumble state with a device", lines)

	local no_input = setup()

	t.check(joined(no_input.command("rumble")):find("not ready", 1, true), "rumble before the input manager exists")
end

-- Without the game's sound table recording cannot start; an unknown subcommand lists the usage.
do
	local scout, world = setup({ no_wwise = true })

	t.check(joined(scout.command("rec", "on")):find("WwiseWorld", 1, true), "recording without the sound table says why")
	t.eq(world.hooks, 0, "no hook without the sound table")
	t.check(joined(scout.command("what")):find("usage", 1, true), "unknown subcommand: usage")
	t.check(joined(scout.command()):find("usage", 1, true), "no subcommand: usage")
end

-- rec needs on or off; a hook that cannot be installed is reported and recording stays off.
do
	local scout = setup()

	t.check(joined(scout.command("rec")):find("usage", 1, true), "rec without an argument: usage")
	t.check(joined(scout.command("rec", "maybe")):find("usage", 1, true), "rec with another word: usage")
	t.check(joined(scout.command("sum")):find("0 names, 0 plays", 1, true), "sum before any recording")

	local failing, world = setup({ hook_error = "hook refused" })

	t.check(joined(failing.command("rec", "on")):find("hook refused", 1, true), "a failing hook is reported")

	world.game_plays("world", "wwise/events/player/play_b")

	t.check(joined(failing.command("sum")):find("0 names", 1, true), "nothing is recorded after a failed hook")
end

-- play asks the engine first, where it can: an event the engine does not have is not played.
do
	local asked = {}
	local scout, world = setup({
		application = {
			can_get_resource = function (resource_type, name)
				asked[#asked + 1] = resource_type .. " " .. name

				return name:find("known", 1, true) ~= nil
			end,
		},
	})

	t.check(joined(scout.command("play", "player/play_typo")):find("has not loaded", 1, true), "play: an event the engine lacks is refused")
	t.eq(#world.played, 0, "play: the refused event is not sent to the engine")

	scout.command("play", "player/play_known")

	t.eq(world.played[1], "wwise/events/player/play_known", "play: an event the engine has is played")
	t.eq(asked[1], "wwise_event wwise/events/player/play_typo", "play: the engine is asked by resource type and name")
end

t.finish()
