-- Stage 2 investigation tools (docs/design/stage2-haptics.ko.md, section 3). They answer what
-- the grip haptics design still has to know about the game, and change nothing in it:
--
--   rec on|off   count the sound events the game's Lua plays, by name (question S4)
--   sum          log the counts and how many plays named a source (2D or placed in the world)
--   play <name>  play one sound event through the game's own 2D sound function, so an event's
--                rumble can be felt without owning the weapon (questions S1 and S2)
--   rumble       what the game's input manager currently decides about rumble (question S1)
--
-- The recorder is a hook_safe observer on WwiseWorld.trigger_resource_event: it runs after the
-- game's call and cannot change its arguments or results. It is installed the first time
-- recording is turned on and only counts while recording is on.
--
-- deps: log(tag, fmt, ...), globals, managers() -> the game's Managers or nil,
--       hook_safe(object, method, handler)   DMF's mod:hook_safe
--
-- play refuses an event the engine says it cannot get (Application.can_get_resource), because
-- what the engine does with an unknown event name is not known. Where the engine has no such
-- check the event is played as asked.
--
-- Returns a factory: function (deps) -> { command(subcommand, argument) -> lines }

local EVENT_FOLDER = "wwise/events/"
local SOUND_TABLE = "WwiseWorld"
local SOUND_FUNCTION = "trigger_resource_event"
local RESOURCE_TYPE = "wwise_event"
-- More distinct names than the game has sound events; past it something is building names.
local MAX_NAMES = 10000
local USAGE = {
	"usage: rec on|off, sum, play <event>, rumble",
	"play takes a name under wwise/events/, for example player/play_2d_rumble_05s",
}

local function index(object, key)
	return object[key]
end

-- object[key], or nil when there is no object or reading it raises (a strict game table).
local function field(object, key)
	if object == nil then
		return nil
	end

	local ok, value = pcall(index, object, key)

	if ok then
		return value
	end

	return nil
end

return function (deps)
	local log = deps.log
	local recording, hooked = false, false
	local order, counts = {}, {} -- counts[name] = { plays, with_source }

	-- (wwise_world, event_name, source...): the arguments of the game's call.
	local function observe(_, event_name, source)
		if not recording or type(event_name) ~= "string" then
			return
		end

		local count = counts[event_name]

		if not count then
			if #order >= MAX_NAMES then
				return
			end

			count = { plays = 0, with_source = 0 }
			counts[event_name] = count
			order[#order + 1] = event_name

			log("TAP", "new %s", event_name)
		end

		count.plays = count.plays + 1

		if source ~= nil then
			count.with_source = count.with_source + 1
		end
	end

	local function set_recording(argument)
		if argument ~= "on" and argument ~= "off" then
			return USAGE
		end

		if argument == "on" and not hooked then
			local sound_table = field(deps.globals, SOUND_TABLE)

			if type(field(sound_table, SOUND_FUNCTION)) ~= "function" then
				return { "cannot record: the game has no " .. SOUND_TABLE .. "." .. SOUND_FUNCTION }
			end

			local ok, err = pcall(deps.hook_safe, sound_table, SOUND_FUNCTION, observe)

			if not ok then
				log("TAP", "hook failed: %s", tostring(err))

				return { "cannot record: " .. tostring(err) }
			end

			hooked = true
		end

		recording = argument == "on"

		log("TAP", "recording %s", argument)

		return { "recording " .. argument }
	end

	local function summary()
		local plays = 0

		for _, name in ipairs(order) do
			local count = counts[name]

			plays = plays + count.plays

			log("TAP", "sum %s plays=%d with_source=%d", name, count.plays, count.with_source)
		end

		return { string.format("%d names, %d plays (the list is in the console log)%s", #order, plays,
			#order >= MAX_NAMES and ", name limit reached" or "") }
	end

	local function play_through_ui(ui, name)
		return ui:play_2d_sound(name)
	end

	-- false only when the engine answers that it does not have the event.
	local function engine_has(name)
		local can_get = field(field(deps.globals, "Application"), "can_get_resource")

		if type(can_get) ~= "function" then
			return true
		end

		local ok, found = pcall(can_get, RESOURCE_TYPE, name)

		return not ok or found ~= false
	end

	local function play(argument)
		if type(argument) ~= "string" or argument == "" then
			return USAGE
		end

		if not argument:match("^[%w_/]+$") then
			return { "not an event name: " .. argument }
		end

		local name = argument:sub(1, #EVENT_FOLDER) == EVENT_FOLDER and argument or (EVENT_FOLDER .. argument)
		local ui = field(deps.managers(), "ui")

		if not ui then
			return { "the game is not ready to play sounds yet" }
		end

		if not engine_has(name) then
			return { "the game has not loaded " .. name }
		end

		local ok, result = pcall(play_through_ui, ui, name)

		log("TAP", "play %s ok=%s result=%s", name, tostring(ok), tostring(result))

		if not ok then
			return { "could not play " .. name .. ": " .. tostring(result) }
		end

		return { "played " .. name .. " (id " .. tostring(result) .. ")" }
	end

	local function rumble_state()
		local input = field(deps.managers(), "input")

		if not input then
			return { "the game's input manager is not ready yet" }
		end

		local device = field(input, "_rumble_device")
		local line = string.format("user=%s device=%s suppressed=%s wwise=%s rumble_device=%s",
			tostring(field(input, "_user_rumble_state")), tostring(field(input, "_device_wwise_rumble_state")),
			tostring(field(input, "_wwise_rumble_suppression") == true), tostring(field(input, "_wwise_rumble_state")),
			tostring(device and (field(device, "device_type") or "unknown") or "none"))

		log("TAP", "rumble %s", line)

		return { line }
	end

	local Scout = {}

	Scout.command = function (subcommand, argument)
		if subcommand == "rec" then
			return set_recording(argument)
		elseif subcommand == "sum" then
			return summary()
		elseif subcommand == "play" then
			return play(argument)
		elseif subcommand == "rumble" then
			return rumble_state()
		end

		return USAGE
	end

	return Scout
end
