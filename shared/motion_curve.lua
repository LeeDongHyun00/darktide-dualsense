-- Plays Wwise Motion style vibration clips on the DualSense's grip actuators. Pure Lua, no FFI.
--
-- The game's sound events describe rumble as Wwise Motion sources: Driver curves (0..1) that
-- time modulators move along over time, plus a make-up gain in dB. This module turns such a
-- clip into the pad's 4-channel USB audio, in the way Lofelt's NiceVibrations (MIT) turns a
-- haptic clip into gamepad rumble: the first curve (Driver A) drives the low frequency motor,
-- the second (Driver B) the high frequency motor.
--
-- Which motor Driver A and B feed in the game is not confirmed (Wwise refuses to write Motion
-- banks without a licence). A = low and B = high is the assumption; swap DRIVER_LOW and
-- DRIVER_HIGH if the pad says otherwise.
--
-- A clip is a table:
--   duration  seconds of one pass of the time modulator (required, > 0)
--   rate      playback rate of the modulator (default 1)
--   loops     passes before the clip ends (default 1)
--   gain_db   make-up gain in dB (default 0)
--   drivers   { A = points, B = points }, points = { { x_seconds, y, "lin" | "const" }, ... }
-- Driver curves are additive on a base of 0 and clamped to 0..1, as Wwise does for an
-- additive RTPC on a 0..1 property.
--
-- Returns a table: RATE, CHANNELS, LEFT_SLOT, RIGHT_SLOT, FULL_SCALE, LOW_HZ, HIGH_HZ,
-- evaluate, validate, length, frames, motors, render.

local RATE = 48000
local CHANNELS = 4
local LEFT_SLOT, RIGHT_SLOT = 2, 3 -- 0-based slots of channels 3 and 4 in an interleaved frame
local FULL_SCALE = 32767
local TWO_PI = 2 * math.pi

-- Carrier tones standing in for the two rumble motors. 80 Hz is the tone the stage 0 patterns
-- were felt with; the high one is a guess to tune on the pad.
local LOW_HZ = 80
local HIGH_HZ = 160

local DRIVER_LOW, DRIVER_HIGH = "A", "B"
local INTERPOLATIONS = { lin = true, const = true }

local function clamp01(value)
	if value ~= value then
		return 0
	end

	return math.max(0, math.min(1, value))
end

local MotionCurve = {
	RATE = RATE,
	CHANNELS = CHANNELS,
	LEFT_SLOT = LEFT_SLOT,
	RIGHT_SLOT = RIGHT_SLOT,
	FULL_SCALE = FULL_SCALE,
	LOW_HZ = LOW_HZ,
	HIGH_HZ = HIGH_HZ,
}

-- Value of a curve at x. Before the first point and after the last, the end values hold.
-- A point's interpolation shapes the segment that starts at it.
MotionCurve.evaluate = function (points, x)
	local count = #points

	if count == 0 then
		return 0
	end

	if x <= points[1][1] then
		return points[1][2]
	end

	for i = 1, count - 1 do
		local a, b = points[i], points[i + 1]

		if x < b[1] then
			if a[3] == "const" or b[1] == a[1] then
				return a[2]
			end

			return a[2] + (b[2] - a[2]) * (x - a[1]) / (b[1] - a[1])
		end
	end

	return points[count][2]
end

local function validate_points(name, points)
	if type(points) ~= "table" then
		return false, name .. ": points must be a table"
	end

	for i, point in ipairs(points) do
		if type(point[1]) ~= "number" or type(point[2]) ~= "number" then
			return false, string.format("%s: point %d needs numbers", name, i)
		end

		if not INTERPOLATIONS[point[3]] then
			return false, string.format("%s: point %d has unknown interpolation %s", name, i, tostring(point[3]))
		end

		if i > 1 and point[1] < points[i - 1][1] then
			return false, string.format("%s: point %d is earlier than the one before", name, i)
		end
	end

	return true
end

-- Returns true, or false and a reason. Clips come from parsed game files, so check them once
-- before playing.
MotionCurve.validate = function (clip)
	if type(clip) ~= "table" then
		return false, "clip must be a table"
	end

	if type(clip.duration) ~= "number" or not (clip.duration > 0) then
		return false, "duration must be a number above 0"
	end

	if clip.rate ~= nil and (type(clip.rate) ~= "number" or not (clip.rate > 0)) then
		return false, "rate must be a number above 0"
	end

	if clip.loops ~= nil and (type(clip.loops) ~= "number" or clip.loops < 1) then
		return false, "loops must be 1 or more"
	end

	if clip.gain_db ~= nil and type(clip.gain_db) ~= "number" then
		return false, "gain_db must be a number"
	end

	if type(clip.drivers) ~= "table" then
		return false, "drivers must be a table"
	end

	for name, points in pairs(clip.drivers) do
		local ok, reason = validate_points("driver " .. tostring(name), points)

		if not ok then
			return false, reason
		end
	end

	return true
end

-- Seconds the clip plays for.
MotionCurve.length = function (clip)
	return clip.duration * (clip.loops or 1) / (clip.rate or 1)
end

MotionCurve.frames = function (clip)
	return math.floor(MotionCurve.length(clip) * RATE + 0.5)
end

local function driver_at(clip, name, x)
	local points = clip.drivers[name]

	return points and clamp01(MotionCurve.evaluate(points, x)) or 0
end

-- Low and high motor levels (0..1) at t seconds into the clip.
MotionCurve.motors = function (clip, t)
	if t < 0 or t > MotionCurve.length(clip) then
		return 0, 0
	end

	-- Position inside the current pass of the time modulator.
	local x = math.min(t * (clip.rate or 1), clip.duration * (clip.loops or 1))
	if x < clip.duration * (clip.loops or 1) then
		x = x % clip.duration
	else
		x = clip.duration
	end

	local gain = 10 ^ ((clip.gain_db or 0) / 20)

	return clamp01(driver_at(clip, DRIVER_LOW, x) * gain), clamp01(driver_at(clip, DRIVER_HIGH, x) * gain)
end

local function to_sample(value)
	local scaled = math.floor(value * FULL_SCALE + 0.5)

	return math.max(-FULL_SCALE, math.min(FULL_SCALE, scaled))
end

-- Fills out[0 .. count * CHANNELS - 1] with interleaved 16-bit values for frames
-- first .. first + count - 1 of the clip and returns count. Frames past the clip's end are
-- silent. The carriers' phase follows the frame number, so pieces join without clicks.
-- out may be an FFI int16_t array or a plain table.
MotionCurve.render = function (clip, out, first, count)
	for i = 0, count - 1 do
		local t = (first + i) / RATE
		local low, high = MotionCurve.motors(clip, t)
		local base = i * CHANNELS

		out[base] = 0
		out[base + 1] = 0
		out[base + LEFT_SLOT] = low > 0 and to_sample(low * math.sin(TWO_PI * LOW_HZ * t)) or 0
		out[base + RIGHT_SLOT] = high > 0 and to_sample(high * math.sin(TWO_PI * HIGH_HZ * t)) or 0
	end

	return count
end

return MotionCurve
