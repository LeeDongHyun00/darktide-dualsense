-- Tests for the PS5 rumble sound guard (shared/sound_guard.lua).
-- Run: luajit tests/sound_guard_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("sound_guard")
local make_guard = dofile(t.root .. "/shared/sound_guard.lua")

local RUMBLE = "wwise/events/weapon/play_ps5_rumble_dual_stub_right"
local CLICK = "wwise/events/ui/play_click"

-- A class registry with a UIManager whose play_2d_sound records what reaches the game, and a
-- hook function that wraps a method the way DMF's mod:hook does.
local function setup(options)
	options = options or {}

	local world = { played = {}, hooks = 0, dropping = false, dropped_events = {} }
	local UIManager = {}

	UIManager.play_2d_sound = function (self, event_name, ...)
		world.played[#world.played + 1] = { self = self, event = event_name, extra = select("#", ...) }

		return "playing id", 7
	end

	world.classes = { UIManager = UIManager }
	world.ui = setmetatable({}, { __index = UIManager })
	world.guard = make_guard({
		hook = function (class_table, method, handler)
			local original = class_table[method]

			world.hooks = world.hooks + 1
			class_table[method] = function (...)
				return handler(original, ...)
			end
		end,
		should_drop = function ()
			return world.dropping
		end,
		on_drop = not options.no_on_drop and function (event_name)
			world.dropped_events[#world.dropped_events + 1] = event_name
		end or nil,
	})

	return world
end

-- Nothing to hook yet: the class registry is absent, or has no UIManager, or no such method.
do
	local world = setup()

	t.eq(world.guard.install(nil), false, "no registry: not installed")
	t.eq(world.guard.install({}), false, "no UIManager: not installed")
	t.eq(world.guard.install({ UIManager = "not a class" }), false, "UIManager is not a table: not installed")
	t.eq(world.guard.install({ UIManager = {} }), false, "no play_2d_sound: not installed")
	t.eq(world.guard.install({ UIManager = setmetatable({}, { __index = world.classes.UIManager }) }), false,
		"an inherited play_2d_sound is not the class's own: not installed")
	t.eq(world.guard.installed, false, "nothing to hook: installed stays false")
	t.eq(world.hooks, 0, "nothing to hook: no hook call")
end

-- Installed once, however often it is asked.
do
	local world = setup()

	t.eq(world.guard.install(world.classes), true, "install: reports the hook")
	t.eq(world.guard.installed, true, "install: installed is true")
	t.eq(world.guard.install(world.classes), true, "install again: still reports the hook")
	t.eq(world.guard.install({}), true, "install again with another registry: still installed")
	t.eq(world.hooks, 1, "install: the method is hooked once")
end

-- Outside the caller's own run every sound reaches the game, arguments and results unchanged.
do
	local world = setup()

	world.guard.install(world.classes)

	local first, second = world.ui:play_2d_sound(RUMBLE, "extra", nil)

	t.eq(#world.played, 1, "pass through: the rumble event is played when nothing asks to drop it")
	t.check(world.played[1].self == world.ui, "pass through: self is handed on")
	t.eq(world.played[1].event, RUMBLE, "pass through: the event name is handed on")
	t.eq(world.played[1].extra, 2, "pass through: extra arguments are handed on, nil included")
	t.eq(first, "playing id", "pass through: first result")
	t.eq(second, 7, "pass through: second result")
	t.eq(world.guard.dropped, 0, "pass through: nothing counted")
end

-- Inside the caller's own run only the PS5 rumble events are dropped.
do
	local world = setup()

	world.guard.install(world.classes)
	world.dropping = true

	local result = world.ui:play_2d_sound(RUMBLE)

	t.eq(#world.played, 0, "drop: the rumble event does not reach the game")
	t.eq(result, nil, "drop: nothing is returned")
	t.eq(world.guard.dropped, 1, "drop: counted")
	t.eq(world.dropped_events[1], RUMBLE, "drop: on_drop gets the event name")

	world.ui:play_2d_sound(CLICK)
	world.ui:play_2d_sound(nil)
	world.ui:play_2d_sound(42)

	t.eq(#world.played, 3, "drop: other events, and names that are not strings, still reach the game")
	t.eq(world.guard.dropped, 1, "drop: other events are not counted")

	world.dropping = false
	world.ui:play_2d_sound(RUMBLE)

	t.eq(#world.played, 4, "drop: over as soon as should_drop says so")
end

-- on_drop is optional.
do
	local world = setup({ no_on_drop = true })

	world.guard.install(world.classes)
	world.dropping = true
	world.ui:play_2d_sound(RUMBLE)

	t.eq(world.guard.dropped, 1, "no on_drop: the event is still dropped and counted")
	t.eq(#world.played, 0, "no on_drop: nothing reaches the game")
end

t.finish()
