-- Tests for the stage 2 sound engine experiment (core/wwise_output.lua) on a fake plug-in
-- library: the real FFI structures, and Lua functions in place of the game's exported ones.
-- Run: luajit tests/wwise_output_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("wwise_output")
local ffi = require("ffi")
local make_output = dofile(t.root .. "/mod/darktide_dualsense/scripts/mods/darktide_dualsense/core/wwise_output.lua")
local wwise_id = dofile(t.root .. "/shared/wwise_id.lua")

local PAD = "Speakers (DualSense Wireless Controller) (Quadraphonic Haptics)"
local SPEAKERS = "Speakers (Realtek(R) Audio) (Quadraphonic Haptics)"
local XINPUT = "XInput Controller #0"

-- A fake plug-in with these device names (ids 101, 102, ...), the module on it, and what it saw.
local function setup(options)
	options = options or {}

	local seen = { added = {}, removed = {}, volumes = {}, logs = {}, loads = 0, asked = {}, parameters = {}, suppressed = {}, replaced = {} }
	local names = options.names or { XINPUT, SPEAKERS, PAD }
	local library = {
		DTDS_AK_GetDeviceList = function (shareset, count, list)
			seen.shareset = shareset

			if options.list_result then
				return options.list_result
			end

			for i, name in ipairs(names) do
				list[i - 1].device = 100 + i
				list[i - 1].is_default = i == 1 and 1 or 0

				for c = 1, #name do
					list[i - 1].name[c - 1] = name:byte(c)
				end
			end

			count[0] = options.count or #names

			return 1
		end,
		DTDS_AK_AddOutput = function (settings, output, listeners, listener_count)
			seen.added[#seen.added + 1] = { shareset = settings.shareset, device = settings.device, panning = settings.panning,
				channels = settings.channels, listeners = listeners, listener_count = listener_count }
			output[0] = 4242

			return options.add_result or 1
		end,
		DTDS_AK_RemoveOutput = function (output)
			seen.removed[#seen.removed + 1] = tonumber(output)

			return 1
		end,
		DTDS_AK_SetOutputVolume = function (output, volume)
			seen.volumes[#seen.volumes + 1] = { tonumber(output), volume }

			return 1
		end,
		DTDS_AK_ReplaceOutput = function (settings, replaced, output)
			seen.replaced[#seen.replaced + 1] = { device = settings.device, shareset = settings.shareset, old = tonumber(replaced) }
			output[0] = settings.device == 0 and 7000 or 4242

			if options.replace_results then
				return table.remove(options.replace_results, 1) or 1
			end

			return options.replace_result or 1
		end,
		-- Open outputs are options.open: { [id] = channel config }.
		DTDS_AK_GetOutputDeviceConfiguration = function (output, config, capabilities)
			local value = (options.open or {})[tonumber(output)]

			seen.asked[#seen.asked + 1] = tonumber(output)

			if not value then
				return 15
			end

			config[0] = value

			return 1
		end,
		DTDS_AK_GetRTPCValue = function (parameter, object, playing, value, kind)
			seen.parameters[#seen.parameters + 1] = { id = parameter, object = object, playing = playing, kind = kind[0] }

			if parameter == 0xad820df2 then
				return 2
			end

			value[0] = 0.5
			kind[0] = 0

			return 1
		end,
	}

	if options.missing then
		library[options.missing] = nil
	end

	local state = options.state or {}
	local output = make_output({
		ffi = not options.no_ffi and ffi or nil,
		wwise_id = wwise_id,
		state = state,
		log = function (tag, fmt, ...)
			seen.logs[#seen.logs + 1] = tag .. "|" .. string.format(fmt, ...)
		end,
		suppress = not options.no_switch and function (enabled)
			seen.suppressed[#seen.suppressed + 1] = enabled

			if options.switch_error then
				return nil, options.switch_error
			end

			return true
		end or nil,
		load = function (name)
			seen.loads = seen.loads + 1
			seen.library_name = name

			if options.load_error then
				error(options.load_error, 0)
			end

			return library
		end,
	})

	return output, seen, state
end

local function text(lines)
	return table.concat(lines, "\n")
end

-- The id Wwise gives a name ------------------------------------------------------------------

t.eq(wwise_id("Wwise_Motion"), wwise_id("wwise_motion"), "wwise_id: case does not matter")
t.eq(wwise_id(""), 2166136261, "wwise_id: the empty name is the FNV offset basis")
t.eq(wwise_id("a"), 0x050c5d7e, "wwise_id: FNV-1 of one letter")
t.eq(wwise_id("options_rumble_slider"), 0xdaea5a5d, "wwise_id: a game parameter name")

-- Listing ------------------------------------------------------------------------------------

do
	local output, seen = setup()
	local lines = output.command("list")

	t.eq(lines[1], "3 vibration device(s)", "list: the count")
	t.eq(lines[2], "1: " .. XINPUT .. " [default]", "list: the default device is marked")
	t.eq(lines[3], "2: " .. SPEAKERS, "list: other four-channel speakers are not the pad")
	t.eq(lines[4], "3: " .. PAD .. " [pad]", "list: the DualSense is marked")
	t.eq(seen.shareset, wwise_id("Wwise_Motion"), "list: asks for the vibration output's devices")
	t.eq(seen.library_name, "wwise_pluginw64_release", "list: uses the game's sound plug-in")

	output.command("list")

	t.eq(seen.loads, 1, "list: the plug-in is resolved once")
end

do
	local output = setup({ names = { "Haut-parleurs \233 (Quadraphonic Haptics)" } })

	t.eq(output.command("list")[2], "1: Haut-parleurs ? (Quadraphonic Haptics) [default]", "list: non-ASCII letters are replaced")
end

do
	local output = setup({ list_result = 2 })

	t.check(text(output.command("list")):find("GetDeviceList returned 2 (fail)", 1, true) ~= nil, "list: a failure is reported")

	output = setup({ count = 500 })

	t.check(text(output.command("list")):find("count 500", 1, true) ~= nil, "list: an implausible count is refused")
end

-- Adding and removing -------------------------------------------------------------------------

do
	local output, seen, state = setup()
	local lines = output.command("on")

	t.eq(lines[1], "vibration output requested on " .. PAD .. "; wwise status says whether it opened", "on: picks the DualSense by itself")
	t.eq(#seen.added, 1, "on: one output is added")
	t.eq(seen.added[1].device, 103, "on: on the pad's device id")
	t.eq(seen.added[1].shareset, wwise_id("Wwise_Motion"), "on: of the vibration kind")
	t.eq(seen.added[1].panning + seen.added[1].channels + seen.added[1].listener_count, 0, "on: default settings and listeners")
	t.eq(seen.added[1].listeners, nil, "on: no listener list")
	t.eq(tonumber(state.output), 4242, "on: the output is remembered")
	t.check(text(seen.logs):find("WWISE|add output on", 1, true) ~= nil, "on: logged")
	t.check(text(output.command("on")):find("already on", 1, true) ~= nil, "on: a second output is refused")
	t.eq(#seen.added, 1, "on: nothing more is added")

	t.eq(output.command("vol", "0.5")[1], "SetOutputVolume returned 1 (success)", "vol: set")
	t.eq(seen.volumes[1][1], 4242, "vol: on the added output")
	t.eq(seen.volumes[1][2], 0.5, "vol: the value")
	t.eq(output.command("vol", "2"), output.command("nonsense"), "vol: out of range shows the usage")
	t.eq(output.command("vol", "nan"), output.command("nonsense"), "vol: not-a-number shows the usage")
	t.eq(#seen.volumes, 1, "vol: and nothing reaches the engine")
	t.eq(ffi.sizeof("DTDS_AkOutputSettings"), 16, "the settings structure is the engine's 16 bytes")
	t.eq(ffi.sizeof("DTDS_AkDeviceDescription"), 532, "the device description is the engine's 532 bytes")
	t.eq(ffi.offsetof("DTDS_AkDeviceDescription", "state"), 524, "the device name is 260 wide characters")

	t.eq(output.command("off")[1], "RemoveOutput returned 1 (success)", "off: removed")
	t.eq(seen.removed[1], 4242, "off: the added output")
	t.eq(state.output, nil, "off: forgotten")
	t.eq(output.command("off")[1], "the output is not on", "off: nothing to remove")
	t.eq(output.command("vol", "0.5")[1], "the output is not on", "vol: nothing to set")
end

do
	local output, seen = setup()

	t.eq(output.command("on", "2")[1], "vibration output requested on " .. SPEAKERS .. "; wwise status says whether it opened", "on n: a device by number")
	t.eq(seen.added[1].device, 102, "on n: its id")

	output = setup()

	t.eq(output.command("on", "9")[1], "there is no device 9", "on n: an unknown number")
	t.eq(output.command("on", "pad"), output.command("nonsense"), "on n: not a number shows the usage")
end

do
	local output, seen, state = setup({ add_result = 90 })

	t.eq(output.command("on")[1], "AddOutput on " .. PAD .. " returned 90 (device not compatible)", "on: a refusal is reported")
	t.eq(state.output, nil, "on: a refused output is not remembered")

	output = setup({ names = { XINPUT, SPEAKERS } })

	t.check(text(output.command("on")):find("no DualSense haptics device", 1, true) ~= nil, "on: no pad in the list")

	output, seen = setup({ add_result = 97 })

	t.check(text(output.command("on")):find("97 (see AKRESULT)", 1, true) ~= nil, "on: an unnamed result code is shown as a number")
end

-- A reload keeps the output; unloading removes it --------------------------------------------

do
	local state = { output = ffi.new("uint64_t", 77), output_name = PAD }
	local output, seen = setup({ state = state })

	t.eq(output.command("vol", "1")[1], "SetOutputVolume returned 1 (success)", "reload: the remembered output still takes a volume")
	t.eq(seen.volumes[1][1], 77, "reload: on the remembered id")

	output.remove()

	t.eq(seen.removed[1], 77, "unload: the output is removed")
	t.eq(state.output, nil, "unload: and forgotten")

	output.remove()

	t.eq(#seen.removed, 1, "unload: nothing to remove the second time")
end

-- Failures to reach the plug-in ---------------------------------------------------------------

do
	local output, seen = setup({ load_error = "not found" })

	t.check(text(output.command("list")):find("sound plug-in is not loaded: not found", 1, true) ~= nil, "no plug-in: said so")
	t.eq(text(output.command("on")), text(output.command("list")), "no plug-in: every command says the same")
	t.eq(seen.loads, 1, "no plug-in: not retried")

	output = setup({ missing = "DTDS_AK_AddOutput" })

	t.check(text(output.command("list")):find("has no AddOutput of the expected shape", 1, true) ~= nil,
		"changed plug-in: a missing function stops everything")

	output = setup({ no_ffi = true })

	t.eq(output.command("list")[1], "the mod loader provides no FFI", "no FFI: said so")

	local remembered = { output = 5, output_name = PAD }

	output = setup({ no_ffi = true, state = remembered })

	t.eq(output.command("off")[1], "the mod loader provides no FFI", "no FFI: off says so")
	t.eq(output.command("vol", "1")[1], "the mod loader provides no FFI", "no FFI: vol says so")
end

do
	local output, seen = setup()

	t.eq(output.command(), output.command("nonsense"), "no action: the usage")

	local broken = make_output({
		ffi = ffi,
		wwise_id = function ()
			error("boom", 0)
		end,
		state = {},
		log = function (tag, fmt, ...)
			seen.logs[#seen.logs + 1] = tag .. "|" .. string.format(fmt, ...)
		end,
		load = function ()
			return { DTDS_AK_GetDeviceList = print, DTDS_AK_AddOutput = print, DTDS_AK_RemoveOutput = print, DTDS_AK_SetOutputVolume = print,
				DTDS_AK_GetOutputDeviceConfiguration = print, DTDS_AK_GetRTPCValue = print, DTDS_AK_ReplaceOutput = print }
		end,
	})

	t.eq(broken.command("list")[1], "wwise list failed: boom", "an error inside a command is reported, not raised")
	t.check(text(seen.logs):find("WWISE|list failed: boom", 1, true) ~= nil, "and logged")
end

-- The listener option and the status ---------------------------------------------------------

do
	local output, seen = setup()

	output.command("on", "listener")

	t.eq(seen.added[1].device, 103, "on listener: still picks the DualSense")
	t.eq(seen.added[1].listener_count, 1, "on listener: one listener is named")
	t.eq(tonumber(seen.added[1].listeners[0]), 0x800, "on listener: the game's first listener")
	t.check(text(seen.logs):find("listener=first", 1, true) ~= nil, "on listener: logged")

	output, seen = setup()
	output.command("on", "listener", "2")

	t.eq(seen.added[1].device, 102, "on listener n: the words come in either order")
	t.eq(seen.added[1].listener_count, 1, "on listener n: with the listener")

	output, seen = setup()

	t.eq(output.command("on", "2", "3"), output.command("nonsense"), "on: two numbers show the usage")
	t.eq(output.command("on", "listener", "listener"), output.command("nonsense"), "on: the word twice shows the usage")
	t.eq(#seen.added, 0, "on: and nothing is added")
end

do
	local game_output = wwise_id("Wwise_Motion")
	local output, seen = setup({ open = { [4242] = 2 + 3 * 4096 } })
	local lines = output.command("status")

	t.eq(lines[2], "our output: not requested", "status: before on")
	t.eq(lines[3], "the game's own output: not open, 15 (id not found)", "status: the game's output is asked for by its id")
	t.eq(seen.asked[1], game_output, "status: which is the vibration kind on device 0")
	t.eq(lines[7], "options_rumble_slider = 0.500 (default)", "status: the master slider and where its value comes from")
	t.eq(lines[12], "unnamed mute parameter: 2 (fail)", "status: a parameter the engine cannot read is reported")
	t.eq(#lines, 12, "status: the switch, two outputs, three devices and six parameters")
	t.eq(lines[6], "device 3 (" .. PAD .. "): not open, 15 (id not found)", "status: each listed device is asked about")
	t.eq(seen.asked[4], 103 * 4294967296 + game_output, "status: by the id of the vibration kind on that device")
	t.eq(seen.parameters[1].id, wwise_id("options_rumble_slider"), "status: parameters are asked by id")
	t.eq(seen.parameters[1].kind, 1, "status: as global values")
	t.check(seen.parameters[1].object == ffi.new("uint64_t", 0) - 1, "status: for no game object")

	output.command("on")
	lines = output.command("status")

	t.eq(lines[2], "our output: open, 2 channel(s), speaker mask 0x3", "status: an open output shows its channels")
	t.check(text(seen.logs):find("WWISE|status our output: open", 1, true) ~= nil, "status: logged for the collector")

	output = setup()
	output.command("on")

	t.eq(output.command("status")[2], "our output: not open, 15 (id not found)", "status: requested but never opened")

	output = setup({ missing = "DTDS_AK_GetRTPCValue" })

	t.check(text(output.command("status")):find("no GetRTPCValue of the expected shape", 1, true) ~= nil,
		"status: a plug-in without the query functions is refused")
end

-- The game's own output ----------------------------------------------------------------------

do
	local output, seen, state = setup()

	t.eq(output.command("status")[1], "the game's own output is left to the game", "suppress: off at first")
	t.eq(output.command("suppress", "on")[1], "the game will close its own vibration output on its next frame", "suppress on: said")
	t.eq(seen.suppressed[1], true, "suppress on: the game's switch is used")
	t.eq(output.command("status")[1], "the game's own output is suppressed by this mod", "suppress on: status shows it")
	t.eq(output.command("suppress", "off")[1], "the game decides about its own vibration output again", "suppress off: said")
	t.eq(seen.suppressed[2], false, "suppress off: the switch is released")
	t.eq(state.suppressed, nil, "suppress off: nothing is remembered")
	t.eq(output.command("suppress"), output.command("nonsense"), "suppress: without on or off, the usage")

	output.command("suppress", "on")
	output.command("on")
	output.remove()

	t.eq(#seen.removed, 1, "remove: takes the output away")
	t.eq(seen.suppressed[#seen.suppressed], false, "remove: and gives the game its own output back")
	t.eq(state.suppressed, nil, "remove: nothing stays suppressed")

	output, seen, state = setup({ switch_error = "gone" })

	t.eq(output.command("suppress", "on")[1], "the game's switch failed: gone", "suppress: a failing switch is reported")
	t.eq(state.suppressed, nil, "suppress: and not remembered")

	output = setup({ no_switch = true })

	t.eq(output.command("suppress", "on")[1], "the game's switch is not available here", "suppress: no switch, said so")
end

-- Moving the game's output --------------------------------------------------------------------

do
	local output, seen, state = setup()

	t.check(output.command("replace")[1]:find("asked the engine to move the game's vibration output to " .. PAD, 1, true) ~= nil, "replace: said")
	t.eq(seen.replaced[1].device, 103, "replace: to the pad")
	t.eq(seen.replaced[1].old, wwise_id("Wwise_Motion"), "replace: the vibration output on the default device")
	t.eq(tonumber(state.output), 4242, "replace: the new output is remembered")
	t.check(output.command("replace")[1]:find("already on", 1, true) ~= nil, "replace: not twice")

	output.command("off")

	t.eq(#seen.removed, 0, "replace: off does not remove the moved output")
	t.eq(seen.replaced[2].device, 0, "replace: off moves it back to the game's default device")
	t.eq(seen.replaced[2].old, 4242, "replace: off moves the output that was moved")
	t.eq(state.output, nil, "replace: off forgets the output")
	t.eq(state.moved, nil, "replace: off forgets that it was moved")

	output, seen, state = setup({ replace_result = 93 })

	t.eq(output.command("replace", "2")[1], "ReplaceOutput with " .. SPEAKERS .. " returned 93 (no such output)", "replace: the game has no output to move")
	t.eq(state.output, nil, "replace: nothing is remembered then")
	t.eq(output.command("replace", "x"), output.command("nonsense"), "replace: not a number shows the usage")
	t.eq(output.command("replace", "9")[1], "there is no device 9", "replace: an unknown device")

	output = setup({ list_result = 2 })

	t.check(output.command("replace")[1]:find("GetDeviceList returned", 1, true) ~= nil, "replace: no device list, said so")
end

-- The same move for the automatic feature (core/haptics_route.lua) -----------------------------

do
	local game_output = wwise_id("Wwise_Motion")
	local output, seen, state = setup({ names = { SPEAKERS, PAD }, open = { [game_output] = 2 } })
	local result, detail = output.route()

	t.eq(result, "moved", "route: moves the game's output")
	t.eq(detail, PAD, "route: names the device")
	t.eq(seen.replaced[1].device, 102, "route: to the pad")
	t.eq(seen.replaced[1].old, game_output, "route: from the default device")
	t.eq(output.routed(), true, "route: remembered")
	t.eq(output.route(), "moved", "route: a second call does nothing")
	t.eq(#seen.replaced, 1, "route: and asks the engine nothing")
	t.eq(output.is_open(), false, "is_open: asks the engine about the moved output")
	t.eq(seen.asked[#seen.asked], 4242, "is_open: by its id")

	t.eq(output.restore(), true, "restore: done")
	t.eq(seen.replaced[2].device, 0, "restore: back to the default device")
	t.eq(output.routed(), false, "restore: forgotten")
	t.eq(output.restore(), true, "restore: nothing to do is fine")
	t.eq(#seen.replaced, 2, "restore: and asks the engine nothing")

	-- The moved output is gone (93): the game's default output is added again instead.
	output, seen, state = setup({ names = { SPEAKERS, PAD }, open = { [game_output] = 2 }, replace_results = { 1, 93 } })
	output.route()

	t.eq(output.restore(), true, "restore: a lost output is replaced by a new default one")
	t.eq(seen.added[1].device, 0, "restore: the new one is on the default device")
	t.eq(seen.added[1].listener_count, 0, "restore: with the engine's default listeners, as the game adds it")
	t.eq(output.routed(), false, "restore: forgotten then too")

	output, seen = setup({ names = { PAD, SPEAKERS }, open = { [game_output] = 2 } })

	t.eq(output.route(), "native", "route: the pad is already the game's default device")
	t.eq(#seen.replaced, 0, "route: nothing is moved then")

	output, seen = setup({ names = { XINPUT, SPEAKERS } })

	t.eq(output.route(), "no_pad", "route: no DualSense haptics device")

	output, seen = setup({ names = { SPEAKERS, PAD } })

	t.eq(output.route(), "no_game_output", "route: the game has no vibration output to move")
	t.eq(#seen.replaced, 0, "route: nothing is asked then")

	output, seen, state = setup({ names = { SPEAKERS, PAD }, open = { [game_output] = 2 }, replace_result = 2 })
	result, detail = output.route()

	t.eq(result, "failed", "route: the engine refused")
	t.check(tostring(detail):find("2 (fail)", 1, true) ~= nil, "route: with the engine's result", detail)
	t.eq(output.routed(), false, "route: nothing remembered then")

	output = setup({ load_error = "not there" })
	result, detail = output.route()

	t.eq(result, "failed", "route: no plug-in")
	t.check(tostring(detail):find("not there", 1, true) ~= nil, "route: says why", detail)
	t.eq(output.is_open(), false, "is_open: nothing moved, not open")

	-- An output the developer command added is not the feature's to move or restore.
	output, seen, state = setup({ names = { SPEAKERS, PAD }, open = { [game_output] = 2 } })
	output.command("on")

	t.eq(output.route(), "failed", "route: not while the developer command's output is on")
	t.eq(output.routed(), false, "routed: an added output is not a moved one")
end

-- The moved output's volume, for the grip haptics strength option --------------------------------

do
	local game_output = wwise_id("Wwise_Motion")
	local output, seen = setup({ names = { SPEAKERS, PAD }, open = { [game_output] = 2 } })

	t.eq(output.set_volume(0.4), false, "set_volume: nothing moved, nothing set")
	t.eq(#seen.volumes, 0, "set_volume: and the engine is not asked")

	output.route()

	t.eq(output.set_volume(1.8), true, "set_volume: on the moved output")
	t.eq(seen.volumes[1][1], 4242, "set_volume: by its id")
	t.check(math.abs(seen.volumes[1][2] - 1.8) < 1e-6, "set_volume: the value, above 1 too")
	t.eq(output.set_volume(0 / 0), false, "set_volume: not a number is refused")
	t.eq(output.set_volume(-1), false, "set_volume: a negative value is refused")
	t.eq(output.set_volume("x"), false, "set_volume: a word is refused")
	t.eq(#seen.volumes, 1, "set_volume: refused values never reach the engine")
end

t.finish()
