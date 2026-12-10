-- DualSense adaptive trigger effects: per-mode validation and 11-byte encoding.
-- Byte layouts and valid ranges follow Nielk1's TriggerEffectGenerator (MIT), the public
-- reference for Sony's effect formats. Pure Lua with the LuaJIT bit library, shared by the
-- in-game probe and the offline tools and tests.

local bit = rawget(_G, "bit") or require("bit")

local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift
local floor = math.floor

local EFFECT_LENGTH = 11
local ZONE_COUNT = 10
local MAX_STRENGTH = 8
local MAX_FREQUENCY = 255

local CODE_OFF = 0x05
local CODE_FEEDBACK = 0x21
local CODE_WEAPON = 0x25
local CODE_VIBRATION = 0x26

-- USB output report 0x02: enable flags in byte 1, right effect at byte 11, left at byte 22 (0-based).
local USB_OUTPUT_REPORT_ID = 0x02
local FLAG_RIGHT_TRIGGER = 0x04
local FLAG_LEFT_TRIGGER = 0x08
local RIGHT_EFFECT_OFFSET = 11
local LEFT_EFFECT_OFFSET = 22

-- Mode numbers as the game's HapticTriggerSettings.effect_mode defines them.
local MODE = {
	off = 0,
	feedback = 1,
	weapon = 2,
	vibration = 3,
	multi_position_feedback = 4,
	slope_feedback = 5,
	multi_position_vibration = 6,
}

local MODE_NAME = {}

for name, id in pairs(MODE) do
	MODE_NAME[id] = name
end

local function is_int_in(value, low, high)
	return type(value) == "number" and value == floor(value) and value >= low and value <= high
end

