-- Tests for the trigger effect encoder and validator.
-- Run: luajit tests/effects_test.lua
--
-- Vector sources: "hardware" means the DualSense reported the effect back in its input report
-- (stage 0, G0-10); "layout" means derived by hand from the documented byte layout.

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("effects")
local Effects = dofile(t.root .. "/shared/effects.lua")
local MODE = Effects.MODE

local function check(name, condition, detail)
	t.check(condition, name, detail)
end

local function expect(name, mode, params, want_status, want_hex, want_reason)
	local status, bytes, reason = Effects.encode(mode, params)
	local hex = Effects.hex(bytes)
	local ok = status == want_status
		and (want_hex == nil or hex == want_hex)
		and (want_reason == nil or reason == want_reason)
		and #bytes == Effects.EFFECT_LENGTH

	check(name, ok, string.format("got %s [%s] %s", status, hex, tostring(reason)))
end

local OFF = "05 00 00 00 00 00 00 00 00 00 00"

-- off
expect("off ignores params", MODE.off, nil, "off", OFF)

-- feedback: position 0-9, strength 0-8, strength 0 is Off
expect("feedback(3,4) hardware", MODE.feedback, { 3, 4 }, "effect", "21 F8 03 00 B6 6D 1B 00 00 00 00")
expect("feedback(5,8) layout", MODE.feedback, { 5, 8 }, "effect", "21 E0 03 00 80 FF 3F 00 00 00 00")
expect("feedback(0,1) layout", MODE.feedback, { 0, 1 }, "effect", "21 FF 03 00 00 00 00 00 00 00 00")
expect("feedback strength 0 is off", MODE.feedback, { 3, 0 }, "off", OFF)
expect("feedback position 10 invalid", MODE.feedback, { 10, 4 }, "invalid", OFF, "position")
expect("feedback strength 9 invalid", MODE.feedback, { 3, 9 }, "invalid", OFF, "strength")
expect("feedback fractional strength invalid", MODE.feedback, { 3, 2.5 }, "invalid", OFF, "strength")
expect("feedback missing value invalid", MODE.feedback, { 3 }, "invalid", OFF, "strength")

-- weapon: start 2-7, end start+1..8, strength 0-8, strength 0 is Off
expect("weapon(2,5,6) layout", MODE.weapon, { 2, 5, 6 }, "effect", "25 24 00 05 00 00 00 00 00 00 00")
expect("weapon(7,8,8) layout", MODE.weapon, { 7, 8, 8 }, "effect", "25 80 01 07 00 00 00 00 00 00 00")
expect("weapon strength 0 is off", MODE.weapon, { 2, 5, 0 }, "off", OFF)
expect("weapon start 1 invalid", MODE.weapon, { 1, 5, 4 }, "invalid", OFF, "start_position")
expect("weapon start 8 invalid", MODE.weapon, { 8, 9, 4 }, "invalid", OFF, "start_position")
expect("weapon end equal to start invalid", MODE.weapon, { 3, 3, 4 }, "invalid", OFF, "end_position")
expect("weapon end 9 invalid", MODE.weapon, { 3, 9, 4 }, "invalid", OFF, "end_position")

-- vibration: position 0-9, amplitude 0-8, frequency 0-255; amplitude or frequency 0 is Off
expect("vibration(2,8,30) layout", MODE.vibration, { 2, 8, 30 }, "effect", "26 FC 03 C0 FF FF 3F 00 00 1E 00")
expect("vibration float frequency rounds", MODE.vibration, { 2, 8, 1 / 0.12 }, "effect", "26 FC 03 C0 FF FF 3F 00 00 08 00")
expect("vibration frequency 0 is off", MODE.vibration, { 2, 4, 0 }, "off", OFF)
expect("vibration amplitude 0 is off", MODE.vibration, { 2, 0, 30 }, "off", OFF)
expect("vibration frequency 256 invalid", MODE.vibration, { 2, 4, 256 }, "invalid", OFF, "frequency")
expect("vibration negative frequency invalid", MODE.vibration, { 2, 4, -1 }, "invalid", OFF, "frequency")
expect("vibration fractional amplitude invalid", MODE.vibration, { 2, 4.5, 30 }, "invalid", OFF, "amplitude")

