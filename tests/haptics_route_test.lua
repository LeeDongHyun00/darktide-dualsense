-- Tests for the grip haptics switch (core/haptics_route.lua) on a fake vibration output.
-- Run: luajit tests/haptics_route_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("haptics_route")
local make_route = dofile(t.root .. "/mod/darktide_dualsense/scripts/mods/darktide_dualsense/core/haptics_route.lua")

local CHECK_SECONDS = 2

-- world.results: what output.route() answers, in order (the last one repeats).
local function setup(world)
	world = world or {}
	world.option = world.option ~= false
	world.results = world.results or { "moved" }
	world.open = world.open ~= false
	world.calls = { route = 0, restore = 0 }
	world.gain = world.gain or 1
	world.volumes = {}
	world.logs = {}
	world.route = make_route({
		output = {
			route = function ()
				world.calls.route = world.calls.route + 1

				local result = #world.results > 1 and table.remove(world.results, 1) or world.results[1]

				if result == "error" then
					error("boom", 0)
				end

				world.moved = world.moved or result == "moved"

				return result, "detail"
			end,
			restore = function ()
				world.calls.restore = world.calls.restore + 1
				world.moved = false

				return true
			end,
			routed = function ()
				return world.moved == true
			end,
			is_open = function ()
				return world.open
			end,
			set_volume = function (value)
				world.volumes[#world.volumes + 1] = value

				return world.volume_fails ~= true
			end,
		},
		gain = function ()
			return world.gain
		end,
		enabled = function ()
			return world.option
		end,
		log = function (tag, fmt, ...)
			world.logs[#world.logs + 1] = tag .. "|" .. string.format(fmt, ...)
		end,
	})

	return world
end

local function checks(world, count)
	for _ = 1, count do
		world.route.update(CHECK_SECONDS)
	end
end

do
	local world = setup()

	world.route.update(0.016)

	t.eq(world.calls.route, 1, "the first update moves the output")
	t.eq(world.logs[1], "HAPTICS|route moved detail", "and logs it")

	world.route.update(CHECK_SECONDS / 2)

	t.eq(#world.logs, 1, "nothing is checked before the interval is over")

	checks(world, 3)

	t.eq(world.calls.route, 1, "a moved output is not moved again")
	t.eq(world.logs[2], "HAPTICS|route open ", "an open output is logged once")
	t.eq(#world.logs, 2, "and not again while nothing changes")
	t.eq(world.route.status(), "grip haptics: open", "status: the last result")
end

do
	local world = setup()

	world.route.update(0)
	world.option = false
	world.route.on_setting_changed()

	t.eq(world.calls.restore, 1, "switching the option off gives the output back at once")
	t.eq(world.route.status(), "grip haptics: off", "status: off")

	checks(world, 2)

	t.eq(world.calls.restore, 1, "and only once")
	t.eq(world.calls.route, 1, "nothing is moved while the option is off")

	world.option = true
	world.route.on_setting_changed()

	t.eq(world.calls.route, 2, "switching it on moves the output at once")
end

do
	local world = setup()

	world.route.update(0)
	world.route.set_mod_enabled(false)

	t.eq(world.calls.restore, 1, "a disabled mod gives the output back")

	checks(world, 2)

	t.eq(world.calls.route, 1, "and moves nothing")

	world.route.set_mod_enabled(true)

	t.eq(world.calls.route, 2, "an enabled mod moves it again")
end

do
	local world = setup({ results = { "no_pad", "no_game_output", "native", "moved" } })

	checks(world, 4)

	t.eq(world.calls.route, 4, "it keeps trying while there is nothing to move")
	t.eq(world.moved, true, "until the output is moved")
	t.eq(#world.logs, 4, "each different answer is logged")
end

do
	local world = setup({ results = { "no_pad" } })

	checks(world, 5)

	t.eq(#world.logs, 1, "the same answer is logged once")
end

do
	local world = setup({ open = false })

	checks(world, 2)

	t.eq(world.calls.restore, 0, "one check without the output is not enough to give up")

	checks(world, 1)

	t.eq(world.calls.restore, 1, "the second one gives the output back")
	t.eq(world.route.status(), "grip haptics: lost", "status: lost")

	checks(world, 3)

	t.eq(world.calls.route, 1, "and it is not moved again by itself")

	world.route.on_setting_changed()

	t.eq(world.calls.route, 2, "a settings change tries again")
end

do
	local world = setup({ results = { "failed" } })

	checks(world, 6)

	t.eq(world.calls.route, 3, "three refusals in a row and it stops asking")
	t.eq(world.route.status(), "grip haptics: failed", "status: failed")

	world.route.on_setting_changed()

	t.eq(world.calls.route, 4, "a settings change tries again after refusals")
end

do
	local world = setup({ results = { "error" } })

	checks(world, 1)

	t.eq(world.route.status(), "grip haptics: failed", "an error inside the output counts as a refusal")
	t.check(world.logs[1]:find("boom", 1, true) ~= nil, "and is logged", world.logs[1])
end

do
	local world = setup()

	world.route.update(0)
	world.route.stop(true)

	t.eq(world.calls.restore, 0, "stop at game exit leaves the sound engine alone")

	world.route.stop(false)

	t.eq(world.calls.restore, 1, "stop at a mod unload gives the output back")

	checks(world, 2)

	t.eq(world.calls.route, 1, "nothing happens after stop")
end

do
	local world = setup()

	world.route.update(0)

	for _ = 1, 3 do
		world.open = false
		checks(world, 1)
		world.open = true
		checks(world, 1)
	end

	t.eq(world.calls.restore, 0, "single misses with an open check in between never add up")
end

-- Strength --------------------------------------------------------------------------------------

do
	local world = setup({ gain = 0.4 })

	world.route.update(0)

	t.eq(world.volumes[1], 0.4, "strength: set as soon as the output is moved")

	checks(world, 3)

	t.eq(#world.volumes, 1, "strength: not set again while it stays the same")

	world.gain = 1.8
	world.route.on_setting_changed()

	t.eq(world.volumes[2], 1.8, "strength: a changed option is applied at once")

	world.option = false
	world.route.on_setting_changed()
	world.option = true
	world.route.on_setting_changed()

	t.eq(world.volumes[3], 1.8, "strength: a newly moved output gets it again")
end

do
	local world = setup({ gain = 0.4, volume_fails = true })

	world.route.update(0)
	checks(world, 2)

	t.eq(#world.volumes, 3, "strength: a refused value is tried again at each check")
end

t.finish()
