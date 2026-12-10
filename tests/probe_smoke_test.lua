-- Smoke test for the stage 0 probe mod. Loads the mod through its .mod file into a fake DMF,
-- with game modules taken from a Darktide source mirror, then runs every /dtds command.
-- Path C talks to the USB DualSense on this PC and leaves both triggers Off at the end.
-- Path A goes to a fake PS5Pad1, so its read-back verify is expected to say FAIL.
-- Path A2 goes to fake PC engine functions that drive the real pad through a handle of their
-- own, taking a trigger mask first, so the probe's index reading must fail and the mask reading
-- must pass.
-- Haptics (G0-15) go to the pad's USB audio output: the left grip buzzes for up to 0.6 s twice.
-- Without that output the presence check fails and the checks that need the device are skipped.
--
-- Run: luajit tests/probe_smoke_test.lua <mirror_root> [--verbose]

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("probe_smoke")

if not t.mirror then
	t.skip("no source mirror: pass its root as the first argument or set DTDS_MIRROR")
	t.finish()
end

local ffi = require("ffi")
local make_dmf = dofile(t.root .. "/tests/support/fake_dmf.lua")
local install_mirror = dofile(t.root .. "/tests/support/mirror_env.lua")
local repo_root, verbose = t.root, t.verbose

local MOD_ROOT = repo_root .. "/probe/"
local FRAME_DT = 1 / 60
local FRAME_REAL_MS = 3
local STUB_RIGHT = "wwise/events/weapon/play_ps5_rumble_dual_stub_right"
local STUB_LEFT = "wwise/events/weapon/play_ps5_rumble_dual_stub_left"
local RUMBLE_MARKER = "play_ps5_rumble_"

local PROBE_DIR = MOD_ROOT .. "dtds_probe/scripts/mods/dtds_probe/probe/"
local SHARED_DIR = repo_root .. "/shared/"
-- Where the build puts the shared modules inside the mod, as the mod asks for them.
local SHARED_IN_MOD = "^dtds_probe/scripts/mods/dtds_probe/shared/"
local bit = require("bit")
local now_ms = dofile(SHARED_DIR .. "clock.lua")(ffi)
local Hid = dofile(SHARED_DIR .. "hid.lua")(ffi, now_ms)
local Effects = dofile(SHARED_DIR .. "effects.lua")
local WaveOut = dofile(PROBE_DIR .. "wave_out.lua")(ffi, now_ms)
local HapticWave = dofile(PROBE_DIR .. "haptic_wave.lua")
local AudioSession = dofile(PROBE_DIR .. "audio_session.lua")(ffi, now_ms)
local Wasapi = dofile(PROBE_DIR .. "wasapi.lua")(ffi, now_ms)