-- multi_position_feedback: ten zones 0-8, all zero is Off
expect("multi feedback last zone", MODE.multi_position_feedback, { 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 }, "effect", "21 00 02 00 00 00 00 00 00 00 00")
expect("multi feedback all zero is off", MODE.multi_position_feedback, { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, "off", OFF)
expect("multi feedback nine zones invalid", MODE.multi_position_feedback, { 1, 1, 1, 1, 1, 1, 1, 1, 1 }, "invalid", OFF, "strength_list")
expect("multi feedback level 9 invalid", MODE.multi_position_feedback, { 0, 0, 0, 0, 0, 0, 0, 0, 0, 9 }, "invalid", OFF, "strength_list")

-- slope_feedback: start 0-8, end start+1..9, both strengths 1-8
expect("slope(0,9,1,5) layout", MODE.slope_feedback, { 0, 9, 1, 5 }, "effect", "21 FF 03 40 22 6D 24 00 00 00 00")
expect("slope start strength 0 invalid", MODE.slope_feedback, { 0, 9, 0, 5 }, "invalid", OFF, "start_strength")
expect("slope end strength 0 invalid", MODE.slope_feedback, { 0, 9, 1, 0 }, "invalid", OFF, "end_strength")
expect("slope end not after start invalid", MODE.slope_feedback, { 5, 5, 1, 5 }, "invalid", OFF, "end_position")
expect("slope start 9 invalid", MODE.slope_feedback, { 9, 9, 1, 5 }, "invalid", OFF, "start_position")

-- multi_position_vibration: frequency 0-255, ten zones 0-8; frequency 0 or all zero is Off
expect("multi vibration layout", MODE.multi_position_vibration, { 20, { 0, 0, 0, 0, 0, 0, 0, 0, 0, 8 } }, "effect", "26 00 02 00 00 00 38 00 00 14 00")
expect("multi vibration frequency 0 is off", MODE.multi_position_vibration, { 0, { 1, 1, 1, 1, 1, 1, 1, 1, 1, 1 } }, "off", OFF)
expect("multi vibration all zero is off", MODE.multi_position_vibration, { 20, { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 } }, "off", OFF)
expect("multi vibration bad list invalid", MODE.multi_position_vibration, { 20, { 1, 1 } }, "invalid", OFF, "amplitude_list")

-- mode and params guards
expect("unknown mode invalid", 99, { 1 }, "invalid", OFF, "mode")
expect("missing params invalid", MODE.feedback, nil, "invalid", OFF, "params")

-- encode always returns a fresh table
do
	local _, first = Effects.encode(MODE.off)
	local _, second = Effects.encode(MODE.off)

	first[1] = 0xFF
	check("off bytes are not shared", second[1] == 0x05)
end

-- copy_params is a deep copy
do
	local source = { 20, { 1, 2, 3 } }
	local copy = Effects.copy_params(source)

	source[2][1] = 9
	check("copy_params deep copy", copy[2][1] == 1 and copy ~= source and copy[2] ~= source[2])
	check("copy_params passes non-tables", Effects.copy_params(nil) == nil and Effects.copy_params(5) == 5)
end

-- describe
check("describe weapon", Effects.describe(MODE.weapon, { 2, 5, 6 }) == "weapon(2,5,6)")
check("describe nested", Effects.describe(MODE.multi_position_vibration, { 20, { 1, 2 } }) == "multi_position_vibration(20,{1,2})")
check("describe off", Effects.describe(MODE.off) == "off()")

-- USB output report: only trigger flags and trigger fields are set
do
	local _, right = Effects.encode(MODE.feedback, { 3, 4 })
	local report = Effects.usb_report(48, right, nil)

	check("report length", #report == 48)
	check("report id and flags", report[1] == 0x02 and report[2] == 0x04)
	check("report right effect at byte 11", Effects.hex(report, 12, 22) == "21 F8 03 00 B6 6D 1B 00 00 00 00")
	check("report left untouched", Effects.hex(report, 23, 33) == "00 00 00 00 00 00 00 00 00 00 00")

	local both = Effects.usb_report(48, Effects.off(), Effects.off())

	check("report both flags", both[2] == 0x0C and both[12] == 0x05 and both[23] == 0x05)

	local other = 0

	for i = 3, 48 do
		if (i < 12 or i > 33) and report[i] ~= 0 then
			other = other + 1
		end
	end

	check("report other fields zero", other == 0)
end

t.finish()
