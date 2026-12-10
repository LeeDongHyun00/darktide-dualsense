-- Grip haptics (stage 2): keeps the game's own vibration output on the DualSense while the
-- option is on, and gives it back to the game when the option or the mod goes off.
--
-- The game opens its vibration output on the sound engine's default vibration device, which on
-- a PC without an XInput pad is the first four-channel audio device, not necessarily the pad.
-- core/wwise_output.lua moves that output; this module only decides when.
--
-- It looks every CHECK_SECONDS, not every frame: the move is queued in the sound engine, and
-- the pad or the game's output may not be there yet. An output that the engine no longer has,
-- or a move the engine refuses several times, ends the attempts until a setting changes, so a
-- device is never opened and closed in a loop.
--
-- deps: output (core/wwise_output.lua: route, restore, routed, is_open, set_volume),
--       enabled() -> the option, gain() -> the strength option as an output volume (1: the
--       game's own level), log(tag, fmt, ...)
--
-- Returns a factory: function (deps) -> { update(dt), on_setting_changed(),
--                                         set_mod_enabled(enabled), stop(exit_game), status() }

local CHECK_SECONDS = 2
local LOST_CHECKS = 2
local REFUSALS = 3

return function (deps)
	local output, log = deps.output, deps.log
	local mod_enabled, stopped, gave_up = true, false, false
	local since_check, lost, refused = CHECK_SECONDS, 0, 0
	local last, applied_gain

	local function note(result, detail)
		if result ~= last then
			last = result

			log("HAPTICS", "route %s %s", result, tostring(detail or ""))
		end
	end

	-- The strength option, on the moved output. A new output starts at the game's own level, so
	-- this runs after every move, and again whenever the option differs from what was set.
	local function strengthen()
		local gain = deps.gain()

		if gain ~= applied_gain and output.set_volume(gain) then
			applied_gain = gain
		end
	end

	local function give_back(result)
		local done = output.restore()

		applied_gain = nil

		note(result, done and "" or "the output could not be given back; restart the game for its own vibration")
	end

	-- The moved output: still there, or missing for long enough to stop.
	local function watch()
		if output.is_open() then
			lost = 0

			return note("open")
		end

		lost = lost + 1

		if lost >= LOST_CHECKS then
			lost, gave_up = 0, true

			give_back("lost")
		end
	end

	local function try()
		local ok, result, detail = pcall(output.route)

		if not ok then
			result, detail = "failed", result
		end

		refused = result == "failed" and refused + 1 or 0
		gave_up = refused >= REFUSALS

		note(result, detail)

		if result == "moved" then
			applied_gain = nil

			strengthen()
		end
	end

	local function check()
		since_check = 0

		if stopped then
			return
		elseif not (mod_enabled and deps.enabled()) then
			gave_up, lost, refused = false, 0, 0

			return output.routed() and give_back("off") or note("off")
		elseif output.routed() then
			strengthen()

			return watch()
		elseif not gave_up then
			return try()
		end
	end

	local Route = {}

	Route.update = function (dt)
		since_check = since_check + dt

		if since_check >= CHECK_SECONDS then
			check()
		end
	end

	-- A changed setting is acted on at once, and ends a pause after failures.
	Route.on_setting_changed = function ()
		gave_up, lost, refused = false, 0, 0

		check()
	end

	Route.set_mod_enabled = function (enabled)
		mod_enabled = enabled

		Route.on_setting_changed()
	end

	-- The mod is unloading. Not at game exit: the sound engine may be gone by then.
	Route.stop = function (exit_game)
		if not exit_game and output.routed() then
			give_back("stopped")
		end

		stopped = true
	end

	Route.status = function ()
		return "grip haptics: " .. tostring(last or "not checked yet")
	end

	return Route
end