local function off_bytes()
	return { CODE_OFF, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
end

-- Packs ten zone levels (0..8) into the active-zone mask and the 3-bit level fields.
-- A zone is active when its level is above 0.
local function zone_bytes(code, levels, frequency)
	local active, packed = 0, 0

	for zone = 0, ZONE_COUNT - 1 do
		local level = levels[zone + 1]

		if level > 0 then
			active = bor(active, lshift(1, zone))
			packed = bor(packed, lshift(level - 1, 3 * zone))
		end
	end

	local bytes = off_bytes()

	bytes[1] = code
	bytes[2] = band(active, 0xFF)
	bytes[3] = band(rshift(active, 8), 0xFF)
	bytes[4] = band(packed, 0xFF)
	bytes[5] = band(rshift(packed, 8), 0xFF)
	bytes[6] = band(rshift(packed, 16), 0xFF)
	bytes[7] = band(rshift(packed, 24), 0xFF)

	if frequency then
		bytes[10] = frequency
	end

	return bytes
end

local function levels_from(position, level)
	local levels = {}

	for zone = 0, ZONE_COUNT - 1 do
		levels[zone + 1] = zone >= position and level or 0
	end

	return levels
end

-- The reference generator uses C# Math.Round, which rounds half to even.
local function round_half_even(value)
	local whole = floor(value)
	local fraction = value - whole

	if fraction > 0.5 then
		return whole + 1
	elseif fraction < 0.5 then
		return whole
	end

	return whole % 2 == 0 and whole or whole + 1
end

local function slope_levels(start_zone, end_zone, start_strength, end_strength)
	local levels = levels_from(ZONE_COUNT, 0)
	local slope = (end_strength - start_strength) / (end_zone - start_zone)

	for zone = start_zone, ZONE_COUNT - 1 do
		if zone <= end_zone then
			levels[zone + 1] = round_half_even(start_strength + slope * (zone - start_zone))
		else
			levels[zone + 1] = end_strength
		end
	end

	return levels
end

-- The game passes vibration frequency as a float (1 / auto_fire_time). The PS5 engine's
-- integer conversion is unknown; round half up until a PS5 sample says otherwise.
local function round_frequency(value)
	if type(value) ~= "number" or value < 0 then
		return nil
	end

	return floor(value + 0.5)
end

local function zone_list_valid(levels)
	if type(levels) ~= "table" or #levels ~= ZONE_COUNT then
		return false
	end

	for zone = 1, ZONE_COUNT do
		if not is_int_in(levels[zone], 0, MAX_STRENGTH) then
			return false
		end
	end

	return true
end

local function all_zero(levels)
	for zone = 1, ZONE_COUNT do
		if levels[zone] ~= 0 then
			return false
		end
	end

	return true
end

local function invalid(reason)
	return "invalid", off_bytes(), reason
end

local validators = {}

validators[MODE.off] = function ()
	return "off", off_bytes()
end

validators[MODE.feedback] = function (params)
	local position, strength = params[1], params[2]

	if not is_int_in(position, 0, 9) then
		return invalid("position")
	elseif not is_int_in(strength, 0, MAX_STRENGTH) then
		return invalid("strength")
	elseif strength == 0 then
		return "off", off_bytes()
	end

	return "effect", zone_bytes(CODE_FEEDBACK, levels_from(position, strength))
end

validators[MODE.weapon] = function (params)
	local start_zone, end_zone, strength = params[1], params[2], params[3]

	if not is_int_in(start_zone, 2, 7) then
		return invalid("start_position")
	elseif not is_int_in(end_zone, 0, 8) or end_zone <= start_zone then
		return invalid("end_position")
	elseif not is_int_in(strength, 0, MAX_STRENGTH) then
		return invalid("strength")
	elseif strength == 0 then
		return "off", off_bytes()
	end

	local zones = bor(lshift(1, start_zone), lshift(1, end_zone))
	local bytes = off_bytes()

	bytes[1] = CODE_WEAPON
	bytes[2] = band(zones, 0xFF)
	bytes[3] = band(rshift(zones, 8), 0xFF)
	bytes[4] = strength - 1

	return "effect", bytes
end

validators[MODE.vibration] = function (params)
	local position, amplitude = params[1], params[2]
	local frequency = round_frequency(params[3])

	if not is_int_in(position, 0, 9) then
		return invalid("position")
	elseif not is_int_in(amplitude, 0, MAX_STRENGTH) then
		return invalid("amplitude")
	elseif not frequency or frequency > MAX_FREQUENCY then
		return invalid("frequency")
	elseif amplitude == 0 or frequency == 0 then
		return "off", off_bytes()
	end

	return "effect", zone_bytes(CODE_VIBRATION, levels_from(position, amplitude), frequency)
end

validators[MODE.multi_position_feedback] = function (params)
	if not zone_list_valid(params) then
		return invalid("strength_list")
	elseif all_zero(params) then
		return "off", off_bytes()
	end

	return "effect", zone_bytes(CODE_FEEDBACK, params)
end

validators[MODE.slope_feedback] = function (params)
	local start_zone, end_zone, start_strength, end_strength = params[1], params[2], params[3], params[4]

	if not is_int_in(start_zone, 0, 8) then
		return invalid("start_position")
	elseif not is_int_in(end_zone, 0, 9) or end_zone <= start_zone then
		return invalid("end_position")
	elseif not is_int_in(start_strength, 1, MAX_STRENGTH) then
		return invalid("start_strength")
	elseif not is_int_in(end_strength, 1, MAX_STRENGTH) then
		return invalid("end_strength")
	end

	return "effect", zone_bytes(CODE_FEEDBACK, slope_levels(start_zone, end_zone, start_strength, end_strength))
end

validators[MODE.multi_position_vibration] = function (params)
	local frequency = round_frequency(params[1])
	local amplitudes = params[2]

	if not frequency or frequency > MAX_FREQUENCY then
		return invalid("frequency")
	elseif not zone_list_valid(amplitudes) then
		return invalid("amplitude_list")
	elseif frequency == 0 or all_zero(amplitudes) then
		return "off", off_bytes()
	end

	return "effect", zone_bytes(CODE_VIBRATION, amplitudes, frequency)
end

local Effects = {
	MODE = MODE,
	MODE_NAME = MODE_NAME,
	EFFECT_LENGTH = EFFECT_LENGTH,
}

-- Returns status, bytes, reason. status is "effect", "off" (a documented Off case) or
-- "invalid"; bytes is always a valid 11-byte effect (Off when invalid).
Effects.encode = function (mode, params)
	local validate = validators[mode]

	if not validate then
		return invalid("mode")
	elseif mode ~= MODE.off and type(params) ~= "table" then
		return invalid("params")
	end

	return validate(params)
end

Effects.off = off_bytes

-- Effect type the pad reports in its status for an encoded effect (G0-10): multi-position and
-- slope effects share the feedback and vibration codes, so they report as those types.
local STATUS_EFFECT = { [CODE_OFF] = 0, [CODE_FEEDBACK] = 1, [CODE_WEAPON] = 2, [CODE_VIBRATION] = 3 }

Effects.status_effect = function (bytes)
	return type(bytes) == "table" and STATUS_EFFECT[bytes[1]] or nil
end

-- The game reuses its parameter tables between calls, so values are copied on receipt.
Effects.copy_params = function (params)
	if type(params) ~= "table" then
		return params
	end

	local copy = {}

	for key, value in pairs(params) do
		copy[key] = Effects.copy_params(value)
	end

	return copy
end

local function list_text(values)
	local parts = {}

	for i = 1, #values do
		local value = values[i]

		parts[i] = type(value) == "table" and "{" .. list_text(value) .. "}" or tostring(value)
	end

	return table.concat(parts, ",")
end

Effects.describe = function (mode, params)
	local name = MODE_NAME[mode] or tostring(mode)

	return string.format("%s(%s)", name, type(params) == "table" and list_text(params) or "")
end

Effects.hex = function (bytes, first, last)
	local parts = {}

	for i = first or 1, last or #bytes do
		parts[#parts + 1] = string.format("%02X", bytes[i])
	end

	return table.concat(parts, " ")
end

-- Builds a USB output report that touches only the trigger fields. Pass nil for a side to
-- leave that trigger as it is.
Effects.usb_report = function (length, right, left)
	local report = {}

	for i = 1, length do
		report[i] = 0
	end

	local flags = 0

	if right then
		flags = flags + FLAG_RIGHT_TRIGGER

		for i = 1, EFFECT_LENGTH do
			report[RIGHT_EFFECT_OFFSET + i] = right[i]
		end
	end

	if left then
		flags = flags + FLAG_LEFT_TRIGGER

		for i = 1, EFFECT_LENGTH do
			report[LEFT_EFFECT_OFFSET + i] = left[i]
		end
	end

	report[1] = USB_OUTPUT_REPORT_ID
	report[2] = flags

	return report
end

return Effects