local function wide_ascii(text)
	local buffer = ffi.new("uint16_t[?]", #text + 1)

	for i = 1, #text do
		buffer[i - 1] = text:byte(i)
	end

	return buffer
end

local UNKNOWN_ENDPOINT = "{0.0.0.00000000}.{00000000-0000-0000-0000-000000000000}"

local function open_usb_pad()
	for _, device in ipairs(Hid.enumerate() or {}) do
		if not device.bluetooth then
			return Hid.open(device)
		end
	end

	return nil
end

-- Results ----------------------------------------------------------------------------------------

local check = t.check
local log_lines = {}

local function mark()
	return #log_lines + 1
end

local function find_log(pattern, from)
	for i = from or 1, #log_lines do
		if log_lines[i]:find(pattern) then
			return log_lines[i]
		end
	end

	return nil
end

local engine_calls = {}

local function fake_device(name, with_trigger)
	local device = {
		active = function ()
			return true
		end,
		name = function ()
			return name
		end,
		type = function ()
			return "fake"
		end,
	}

	if with_trigger then
		device.set_trigger_effect = function (index, mask, mode, params)
			engine_calls[#engine_calls + 1] = { index = index, mask = mask, mode = mode, params = params }
		end
	end

	return device
end

PS5Pad1 = fake_device("PS5Pad1", true)
Pad1 = fake_device("Pad1", false)

-- Fake PC engine trigger functions for path A2: luaL-style argument errors and a trigger mask
-- first (1 = L2, 2 = R2). While engine_handle is open they write to the real pad.
local engine_handle

local function engine_write(mask, bytes)
	local right = bit.band(mask, 2) ~= 0 and bytes or nil
	local left = bit.band(mask, 1) ~= 0 and bytes or nil

	if engine_handle and (right or left) then
		Hid.write(engine_handle, Effects.usb_report(engine_handle.output_length, right, left))
	end
end

local function pc_trigger_function(name, count, encode)
	return function (...)
		local args = { ... }

		for i = 1, count do
			if type(args[i]) ~= "number" then
				error(string.format("bad argument #%d to '%s' (number expected, got %s)", i, name,
					args[i] == nil and "no value" or type(args[i])), 0)
			end
		end

		if encode then
			engine_write(args[1], encode(args))
		end
	end
end

PS5Pad1.set_trigger_effect_off = pc_trigger_function("set_trigger_effect_off", 1, function ()
	return Effects.off()
end)
PS5Pad1.set_trigger_effect_feedback = pc_trigger_function("set_trigger_effect_feedback", 3, function (args)
	local _, bytes = Effects.encode(Effects.MODE.feedback, { args[2], args[3] })

	return bytes
end)
PS5Pad1.set_trigger_effect_weapon = pc_trigger_function("set_trigger_effect_weapon", 4)
PS5Pad1.set_trigger_effect_vibration = pc_trigger_function("set_trigger_effect_vibration", 4)
PS5Pad1.set_trigger_effect_slope_feedback = pc_trigger_function("set_trigger_effect_slope_feedback", 5)

-- A PS5Pad1 like the real one in run 2: all five functions return quietly whatever they get.
-- When working, off and feedback still act on all-number calls, as the fake engine above does.
local function quiet_pad(working)
	local pad = fake_device("PS5Pad1", false)

	for _, short_name in ipairs({ "off", "feedback", "weapon", "vibration", "slope_feedback" }) do
		pad["set_trigger_effect_" .. short_name] = function () end
	end

	local function quietly(count, encode)
		return function (...)
			local args = { ... }

			for i = 1, count do
				if type(args[i]) ~= "number" then
					return
				end
			end

			engine_write(args[1], encode(args))
		end
	end

	if working then
		pad.set_trigger_effect_off = quietly(1, function ()
			return Effects.off()
		end)
		pad.set_trigger_effect_feedback = quietly(3, function (args)
			local _, bytes = Effects.encode(Effects.MODE.feedback, { args[2], args[3] })

			return bytes
		end)
	end

	return pad
end

-- The real platform_device_list on PC lists mouse, keyboard, Pad1, PS5Pad1. The stub lists only
-- the fake PS5Pad1, so any HapticTrigger call that escapes the capture shows up in engine_calls.
local stub_input_utils = {
	platform_device_list = function ()
		return { PS5Pad1 }
	end,
}

-- The game's class(), math and table helpers come from the mirror itself.
install_mirror(t.mirror, { ["scripts/managers/input/input_utils"] = stub_input_utils })

local ui_sounds = {}
local UIManager = class("UIManager")

-- Answers playing id 0, as Wwise does on PC for events missing from the loaded banks.
UIManager.play_2d_sound = function (_, event_name)
	ui_sounds[event_name] = (ui_sounds[event_name] or 0) + 1

	return 0
end

Managers = { ui = UIManager:new(), input = {} }

local function noop()
end

local ActionWeaponBase = class("ActionWeaponBase")

ActionWeaponBase._set_haptic_trigger_template = noop

local ActionShoot = class("ActionShoot", "ActionWeaponBase")

for _, method in ipairs({ "_shoot", "_set_fire_state", "server_correction_occurred", "finish" }) do
	ActionShoot[method] = noop
end

local ActionShootHitScan = class("ActionShootHitScan", "ActionShoot")
local ActionUnwield = class("ActionUnwield", "ActionWeaponBase")

ActionUnwield.start = noop

local ChainWeaponEffects = class("ChainWeaponEffects")

ChainWeaponEffects._update_intensity = noop

local AmmoCountEffects = class("AmmoCountEffects")

AmmoCountEffects.update = noop
class("MeltagunAmmoCountEffects", "AmmoCountEffects")

local PlayerCharacterStateBase = class("PlayerCharacterStateBase")

PlayerCharacterStateBase.on_enter = noop
PlayerCharacterStateBase.on_exit = noop
class("PlayerCharacterStateWalking", "PlayerCharacterStateBase")

-- Fake DMF -----------------------------------------------------------------------------------------

__print = function (text)
	log_lines[#log_lines + 1] = text

	if verbose then
		print(text)
	end
end

Mods = { lua = { ffi = ffi, debug = debug, io = io, os = os, loadstring = loadstring } }

-- The probe's own module instances by name, kept for the sections that stub one of their functions.
local probe_modules = {}

local function keep_instance(name, factory)
	return function (...)
		local instance = factory(...)

		probe_modules[name] = instance

		return instance
	end
end

local dmf = make_dmf({
	resolve = function (path)
		return (path:find(SHARED_IN_MOD) and SHARED_DIR .. path:gsub(SHARED_IN_MOD, "") or MOD_ROOT .. path) .. ".lua"
	end,
	on_loaded = function (path, value)
		local module_name = path:match("/probe/([%w_]+)$") or path:match("/shared/([%w_]+)$")

		if module_name and type(value) == "function" then
			return keep_instance(module_name, value)
		end

		return value
	end,
	on_print = function (text)
		if verbose or text:find("^%[error%]") then
			print("DMF " .. text)
		end
	end,
})

dmf.install_globals(_G)

local chat_lines, dmf_errors = dmf.chat, dmf.errors

-- Driving the mod ---------------------------------------------------------------------------------

local mod

local function frames(count)
	for _ = 1, count do
		local deadline = now_ms() + FRAME_REAL_MS

		while now_ms() < deadline do
		end

		if engine_handle then
			Hid.poll(engine_handle)
		end

		mod.update(FRAME_DT)
	end
end

local function seconds(duration)
	frames(math.ceil(duration / FRAME_DT))
end

-- Runs frames until a log line matches or the wall-clock timeout passes.
local function wait_for(pattern, from, timeout_ms)
	local deadline = now_ms() + timeout_ms

	repeat
		local line = find_log(pattern, from)

		if line then
			return line
		end

		frames(1)
	until now_ms() > deadline

	return find_log(pattern, from)
end

local function has(line, text)
	return line ~= nil and line:find(text, 1, true) ~= nil
end

local function command(...)
	dmf.commands.dtds(...)
end

local function chat_since(index, text)
	for i = index + 1, #chat_lines do
		if has(chat_lines[i], text) then
			return true
		end
	end

	return false
end

local function rumble_sounds()
	local count = 0

	for event_name, n in pairs(ui_sounds) do
		if event_name:find(RUMBLE_MARKER, 1, true) then
			count = count + n
		end
	end

	return count
end

-- 0. Test waveforms: only channels 3 and 4 carry signal, on the sides each pattern names, in
-- 16-bit range, without a click at either end.
local function peak_between(samples, slot, from_s, to_s)
	local peak = 0

	for i = math.floor(from_s * HapticWave.RATE), math.floor(to_s * HapticWave.RATE) - 1 do
		peak = math.max(peak, math.abs(samples[i * HapticWave.CHANNELS + slot]))
	end

	return peak
end

for _, pattern in ipairs(HapticWave.PATTERNS) do
	local samples = {}
	local frames = HapticWave.render(pattern, samples)
	local speaker, out_of_range, peak = 0, 0, { 0, 0 }

	for i = 0, frames - 1 do
		local base = i * HapticWave.CHANNELS

		if samples[base] ~= 0 or samples[base + 1] ~= 0 then
			speaker = speaker + 1
		end

		for side, slot in ipairs({ HapticWave.LEFT_SLOT, HapticWave.RIGHT_SLOT }) do
			local value = samples[base + slot]

			if value ~= math.floor(value) or math.abs(value) > 32767 then
				out_of_range = out_of_range + 1
			end

			peak[side] = math.max(peak[side], math.abs(value))
		end
	end

	local last = (frames - 1) * HapticWave.CHANNELS
	local edge = math.max(math.abs(samples[HapticWave.LEFT_SLOT]), math.abs(samples[HapticWave.RIGHT_SLOT]),
		math.abs(samples[last + HapticWave.LEFT_SLOT]), math.abs(samples[last + HapticWave.RIGHT_SLOT]))
	local sides = (pattern.left ~= nil) == (peak[1] > 0) and (pattern.right ~= nil) == (peak[2] > 0)

	check(frames == HapticWave.frames(pattern) and frames == math.floor(pattern.seconds * 48000 + 0.5) and speaker == 0
		and out_of_range == 0 and sides and edge < 1000,
		string.format("waveform %s: %d frames, speaker silent, peaks L=%d R=%d, edge %d", pattern.name, frames, peak[1], peak[2], edge))

	if pattern.name == "ladder_150hz" then
		local steps, near = {}, true

		for i, target in ipairs({ 0.125, 0.25, 0.5, 1.0 }) do
			local from_s = (i - 1) * 0.675

			steps[i] = peak_between(samples, HapticWave.RIGHT_SLOT, from_s, from_s + 0.3)
			near = near and math.abs(steps[i] / (target * 32767) - 1) < 0.01
		end

		check(near, string.format("waveform ladder_150hz: 12.5/25/50/100%% in turn (%d, %d, %d, %d)", steps[1], steps[2],
			steps[3], steps[4]))
	end
end

-- 0b. Device matching from made-up caps: USB IDs decide when present, the name only without them.
local function fake_caps(name, vendor, product)
	local caps = ffi.new("DTDS_WAVEOUTCAPS2W")

	for i = 1, #name do
		caps.szPname[i - 1] = name:byte(i)
	end

	if vendor then
		caps.ManufacturerGuid.Data1, caps.ManufacturerGuid.Data2, caps.ManufacturerGuid.Data3 = 0x4E1CECD2 + vendor, 0x1679, 0x463B
		caps.ProductGuid.Data1, caps.ProductGuid.Data2, caps.ProductGuid.Data3 = 0xABCC5A5E + product, 0xC263, 0x463B
	end

	return caps
end

check(WaveOut.match(fake_caps("Speakers (DualSense Wireless Controller)", 0x054C, 0x0CE6)) == "usb_id"
	and WaveOut.match(fake_caps("Speakers (DualSense Edge Wireless Controller)", 0x054C, 0x0DF2)) == "usb_id",
	"wave_out: DualSense and Edge matched by USB IDs")
check(WaveOut.match(fake_caps("Speakers (Wireless Controller)", 0x054C, 0x09CC)) == nil, "wave_out: a DualShock 4 is not taken for the pad")
check(WaveOut.match(fake_caps("Speakers (DualSense Wireless Controller)")) == "name"
	and WaveOut.match(fake_caps("Speakers (Some Audio)")) == nil, "wave_out: without USB IDs the name decides")

-- 0c. A close that fails keeps everything the driver might touch: made-up handle, prepared buffer.
local fake_header = ffi.new("DTDS_WAVEHDR")

fake_header.dwFlags = 0x2 -- WHDR_PREPARED, so unprepare has to ask the (made-up) device

local fake_stream = { handle = ffi.cast("void *", 0x1234), queue = { { header = fake_header, frames = 0 } }, time = ffi.new("DTDS_MMTIME") }
local fake_leaks = {}
local stuck_count, fake_close = WaveOut.close(fake_stream, fake_leaks)
local fake_entry = fake_leaks[1]

check(stuck_count == 1 and fake_close == "MMSYSERR_INVALHANDLE(5)" and fake_stream.handle == nil and #fake_leaks == 1
	and fake_entry.items[1].header == fake_header and fake_entry.winmm ~= nil and fake_entry.handle ~= nil,
	"wave_out: failed close keeps handle, buffer and winmm in the leak table " .. tostring(fake_close))
check(WaveOut.play(fake_stream, WaveOut.buffer(1), 1, "after close") == nil and WaveOut.position(fake_stream) == nil,
	"wave_out: a closed stream refuses play and position")

-- 0d. The pad's audio output on its own: found by USB IDs, set up for 4 channels, a silent buffer
-- plays and comes back with the GC running, and close in mid-buffer leaks nothing.
local haptics_device = WaveOut.find()

check(haptics_device ~= nil, "wave_out: the pad's audio output is present (USB pad, speaker enabled in Windows)")

if haptics_device then
	local format = WaveOut.endpoint_format(haptics_device.index)

	check(haptics_device.by == "usb_id" and haptics_device.vendor == 0x054C, "wave_out: pad audio output found by USB IDs")
	check(format ~= nil and WaveOut.format_problem(format) == nil, "wave_out: endpoint carries channels 3 and 4")

	local effects_state, effects_error = WaveOut.effects(haptics_device.index)

	check(effects_state == "on" or effects_state == "off" or effects_state == "none",
		"wave_out: Windows' audio enhancements on the pad output read (" .. tostring(effects_state or effects_error) .. ")")
	check(WaveOut.format_problem({ channels = 2 }) == "channels=2" and WaveOut.format_problem({ channels = 4, speakers = 3 }) == "speakers=0x3",
		"wave_out: a stereo endpoint or speaker setup is refused")

	local stream, open_error = WaveOut.open(haptics_device.index)

	check(stream ~= nil, "wave_out: 4-channel open " .. tostring(open_error or "ok"))

	if stream then
		local frames = HapticWave.RATE / 10
		local item = WaveOut.play(stream, WaveOut.buffer(frames), frames, "silence")
		local finished
		local deadline = now_ms() + 1000

		-- Only the queue holds the buffer and its header: full collections must not free them.
		collectgarbage("collect")
		collectgarbage("collect")

		while not finished and now_ms() < deadline do
			finished = WaveOut.poll(stream)[1]
		end

		check(item ~= nil and finished == item and item.start_ms ~= nil and item.done_ms ~= nil,
			string.format("wave_out: silent 100 ms buffer played and handed back (start %s ms, done %s ms)",
				tostring(item and item.start_ms), tostring(item and item.done_ms)))

		-- Windows' volumes on the pad output, read as the probe reads them in the game: this
		-- process has a session there now, and an endpoint that does not exist fails cleanly.
		local function fraction(value)
			return type(value) == "number" and value >= 0 and value <= 1
		end

		local levels, levels_error = AudioSession.levels(assert(WaveOut.endpoint_id(haptics_device.index)))

		check(levels ~= nil and fraction(levels.endpoint) and fraction(levels.own) and #levels.sessions >= 1 and levels.others >= 0,
			string.format("audio_session: volumes on the pad output (endpoint %s, app %s, own sessions %s, others %s) %s",
				tostring(levels and levels.endpoint), tostring(levels and levels.own), tostring(levels and #levels.sessions),
				tostring(levels and levels.others), tostring(levels_error or "ok")))

		local missing, missing_error = AudioSession.levels(wide_ascii(UNKNOWN_ENDPOINT))

		check(missing == nil and tostring(missing_error):find("^device 0x") ~= nil,
			"audio_session: an unknown endpoint fails cleanly (" .. tostring(missing_error) .. ")")

		local ducking = AudioSession.ducking()
		local choices = { default = true, mute_others = true, reduce_80 = true, reduce_50 = true, none = true }

		check(choices[ducking or ""] == true, "audio_session: Windows' ducking choice read (" .. tostring(ducking) .. ")")

		WaveOut.play(stream, WaveOut.buffer(frames * 5), frames * 5, "reset")
		collectgarbage("collect")

		local leaks = {}
		local leaked, close_result = WaveOut.close(stream, leaks)

		check(leaked == 0 and close_result == "ok" and stream.handle == nil and #leaks == 0, "wave_out: close in mid-buffer leaks nothing")
		check(WaveOut.close(stream, {}) == 0, "wave_out: a second close does nothing")
	end
end

-- 0e. The raw stream on the pad's output: opens shared and raw, a silent 100 ms item plays and
-- finishes, an item longer than the 1 s buffer is written in parts while polled, close in
-- mid-item releases everything, and an endpoint that does not exist fails cleanly.
if haptics_device then
	local stream, open_error, open_ms = Wasapi.open(assert(WaveOut.endpoint_id(haptics_device.index)), true)
	local buffer_ms = stream and Wasapi.buffer_ms(stream) or 0

	check(stream ~= nil and stream.raw and buffer_ms >= 900, string.format("wasapi: raw shared open (%s, %.1f ms, buffer %.0f ms)",
		tostring(open_error or "ok"), open_ms or -1, buffer_ms))

	if stream then
		local frames = HapticWave.RATE / 10
		local item = Wasapi.play(stream, Wasapi.buffer(frames), frames, "silence")
		local finished
		local deadline = now_ms() + 1000

		-- The engine copies frames at write time; a full collection must not matter.
		collectgarbage("collect")

		while not finished and now_ms() < deadline do
			finished = Wasapi.poll(stream)[1]
		end

		check(item ~= nil and finished == item and item.start_ms ~= nil and item.done_ms ~= nil,
			string.format("wasapi: silent 100 ms item played and finished (start %s ms, done %s ms)",
				tostring(item and item.start_ms), tostring(item and item.done_ms)))

		local long_frames = HapticWave.RATE * 3 / 2
		local long_item = Wasapi.play(stream, Wasapi.buffer(long_frames), long_frames, "long")
		local written_at_once = long_item and long_item.offset or 0

		finished = nil
		deadline = now_ms() + 3000

		while not finished and now_ms() < deadline do
			finished = Wasapi.poll(stream)[1]
		end

		check(long_item ~= nil and written_at_once < long_frames and finished == long_item and stream.underruns == 0,
			string.format("wasapi: a 1.5 s item is written in parts (%d of %d frames at once, underruns %d)", written_at_once,
				long_frames, stream.underruns))

		local position = Wasapi.position(stream)

		check(position ~= nil and position >= frames + long_frames, "wasapi: position counts the frames taken (" .. tostring(position) .. ")")

		Wasapi.play(stream, Wasapi.buffer(frames * 5), frames * 5, "cut")

		local leaked, close_result = Wasapi.close(stream)

		check(leaked == 0 and close_result == "ok" and stream.closed and #stream.held == 0,
			"wasapi: close in mid-item releases everything (" .. tostring(close_result) .. ")")
		check(Wasapi.close(stream) == 0 and Wasapi.play(stream, Wasapi.buffer(1), 1, "after close") == nil
			and Wasapi.position(stream) == nil, "wasapi: a closed stream refuses play and position, a second close does nothing")
	end

	local missing, missing_error = Wasapi.open(wide_ascii(UNKNOWN_ENDPOINT), true)

	check(missing == nil and tostring(missing_error):find("^device 0x80070490") ~= nil,
		"wasapi: an unknown endpoint fails cleanly (" .. tostring(missing_error) .. ")")
end

-- 0f. The game's main thread may already run COM, in either model. The raw stream has to work in
-- both and leave the thread as it found it: under MTA it neither initializes nor uninitializes,
-- under STA its own init and uninit pair up. Every open and close above must have paired too, or
-- the first init here would not say S_OK.
if haptics_device then
	local ole32 = ffi.load("ole32")
	local S_OK, S_FALSE, MTA, STA = 0, 1, 0, 2
	local endpoint_id = assert(WaveOut.endpoint_id(haptics_device.index))

	local function round_trip(label)
		local stream, open_error = Wasapi.open(endpoint_id, true)
		local frames = HapticWave.RATE / 20
		local item = stream and Wasapi.play(stream, Wasapi.buffer(frames), frames, label)
		local finished
		local deadline = now_ms() + 1000

		while item and not finished and now_ms() < deadline do
			finished = Wasapi.poll(stream)[1]
		end

		local owns_com = stream and stream.com_init

		if stream then
			Wasapi.close(stream)
		end

		return item ~= nil and finished == item, owns_com, open_error
	end

	for _, case in ipairs({ { name = "MTA", model = MTA, owns = false }, { name = "STA", model = STA, owns = true } }) do
		local before = ole32.DTDS_WASAPI_CoInitializeEx(nil, case.model)
		local played, owns_com, open_error = round_trip("com " .. case.name)
		-- Still in the same model after close: another init in it says S_FALSE.
		local after = ole32.DTDS_WASAPI_CoInitializeEx(nil, case.model)

		ole32.DTDS_WASAPI_CoUninitialize()
		ole32.DTDS_WASAPI_CoUninitialize()

		check(before == S_OK and played and owns_com == case.owns and after == S_FALSE, string.format(
			"wasapi: plays with the thread already in %s and leaves it there (init %d, owns %s, after %d, %s)", case.name,
			before, tostring(owns_com), after, tostring(open_error or "ok")))
	end

	local free = ole32.DTDS_WASAPI_CoInitializeEx(nil, MTA)

	if free >= 0 then
		ole32.DTDS_WASAPI_CoUninitialize()
	end

	check(free == S_OK, "wasapi: the thread has no COM left over afterwards (" .. free .. ")")
end

-- 1. Load through the .mod file.
local mod_file = assert(loadfile(MOD_ROOT .. "dtds_probe/dtds_probe.mod"))()

mod_file.run()
mod = dmf.get_mod("dtds_probe")

check(mod ~= nil and dmf.commands.dtds ~= nil, "load: new_mod registered dtds_probe and /dtds")
check(#dmf_errors == 0, "load: no DMF errors")

-- 2. Startup checks.
local m = mark()

mod.on_all_mods_loaded()

check(find_log("^DTDS|G0%-6|mods_lua=table ffi=table debug=table", m) ~= nil, "G0-6: Mods.lua exposes ffi and debug")
check(find_log("^DTDS|ENV|jit=LuaJIT", m) ~= nil, "ENV: LuaJIT version logged")
check(find_log("^DTDS|ENV|wave_out_module=ok  wasapi_module=ok  haptic_wave_module=ok audio_session_module=ok", m) ~= nil,
	"ENV: haptics modules loaded over the test's own FFI declarations")
check(find_log("^DTDS|G0%-1|PS5Pad1 type=table active=true", m) ~= nil, "G0-1: PS5Pad1 described")
check(find_log("^DTDS|G0%-3|PS5Pad1.set_trigger_effect=function", m) ~= nil, "G0-3: set_trigger_effect found")
check(find_log("^DTDS|PADS|Pad1 type=table", m) ~= nil, "PADS: Pad1 described")
check(find_log("^DTDS|G0%-7|open ok", m) ~= nil, "G0-7: USB DualSense opened on path C")
check(find_log("^DTDS|G0%-11|sound guard installed", m) ~= nil, "G0-11: sound guard installed")
check(find_log("^DTDS|G0%-14|scan reason=load number=1 wrapped_now=20 ", m) ~= nil, "G0-14: load scan wrapped 20 methods")

-- 3. The first frames run the capture sweep.
m = mark()

local engine_before = #engine_calls

frames(3)

local sweep_line = find_log("^DTDS|G0%-12|sweep templates=", m)

check(find_log("^DTDS|G0%-12|capture method=upvalue", m) ~= nil, "G0-12: capture installed through the upvalue")
check(sweep_line ~= nil and sweep_line:find("mismatches=0 errors=0", 1, true) ~= nil, "G0-12: sweep has no mismatches or errors")
check(#engine_calls == engine_before, "G0-12: the sweep sent nothing to the engine pad")
check(rumble_sounds() == 0, "G0-12: rumble sounds of the sweep were intercepted")

local HapticTrigger = require("scripts/managers/input/haptic_trigger")
local templates = require("scripts/settings/equipment/haptic_trigger_templates")
local trigger = HapticTrigger:new("right")

trigger:enable_haptics()
trigger:set_haptic_trigger_template(templates.melee.chainsword)

check(#engine_calls > engine_before, "G0-12: after release the game's own calls pass through again")

-- 4. Path C writes, verified by the pad's own status report.
m = mark()
command("c_r2")

local verify_line = wait_for("^DTDS|G0%-8|verify ", m, 3000)

check(find_log("^DTDS|G0%-8|path=C write complete ok=true", m) ~= nil, "G0-8: c_r2 write completed")
check(has(verify_line, "verify PASS") and has(verify_line, "R2 effect=feedback stop=3"), "G0-8: c_r2 read-back PASS at stop 3")
print("     " .. tostring(verify_line))

m = mark()
command("c_off")
verify_line = wait_for("^DTDS|G0%-8|verify ", m, 3000)
check(has(verify_line, "verify PASS") and has(verify_line, "R2 effect=none"), "G0-8: c_off read-back PASS")
print("     " .. tostring(verify_line))

-- 5. Path A goes to the fake engine pad.
m = mark()
engine_before = #engine_calls
command("a_r2")
verify_line = wait_for("^DTDS|G0%-4|verify ", m, 3000)

local a_call = engine_calls[engine_before + 1]

check(a_call ~= nil and a_call.index == 1 and a_call.mask == 2 and a_call.mode == 1 and a_call.params[1] == 3 and a_call.params[2] == 4,
	"G0-4: a_r2 calls PS5Pad1.set_trigger_effect(1, 2, 1, {3, 4})")
check(has(verify_line, "verify FAIL "), "G0-4: read-back FAIL on the fake engine pad (expected)")

m = mark()
command("a_off")
verify_line = wait_for("^DTDS|G0%-5|verify ", m, 3000)

local off_call = engine_calls[engine_before + 2]

check(off_call ~= nil and off_call.mode == 0 and off_call.params == nil, "G0-5: a_off sends mode 0 without params")
check(has(verify_line, "verify PASS"), "G0-5: pad reports no effect after a_off")

-- 6. Hold on path C for 10 s.
m = mark()
command("hold", "c")

local hold_line = wait_for("^DTDS|G0%-9|hold end path=c", m, 13000)

verify_line = wait_for("^DTDS|G0%-9|verify ", m, 3000)
check(has(hold_line, "result=KEPT"), "G0-9: effect kept for 10 s with nothing else writing")
check(has(verify_line, "verify PASS") and has(verify_line, "R2 effect=none"), "G0-9: hold ends with Off, read-back PASS")
print("     " .. tostring(hold_line))

-- 7. Stub events reach the game's sound path outside the sweep; playing id 0 means not played.
m = mark()

local chat_mark = #chat_lines

command("stub")
check(ui_sounds[STUB_RIGHT] == 1 and ui_sounds[STUB_LEFT] == 1, "G0-11: stub events reach UIManager.play_2d_sound")
check(find_log("^DTDS|G0%-11|play .-stub_right ok=true result=0 played=false", m) ~= nil, "G0-11: playing id 0 logged as not played")
check(has(chat_lines[chat_mark + 1], "재생되지 않았습니다"), "G0-11: chat says the events did not play")

-- 7b. Demo: real template effects on path C, stopped after the first one.
m = mark()
command("demo")

local demo_line = wait_for("^DTDS|DEMO|verify ", m, 3000)

check(find_log("^DTDS|STEPS|DEMO start steps=%d+", m) ~= nil, "demo: steps started")
check(find_log("^DTDS|DEMO|skip ", m) == nil, "demo: every demo entry encodes")
check(find_log("^DTDS|DEMO|1/%d+ ranged%.assault R2 저항 weapon%(", m) ~= nil, "demo: first effect is the assault R2 weapon effect")
check(has(demo_line, "verify PASS") and has(demo_line, "R2 effect=weapon"), "demo: pad reports the weapon effect")
print("     " .. tostring(demo_line))

chat_mark = #chat_lines
command("hold", "c")
check(has(chat_lines[chat_mark + 1], "다른 시험이 진행 중"), "demo: hold refused while the demo runs")

m = mark()
command("stop")

local stop_line = wait_for("^DTDS|DEMO|verify ", m, 3000)

check(find_log("^DTDS|STEPS|DEMO end reason=stop", m) ~= nil, "demo: stop ends the run")
check(has(stop_line, "verify PASS") and has(stop_line, "R2 effect=none") and has(stop_line, "L2 effect=none"),
	"demo: both triggers off after stop")

-- 7c. Path A2 on the fake PC engine functions: the index reading lands on L2, the mask reading on R2.
engine_handle = open_usb_pad()
check(engine_handle ~= nil, "A2: the fake engine has its own handle to the pad")

m = mark()
command("a2")

local a2_result = wait_for("^DTDS|G0%-4|A2 result ", m, 10000)
local cleanup_line = wait_for("^DTDS|CLEANUP|verify ", m, 3000)
local index_verify = find_log("^DTDS|G0%-4|verify ", m)

check(find_log("^DTDS|G0%-4|A2 set_trigger_effect_off arity=1 types=number ", m) ~= nil, "A2: off signature read from argument errors")
check(find_log("^DTDS|G0%-4|A2 set_trigger_effect_feedback arity=3 types=number,number,number ", m) ~= nil,
	"A2: feedback signature read")
check(find_log("^DTDS|G0%-4|A2 set_trigger_effect_slope_feedback arity=5 ", m) ~= nil, "A2: slope_feedback signature read")
check(has(index_verify, "verify FAIL") and has(index_verify, "L2 effect=feedback"), "A2: index reading lands on L2 and fails on R2")
check(has(a2_result, "found=true reading=mask args=2,3,4"), "A2: mask reading confirmed on R2")
check(has(cleanup_line, "verify PASS") and has(cleanup_line, "R2 effect=none") and has(cleanup_line, "L2 effect=none"),
	"A2: both triggers off at the end")
print("     " .. tostring(a2_result))

Hid.close(engine_handle, nil, {})
engine_handle = nil

-- 7d. Haptics through the pad's audio output: the first pattern (left grip, 0.6 s) plays and comes
-- back, other tests are refused meanwhile, and stop closes the device.
if haptics_device then
	m = mark()
	chat_mark = #chat_lines
	command("haptics")

	local haptics_done = wait_for("^DTDS|G0%-15|done 1/6 ", m, 5000)

	check(find_log("^DTDS|G0%-15|device index=%d+ by=usb_id model=DualSense outputs=%d+ is_default=", m) ~= nil,
		"G0-15: pad audio output found by USB IDs")
	check(find_log("^DTDS|G0%-15|endpoint channels=4 rate=48000 bits=16 speakers=", m) ~= nil, "G0-15: endpoint format logged")
	check(find_log("^DTDS|G0%-15|endpoint channels=4 rate=48000 bits=16 speakers=[^ ]+ effects=%a+$", m) ~= nil,
		"G0-15: Windows' audio enhancements on the endpoint logged")
	check(find_log("^DTDS|G0%-15|open ok backend=raw ms=[%d.]+ buffer_ms=%d+$", m) ~= nil, "G0-15: raw stream opened")
	check(has(chat_lines[chat_mark + 1], "진동 1/6 곧: 왼쪽 손잡이만"), "G0-15: first pattern announced in chat")
	check(find_log("^DTDS|G0%-15|play 1/6 left_80hz frames=28800 render_ms=", m) ~= nil, "G0-15: first pattern written")

	local levels_line = find_log("^DTDS|G0%-15|levels at=playing endpoint=%d%.%d%d endpoint_mute=%a+ app=%d%.%d%d app_mute=%a+ "
		.. "app_sessions=[^ ]+ others=%d+ others_active=%d+ ducking=[%w_]+ ms=", m)

	check(levels_line ~= nil, "G0-15: Windows' volumes on the stream logged while the first pattern plays")
	print("     " .. tostring(levels_line))
	check(haptics_done ~= nil and not has(haptics_done, "start_ms=-") and has(haptics_done, "length_ms=600"),
		"G0-15: first pattern played and handed back")
	print("     " .. tostring(haptics_done))

	chat_mark = #chat_lines
	command("hold", "c")
	check(has(chat_lines[chat_mark + 1], "다른 시험이 진행 중"), "G0-15: hold refused while haptics run")

	m = mark()
	command("stop")
	check(find_log("^DTDS|STEPS|HAPTICS end reason=stop after=2/12", m) ~= nil, "G0-15: stop ends the run after the first pattern")
	check(find_log("^DTDS|G0%-15|close reason=stop result=ok leaked=0 played=1/6 ms=[%d.]+ backend=raw underruns=0$", m) ~= nil,
		"G0-15: raw stream closed on stop, never starved")

	-- The comparison run through winmm: same first pattern, and the enhancements note when they
	-- are on.
	local endpoint_line = find_log("^DTDS|G0%-15|endpoint channels=", 1)

	m = mark()
	chat_mark = #chat_lines
	command("haptics", "winmm")

	local winmm_done = wait_for("^DTDS|G0%-15|done 1/6 ", m, 5000)

	check(find_log("^DTDS|G0%-15|open ok backend=winmm ms=[%d.]+ why=asked$", m) ~= nil
		and has(chat_lines[chat_mark + 1], "비교용: 예전 출력(winmm)"), "G0-15: haptics winmm opens winmm for comparison")
	check(not has(endpoint_line, "effects=on") or chat_since(chat_mark, "오디오 향상이 켜져"),
		"G0-15: winmm warns when Windows' audio enhancements are on")
	check(winmm_done ~= nil and has(winmm_done, "length_ms=600"), "G0-15: winmm plays the first pattern")
	command("stop")
	check(find_log("^DTDS|G0%-15|close reason=stop result=ok leaked=0 played=1/6 ms=[%d.]+ backend=winmm underruns=%-$", m) ~= nil,
		"G0-15: winmm output closed on stop")

	m = mark()
	chat_mark = #chat_lines
	command("haptics", "loud")
	check(has(chat_lines[chat_mark + 1], "사용법: /dtds haptics") and find_log("^DTDS|G0%-15|", m) == nil,
		"G0-15: an unknown haptics option is refused before anything opens")
end

-- 8. Coverage counts per class, and a class defined after its parent was wrapped.
local hitscan = ActionShootHitScan:new()

for _ = 1, 3 do
	hitscan:_shoot()
end

class("ActionShootLate", "ActionShoot")

local late = CLASSES.ActionShootLate:new()

m = mark()
mod.on_game_state_changed("enter", "StateGameplay")
check(find_log("^DTDS|G0%-14|new class after load: ActionShootLate", m) ~= nil, "G0-14: class defined after load found")
check(find_log("^DTDS|G0%-14|inherited hook ActionShootLate._shoot %-> ActionShoot._shoot", m) ~= nil, "G0-14: inherited wrapper not wrapped twice")

late:_shoot()

m = mark()
command("cov")
check(find_log("^DTDS|G0%-14|count ActionShootHitScan._shoot=3", m) ~= nil, "G0-14: subclass calls counted under the subclass")
check(find_log("^DTDS|G0%-14|count ActionShoot._shoot=1", m) ~= nil, "G0-14: late subclass call counted once, under its parent")
check(find_log("^DTDS|G0%-14|ActionShoot descendants=3 wrapped=8 inherited=4 calls=4 zero=6", m) ~= nil, "G0-14: report line totals")

-- 9. Re-check, summary, unknown command, path A unavailable.
m = mark()
command("env")
seconds(0.2)
check(find_log("^DTDS|G0%-13|close final_off=sent leaked=0", m) ~= nil, "env: the open pad is closed with Off before reopening")
check(find_log("^DTDS|G0%-7|open ok", m) ~= nil, "env: pad reopened")

m = mark()
command("done")
check(find_log("^DTDS|G0%-13|frames=%d+ update_avg_ms=", m) ~= nil, "G0-13: frame cost logged")
check(find_log("^DTDS|SUMMARY|wrote_c=true wrote_a=true wrote_a2=true haptics_played=" .. (haptics_device and 2 or 0)
	.. " leaked_io=0 update_errors=0", m) ~= nil, "SUMMARY: clean run")
check(find_log("^DTDS|G0%-1|PS5Pad1 type=table active=true", m) ~= nil, "done: pads described again")

local chat_before = #chat_lines

command("bogus")
check(#chat_lines == chat_before + 1, "unknown command answers once in chat")

local saved_pad = PS5Pad1

PS5Pad1 = nil
m = mark()
command("a_r2")
check(find_log("^DTDS|G0%-4|path=A skipped: PS5Pad1=nil", m) ~= nil, "path A reports a missing PS5Pad1")
command("a2")
check(find_log("^DTDS|G0%-4|A2 skipped: PS5Pad1=nil", m) ~= nil, "path A2 reports a missing PS5Pad1")

-- Runs 2b and 2c (Steam Input on): the engine does not see the pad, so a2 refuses before it
-- writes anything and says why.
PS5Pad1 = quiet_pad(false)
PS5Pad1.active = function ()
	return false
end
m = mark()

local chat_mark = #chat_lines

command("a2")
check(find_log("^DTDS|G0%-4|A2 skipped: engine pad inactive %(PS5Pad1 active=false%)", m) ~= nil
	and find_log("^DTDS|G0%-4|A2 set_trigger", m) == nil and chat_since(chat_mark, "Steam Input을 끈 상태에서"),
	"A2: an engine pad the engine does not see is refused with the cause")

-- Run 2 on the real PC engine: all five functions return quietly even with no arguments. A2
-- then guesses the all-number shapes and lets the pad decide.
PS5Pad1 = quiet_pad(false)
m = mark()
chat_mark = #chat_lines

command("a2")

local quiet_result = wait_for("^DTDS|G0%-4|A2 result ", m, 10000)

check(find_log("^DTDS|G0%-4|A2 blind: feedback returns without arguments, trying 3 all%-number candidates", m) ~= nil
	and has(quiet_result, "found=false") and has(quiet_result, "blind=true") and chat_since(chat_mark, "숫자 인자 후보로도"),
	"A2: quiet functions get all-number guesses, and none of them works")
check(find_log("^DTDS|G0%-5|A2 off reading=index%+mask args=1,2 ok=true", m) ~= nil, "A2: a quiet off gets the whole selector")
check(has(wait_for("^DTDS|CLEANUP|verify ", m, 3000), "verify PASS"), "A2: triggers off after the guesses")

engine_handle = open_usb_pad()
PS5Pad1 = quiet_pad(true)
m = mark()
chat_mark = #chat_lines
command("a2")

local guessed = wait_for("^DTDS|G0%-4|A2 result ", m, 10000)

check(has(guessed, "found=true reading=mask args=2,3,4") and has(guessed, "blind=true") and chat_since(chat_mark, "추측한 형태"),
	"A2: a quiet function that works is found by guessing")
check(has(wait_for("^DTDS|CLEANUP|verify ", m, 3000), "verify PASS"), "A2: triggers off after a guessed hit")
print("     " .. tostring(guessed))

Hid.close(engine_handle, nil, {})
engine_handle = nil
PS5Pad1 = saved_pad

-- 9b. A pad hidden from SetupAPI, as Steam Input does inside the game (2026-12-10). The probe lists
-- the HID interfaces through cfgmgr32 as well, and when the pad is missing there too it tells
-- "hidden" from "absent" by the pad's audio device.
local probe_hid, probe_wave_out = probe_modules.hid, probe_modules.wave_out
local real_enumerate, real_cfgmgr, real_find = probe_hid.enumerate, probe_hid.enumerate_cfgmgr, probe_wave_out.find

check(Hid.missing_reason(nil, true) == "hidden" and Hid.missing_reason({ { bluetooth = true } }, false) == "bluetooth"
	and Hid.missing_reason({}, false) == "absent", "missing_reason: hidden, bluetooth and absent")

local setup_devices, setup_total = Hid.enumerate()
local cfgmgr_devices, cfgmgr_total = Hid.enumerate_cfgmgr()

check(cfgmgr_devices ~= nil and #cfgmgr_devices == #setup_devices and cfgmgr_total == setup_total,
	string.format("cfgmgr: lists what SetupAPI lists (%s and %s interfaces)", tostring(cfgmgr_total), tostring(setup_total)))

local function without_usb(devices, total, elapsed)
	local kept = {}

	for _, device in ipairs(devices) do
		if device.bluetooth then
			kept[#kept + 1] = device
		end
	end

	return kept, total - (#devices - #kept), elapsed
end

probe_hid.enumerate = function ()
	return without_usb(real_enumerate())
end
m = mark()
chat_mark = #chat_lines
command("env")
check(find_log("^DTDS|G0%-7|cfgmgr enumerate hid_interfaces=%d+ dualsense=1 ", m) ~= nil
	and find_log("^DTDS|G0%-7|open ok .* found_by=cfgmgr$", m) ~= nil and chat_since(chat_mark, "한 단계 아래 목록에서"),
	"hidden from SetupAPI: cfgmgr32 lists the pad and path C opens it")

m = mark()
command("c_r2")
check(has(wait_for("^DTDS|G0%-8|verify ", m, 3000), "verify PASS"), "hidden from SetupAPI: c_r2 read-back PASS")
m = mark()
command("c_off")
check(has(wait_for("^DTDS|G0%-8|verify ", m, 3000), "verify PASS"), "hidden from SetupAPI: c_off read-back PASS")

-- Inside the game the hidden pad opened but its caps could not be read (2026-12-10). A DualSense
-- then opens with its known report lengths and path C still verifies; a model without known
-- lengths stays closed and is reported as hidden.
local real_read_caps = probe_hid.read_caps

probe_hid.read_caps = function ()
	return nil, "preparsed error 1"
end
m = mark()
chat_mark = #chat_lines
command("env")
check(find_log("^DTDS|G0%-7|open ok .* input=64 output=48 feature=64 caps=assumed%(preparsed error 1%) found_by=cfgmgr$", m) ~= nil
	and chat_since(chat_mark, "한 단계 아래 목록에서"), "caps unreadable: the DualSense opens with its known report lengths")

m = mark()
command("c_r2")
check(has(wait_for("^DTDS|G0%-8|verify ", m, 3000), "verify PASS"), "caps unreadable: c_r2 read-back PASS")
m = mark()
command("c_off")
check(has(wait_for("^DTDS|G0%-8|verify ", m, 3000), "verify PASS"), "caps unreadable: c_off read-back PASS")

probe_hid.enumerate_cfgmgr = function ()
	local devices, total, elapsed = real_cfgmgr()
	local edges = {}

	for _, device in ipairs(devices) do
		local copy = {}

		for key, value in pairs(device) do
			copy[key] = value
		end

		copy.product, copy.model = 0x0DF2, "DualSense Edge"
		edges[#edges + 1] = copy
	end

	return edges, total, elapsed
end
m = mark()
chat_mark = #chat_lines
command("env")
check(find_log("^DTDS|G0%-7|open failed reason=caps error=preparsed error 1 open_ms=.* found_by=cfgmgr$", m) ~= nil
	and chat_since(chat_mark, "게임 안에서는 숨겨져"), "caps unreadable, lengths unknown: not opened and reported as hidden")

probe_hid.read_caps, probe_hid.enumerate_cfgmgr = real_read_caps, real_cfgmgr

probe_hid.enumerate_cfgmgr = function ()
	return without_usb(real_cfgmgr())
end
m = mark()
chat_mark = #chat_lines
command("env")

if haptics_device then
	check(find_log("^DTDS|G0%-7|no usb pad: reason=hidden audio=usb_id ", m) ~= nil and chat_since(chat_mark, "게임 안에서는 숨겨져"),
		"hidden everywhere: the pad's audio device points at Steam Input")

	m = mark()
	chat_mark = #chat_lines
	command("c_r2")
	check(find_log("^DTDS|G0%-8|path=C skipped: pad not open missing=hidden", m) ~= nil
		and chat_since(chat_mark, "숨겨져 있습니다(Steam Input 등)"), "hidden everywhere: path C commands repeat the cause")

	m = mark()
	chat_mark = #chat_lines
	command("a2")
	check(find_log("^DTDS|G0%-4|A2 test skipped: candidates=%d+ reader=false", m) ~= nil
		and chat_since(chat_mark, "경로 A2: 시험하지 않았습니다. 패드가 게임 안에서 숨겨져"), "hidden everywhere: a2 repeats the cause")
end

probe_wave_out.find = function ()
	return nil
end
m = mark()
chat_mark = #chat_lines
command("env")
check(find_log("^DTDS|G0%-7|no usb pad: reason=absent audio=none ", m) ~= nil and chat_since(chat_mark, "USB DualSense를 찾지 못했습니다."),
	"no pad and no pad audio: reported as absent")

m = mark()
chat_mark = #chat_lines
command("c_r2")
check(find_log("^DTDS|G0%-8|path=C skipped: pad not open missing=absent", m) ~= nil
	and chat_since(chat_mark, "USB 연결과 로그를 확인하세요."), "absent: path C keeps the plain message")

probe_hid.enumerate, probe_hid.enumerate_cfgmgr, probe_wave_out.find = real_enumerate, real_cfgmgr, real_find
m = mark()
command("env")
check(find_log("^DTDS|G0%-7|open ok .* found_by=setupapi$", m) ~= nil, "restored: SetupAPI finds the pad again")

-- 10. Unload closes the pad with Off and stops the haptics output in mid-pattern.
m = mark()

if haptics_device then
	command("haptics")
	check(wait_for("^DTDS|G0%-15|play 1/6 ", m, 3000) ~= nil, "unload: haptics pattern playing")
end

dmf.unload(true)
check(find_log("^DTDS|G0%-13|close final_off=sent leaked=0", m) ~= nil, "unload: pad closed with Off, nothing leaked")

if haptics_device then
	check(find_log("^DTDS|G0%-15|close reason=UNLOAD result=ok leaked=0 played=0/6 ", m) ~= nil,
		"unload: haptics device closed in mid-pattern")
end
check(find_log("^DTDS|ERROR", 1) == nil, "no DTDS|ERROR lines")
check(#dmf_errors == 0, "no DMF errors")

-- 11. Reload in the same Lua state: the capture's shared record and the FFI declarations are reused.
mod_file.run()
mod = dmf.get_mod("dtds_probe")
m = mark()
mod.on_all_mods_loaded()
frames(3)
check(#dmf_errors == 0, "reload: no DMF errors")
check(find_log("^DTDS|G0%-7|open ok", m) ~= nil, "reload: pad opened again")
check(find_log("^DTDS|G0%-12|capture method=upvalue detail=reused from an earlier install", m) ~= nil, "reload: capture table reused")
check(find_log("^DTDS|ENV|wave_out_module=ok  wasapi_module=ok  haptic_wave_module=ok audio_session_module=ok", m) ~= nil,
	"reload: haptics FFI declarations reused")

-- 12. An update loop that keeps failing switches itself off and releases the trigger mid-hold.
local function read_pad_status()
	local pad = open_usb_pad()

	if not pad then
		return nil
	end

	local status, done

	Hid.request_status(pad, 2, function (s)
		status, done = s, true
	end)

	local deadline = now_ms() + 1000

	while not done and now_ms() < deadline do
		Hid.poll(pad)
	end

	Hid.close(pad, nil, {})

	return status
end

m = mark()
command("hold", "c")
check(wait_for("^DTDS|G0%-9|t=%d+ms effect present", m, 2000) ~= nil, "disable: hold running with the effect on")

local before_disable = read_pad_status()

check(before_disable ~= nil and before_disable.right_effect == 1, "disable: pad reports feedback before the failures")

for _ = 1, 5 do
	mod.update("not a number")
end

local settle_until = now_ms() + 50

while now_ms() < settle_until do
end

local after_disable = read_pad_status()

check(find_log("^DTDS|ERROR|probe update disabled after 5 errors", m) ~= nil, "disable: update switched off after 5 errors")
check(find_log("^DTDS|G0%-13|close final_off=sent leaked=0", m) ~= nil, "disable: pad closed with Off")
check(after_disable ~= nil and after_disable.right_effect == 0, "disable: pad reports no effect afterwards")
check(find_log("^DTDS|G0%-9|hold end", m) == nil, "disable: the hold was dropped, not finished")

command("haptics")
check(has(chat_lines[#chat_lines], "오류로 멈춰 있어") and find_log("^DTDS|G0%-15|", m) == nil,
	"disable: later commands are refused and open nothing")

m = mark()
dmf.unload(true)
check(find_log("^DTDS|ERROR", m) == nil, "unload after disable: no errors")
check(#dmf_errors == 0, "no DMF errors at the end")

print(string.format("%d log lines, %d chat lines", #log_lines, #chat_lines))
t.finish()
