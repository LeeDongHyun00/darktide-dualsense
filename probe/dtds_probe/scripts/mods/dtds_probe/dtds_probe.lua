-- DTDS stage 0 probe. Diagnostics only: it does not change game state, and it writes trigger
-- effects only when the tester types a command. Results go to the console log as lines that
-- start with "DTDS|"; short notes for the tester go to chat.
--
-- This file is over the usual 800-line ceiling on purpose: it is the command and timer glue of a
-- throwaway stage 0 tool. The parts with logic of their own live in probe/*.lua.
local mod = get_mod("dtds_probe")

local MODULE_DIR = "dtds_probe/scripts/mods/dtds_probe/probe/"
-- Modules the probe shares with the darktide_dualsense mod. The build copies them in from the
-- repository's shared/ folder.
local SHARED_DIR = "dtds_probe/scripts/mods/dtds_probe/shared/"
local LOG_PREFIX = "DTDS|"
local TEMPLATES_PATH = "scripts/settings/equipment/haptic_trigger_templates"
local OVERLAY_MODULE = "GameOverlayRenderer64.dll"
local STUB_EVENTS = {
	"wwise/events/weapon/play_ps5_rumble_dual_stub_right",
	"wwise/events/weapon/play_ps5_rumble_dual_stub_left",
}
local DEVICE_GETTERS = { "active", "connected", "name", "type", "controller_type" }

-- Read-back timing is in wall-clock ms. The effect-type nibble changes within one input report,
-- but the stop nibble follows the trigger motor, which needs about 150 ms to reach its position.
local VERIFY_FIRST_MS = 10
local VERIFY_RETRY_MS = 40
local VERIFY_WINDOW_MS = 1500
local STATUS_READS = 2
local HOLD_MS = 10000
local HOLD_POLL_MS = 100
local SOUND_GUARD_RETRY_S = 1
local MAX_UPDATE_ERRORS = 5
local MAX_LOGGED_ROWS = 40

local TEST_FEEDBACK = { 3, 4 } -- feedback at position 3, strength 4 (G0-8)
local EXPECT_FEEDBACK = { effect = 1, stop = 3 }
local EXPECT_OFF = { effect = 0 }
local EXPECT_ALL_OFF = { effect = 0, left = 0 }
local A2_SETTLE_MS = 300

-- /dtds demo: R2 effects of real templates at the game's default multiplier, 5 s each.
local DEMO_LEVEL = "strong"
local DEMO_STEP_MS = 5000
local DEMO_ENTRIES = {
	{ group = "ranged", name = "assault", kind = "resistance" },
	{ group = "ranged", name = "assault", kind = "vibration" },
	{ group = "ranged", name = "plasmagun", kind = "resistance" },
	{ group = "ranged", name = "crossbow", kind = "resistance" },
	{ group = "melee", name = "heavy", kind = "resistance" },
}
local KIND_TEXT = { resistance = "R2 저항", vibration = "R2 연사 진동" }
local BUSY_TEXT = "다른 시험이 진행 중입니다. 끝난 뒤 다시 하거나 /dtds stop"

-- /dtds haptics (G0-15): test waveforms on the actuators through the pad's USB audio device, as a
-- raw stream that skips Windows' audio enhancements (wasapi.lua); /dtds haptics winmm plays the
-- same patterns through winmm, which the enhancements process, to compare. Each pattern is
-- announced in chat, plays HAPTIC_ANNOUNCE_MS later, and is followed by HAPTIC_GAP_MS of quiet.
local HAPTIC_ANNOUNCE_MS = 1000
local HAPTIC_GAP_MS = 1500

local raw_print = rawget(_G, "__print") or print
local lua_lib = (rawget(_G, "Mods") and Mods.lua) or {}
local ffi = lua_lib.ffi
local debug_lib = lua_lib.debug

local function log(tag, fmt, ...)
	local ok, text = pcall(string.format, fmt, ...)

	raw_print(LOG_PREFIX .. tag .. "|" .. (ok and text or ("bad log format " .. tostring(fmt))))
end

local function say(text)
	log("CHAT", "%s", text)
	mod:echo("%s", text)
end

local function load_module(name, directory)
	local value = mod:io_dofile((directory or MODULE_DIR) .. name)

	if not value then
		log("LOAD", "module %s failed to load", name)

		return nil
	end

	return value
end

local function game_require(path)
	local ok, value = pcall(require, path)

	if ok then
		return value
	end

	log("LOAD", "require %s failed: %s", path, tostring(value))

	return nil
end

local function field(object, key)
	if object == nil then
		return nil
	end

	local ok, value = pcall(function ()
		return object[key]
	end)

	return ok and value or nil
end

local state = mod:persistent_table("probe_state")

state.leaked_io = state.leaked_io or {}

local effects = load_module("effects", SHARED_DIR)
local haptic_wave = load_module("haptic_wave")
local now_ms = function ()
	return 0
end
local clock_source = "none"
local hid, hid_error
local wave_out, wave_out_error
local wasapi, wasapi_error
local audio_session, audio_session_error

if ffi then
	local ok, value = pcall(load_module("clock", SHARED_DIR), ffi)

	if ok and value then
		now_ms = value
		clock_source = "qpc"
	end

	ok, value = pcall(load_module("hid", SHARED_DIR), ffi, now_ms)

	if ok then
		hid = value
	else
		hid_error = tostring(value)
	end

	ok, value = pcall(load_module("wave_out"), ffi, now_ms)

	if ok then
		wave_out = value
	else
		wave_out_error = tostring(value)
	end

	ok, value = pcall(load_module("wasapi"), ffi, now_ms)

	if ok then
		wasapi = value
	else
		wasapi_error = tostring(value)
	end

	ok, value = pcall(load_module("audio_session"), ffi, now_ms)

	if ok then
		audio_session = value
	else
		audio_session_error = tostring(value)
	end
end

local pad_finder

if hid then
	local make_finder = load_module("pad_finder", SHARED_DIR)

	pad_finder = make_finder and make_finder(hid)
end

local engine_pad

do
	local ok, value = pcall(load_module("engine_pad"))

	if ok then
		engine_pad = value
	else
		log("LOAD", "engine_pad module failed: %s", tostring(value))
	end
end

local InputUtils = game_require("scripts/managers/input/input_utils")
local HapticTrigger = game_require("scripts/managers/input/haptic_trigger")
local HapticTriggerSettings = game_require("scripts/settings/equipment/haptic_trigger_settings")

local feedback_bytes

if effects then
	local _

	_, feedback_bytes = effects.encode(effects.MODE.feedback, TEST_FEEDBACK)
end

local probe = {
	time = 0,
	frames = 0,
	update_ms_total = 0,
	update_ms_max = 0,
	update_errors = 0,
	sweep_ms = nil,
	sounds = {},
	next_sound_guard_try = 0,
	haptics_played = 0,
}

-- QueryPerformanceCounter when FFI loaded, otherwise accumulated frame time.
local function wall_ms()
	if clock_source == "qpc" then
		return now_ms()
	end

	return probe.time * 1000
end

-- Environment and engine devices (G0-1..3, G0-6) ----------------------------------------------

local function check_environment()
	local mods_lua = field(rawget(_G, "Mods"), "lua")
	local jit_lib = rawget(_G, "jit")

	log("G0-6", "mods_lua=%s ffi=%s debug=%s io=%s os=%s loadstring=%s", type(mods_lua), type(lua_lib.ffi),
		type(lua_lib.debug), type(lua_lib.io), type(lua_lib.os), type(lua_lib.loadstring))
	log("ENV", "jit=%s abi64=%s clock=%s hid_module=%s %s", tostring(field(jit_lib, "version")),
		ffi and tostring(ffi.abi("64bit")) or "nil", clock_source, hid and "ok" or "unavailable", hid_error or "")
	log("ENV", "wave_out_module=%s %s wasapi_module=%s %s haptic_wave_module=%s audio_session_module=%s %s",
		wave_out and "ok" or "unavailable", wave_out_error or "", wasapi and "ok" or "unavailable", wasapi_error or "",
		haptic_wave and "ok" or "unavailable", audio_session and "ok" or "unavailable", audio_session_error or "")
	log("ENV", "IS_WINDOWS=%s IS_PLAYSTATION=%s IS_XBS=%s PLATFORM=%s BUILD=%s", tostring(rawget(_G, "IS_WINDOWS")),
		tostring(rawget(_G, "IS_PLAYSTATION")), tostring(rawget(_G, "IS_XBS")), tostring(rawget(_G, "PLATFORM")),
		tostring(rawget(_G, "BUILD")))

	if hid then
		log("ENV", "steam_overlay_module_loaded=%s", tostring(hid.module_loaded(OVERLAY_MODULE)))
	end
end

local function describe_device(name, tag)
	local device = rawget(_G, name)

	if device == nil then
		log(tag, "%s=nil", name)

		return nil
	end

	local functions, facts = {}, {}

	if type(device) == "table" then
		for key, value in pairs(device) do
			if type(value) == "function" then
				functions[#functions + 1] = tostring(key)
			end
		end

		table.sort(functions)
	end

	for _, getter in ipairs(DEVICE_GETTERS) do
		local fn = field(device, getter)

		if type(fn) == "function" then
			local ok, value = pcall(fn)

			facts[#facts + 1] = getter .. "=" .. (ok and tostring(value) or ("error " .. tostring(value)))
		end
	end

	log(tag, "%s type=%s %s", name, type(device), table.concat(facts, " "))
	log(tag, "%s functions(%d)=%s", name, #functions, table.concat(functions, ","))

	return device
end

local function check_engine_pads()
	local ps5_pad = describe_device("PS5Pad1", "G0-1")

	if ps5_pad ~= nil then
		log("G0-3", "PS5Pad1.set_trigger_effect=%s", type(field(ps5_pad, "set_trigger_effect")))
	end

	describe_device("Pad1", "PADS")

	local input_manager = field(rawget(_G, "Managers"), "input")

	log("ENV", "game_haptic_trigger_effects=%s", type(input_manager and rawget(input_manager, "haptic_trigger_effects")))
end

-- Path C pad (G0-7) ---------------------------------------------------------------------------

local function close_pad()
	local pad = probe.pad

	if not pad then
		return
	end

	-- Cleared first, so a failure inside close can never lead to a second close of the handle.
	probe.pad = nil

	local wrote = probe.wrote_c or probe.wrote_a2
	local final_report = wrote and effects.usb_report(pad.output_length, effects.off(), effects.off()) or nil
	local started = now_ms()
	local leaked, final_state = hid.close(pad, final_report, state.leaked_io)

	log("G0-13", "close final_off=%s leaked=%d ms=%.2f", final_state, leaked, now_ms() - started)
end

-- Steam Input (or a remapper) hides the pad from the game, which then sees an Xbox pad
-- (stage 0, 2026-12-10). Haptics still work: the pad's audio device is not hidden.
local PAD_MISSING_TEXT = {
	absent = { "USB DualSense를 찾지 못했습니다." },
	bluetooth = { "DualSense가 Bluetooth로 연결돼 있습니다. USB 케이블로 연결하세요." },
	hidden = {
		"DualSense가 USB로 연결돼 있지만 게임 안에서는 숨겨져 있습니다. Steam Input이나 패드 변환 프로그램(DS4Windows, DSX 등)이 패드를 넘겨받은 상태입니다.",
		"트리거 시험(경로 C)을 하려면 Darktide의 Steam Input을 끄고 변환 프로그램을 닫은 뒤 게임을 다시 시작하세요. 버튼 안내가 PlayStation 모양이면 꺼진 것입니다. 진동 시험(haptics)은 이 상태에서도 됩니다.",
	},
}
local PAD_HIDDEN_HINT = "패드가 게임 안에서 숨겨져 있습니다(Steam Input 등). 시작할 때 나온 안내를 보세요."
local PAD_UNHIDDEN_TEXT = "DualSense가 게임 안에서 숨겨져 있어(Steam Input 등) 한 단계 아래 목록에서 찾아 열었습니다. 나머지 시험도 그대로 하세요."

local function active_text(name)
	local fn = field(rawget(_G, name), "active")

	if type(fn) ~= "function" then
		return "none"
	end

	local ok, value = pcall(fn)

	return ok and tostring(value) or "error"
end

local function say_missing(reason)
	probe.pad_missing = reason

	for _, text in ipairs(PAD_MISSING_TEXT[reason]) do
		say(text)
	end
end

-- No USB pad in this process. The pad's USB audio device tells "hidden" from "absent": with
-- Steam Input on, the game saw an Xbox pad and 19 HID interfaces instead of 20 (2026-12-10).
local function report_missing_pad(devices)
	local audio, audio_error

	if wave_out then
		local ok, found = pcall(wave_out.find)

		if ok then
			audio = found
		else
			audio_error = tostring(found)
		end
	end

	local reason = hid.missing_reason(devices, audio ~= nil)

	log("G0-7", "no usb pad: reason=%s audio=%s ps5pad1_active=%s pad1_active=%s", reason,
		audio and audio.by or (audio_error and ("error " .. audio_error) or "none"), active_text("PS5Pad1"), active_text("Pad1"))
	say_missing(reason)
end

local function open_pad(usb, found_by)
	local firmware, firmware_error = hid.firmware(usb)

	if firmware then
		log("G0-7", "firmware build=%q hw=0x%08X fw=0x%08X update=0x%04X ms=%.2f", firmware.build, firmware.hardware,
			firmware.firmware, firmware.update, firmware.ms)
	else
		log("G0-7", "firmware read failed: %s", tostring(firmware_error))
	end

	local pad, open_error = hid.open(usb)

	if not pad then
		log("G0-7", "open failed reason=%s error=%s open_ms=%s caps_ms=%s found_by=%s", tostring(open_error.reason),
			tostring(open_error.error), tostring(open_error.open_ms), tostring(open_error.caps_ms), found_by)

		if found_by == "cfgmgr" then
			say_missing("hidden")
		else
			say("경로 C: 패드를 열지 못했습니다. 로그를 확인하세요.")
		end

		return
	end

	log("G0-7", "open ok open_ms=%.3f caps_ms=%.3f input=%d output=%d feature=%d caps=%s found_by=%s", pad.open_ms,
		pad.caps_ms, pad.input_length, pad.output_length, pad.feature_length,
		pad.caps_error and string.format("%s(%s)", pad.caps_source, pad.caps_error) or pad.caps_source, found_by)

	if found_by == "cfgmgr" then
		say(PAD_UNHIDDEN_TEXT)
	end

	probe.pad = pad
end

-- Finds the pad as the mod does (shared/pad_finder.lua): SetupAPI first, then cfgmgr32 one layer
-- below. A pad that only cfgmgr32 lists is hidden from SetupAPI alone, and whether it opens
-- tells if path C works with Steam Input on.
local function check_hid()
	if not pad_finder then
		log("G0-7", "skipped: hid module unavailable %s", hid_error or "")

		return
	end

	close_pad()

	probe.pad_missing = nil

	local usb, info = pad_finder.find()

	-- The finder tries cfgmgr32 also when SetupAPI cannot be read, so either list can be missing.
	if info.setupapi then
		log("G0-7", "enumerate hid_interfaces=%d dualsense=%d ms=%.2f", info.setupapi.interfaces, info.setupapi.pads,
			info.setupapi.ms)
	else
		log("G0-7", "enumerate failed: %s", tostring(info.setupapi_error))
	end

	for i, device in ipairs(info.devices) do
		log("G0-7", "device=%d model=%s product=%04X transport=%s", i, device.model, device.product,
			device.bluetooth and "bluetooth" or "usb")
	end

	if info.cfgmgr then
		log("G0-7", "cfgmgr enumerate hid_interfaces=%d dualsense=%d ms=%.2f", info.cfgmgr.interfaces, info.cfgmgr.pads,
			info.cfgmgr.ms)
	elseif info.cfgmgr_error then
		log("G0-7", "cfgmgr enumerate failed: %s", info.cfgmgr_error)
	end

	if usb then
		open_pad(usb, info.found_by)
	elseif info.reason ~= "enumerate" then
		report_missing_pad(info.devices)
	end
end

-- Writes and read-back verification (G0-4, G0-5, G0-8, G0-10, G0-13) ---------------------------

local function effect_matches(status, expected)
	return status.right_effect == expected.effect and (expected.left == nil or status.left_effect == expected.left)
end

local function position_matches(status, expected)
	return expected.stop == nil or status.right_stop == expected.stop
end

local function format_ms(value)
	return value and string.format("%.0f", value) or "-"
end

-- on_done(outcome), if given, hears how the read-back ended: PASS, FAIL_POSITION, FAIL,
-- SUPERSEDED or SKIPPED.
local function schedule_verify(label, expected, on_done)
	if not probe.pad then
		log(label, "verify skipped: path C reader unavailable")

		if on_done then
			on_done("SKIPPED")
		end

		return
	end

	local previous = probe.verify

	if previous then
		probe.verify = nil

		log(previous.label, "verify superseded by %s", label)

		if previous.on_done then
			previous.on_done("SUPERSEDED")
		end
	end

	local started = wall_ms()

	probe.verify = {
		label = label,
		expected = expected,
		on_done = on_done,
		started = started,
		next_read = started + VERIFY_FIRST_MS,
		reads = 0,
		read_errors = 0,
	}
end

-- outcome: PASS, FAIL_POSITION (effect type right, motor never reached the stop) or FAIL.
local function finish_verify(verify, outcome)
	probe.verify = nil

	local status = verify.last
	local text = status and hid.status_text(status) or "no status"

	log(verify.label, "verify %s effect_ms=%s position_ms=%s reads=%d read_errors=%d %s", outcome, format_ms(verify.effect_ms),
		format_ms(verify.position_ms), verify.reads, verify.read_errors, text)
	say(string.format("%s 패드 보고: %s (%s)", verify.label, text, outcome == "PASS" and "기대와 일치" or "기대와 다름"))

	if verify.on_done then
		verify.on_done(outcome)
	end
end

local function on_verify_status(verify, status, info)
	verify.pending = false

	if probe.verify ~= verify then
		return
	end

	local elapsed = wall_ms() - verify.started

	verify.reads = verify.reads + 1

	if status then
		verify.last = status

		if effect_matches(status, verify.expected) then
			verify.effect_ms = verify.effect_ms or elapsed

			if position_matches(status, verify.expected) then
				verify.position_ms = elapsed

				return finish_verify(verify, "PASS")
			end
		end
	else
		verify.read_errors = verify.read_errors + 1

		log(verify.label, "verify read failed error=%s", tostring(info and info.error))
	end

	if elapsed >= VERIFY_WINDOW_MS then
		return finish_verify(verify, verify.effect_ms and "FAIL_POSITION" or "FAIL")
	end

	verify.next_read = wall_ms() + VERIFY_RETRY_MS
end

-- Reads the pad's status until it matches or the window closes. The callback may run inside
-- request_status, so pending is set before the call.
local function update_verify()
	local verify = probe.verify

	if not verify or verify.pending or not probe.pad or wall_ms() < verify.next_read then
		return
	end

	verify.pending = true

	local requested = hid.request_status(probe.pad, STATUS_READS, function (status, info)
		on_verify_status(verify, status, info)
	end)

	if not requested then
		verify.pending = false
	end
end

local function write_c(label, right, left, expected)
	if not (hid and probe.pad and effects and right) then
		log(label, "path=C skipped: pad not open missing=%s", tostring(probe.pad_missing))
		say(probe.pad_missing == "hidden" and ("경로 C를 쓸 수 없습니다. " .. PAD_HIDDEN_HINT) or
			"경로 C를 쓸 수 없습니다. USB 연결과 로그를 확인하세요.")

		return false
	end

	local report = effects.usb_report(probe.pad.output_length, right, left)
	local result, err = hid.write(probe.pad, report, function (done)
		log(label, "path=C write complete ok=%s error=%s submit_ms=%.3f detected_ms=%.2f", tostring(done.ok),
			tostring(done.error), done.submit_ms, done.total_ms)
	end)

	log(label, "path=C write %s error=%s right=[%s] left=[%s]", result, tostring(err), effects.hex(right),
		left and effects.hex(left) or "-")

	if result == "failed" then
		return false
	end

	probe.wrote_c = true

	if expected then
		schedule_verify(label, expected)
	end

	return true
end

local function write_a(label, mode_name, params, expected)
	local ps5_pad = rawget(_G, "PS5Pad1")
	local set_effect = field(ps5_pad, "set_trigger_effect")

	if type(set_effect) ~= "function" or not HapticTriggerSettings then
		log(label, "path=A skipped: PS5Pad1=%s set_trigger_effect=%s", type(ps5_pad), type(set_effect))
		say("경로 A: 이 PC에는 PS5Pad1.set_trigger_effect가 없습니다.")

		return false
	end

	local settings = HapticTriggerSettings
	local started = now_ms()
	local ok, err = pcall(function ()
		return set_effect(settings.trigger_index.r2, settings.trigger_mask.r2, settings.effect_mode[mode_name], params)
	end)

	log(label, "path=A set_trigger_effect(%s) ok=%s error=%s ms=%.3f", mode_name, tostring(ok), tostring(err), now_ms() - started)

	probe.wrote_a = true

	if ok and expected then
		schedule_verify(label, expected)
	end

	return ok
end

-- Step runs for a2 and demo ----------------------------------------------------------------------

local function busy()
	return probe.steps ~= nil or probe.hold ~= nil
end

-- Runs steps one at a time. A step starts once the previous step's read-back has finished and
-- its wait has passed. A step returns its wait in ms, or false to end the run. finish(reason)
-- runs at the end in every case: last step ("done"), false ("early"), an error in a step
-- ("error"), or /dtds stop ("stop"). release_all drops a run without calling finish.
local function start_steps(name, steps, finish)
	if busy() then
		say(BUSY_TEXT)

		return false
	end

	probe.steps = { name = name, list = steps, finish = finish, index = 0, next_at = 0 }

	log("STEPS", "%s start steps=%d", name, #steps)

	return true
end

local function end_steps(reason)
	local run = probe.steps

	if not run then
		return
	end

	probe.steps = nil

	log("STEPS", "%s end reason=%s after=%d/%d", run.name, reason, run.index, #run.list)

	local ok, err = pcall(run.finish, reason)

	if not ok then
		log("ERROR", "%s finish: %s", run.name, tostring(err))
	end
end

local function update_steps()
	local run = probe.steps

	if not run or probe.verify or wall_ms() < run.next_at then
		return
	end

	run.index = run.index + 1

	local step = run.list[run.index]

	if not step then
		return end_steps("done")
	end

	local ok, wait = pcall(step)

	if not ok then
		log("ERROR", "%s step %d: %s", run.name, run.index, tostring(wait))

		return end_steps("error")
	elseif not wait then
		return end_steps("early")
	end

	run.next_at = wall_ms() + wait
end

-- Hold under game rumble (G0-9) ----------------------------------------------------------------

local function hold_result(hold)
	if hold.samples == 0 then
		return "NO_DATA"
	elseif hold.present == 0 then
		return "NOT_APPLIED"
	elseif hold.resets > 0 then
		return "RESET"
	end

	return "KEPT"
end

local function finish_hold()
	local hold = probe.hold

	probe.hold = nil

	local result = hold_result(hold)

	log("G0-9", "hold end path=%s samples=%d present=%d at_position=%d resets=%d read_failures=%d result=%s", hold.path,
		hold.samples, hold.present, hold.at_position, hold.resets, hold.failures, result)
	say(string.format("G0-9 결과: %s (표본 %d, 해제 %d회). 저항을 끕니다.", result, hold.samples, hold.resets))

	if hold.path == "a" then
		write_a("G0-9", "off", nil, EXPECT_OFF)
	else
		write_c("G0-9", effects.off(), nil, EXPECT_OFF)
	end
end

-- The effect counts as present while the pad reports the feedback effect type. The stop nibble
-- only says where the motor is, so it is counted separately.
local function sample_hold(hold)
	hid.request_status(probe.pad, STATUS_READS, function (status)
		if not status then
			hold.failures = hold.failures + 1

			return
		end

		local present = effect_matches(status, EXPECT_FEEDBACK)

		hold.samples = hold.samples + 1
		hold.present = hold.present + (present and 1 or 0)
		hold.at_position = hold.at_position + ((present and position_matches(status, EXPECT_FEEDBACK)) and 1 or 0)

		if hold.last_present ~= present then
			if hold.last_present == true then
				hold.resets = hold.resets + 1
			end

			hold.last_present = present

			log("G0-9", "t=%.0fms %s %s", wall_ms() - hold.started, present and "effect present" or "effect missing",
				hid.status_text(status))
		end
	end)
end

local function update_hold()
	local hold = probe.hold

	if not hold then
		return
	end

	local now = wall_ms()

	if now - hold.started >= HOLD_MS then
		return finish_hold()
	elseif probe.pad and now >= hold.next_poll and not probe.pad.read_pending then
		hold.next_poll = now + HOLD_POLL_MS

		sample_hold(hold)
	end
end

local function start_hold(path)
	if busy() then
		say(BUSY_TEXT)

		return
	end

	local params = { TEST_FEEDBACK[1], TEST_FEEDBACK[2] }
	local ok

	if path == "a" then
		ok = write_a("G0-9", "feedback", params, nil)
	else
		ok = write_c("G0-9", feedback_bytes, nil, nil)
	end

	if not ok then
		return
	end

	local started = wall_ms()

	probe.hold = {
		path = path,
		started = started,
		next_poll = started + VERIFY_FIRST_MS,
		samples = 0,
		present = 0,
		at_position = 0,
		resets = 0,
		failures = 0,
	}

	log("G0-9", "hold start path=%s ms=%d", path, HOLD_MS)
	say("G0-9: 10초 동안 R2 저항을 유지합니다. 지금 사격·근접 공격을 하거나 피격당해 진동을 일으키세요.")
end

-- Capture and template sweep (G0-11 guard, G0-12) ----------------------------------------------

-- The guard is the one the darktide_dualsense mod uses (shared/sound_guard.lua). Here it drops
-- the PS5 rumble sound events while the probe itself drives the game's trigger code, and counts
-- them by name.
local make_sound_guard = load_module("sound_guard", SHARED_DIR)
local sound_guard = make_sound_guard and make_sound_guard({
	hook = function (class_table, method, handler)
		mod:hook(class_table, method, handler)
	end,
	should_drop = function ()
		return probe.intercept_sounds
	end,
	on_drop = function (event_name)
		probe.sounds[event_name] = (probe.sounds[event_name] or 0) + 1
	end,
})

-- Returns whether the guard is in place. UIManager is defined after the mods load, so this is
-- tried again until it is.
local function try_sound_guard()
	if not sound_guard then
		return false
	elseif sound_guard.installed or probe.time < probe.next_sound_guard_try then
		return sound_guard.installed
	end

	probe.next_sound_guard_try = probe.time + SOUND_GUARD_RETRY_S

	if sound_guard.install(rawget(_G, "CLASSES")) then
		log("G0-11", "sound guard installed on UIManager.play_2d_sound")
	end

	return sound_guard.installed
end

local function count_templates(templates)
	local count = 0

	for _, group in pairs(templates) do
		for _ in pairs(group) do
			count = count + 1
		end
	end

	return count
end

local function log_sweep(method, result, templates, elapsed)
	log("G0-12", "sweep templates=%d rows=%d calls=%d mismatches=%d errors=%d invalid_calls=%d unique_invalid=%d ms=%.2f",
		count_templates(templates), result.rows, result.calls, #result.mismatches, #result.errors, result.invalid_calls,
		#result.unique_invalid, elapsed)

	for i, entry in ipairs(result.unique_invalid) do
		if i > MAX_LOGGED_ROWS then
			break
		end

		log("G0-12", "invalid %s count=%d first=%s", entry.key, entry.count, entry.first)
	end

	for i, text in ipairs(result.mismatches) do
		if i > MAX_LOGGED_ROWS then
			break
		end

		log("G0-12", "mismatch %s", text)
	end

	for _, text in ipairs(result.errors) do
		log("G0-12", "error %s", text)
	end

	for event_name, count in pairs(probe.sounds) do
		log("G0-12", "intercepted sound %s count=%d", event_name, count)
	end

	say(string.format("G0-12 템플릿 검사: 캡처=%s, 불일치 %d, 무효 조합 %d", method, #result.mismatches, #result.unique_invalid))
end

-- The probe's sweep on top of the capture it shares with the darktide_dualsense mod.
local function new_capture()
	local make_shared, make_capture = load_module("trigger_capture", SHARED_DIR), load_module("capture")

	if not (make_shared and make_capture) then
		return nil
	end

	local ok, capture = pcall(function ()
		return make_capture({
			capture = make_shared({
				debug = debug_lib,
				InputUtils = InputUtils,
				HapticTrigger = HapticTrigger,
				install_fallback = function (handler)
					mod:hook(InputUtils, "platform_device_list", handler)
				end,
			}),
			HapticTrigger = HapticTrigger,
			HapticTriggerSettings = HapticTriggerSettings,
			effects = effects,
		})
	end)

	if not ok then
		log("G0-12", "capture module failed: %s", tostring(capture))

		return nil
	end

	return capture
end

local function run_sweep()
	probe.swept = true

	local input_manager = field(rawget(_G, "Managers"), "input")
	local game_effects = input_manager and rawget(input_manager, "haptic_trigger_effects")

	if game_effects ~= nil then
		log("G0-12", "sweep skipped: the game runs its own HapticTriggerEffects here (%s)", type(game_effects))

		return
	elseif not (debug_lib and InputUtils and HapticTrigger and HapticTriggerSettings and effects) then
		log("G0-12", "sweep skipped: debug=%s InputUtils=%s HapticTrigger=%s settings=%s effects=%s", type(debug_lib),
			type(InputUtils), type(HapticTrigger), type(HapticTriggerSettings), type(effects))

		return
	end

	local templates = game_require(TEMPLATES_PATH)
	local capture = templates and new_capture()

	if not capture then
		return
	end

	probe.capture = capture

	local started = now_ms()
	local method = capture.install()

	log("G0-12", "capture method=%s detail=%s install_ms=%.3f", method, capture.detail, now_ms() - started)

	if method == "failed" then
		return
	end

	probe.intercept_sounds = true
	started = now_ms()

	local ok, result = pcall(capture.sweep, templates)
	local elapsed = now_ms() - started

	probe.intercept_sounds = false

	if not ok then
		log("G0-12", "sweep error: %s", tostring(result))

		return elapsed
	end

	log_sweep(method, result, templates, elapsed)

	return elapsed
end

-- Hook coverage (G0-14) ------------------------------------------------------------------------

local coverage

do
	local ok, value = pcall(load_module("coverage"), {
		class_scan = load_module("class_scan", SHARED_DIR),
		classes = function ()
			return rawget(_G, "CLASSES")
		end,
		hook_safe = function (class_table, method, handler)
			mod:hook_safe(class_table, method, handler)
		end,
	})

	if ok then
		coverage = value
	else
		log("G0-14", "coverage module failed: %s", tostring(value))
	end
end

local function scan_coverage(reason)
	if not coverage then
		return
	end

	local started = now_ms()
	local ok, summary = pcall(coverage.scan)

	if not ok then
		log("G0-14", "scan error: %s", tostring(summary))

		return
	end

	log("G0-14", "scan reason=%s number=%d wrapped_now=%d new_classes=%d missing_bases=%s ms=%.2f", reason, coverage.scans,
		summary.wrapped, #summary.new_classes, table.concat(summary.missing_bases, ","), now_ms() - started)

	for _, class_name in ipairs(summary.new_classes) do
		log("G0-14", "new class after load: %s", class_name)
	end

	for _, mapping in ipairs(summary.inherited) do
		log("G0-14", "inherited hook %s", mapping)
	end
end

local function report_coverage()
	if not coverage then
		return
	end

	for _, line in ipairs(coverage.report()) do
		log("G0-14", "%s", line)
	end

	for _, row in ipairs(coverage.counts()) do
		log("G0-14", "count %s=%d", row.key, row.count)
	end
end

-- Path A2: the PC engine's own trigger functions (G0-4, G0-5) ------------------------------------

local function a2_signatures(ps5_pad)
	local signatures = {}

	for _, short_name in ipairs(engine_pad.FUNCTIONS) do
		local name = engine_pad.function_name(short_name)
		local fn = field(ps5_pad, name)

		if type(fn) == "function" then
			local signature = engine_pad.discover(fn)

			signatures[short_name] = signature

			log("G0-4", "A2 %s arity=%s types=%s error=%s", name, tostring(signature.arity), table.concat(signature.types, ","),
				tostring(signature.error))

			for count, message in ipairs(signature.trail) do
				log("G0-4", "A2 %s args=%d -> %s", name, count - 1, message)
			end
		else
			log("G0-4", "A2 %s=%s", name, type(fn))
		end
	end

	return signatures
end

-- Per candidate: feedback on R2 with read-back, then off with the same leading arguments.
-- The first candidate the pad confirms ends the search.
local function a2_steps(ps5_pad, signatures, candidates, result)
	local feedback = field(ps5_pad, "set_trigger_effect_feedback")
	local off = field(ps5_pad, "set_trigger_effect_off")
	local steps = {}

	for _, candidate in ipairs(candidates) do
		steps[#steps + 1] = function ()
			if result.found then
				return false
			end

			local ok, err = engine_pad.call(feedback, candidate.args)

			log("G0-4", "A2 feedback reading=%s args=%s ok=%s error=%s", candidate.reading, engine_pad.args_text(candidate.args),
				tostring(ok), tostring(err))

			if ok then
				schedule_verify("G0-4", EXPECT_FEEDBACK, function (outcome)
					if outcome == "PASS" then
						result.found = candidate
					end
				end)
			end

			return A2_SETTLE_MS
		end

		steps[#steps + 1] = function ()
			local args = engine_pad.off_args(signatures.off, candidate)

			if not (off and args) then
				log("G0-5", "A2 off skipped reading=%s: off signature unknown", candidate.reading)

				return A2_SETTLE_MS
			end

			local ok, err = engine_pad.call(off, args)

			log("G0-5", "A2 off reading=%s args=%s ok=%s error=%s", candidate.reading, engine_pad.args_text(args), tostring(ok),
				tostring(err))

			if ok then
				schedule_verify("G0-5", EXPECT_ALL_OFF)
			end

			return A2_SETTLE_MS
		end
	end

	return steps
end

local function finish_a2(result)
	local found = result.found

	log("G0-4", "A2 result found=%s reading=%s args=%s blind=%s", tostring(found ~= nil), found and found.reading or "-",
		found and engine_pad.args_text(found.args) or "-", tostring(result.blind == true))

	if found then
		say(string.format("경로 A2: 엔진 함수 set_trigger_effect_feedback(%s)로 R2 저항이 걸렸습니다 (인자 해석: %s%s).",
			engine_pad.args_text(found.args), found.reading, found.blind and ", 추측한 형태" or ""))
	elseif result.blind then
		say("경로 A2: 엔진 함수가 어떤 인자에도 오류를 내지 않았고, 숫자 인자 후보로도 R2 저항이 걸리지 않았습니다. 로그에 기록했습니다.")
	else
		say("경로 A2: 엔진 함수로 R2 저항을 걸지 못했습니다. 로그에 기록했습니다.")
	end

	-- Whatever the engine calls left on either trigger, path C switches it off.
	write_c("CLEANUP", effects.off(), effects.off(), EXPECT_ALL_OFF)
end

-- Real weapon effects for /dtds demo -------------------------------------------------------------

-- Runs DEMO_ENTRIES through the game's HapticTrigger with the capture active and encodes what
-- each one sends. Entries the encoder rejects are skipped and logged.
local function demo_effects()
	local templates = game_require(TEMPLATES_PATH)
	local capture = probe.capture or new_capture()

	if not (templates and capture) then
		return nil, "templates or capture unavailable"
	end

	probe.capture = capture

	if capture.install() == "failed" then
		return nil, "capture install failed"
	end

	local list = {}

	probe.intercept_sounds = true

	local ok, err = pcall(function ()
		for _, entry in ipairs(DEMO_ENTRIES) do
			local call, why = capture.sample(templates, entry.group, entry.name, "right", entry.kind, DEMO_LEVEL)
			local status, bytes, reason

			if call then
				status, bytes, reason = effects.encode(call.mode, call.params)
			end

			if status == "effect" then
				list[#list + 1] = { entry = entry, call = call, bytes = bytes }
			else
				log("DEMO", "skip %s.%s %s: %s", entry.group, entry.name, entry.kind, tostring(why or reason or status))
			end
		end
	end)

	probe.intercept_sounds = false

	if not ok then
		return nil, tostring(err)
	end

	return list
end

local function demo_steps(list)
	local steps = {}

	for i, item in ipairs(list) do
		steps[i] = function ()
			local text = string.format("%s.%s %s %s", item.entry.group, item.entry.name, KIND_TEXT[item.entry.kind],
				effects.describe(item.call.mode, item.call.params))

			log("DEMO", "%d/%d %s bytes=[%s]", i, #list, text, effects.hex(item.bytes))
			write_c("DEMO", item.bytes, nil, { effect = effects.status_effect(item.bytes) })
			say(string.format("데모 %d/%d: %s. R2를 눌러 보세요.", i, #list, text))

			return DEMO_STEP_MS
		end
	end

	return steps
end

-- Haptics through the pad's USB audio device for /dtds haptics (G0-15) ---------------------------

-- The volumes Windows applies to the haptics stream are read once, while this pattern plays.
local LEVELS_AT_PATTERN = 1
local LEVEL_FULL = 0.995

local function session_text(sessions)
	local parts = {}

	for _, session in ipairs(sessions) do
		parts[#parts + 1] = string.format("%s:%.2f%s", session.state, session.volume, session.mute and ":muted" or "")
	end

	return #parts > 0 and table.concat(parts, ",") or "none"
end

local function ducking_text()
	local ok, value, why = pcall(audio_session.ducking)

	if not ok then
		return "error " .. tostring(value)
	end

	return value or ("unknown " .. tostring(why))
end

-- Logs what scales the haptics stream on its way to the pad: the pad output's volume, the game's
-- Volume Mixer entry on it (the session this stream plays in), the game's sessions there, other
-- apps' sessions (counted only) and Windows' communications ducking choice. Returns the levels,
-- or nil if they could not be read.
local function log_levels(device_index, at)
	if not audio_session then
		log("G0-15", "levels at=%s skipped: audio_session module unavailable %s", at, audio_session_error or "")

		return nil
	end

	local endpoint_id, why = wave_out.endpoint_id(device_index)
	local ok, levels

	if endpoint_id then
		ok, levels, why = pcall(audio_session.levels, endpoint_id)

		if not ok then
			levels, why = nil, levels
		end
	end

	if not levels then
		log("G0-15", "levels at=%s failed: %s ducking=%s", at, tostring(why), ducking_text())

		return nil
	end

	log("G0-15", "levels at=%s endpoint=%.2f endpoint_mute=%s app=%.2f app_mute=%s app_sessions=%s others=%d others_active=%d ducking=%s ms=%.2f",
		at, levels.endpoint, tostring(levels.endpoint_mute), levels.own, tostring(levels.own_mute),
		session_text(levels.sessions), levels.others, levels.others_active, ducking_text(), levels.ms)

	return levels
end

-- Every pattern is scaled by these volumes, so the tester hears about any below full.
local function warn_levels(levels)
	if levels.endpoint_mute or levels.own_mute then
		say("참고: Windows에서 듀얼센스 출력이나 볼륨 믹서의 이 게임이 음소거돼 있어 진동이 나지 않습니다.")
	elseif levels.endpoint < LEVEL_FULL or levels.own < LEVEL_FULL then
		say(string.format("참고: Windows 음량이 진동을 줄이고 있습니다(듀얼센스 출력 %d%%, 볼륨 믹서의 이 게임 %d%%).",
			math.floor(levels.endpoint * 100 + 0.5), math.floor(levels.own * 100 + 0.5)))
	end
end

local function close_haptics(reason)
	local haptics = probe.haptics

	if not haptics then
		return
	end

	-- Cleared first, so a failure inside close can never lead to a second close of the device.
	probe.haptics = nil

	local started = now_ms()
	local leaked, result = haptics.output.close(haptics.stream, state.leaked_io)

	log("G0-15", "close reason=%s result=%s leaked=%d played=%d/%d ms=%.2f backend=%s underruns=%s", tostring(reason),
		result, leaked, haptics.played, haptics.total, now_ms() - started, haptics.backend,
		tostring(haptics.stream.underruns or "-"))
end

-- Logs each pattern the driver hands back: start_ms is write to first sample played, done_ms
-- write to buffer returned, both at frame resolution.
local function update_haptics()
	local haptics = probe.haptics

	if not haptics then
		return
	end

	for _, item in ipairs(haptics.output.poll(haptics.stream)) do
		haptics.played = haptics.played + 1
		probe.haptics_played = probe.haptics_played + 1

		log("G0-15", "done %s start_ms=%s done_ms=%s length_ms=%.0f", item.tag, format_ms(item.start_ms),
			format_ms(item.done_ms), item.frames * 1000 / haptic_wave.RATE)
	end

	-- A raw stream stops for good when the device goes away or Windows changes its format.
	if haptics.stream.failed then
		log("G0-15", "stream failed: %s", haptics.stream.failed)
		say("진동 출력이 끊겼습니다. 로그를 확인하세요.")
		close_haptics("failed")
	end
end

local function haptic_steps(haptics)
	local steps = {}
	local total = haptics.total

	for i, pattern in ipairs(haptic_wave.PATTERNS) do
		local tag = string.format("%d/%d %s", i, total, pattern.name)

		steps[#steps + 1] = function ()
			say(string.format("진동 %d/%d 곧: %s", i, total, pattern.text))

			return HAPTIC_ANNOUNCE_MS
		end
		steps[#steps + 1] = function ()
			if probe.haptics ~= haptics then
				return false
			end

			local started = now_ms()
			local frames = haptic_wave.frames(pattern)
			local samples = haptics.output.buffer(frames)

			haptic_wave.render(pattern, samples)

			local render_ms = now_ms() - started
			local item, err = haptics.output.play(haptics.stream, samples, frames, tag)

			if not item then
				log("G0-15", "play %s failed: %s", tag, tostring(err))
				say("진동 출력에 실패했습니다. 로그를 확인하세요.")

				return false
			end

			log("G0-15", "play %s frames=%d render_ms=%.1f write_ms=%.3f", tag, frames, render_ms, item.write_ms)

			-- The first pattern is already written whole, so the read cannot starve the device.
			if i == LEVELS_AT_PATTERN then
				local levels = log_levels(haptics.device_index, "playing")

				if levels then
					warn_levels(levels)
				end
			end

			return pattern.seconds * 1000 + HAPTIC_GAP_MS
		end
	end

	return steps
end

-- Finds the pad's audio output and checks that channels 3 and 4 reach the actuators. Returns the
-- device, or nil after telling the tester why not. When the setup cannot be read, the test does
-- not run: on a 2-channel setup Windows would play the waveforms on the pad's speaker or on a
-- headset plugged into it, at full scale.
local function find_haptics_device()
	local device, count = wave_out.find()

	if not device then
		log("G0-15", "pad audio output not found among %d outputs", count)
		say("듀얼센스 오디오 장치를 찾지 못했습니다. USB로 연결하고 Windows 소리 설정에서 듀얼센스 스피커가 사용 안 함으로 돼 있지 않은지 확인하세요.")

		return nil
	end

	local default_index = wave_out.default_index()

	-- A device matched by name alone may have been renamed by the user, so its name is not logged.
	log("G0-15", "device index=%d by=%s model=%s outputs=%d is_default=%s name=%q", device.index, device.by,
		tostring(device.model), device.count, tostring(default_index == device.index),
		device.by == "usb_id" and device.name or "(not logged)")

	local format, format_error = wave_out.endpoint_format(device.index)

	if not format then
		log("G0-15", "skipped: endpoint format unknown: %s", tostring(format_error))
		say("듀얼센스 스피커 설정을 읽지 못해 진동 시험을 하지 않습니다. 진동 대신 패드 스피커나 이어폰에서 큰 소리가 날 수 있어서입니다. 로그를 확인하세요.")

		return nil
	end

	local effects_state, effects_error = wave_out.effects(device.index)

	device.effects = effects_state
	log("G0-15", "endpoint channels=%d rate=%d bits=%d speakers=%s effects=%s", format.channels, format.rate, format.bits,
		format.speakers and string.format("0x%X", format.speakers) or "unset", effects_state or ("unknown " .. tostring(effects_error)))

	local problem = wave_out.format_problem(format)

	if problem then
		log("G0-15", "skipped: channels 3 and 4 would not reach the actuators (%s)", problem)
		say("듀얼센스 스피커가 4채널(쿼드)이 아니라서 진동 대신 패드 스피커 소리로 나옵니다. Windows 소리 설정에서 4채널로 바꾼 뒤 다시 하세요.")

		return nil
	end

	return device
end

local EFFECTS_NOTE = "참고: 이 PC는 듀얼센스 스피커에 Windows 오디오 향상이 켜져 있어, 이 출력에서는 진동 세기가 자동으로 고르게 바뀝니다(4번 패턴의 단계가 비슷하게 느껴짐)."

-- Stores an open stream before anything else runs, so stop and release_all can always close it.
local function keep_stream(haptics, output, stream, backend)
	haptics.output, haptics.stream, haptics.backend = output, stream, backend
	probe.haptics = haptics
end

local function open_winmm(haptics, device, why)
	local stream, open_error, open_ms = wave_out.open(device.index)

	if not stream then
		log("G0-15", "open failed backend=winmm result=%s ms=%.2f", open_error, open_ms)
		say(string.format("듀얼센스 오디오 장치를 열지 못했습니다(%s). 로그를 확인하세요.", open_error))

		return false
	end

	keep_stream(haptics, wave_out, stream, "winmm")
	log("G0-15", "open ok backend=winmm ms=%.2f why=%s", open_ms, why)

	if device.effects == "on" then
		say(EFFECTS_NOTE)
	end

	return true
end

-- Opens the haptics output into haptics and probe.haptics: a raw stream unless winmm is asked
-- for, winmm when the raw stream cannot open. Returns false after telling the tester why not.
local function open_haptics_stream(haptics, device, want_winmm)
	if want_winmm then
		say("비교용: 예전 출력(winmm)으로 진동합니다.")

		return open_winmm(haptics, device, "asked")
	end

	local endpoint_id, why = wave_out.endpoint_id(device.index)
	local stream, open_error, open_ms

	if not wasapi then
		open_error = "wasapi module unavailable " .. tostring(wasapi_error)
	elseif not endpoint_id then
		open_error = "endpoint id " .. tostring(why)
	else
		stream, open_error, open_ms = wasapi.open(endpoint_id, true)
	end

	if stream then
		keep_stream(haptics, wasapi, stream, "raw")
		log("G0-15", "open ok backend=raw ms=%.2f buffer_ms=%.0f", open_ms, wasapi.buffer_ms(stream))

		return true
	end

	log("G0-15", "open failed backend=raw error=%s ms=%s", tostring(open_error), format_ms(open_ms))
	say("RAW 출력을 열지 못해 예전 출력(winmm)으로 진동합니다. 이유는 로그에 남겼습니다.")

	return open_winmm(haptics, device, "raw failed")
end

-- Commands -------------------------------------------------------------------------------------

local HELP = {
	"/dtds c_r2 → /dtds c_off : 경로 C(모드 FFI)로 R2 저항 켜기·끄기",
	"/dtds a_r2 → /dtds a_off : 경로 A(엔진 PS5Pad1)로 R2 저항 켜기·끄기",
	"/dtds hold c (또는 a) : R2 저항을 10초 유지, 그동안 사격·피격",
	"/dtds demo : 실제 무기 템플릿 효과를 하나씩 5초간 R2에 걸기",
	"/dtds haptics : 손잡이 진동(듀얼센스 오디오 3·4채널) 시험 6가지, 약 25초. Windows 음향 효과를 거치지 않는 RAW 출력",
	"/dtds haptics winmm : 같은 시험을 예전 출력(winmm)으로. Windows 음향 효과가 진동을 바꾸는지 비교용",
	"/dtds stub : 듀얼 스텁 진동 이벤트 재생",
	"/dtds cov : 훅 실행 횟수 기록",
	"/dtds env : 환경·패드 다시 검사",
	"/dtds done : 요약 기록",
	"/dtds a2 : 경로 A2(엔진의 PC 전용 트리거 함수) 인자 확인과 R2 시험. 맨 마지막에",
	"/dtds stop : 진행 중인 demo·haptics·a2·hold를 멈추고 효과 끄기",
}

local commands = {}

commands.help = function ()
	for _, line in ipairs(HELP) do
		say(line)
	end
end

commands.c_r2 = function ()
	if write_c("G0-8", feedback_bytes, nil, EXPECT_FEEDBACK) then
		say("G0-8: 경로 C로 R2 저항을 켰습니다. R2를 눌러 확인한 뒤 /dtds c_off")
	end
end

commands.c_off = function ()
	write_c("G0-8", effects and effects.off(), effects and effects.off(), EXPECT_OFF)
end

commands.a_r2 = function ()
	if write_a("G0-4", "feedback", { TEST_FEEDBACK[1], TEST_FEEDBACK[2] }, EXPECT_FEEDBACK) then
		say("G0-4: 경로 A로 R2 저항을 요청했습니다. R2를 눌러 확인한 뒤 /dtds a_off")
	end
end

commands.a_off = function ()
	write_a("G0-5", "off", nil, EXPECT_OFF)
end

commands.hold = function (path)
	start_hold(path == "a" and "a" or "c")
end

commands.stub = function ()
	local ui = field(rawget(_G, "Managers"), "ui")

	if not ui then
		say("UI 관리자가 아직 없습니다. 허브에서 다시 시도하세요.")

		return
	end

	local played = 0

	for _, event_name in ipairs(STUB_EVENTS) do
		local ok, result = pcall(ui.play_2d_sound, ui, event_name)
		-- Wwise answers playing id 0 when the event is not in the loaded sound banks.
		local did_play = ok and type(result) == "number" and result ~= 0

		played = played + (did_play and 1 or 0)

		log("G0-11", "play %s ok=%s result=%s played=%s", event_name, tostring(ok), tostring(result), tostring(did_play))
	end

	if played > 0 then
		say(string.format("G0-11: 듀얼 스텁 이벤트 %d개가 재생됐습니다. 소리나 패드 진동이 있었는지 기억해 두세요.", played))
	else
		say("G0-11: 듀얼 스텁 이벤트가 재생되지 않았습니다(PC 사운드에 없음). 이때 느낀 진동은 이 이벤트 때문이 아닙니다.")
	end
end

commands.demo = function ()
	if not probe.pad then
		say("데모는 경로 C로 씁니다. USB 연결을 확인하고 /dtds env")

		return
	elseif busy() then
		say(BUSY_TEXT)

		return
	end

	local list, why = demo_effects()

	if not list or #list == 0 then
		log("DEMO", "no effects: %s", tostring(why))
		say("데모에 쓸 효과를 만들지 못했습니다. 로그를 확인하세요.")

		return
	end

	start_steps("DEMO", demo_steps(list), function ()
		write_c("DEMO", effects.off(), effects.off(), EXPECT_ALL_OFF)
		say("데모를 마치고 트리거 효과를 껐습니다.")
	end)
end

commands.haptics = function (mode)
	if busy() then
		say(BUSY_TEXT)

		return
	elseif mode ~= nil and mode ~= "winmm" then
		say("사용법: /dtds haptics 또는 /dtds haptics winmm")

		return
	elseif not (wave_out and haptic_wave) then
		log("G0-15", "skipped: wave_out=%s haptic_wave=%s %s", tostring(wave_out ~= nil), tostring(haptic_wave ~= nil),
			wave_out_error or "")
		say("진동 시험: 오디오 모듈을 불러오지 못했습니다. 로그를 확인하세요.")

		return
	end

	-- Nothing should be open here. If an earlier failure left a device open, it is closed now.
	close_haptics("replaced")

	local device = find_haptics_device()

	if not device then
		return
	end

	-- Everything that can fail without the device runs before it opens, and the open stream is
	-- stored right away, so an error after this point still leaves it for stop and release_all.
	local haptics = { played = 0, total = #haptic_wave.PATTERNS, device_index = device.index }
	local steps = haptic_steps(haptics)

	if not open_haptics_stream(haptics, device, mode == "winmm") then
		return
	end

	local started = start_steps("HAPTICS", steps, function (reason)
		close_haptics(reason)
		say(reason == "done" and "진동 시험을 마쳤습니다. 느껴진 단계와 세기를 적어 두세요." or "진동 시험을 멈췄습니다.")
	end)

	if not started then
		close_haptics("refused")
	end
end

commands.a2 = function ()
	if busy() then
		say(BUSY_TEXT)

		return
	end

	local ps5_pad = describe_device("PS5Pad1", "G0-1")

	if not (ps5_pad and engine_pad and HapticTriggerSettings and effects) then
		log("G0-4", "A2 skipped: PS5Pad1=%s engine_pad=%s settings=%s", type(ps5_pad), type(engine_pad), type(HapticTriggerSettings))
		say("경로 A2: PS5Pad1이나 필요한 모듈이 없습니다.")

		return
	end

	-- With Steam Input on the engine never sees the pad (2b, 2c: PS5Pad1 active=false): its
	-- functions return without doing anything, so no candidate could show an effect.
	local engine_active = active_text("PS5Pad1")

	if engine_active == "false" then
		log("G0-4", "A2 skipped: engine pad inactive (PS5Pad1 active=false)")
		say("경로 A2: 게임 엔진이 이 패드를 보지 못합니다(Steam Input 켬 등). 엔진 함수가 패드에 닿지 않으니 Steam Input을 끈 상태에서 하세요.")

		return
	end

	-- The signature calls below may already reach the pad, so close and unload switch it off.
	probe.wrote_a2 = true

	local signatures = a2_signatures(ps5_pad)
	local feedback = signatures.feedback
	-- Run 2 (Steam Input on): every function returned without error even with no arguments, so
	-- no error named an argument. Then the all-number shapes are tried one by one instead.
	local blind = feedback ~= nil and feedback.arity == 0
	local candidates = {}

	if blind then
		candidates = engine_pad.blind_candidates(HapticTriggerSettings, TEST_FEEDBACK[1], TEST_FEEDBACK[2])
		log("G0-4", "A2 blind: feedback returns without arguments, trying %d all-number candidates", #candidates)
	elseif feedback and feedback.arity then
		candidates = engine_pad.feedback_candidates(feedback, HapticTriggerSettings, TEST_FEEDBACK[1], TEST_FEEDBACK[2])
	end

	if #candidates == 0 or not probe.pad then
		log("G0-4", "A2 test skipped: candidates=%d reader=%s", #candidates, tostring(probe.pad ~= nil))

		if probe.pad then
			say("경로 A2: 엔진 함수의 인자 형태를 알아내지 못했습니다. 로그에 기록했습니다.")
		elseif probe.pad_missing == "hidden" then
			say("경로 A2: 시험하지 않았습니다. " .. PAD_HIDDEN_HINT)
		else
			say("경로 A2: 패드 상태를 읽을 수 없어 시험하지 않았습니다. 로그에 기록했습니다.")
		end

		write_c("CLEANUP", effects.off(), effects.off(), nil)

		return
	end

	local result = { blind = blind }

	start_steps("A2", a2_steps(ps5_pad, signatures, candidates, result), function ()
		finish_a2(result)
	end)

	if blind then
		say("경로 A2: 엔진 함수가 인자를 검사하지 않아 숫자 인자 후보를 하나씩 넣어 봅니다. 몇 초 동안 패드를 그대로 두세요.")
	else
		say("경로 A2 시험 중입니다. 결과가 나올 때까지 몇 초 동안 패드를 그대로 두세요.")
	end
end

commands.stop = function ()
	if probe.steps then
		end_steps("stop")
	elseif probe.hold then
		finish_hold()
	elseif probe.haptics then
		close_haptics("stop")
		say("열려 있던 진동 출력을 닫았습니다.")
	else
		say("진행 중인 시험이 없습니다.")
	end
end

commands.cov = function ()
	scan_coverage("command")
	report_coverage()
	say("G0-14: 훅 실행 횟수를 로그에 남겼습니다.")
end

commands.env = function ()
	check_environment()
	check_engine_pads()
	check_hid()
end

commands.done = function ()
	local average = probe.frames > 0 and probe.update_ms_total / probe.frames or 0

	-- The startup check runs before the game polls its pads, so connected is read again here.
	check_engine_pads()
	log("G0-13", "frames=%d update_avg_ms=%.4f update_max_ms=%.3f sweep_ms=%s", probe.frames, average,
		probe.update_ms_max, tostring(probe.sweep_ms))
	log("SUMMARY", "wrote_c=%s wrote_a=%s wrote_a2=%s haptics_played=%d leaked_io=%d update_errors=%d",
		tostring(probe.wrote_c), tostring(probe.wrote_a), tostring(probe.wrote_a2), probe.haptics_played, #state.leaked_io,
		probe.update_errors)
	report_coverage()
	say("진단 요약을 남겼습니다. 게임을 종료해도 됩니다.")
end

-- Once the update loop has switched itself off, nothing would run a test's later steps or poll
-- an open device, so only commands that finish at once are taken.
local COMMANDS_WHEN_DISABLED = { help = true, done = true }

mod:command("dtds", "DualSense stage 0 probe (/dtds help)", function (name, ...)
	name = name or "help"

	local handler = commands[name]

	if not handler then
		say("알 수 없는 명령입니다. /dtds help")

		return
	elseif probe.disabled and not COMMANDS_WHEN_DISABLED[name] then
		say("진단 모드가 오류로 멈춰 있어 이 명령을 받지 않습니다. 게임을 다시 시작하세요.")

		return
	end

	local ok, err = pcall(handler, ...)

	if not ok then
		log("ERROR", "command %s: %s", tostring(name), tostring(err))
		say("명령 실행 중 오류가 났습니다. 로그를 확인하세요.")
	end
end)

-- Lifecycle ------------------------------------------------------------------------------------

-- Stops the timers, switches off every effect the probe wrote and stops the haptics output.
-- Each step runs on its own, so one failure cannot skip the others. Path C goes first: it is the
-- path the probe controls.
local function release_all(reason)
	probe.hold = nil
	probe.verify = nil
	probe.steps = nil

	local steps = {
		{ "path C close", close_pad },
		{
			"path A off",
			function ()
				if probe.wrote_a then
					write_a(reason, "off", nil, nil)
				end
			end,
		},
		{
			"haptics close",
			function ()
				close_haptics(reason)
			end,
		},
	}

	for _, step in ipairs(steps) do
		local ok, err = pcall(step[2])

		if not ok then
			log("ERROR", "%s: %s failed: %s", reason, step[1], tostring(err))
		end
	end
end

local function managers_ready()
	local managers = rawget(_G, "Managers")

	return field(managers, "ui") ~= nil and field(managers, "input") ~= nil
end

local function update_body(dt)
	probe.time = probe.time + (dt or 0)

	if probe.pad then
		hid.poll(probe.pad)
	end

	local sweep_ms = 0

	if not probe.swept and try_sound_guard() and managers_ready() then
		sweep_ms = run_sweep() or 0
		probe.sweep_ms = sweep_ms
	end

	update_verify()
	update_hold()
	update_haptics()
	update_steps()

	return sweep_ms
end

mod.update = function (dt)
	if probe.disabled then
		return
	end

	local started = now_ms()
	local ok, sweep_ms = pcall(update_body, dt)
	local spent = now_ms() - started - (ok and sweep_ms or 0)

	probe.frames = probe.frames + 1
	probe.update_ms_total = probe.update_ms_total + spent

	if spent > probe.update_ms_max then
		probe.update_ms_max = spent
	end

	if not ok then
		probe.update_errors = probe.update_errors + 1

		log("ERROR", "update: %s", tostring(sweep_ms))

		if probe.update_errors >= MAX_UPDATE_ERRORS then
			probe.disabled = true

			log("ERROR", "probe update disabled after %d errors", probe.update_errors)
			release_all("DISABLED")
			say("진단 모드가 오류로 멈췄습니다. 트리거 효과를 껐습니다. 로그를 확인하세요.")
		end
	end
end

mod.on_game_state_changed = function (status, state_name)
	log("STATE", "%s %s", tostring(status), tostring(state_name))

	if status == "enter" then
		scan_coverage("state " .. tostring(state_name))
	end
end

mod.on_all_mods_loaded = function ()
	log("START", "dtds_probe stage 0")
	check_environment()
	check_engine_pads()
	check_hid()
	try_sound_guard()
	scan_coverage("load")
	say("DTDS 진단 모드가 켜졌습니다. 채팅창에 /dtds help")
end

mod.on_unload = function (exit_game)
	log("END", "unload exit_game=%s", tostring(exit_game))

	probe.disabled = true

	release_all("UNLOAD")
end
