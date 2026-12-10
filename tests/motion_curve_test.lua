-- Tests for the Motion curve player (shared/motion_curve.lua).
-- Run: luajit tests/motion_curve_test.lua <repo_root>
--
-- The clips below are made up for the tests. They copy only the shape of the data the game
-- keeps (time modulators driving Driver A/B curves), not any of the game's own values.

local repo_root = arg[1] or "."
local MotionCurve = dofile(repo_root .. "/shared/motion_curve.lua")

local passed, failed = 0, 0

local function check(name, condition, detail)
	if condition then
		passed = passed + 1
	else
		failed = failed + 1
		print("FAIL " .. name .. (detail and (": " .. detail) or ""))
	end
end

local function near(a, b, eps)
	return math.abs(a - b) <= (eps or 1e-6)
end

local function check_near(name, got, want, eps)
	check(name, near(got, want, eps), string.format("got %s want %s", tostring(got), tostring(want)))
end

-- evaluate: linear and constant segments, ends held
do
	local ramp = { { 0, 0, "lin" }, { 1, 1, "lin" } }
	check_near("lin start", MotionCurve.evaluate(ramp, 0), 0)
	check_near("lin middle", MotionCurve.evaluate(ramp, 0.25), 0.25)
	check_near("lin holds last value after end", MotionCurve.evaluate(ramp, 5), 1)
	check_near("lin holds first value before start", MotionCurve.evaluate(ramp, -1), 0)

	local step = { { 0, 0.2, "const" }, { 0.5, 0.8, "lin" } }
	check_near("const holds until next point", MotionCurve.evaluate(step, 0.49), 0.2)
	check_near("const jumps at next point", MotionCurve.evaluate(step, 0.5), 0.8)

	check_near("empty curve is zero", MotionCurve.evaluate({}, 0.3), 0)
end

-- validate: rejects broken clips with a reason
do
	local ok, reason = MotionCurve.validate({ duration = 0, drivers = {} })
	check("rejects zero duration", not ok and reason ~= nil)

	ok, reason = MotionCurve.validate({ duration = 1, drivers = { A = { { 1, 0, "lin" }, { 0, 1, "lin" } } } })
	check("rejects unsorted points", not ok and reason ~= nil)

	ok, reason = MotionCurve.validate({ duration = 1, drivers = { A = { { 0, 0, "cubic" } } } })
	check("rejects unknown interpolation", not ok and reason ~= nil)

	ok = MotionCurve.validate({ duration = 0.5, drivers = { A = { { 0, 1, "const" }, { 0.5, 1, "lin" } } } })
	check("accepts a valid clip", ok)
end

-- motors: Driver A drives the low motor, B the high motor, additive on 0 and clamped to 0..1
do
	local clip = {
		duration = 1,
		drivers = {
			A = { { 0, 1, "lin" }, { 1, -1, "lin" } },
			B = { { 0, 2, "const" }, { 1, 2, "lin" } },
		},
	}
	local low, high = MotionCurve.motors(clip, 0.25)
	check_near("low follows Driver A", low, 0.5)
	check_near("high is clamped to 1", high, 1)

	low = MotionCurve.motors(clip, 0.75)
	check_near("negative driver value clamps to 0", low, 0)

	low, high = MotionCurve.motors(clip, 1.01)
	check("clip is silent after its length", low == 0 and high == 0)
end

-- gain: MakeUpGain in dB scales both motors; -96 dB is effectively off
do
	local clip = { duration = 1, gain_db = -6, drivers = { A = { { 0, 1, "const" }, { 1, 1, "lin" } } } }
	check_near("-6 dB is about half", MotionCurve.motors(clip, 0.5), 10 ^ (-6 / 20))

	clip.gain_db = -96
	check("-96 dB is below 0.0001", MotionCurve.motors(clip, 0.5) < 1e-4)

	clip.gain_db = 10
	check_near("positive gain still clamps to 1", MotionCurve.motors(clip, 0.5), 1)
end

-- time modulator: playback rate speeds the curve up, loops repeat it, then it stops
do
	local clip = {
		duration = 1,
		rate = 2,
		loops = 3,
		drivers = { A = { { 0, 0, "lin" }, { 1, 1, "lin" } } },
	}
	check_near("rate 2 plays the curve twice as fast", MotionCurve.motors(clip, 0.25), 0.5)
	check_near("second loop restarts the curve", MotionCurve.motors(clip, 0.75), 0.5)
	check_near("length is duration * loops / rate", MotionCurve.length(clip), 1.5)
	check("silent after the last loop", MotionCurve.motors(clip, 1.6) == 0)
end

-- render: low motor goes to the left actuator at LOW_HZ, high motor to the right at HIGH_HZ
do
	local clip = {
		duration = 0.1,
		drivers = {
			A = { { 0, 1, "const" }, { 0.1, 1, "lin" } },
		},
	}
	local channels, left, right = MotionCurve.CHANNELS, MotionCurve.LEFT_SLOT, MotionCurve.RIGHT_SLOT
	local out = {}
	local frames = MotionCurve.render(clip, out, 0, MotionCurve.frames(clip))

	check("frame count matches length", frames == math.floor(0.1 * MotionCurve.RATE + 0.5))

	local peak_left, peak_right, speaker = 0, 0, 0
	for i = 0, frames - 1 do
		peak_left = math.max(peak_left, math.abs(out[i * channels + left]))
		peak_right = math.max(peak_right, math.abs(out[i * channels + right]))
		speaker = math.max(speaker, math.abs(out[i * channels]), math.abs(out[i * channels + 1]))
	end

	check("left actuator carries Driver A", peak_left > 0.9 * MotionCurve.FULL_SCALE, tostring(peak_left))
	check("right actuator is silent without Driver B", peak_right == 0)
	check("speaker channels stay silent", speaker == 0)

	-- Count zero crossings on the left to check the carrier frequency.
	local crossings, previous = 0, out[left]
	for i = 1, frames - 1 do
		local value = out[i * channels + left]
		if (previous < 0) ~= (value < 0) then
			crossings = crossings + 1
		end
		previous = value
	end
	local hz = crossings / 2 / 0.1
	check("left carrier is LOW_HZ", math.abs(hz - MotionCurve.LOW_HZ) <= 10, string.format("%.1f Hz", hz))
end

-- render in pieces gives the same samples as one call (streaming into a ring buffer)
do
	local clip = { duration = 0.05, drivers = { B = { { 0, 0, "lin" }, { 0.05, 1, "lin" } } } }
	local total = MotionCurve.frames(clip)
	local whole, pieces = {}, {}
	MotionCurve.render(clip, whole, 0, total)

	local half = math.floor(total / 2)
	local first = {}
	MotionCurve.render(clip, first, 0, half)
	local second = {}
	MotionCurve.render(clip, second, half, total - half)

	for i = 0, half * MotionCurve.CHANNELS - 1 do
		pieces[i] = first[i]
	end
	for i = 0, (total - half) * MotionCurve.CHANNELS - 1 do
		pieces[half * MotionCurve.CHANNELS + i] = second[i]
	end

	local same = true
	for i = 0, total * MotionCurve.CHANNELS - 1 do
		if whole[i] ~= pieces[i] then
			same = false
			break
		end
	end
	check("rendering in pieces matches one call", same)

	local past = {}
	local frames = MotionCurve.render(clip, past, total + 10, 5)
	check("rendering past the end writes silence", frames == 5 and past[MotionCurve.RIGHT_SLOT] == 0)
end

print(string.format("motion_curve_test: %d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
