-- Test waveforms for the DualSense's haptic actuators (stage 0, G0-15). Pure Lua, no FFI.
-- Over USB the pad is a 4-channel speaker: channels 1 and 2 feed its speaker and headset jack,
-- channels 3 and 4 drive the left and right actuators. render() fills only channels 3 and 4.
--
-- The patterns answer four questions by hand: does each side respond on its own, which
-- frequencies the actuators carry best, whether the strength follows the signal, and whether
-- game-like pulses (shots, a hit) feel distinct.
--
-- Returns a table: RATE, CHANNELS, LEFT_SLOT, RIGHT_SLOT, PATTERNS, frames(pattern),
-- render(pattern, out).

local RATE = 48000
local CHANNELS = 4
local LEFT_SLOT, RIGHT_SLOT = 2, 3 -- 0-based slots of channels 3 and 4 in an interleaved frame
local FULL_SCALE = 32767
local FADE_S = 0.01
local TWO_PI = 2 * math.pi

local function tone(frequency, amplitude)
	return function (t)
		return amplitude * math.sin(TWO_PI * frequency * t)
	end
end

-- An exponentially decaying sine: one shot or one hit.
local function burst(frequency, amplitude, tau_s)
	return function (t)
		return amplitude * math.exp(-t / tau_s) * math.sin(TWO_PI * frequency * t)
	end
end

-- A logarithmic sweep from f0 to f1 Hz over length seconds.
local function sweep(f0, f1, length, amplitude)
	local rate = math.log(f1 / f0) / length

	return function (t)
		return amplitude * math.sin(TWO_PI * f0 * (math.exp(rate * t) - 1) / rate)
	end
end

-- Ramps in and out over FADE_S, so a tone neither starts nor stops with a click.
local function faded(length, signal)
	return function (t)
		local gain = math.min(1, t / FADE_S, (length - t) / FADE_S)

		return gain > 0 and gain * signal(t) or 0
	end
end

local function repeating(period, signal)
	return function (t)
		return signal(t % period)
	end
end

-- Plays { seconds, signal } segments one after another. A segment without a signal is silence.
local function sequence(segments)
	return function (t)
		local start = 0

		for _, segment in ipairs(segments) do
			local length, signal = segment[1], segment[2]

			if t < start + length then
				return signal and signal(t - start) or 0
			end

			start = start + length
		end

		return 0
	end
end

local function sum(a, b)
	return function (t)
		return a(t) + b(t)
	end
end

local function gated_tone(length, frequency, amplitude)
	return faded(length, tone(frequency, amplitude))
end

local SHOT = burst(150, 1.0, 0.025)
local HIT = sum(burst(72, 0.75, 0.12), burst(235, 0.25, 0.04))
local SWEEP = faded(2.5, sweep(40, 320, 2.5, 0.7))

local PATTERNS = {
	{ name = "left_80hz", seconds = 0.6, text = "왼쪽 손잡이만, 80 Hz 0.6초", left = gated_tone(0.6, 80, 0.8) },
	{ name = "right_80hz", seconds = 0.6, text = "오른쪽 손잡이만, 80 Hz 0.6초", right = gated_tone(0.6, 80, 0.8) },
	{
		name = "sweep_40_320hz",
		seconds = 2.5,
		text = "양쪽, 2.5초 동안 40 Hz에서 320 Hz로 높아짐. 어디쯤이 가장 센지",
		left = SWEEP,
		right = SWEEP,
	},
	{
		-- Rising steps, each double the one before. Measured with the pad's accelerometer outside
		-- the game (2026-12-10): through a raw stream the actuator grows in proportion to the
		-- signal up to full scale, about 300, 610, 1280 and 2280 counts for these steps. Through
		-- winmm, Windows' audio enhancements on the test PC ran an automatic level control: every
		-- step from 16% up came out at about 2200, and a strong tone weakened the next ones for
		-- seconds, which is why the earlier "50% then 2/4/8%" steps were barely felt in the game.
		-- So each step should feel clearly stronger than the last through the raw stream, and
		-- about the same through winmm with enhancements on.
		name = "ladder_150hz",
		seconds = 2.325,
		text = "오른쪽, 150 Hz를 12.5%·25%·50%·100% 차례로. 단계마다 세지는지",
		right = sequence({
			{ 0.3, gated_tone(0.3, 150, 0.125) },
			{ 0.375 },
			{ 0.3, gated_tone(0.3, 150, 0.25) },
			{ 0.375 },
			{ 0.3, gated_tone(0.3, 150, 0.5) },
			{ 0.375 },
			{ 0.3, gated_tone(0.3, 150, 1.0) },
		}),
	},
	{ name = "autofire_10hz", seconds = 1.5, text = "오른쪽, 초당 10발 연사 흉내 1.5초", right = repeating(0.1, SHOT) },
	{ name = "hit", seconds = 0.5, text = "양쪽, 묵직한 타격 한 번", left = HIT, right = HIT },
}

local function to_sample(value)
	if value ~= value then
		return 0
	end

	local scaled = math.floor(value * FULL_SCALE + 0.5)

	return math.max(-FULL_SCALE, math.min(FULL_SCALE, scaled))
end

local HapticWave = {
	RATE = RATE,
	CHANNELS = CHANNELS,
	LEFT_SLOT = LEFT_SLOT,
	RIGHT_SLOT = RIGHT_SLOT,
	PATTERNS = PATTERNS,
}

HapticWave.frames = function (pattern)
	return math.floor(pattern.seconds * RATE + 0.5)
end

-- Fills out[0 .. frames * CHANNELS - 1] with interleaved 16-bit values and returns the frame
-- count. out may be an FFI int16_t array or a plain table.
HapticWave.render = function (pattern, out)
	local frames = HapticWave.frames(pattern)
	local left, right = pattern.left, pattern.right

	for i = 0, frames - 1 do
		local t = i / RATE
		local base = i * CHANNELS

		out[base] = 0
		out[base + 1] = 0
		out[base + LEFT_SLOT] = left and to_sample(left(t)) or 0
		out[base + RIGHT_SLOT] = right and to_sample(right(t)) or 0
	end

	return frames
end

return HapticWave
