-- Stage 2 experiment (docs/design/stage2-haptics.ko.md, section 3.2, approach "가"): let the
-- game's own sound engine send its vibration bus to the DualSense.
--
-- The game's Wwise plug-in can already play its vibration ("Wwise_Motion") output on a
-- four-channel audio device, on channels 3 and 4, which is how a DualSense on USB takes
-- haptics. The PC game only ever opens that output on XInput controller 0. This module asks the
-- same sound engine for one more output of the same kind, on the pad's audio device, through
-- the functions the plug-in DLL exports. Nothing in the game is patched and no game data is read.
--
-- The grip haptics option (core/haptics_route.lua) uses route(), restore(), routed(),
-- is_open() and set_volume(). The rest is a developer command, kept from the experiments:
--   /dualsense_dev wwise list        the devices the vibration output can use
--   /dualsense_dev wwise on [n] [listener]  add the output on device n (default: the DualSense);
--                                           "listener" names the game's first listener instead
--                                           of leaving the choice to the engine
--   /dualsense_dev wwise off         remove it again; an output that replace moved goes back
--                                    to the game's default device instead
--   /dualsense_dev wwise vol <0..1>  its volume
--   /dualsense_dev wwise status      whether the engine really opened it, and the vibration sliders
--   /dualsense_dev wwise replace [n]  moves the game's own vibration output to device n (default:
--                                    the DualSense) with the engine's ReplaceOutput, instead
--                                    of adding a second one
--   /dualsense_dev wwise suppress on|off  has the game close (or reopen) its own vibration
--                                    output, through the switch its input manager has for that.
--                                    The engine seems to refuse a second output of one kind on
--                                    the same listener, and the game's own is open even without
--                                    an XInput pad. Takes effect on the game's next frame, so
--                                    give "on" afterwards as a separate command.
--
-- AddOutput only queues the request: its "success" says the kind of output is known, not that
-- the device opened. status asks the engine afterwards.
--
-- deps: ffi, log(tag, fmt, ...), wwise_id(name) -> number, state (a table that outlives a mod
--       reload; the open output is remembered there), load(name) (optional; ffi.load),
--       suppress(enabled) -> true, or nil and why (optional; the game's switch)
--
-- Returns a factory: function (deps) -> { command(action, ...) -> lines, remove(), route(),
--                                         restore(), routed(), is_open(), set_volume(value) }

local LIBRARY = "wwise_pluginw64_release"
local SHARESET = "Wwise_Motion"
local HAPTICS_MARK = "(Quadraphonic Haptics)"
local PAD_NAMES = { "DualSense", "Wireless Controller" }
local MAX_DEVICES = 20
local NAME_LENGTH = 260
local AK_SUCCESS = 1
local SETTINGS_SIZE, DESCRIPTION_SIZE = 16, 532
local RESULT_NAME = { [1] = "success", [2] = "fail", [15] = "id not found", [93] = "no such output", [90] = "device not compatible" }
-- The plug-in registers eight listeners at start, numbered from here; the first is the default.
local FIRST_LISTENER = 0x800
local CAPABILITIES_BYTES = 64 -- more than the engine's 3D capabilities structure needs
local GLOBAL_VALUE = 1
local VALUE_KIND = { [0] = "default", [1] = "global", [2] = "object", [3] = "playing", [4] = "unavailable" }
-- What scales the vibration buses: the game's sliders, and one parameter without a known name
-- that silences all four categories at 1.
local PARAMETERS = {
	"options_rumble_slider",
	"options_rumble_slider_gameplay",
	"options_rumble_slider_immersive",
	"options_rumble_slider_combat_melee",
	"options_rumble_slider_combat_ranged",
}
local MUTE_PARAMETER = 0xad820df2
local ASCII_LIMIT = 128

local TYPES = [[
typedef struct { uint32_t shareset, device, panning, channels; } DTDS_AkOutputSettings;
typedef struct { uint32_t device; uint16_t name[260]; uint32_t state; uint8_t is_default; uint8_t pad[3]; } DTDS_AkDeviceDescription;
]]
-- The exported C++ names carry the argument types, so a plug-in whose functions changed shape
-- does not resolve and nothing is called.
local FUNCTIONS = [[
int DTDS_AK_GetDeviceList(uint32_t shareset, uint32_t *count, DTDS_AkDeviceDescription *devices)
	__asm__("?GetDeviceList@SoundEngine@AK@@YA?AW4AKRESULT@@IAEAIPEAUAkDeviceDescription@@@Z");
int DTDS_AK_AddOutput(const DTDS_AkOutputSettings *settings, uint64_t *output, const uint64_t *listeners, uint32_t listener_count)
	__asm__("?AddOutput@SoundEngine@AK@@YA?AW4AKRESULT@@AEBUAkOutputSettings@@PEA_KPEB_KI@Z");
int DTDS_AK_RemoveOutput(uint64_t output) __asm__("?RemoveOutput@SoundEngine@AK@@YA?AW4AKRESULT@@_K@Z");
int DTDS_AK_SetOutputVolume(uint64_t output, float volume) __asm__("?SetOutputVolume@SoundEngine@AK@@YA?AW4AKRESULT@@_KM@Z");
]]
-- Added later, so declared apart: a reload of an older build leaves the first block as it was.
local DIAGNOSTICS = [[
typedef int DTDS_AkDiagnostics;
int DTDS_AK_GetOutputDeviceConfiguration(uint64_t output, uint32_t *channel_config, void *capabilities)
	__asm__("?GetOutputDeviceConfiguration@SoundEngine@AK@@YA?AW4AKRESULT@@_KAEAUAkChannelConfig@@AEAUAk3DAudioSinkCapabilities@@@Z");
int DTDS_AK_GetRTPCValue(uint32_t parameter, uint64_t object, uint32_t playing, float *value, int *kind)
	__asm__("?GetRTPCValue@Query@SoundEngine@AK@@YA?AW4AKRESULT@@I_KIAEAMAEAW4RTPCValue_type@123@@Z");
]]
-- Added after the diagnostics, so declared apart again.
local REPLACE = [[
typedef int DTDS_AkReplace;
int DTDS_AK_ReplaceOutput(const DTDS_AkOutputSettings *settings, uint64_t replaced, uint64_t *output)
	__asm__("?ReplaceOutput@SoundEngine@AK@@YA?AW4AKRESULT@@AEBUAkOutputSettings@@_KPEA_K@Z");
]]
local FUNCTION_NAMES = {
	"DTDS_AK_ReplaceOutput",
	"DTDS_AK_GetDeviceList",
	"DTDS_AK_AddOutput",
	"DTDS_AK_RemoveOutput",
	"DTDS_AK_SetOutputVolume",
	"DTDS_AK_GetOutputDeviceConfiguration",
	"DTDS_AK_GetRTPCValue",
}
local USAGE = { "usage: wwise list | on [n] [listener] | off | vol <0..1> | status | suppress on|off | replace [n]" }

local function result_text(code)
	return string.format("%d (%s)", code, RESULT_NAME[code] or "see AKRESULT")
end

return function (deps)
	local ffi, log, state = deps.ffi, deps.log, deps.state
	local api, api_error

	-- The four engine functions, resolved once. Returns nil and the reason when any is missing.
	local function engine()
		if api or api_error then
			return api, api_error
		end

		if not ffi then
			api_error = "the mod loader provides no FFI"

			return nil, api_error
		end

		-- Declared once per process: a reload of the mod finds them already there.
		if not pcall(ffi.typeof, "DTDS_AkOutputSettings") then
			ffi.cdef(TYPES)

			local declared, why = pcall(ffi.cdef, FUNCTIONS)

			if not declared then
				log("WWISE", "function declarations failed: %s", tostring(why))
			end
		end

		if not pcall(ffi.typeof, "DTDS_AkDiagnostics") then
			local declared, why = pcall(ffi.cdef, DIAGNOSTICS)

			if not declared then
				log("WWISE", "diagnostic declarations failed: %s", tostring(why))
			end
		end

		if not pcall(ffi.typeof, "DTDS_AkReplace") then
			local declared, why = pcall(ffi.cdef, REPLACE)

			if not declared then
				log("WWISE", "replace declaration failed: %s", tostring(why))
			end
		end

		-- The engine writes these structures; a size that is off would let it write past them.
		if ffi.sizeof("DTDS_AkOutputSettings") ~= SETTINGS_SIZE or ffi.sizeof("DTDS_AkDeviceDescription") ~= DESCRIPTION_SIZE then
			api_error = "the structure declarations do not have the expected sizes"

			return nil, api_error
		end

		local ok, library = pcall(deps.load or ffi.load, LIBRARY)

		if not ok then
			api_error = "the game's sound plug-in is not loaded: " .. tostring(library)

			return nil, api_error
		end

		local found = { library = library }

		for _, name in ipairs(FUNCTION_NAMES) do
			local resolved, entry = pcall(function ()
				return library[name]
			end)

			if not resolved or not entry then
				api_error = "the game's sound plug-in has no " .. name:gsub("^DTDS_AK_", "") .. " of the expected shape"

				return nil, api_error
			end

			found[name] = entry
		end

		api = found

		return api
	end

	local function device_name(description)
		local chars = {}

		for i = 0, NAME_LENGTH - 1 do
			local code = description.name[i]

			if code == 0 then
				break
			end

			chars[#chars + 1] = code < ASCII_LIMIT and string.char(code) or "?"
		end

		return table.concat(chars)
	end

	-- The devices the vibration output can use: { { id, name, default } }, or nil and why.
	local function devices()
		local engine_api, why = engine()

		if not engine_api then
			return nil, why
		end

		local count = ffi.new("uint32_t[1]", MAX_DEVICES)
		local list = ffi.new("DTDS_AkDeviceDescription[?]", MAX_DEVICES)
		local result = engine_api.DTDS_AK_GetDeviceList(deps.wwise_id(SHARESET), count, list)

		if result ~= AK_SUCCESS or count[0] > MAX_DEVICES then
			return nil, "GetDeviceList returned " .. result_text(result) .. ", count " .. tostring(count[0])
		end

		local found = {}

		for i = 0, count[0] - 1 do
			found[#found + 1] = { id = list[i].device, name = device_name(list[i]), default = list[i].is_default ~= 0 }
		end

		return found
	end

	local function is_pad(device)
		if not device.name:find(HAPTICS_MARK, 1, true) then
			return false
		end

		for _, name in ipairs(PAD_NAMES) do
			if device.name:find(name, 1, true) then
				return true
			end
		end

		return false
	end

	local function list()
		local found, why = devices()

		if not found then
			return { why }
		end

		local lines = { #found .. " vibration device(s)" }

		for i, device in ipairs(found) do
			lines[#lines + 1] = string.format("%d: %s%s%s", i, device.name, device.default and " [default]" or "",
				is_pad(device) and " [pad]" or "")
		end

		return lines
	end

	local function choose(found, wanted)
		if wanted then
			return found[wanted], "there is no device " .. wanted
		end

		for _, device in ipairs(found) do
			if is_pad(device) then
				return device
			end
		end

		return nil, "no DualSense haptics device in the list (is the pad on USB, with 4-channel audio?)"
	end

	-- "on" takes a device number and the word "listener", in either order, both optional.
	local function add_options(...)
		local wanted, explicit

		for _, word in ipairs({ ... }) do
			if word == "listener" and not explicit then
				explicit = true
			elseif tonumber(word) and not wanted then
				wanted = tonumber(word)
			else
				return nil
			end
		end

		return { wanted = wanted, explicit = explicit }
	end

	local function add(...)
		if state.output then
			return { "the output is already on (" .. tostring(state.output_name) .. "); turn it off first" }
		end

		local options = add_options(...)

		if not options then
			return USAGE
		end

		local wanted = options.wanted

		local found, why = devices()

		if not found then
			return { why }
		end

		local device, missing = choose(found, wanted)

		if not device then
			return { missing }
		end

		local settings = ffi.new("DTDS_AkOutputSettings", { deps.wwise_id(SHARESET), device.id, 0, 0 })
		local output = ffi.new("uint64_t[1]")
		local listeners = options.explicit and ffi.new("uint64_t[1]", FIRST_LISTENER) or nil
		local result = api.DTDS_AK_AddOutput(settings, output, listeners, listeners and 1 or 0)

		log("WWISE", "add output on %s listener=%s result=%d", device.name, listeners and "first" or "engine default", result)

		if result ~= AK_SUCCESS then
			return { "AddOutput on " .. device.name .. " returned " .. result_text(result) }
		end

		state.output, state.output_name = output[0], device.name

		return { "vibration output requested on " .. device.name .. "; wwise status says whether it opened" }
	end

	-- The engine's id for the vibration output on one device (0: the kind's default device).
	local function output_id(device)
		return ffi.new("uint64_t", device) * 4294967296 + deps.wwise_id(SHARESET)
	end

	-- Asks the engine to move the game's own vibration output to this device. Returns the
	-- engine's result. The move is queued: is_open() says later whether the device opened.
	local function move_to(device)
		local settings = ffi.new("DTDS_AkOutputSettings", { deps.wwise_id(SHARESET), device.id, 0, 0 })
		local output = ffi.new("uint64_t[1]")
		local result = api.DTDS_AK_ReplaceOutput(settings, output_id(0), output)

		log("WWISE", "replace the game's output with %s result=%d", device.name, result)

		if result == AK_SUCCESS then
			state.output, state.output_name, state.moved = output[0], device.name, true
		end

		return result
	end

	local function replace(argument)
		if state.output then
			return { "the output is already on (" .. tostring(state.output_name) .. "); turn it off first" }
		end

		local wanted = argument and tonumber(argument)

		if argument and not wanted then
			return USAGE
		end

		local found, why = devices()

		if not found then
			return { why }
		end

		local device, missing = choose(found, wanted)

		if not device then
			return { missing }
		end

		local result = move_to(device)

		if result ~= AK_SUCCESS then
			return { "ReplaceOutput with " .. device.name .. " returned " .. result_text(result) }
		end

		return { "asked the engine to move the game's vibration output to " .. device.name .. "; wwise status says whether it opened" }
	end

	local function is_open(engine_api, output)
		local config = ffi.new("uint32_t[1]")
		local capabilities = ffi.new("uint8_t[?]", CAPABILITIES_BYTES)

		return engine_api.DTDS_AK_GetOutputDeviceConfiguration(output, config, capabilities) == AK_SUCCESS
	end

	-- The automatic move: "moved" and the device name, or why not: "native" (the pad already is
	-- the game's default vibration device), "no_pad", "no_game_output" (the game has opened no
	-- vibration output yet), or "failed" and the reason.
	local function route()
		if state.moved then
			return "moved", state.output_name
		elseif state.output then
			return "failed", "the developer command's output is on"
		end

		local found, why = devices()

		if not found then
			return "failed", why
		end

		local device = choose(found)

		if not device then
			return "no_pad"
		elseif device.default then
			return "native", device.name
		elseif not is_open(api, output_id(0)) then
			return "no_game_output"
		end

		local result = move_to(device)

		if result ~= AK_SUCCESS then
			return "failed", "ReplaceOutput returned " .. result_text(result)
		end

		return "moved", device.name
	end

	-- Moves a moved output back to the game's default device, as the game had it. When the moved
	-- output no longer exists, a new default one is added the way the game adds its own: the game
	-- does not know its output went away and would not add one itself.
	local function give_back(engine_api)
		local settings = ffi.new("DTDS_AkOutputSettings", { deps.wwise_id(SHARESET), 0, 0, 0 })
		local output = ffi.new("uint64_t[1]")
		local how, result = "ReplaceOutput", engine_api.DTDS_AK_ReplaceOutput(settings, state.output, output)

		if result ~= AK_SUCCESS then
			log("WWISE", "the moved output is gone (%d); adding the default one again", result)

			how, result = "AddOutput", engine_api.DTDS_AK_AddOutput(settings, output, nil, 0)
		end

		return how, result
	end

	-- One line on whether the engine has this output, and with how many channels.
	local function output_line(engine_api, label, output)
		local config = ffi.new("uint32_t[1]")
		local capabilities = ffi.new("uint8_t[?]", CAPABILITIES_BYTES)
		local result = engine_api.DTDS_AK_GetOutputDeviceConfiguration(output, config, capabilities)

		if result ~= AK_SUCCESS then
			return string.format("%s: not open, %s", label, result_text(result))
		end

		-- AkChannelConfig: channel count in the low 8 bits, the speaker mask from bit 12 up.
		return string.format("%s: open, %d channel(s), speaker mask 0x%x", label, config[0] % 256, math.floor(config[0] / 4096))
	end

	local function parameter_line(engine_api, label, id)
		local value = ffi.new("float[1]")
		local kind = ffi.new("int[1]", GLOBAL_VALUE)
		local no_object = ffi.new("uint64_t", 0) - 1 -- AK_INVALID_GAME_OBJECT
		local result = engine_api.DTDS_AK_GetRTPCValue(id, no_object, 0, value, kind)

		if result ~= AK_SUCCESS then
			return string.format("%s: %s", label, result_text(result))
		end

		return string.format("%s = %.3f (%s)", label, value[0], VALUE_KIND[kind[0]] or tostring(kind[0]))
	end

	local function status()
		local engine_api, why = engine()

		if not engine_api then
			return { why }
		end

		local lines = {
			"the game's own output is " .. (state.suppressed and "suppressed by this mod" or "left to the game"),
			state.output and output_line(engine_api, "our output", state.output) or "our output: not requested",
			output_line(engine_api, "the game's own output", output_id(0)),
		}

		-- Which device each open vibration output is on.
		for i, device in ipairs(devices() or {}) do
			lines[#lines + 1] = output_line(engine_api, string.format("device %d (%s%s)", i, device.name, device.default and ", default" or ""),
				output_id(device.id))
		end

		for _, name in ipairs(PARAMETERS) do
			lines[#lines + 1] = parameter_line(engine_api, name, deps.wwise_id(name))
		end

		lines[#lines + 1] = parameter_line(engine_api, "unnamed mute parameter", MUTE_PARAMETER)

		for _, line in ipairs(lines) do
			log("WWISE", "status %s", line)
		end

		return lines
	end

	local function remove()
		if not state.output then
			return { "the output is not on" }
		end

		local engine_api, why = engine()

		if not engine_api then
			return { why }
		end

		local how, result = "RemoveOutput", nil

		if state.moved then
			how, result = give_back(engine_api)
		else
			result = engine_api.DTDS_AK_RemoveOutput(state.output)
		end

		log("WWISE", "%s for the output on %s result=%d", how, tostring(state.output_name), result)

		state.output, state.output_name, state.moved = nil, nil, nil

		return { how .. " returned " .. result_text(result) }, result == AK_SUCCESS
	end

	local function volume(argument)
		local value = tonumber(argument)

		-- Written so that a value that is not a number at all (NaN) is refused too.
		if not value or not (value >= 0 and value <= 1) then
			return USAGE
		elseif not state.output then
			return { "the output is not on" }
		end

		local engine_api, why = engine()

		if not engine_api then
			return { why }
		end

		local result = engine_api.DTDS_AK_SetOutputVolume(state.output, value)

		log("WWISE", "output volume %.2f result=%d", value, result)

		return { "SetOutputVolume returned " .. result_text(result) }
	end

	local function suppress(argument)
		if argument ~= "on" and argument ~= "off" then
			return USAGE
		elseif not deps.suppress then
			return { "the game's switch is not available here" }
		end

		local wanted = argument == "on"
		local done, why = deps.suppress(wanted)

		log("WWISE", "suppress the game's output=%s done=%s", tostring(wanted), tostring(done or why))

		if not done then
			return { "the game's switch failed: " .. tostring(why) }
		end

		state.suppressed = wanted or nil

		return { wanted and "the game will close its own vibration output on its next frame" or "the game decides about its own vibration output again" }
	end

	local ACTIONS = { list = list, on = add, off = remove, vol = volume, status = status, suppress = suppress, replace = replace }

	local Output = {}

	-- Runs one sub-command. An error inside it is reported as a line, not raised.
	Output.command = function (action, ...)
		local handler = ACTIONS[action]

		if not handler then
			return USAGE
		end

		local ok, lines = pcall(handler, ...)

		if not ok then
			log("WWISE", "%s failed: %s", tostring(action), tostring(lines))

			return { "wwise " .. action .. " failed: " .. tostring(lines) }
		end

		return lines
	end

	-- Removes the output if it is on and gives the game its own output back (the mod is
	-- unloading or was disabled).
	Output.remove = function ()
		if state.output then
			pcall(remove)
		end

		if state.suppressed then
			pcall(suppress, "off")
		end
	end

	-- For the grip haptics option. None of these raises.
	Output.route = function ()
		local ok, result, detail = pcall(route)

		if not ok then
			return "failed", tostring(result)
		end

		return result, detail
	end

	Output.routed = function ()
		return state.moved == true
	end

	-- Whether the engine has the moved output now.
	Output.is_open = function ()
		local engine_api = state.moved and engine()
		local ok, open = pcall(engine_api and is_open or error, engine_api, state.output)

		return ok and open == true
	end

	-- The moved output's volume: 1 is the game's own level. The engine takes any finite value;
	-- whether one above 1 really amplifies is not known from its code. True when it was asked.
	Output.set_volume = function (value)
		local engine_api = state.moved and type(value) == "number" and value >= 0 and value < math.huge and engine()

		if not engine_api then
			return false
		end

		local ok, result = pcall(engine_api.DTDS_AK_SetOutputVolume, state.output, value)

		log("WWISE", "moved output volume %.2f result=%s", value, tostring(result))

		return ok and result == AK_SUCCESS
	end

	-- Gives a moved output back to the game. True when there is nothing left to give back.
	Output.restore = function ()
		if not state.moved then
			return true
		end

		local ok, _, done = pcall(remove)

		return ok and done == true
	end

	return Output
end
