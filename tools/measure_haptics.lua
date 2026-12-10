-- Measures how strongly the DualSense's right grip actuator moves the pad, using the pad's own
-- accelerometer and gyro. Plays sine tones on audio channel 4 (the right actuator) through the
-- probe's output modules and reads USB input reports at the same time. Read-only on HID: the
-- pad is opened for reading and nothing is written to it.
--
-- Run from the repository root with the same LuaJIT as tests/probe_smoke_test.lua, the pad on
-- USB and lying still on a desk. It vibrates for 10 to 30 seconds. Arguments in any order:
--   luajit tools/measure_haptics.lua [plan] [raw|winmm] [samples.csv]
-- raw (default): a WASAPI raw stream, which skips Windows' audio enhancements (wasapi.lua).
-- winmm: the stream the probe used before 2026-12-10, which the enhancements process.
-- Plans:
-- coarse:   150 Hz and 80 Hz at 3..100%, then 40..320 Hz at 50%.
-- fine:     150 Hz at 1.5..16% and 100%, 80 Hz at 3..35%, 200 Hz at 3..25%.
-- levels:   150 Hz and 80 Hz at 4..100%, rising.
-- ladder:   the probe's haptics pattern 4, 150 Hz at 12.5%, 25%, 50% and 100%, played twice.
-- recovery: 150 Hz 25% probes after silence and at growing delays after a 100% tone, to see
--           whether a strong tone weakens the ones after it and for how long.
-- Each read waits for the next input report. If the pad stops reporting (unplugged, another
-- program holding it), the script waits too: stop it with Ctrl+C.
--
-- Prints, per tone, the RMS of the accel and gyro deviation from the tone's mean (acc_rms,
-- gyr_rms) and of the change between consecutive reports (acc_diff, gyr_diff, which ignores
-- slow hand motion). Values are raw sensor counts. At a fixed frequency they compare strengths;
-- across frequencies they also carry the sensor's own filtering and the 250 Hz report rate
-- (125 Hz and 250 Hz tones alias badly).
--
-- On the test PC (2026-12-10) raw grew in proportion to the signal up to full scale (150 Hz:
-- 25% about 610, 50% about 1280, 100% about 2280; recovery flat). winmm went through an
-- automatic level control: 4% came out near 980, everything from 16% up near 2200, and a 25%
-- probe 0.2 s after a 100% tone near 1300, back to full only after about 2 s. The "knee near 10%"
-- noted from stage 0 run 2 was that level control, not the actuator.

local ffi = require("ffi")

local ROOT = (arg[0]:match("^(.*)[/\\]tools[/\\][^/\\]+$") or ".") .. "/"
local PROBE_DIR = ROOT .. "probe/dtds_probe/scripts/mods/dtds_probe/probe/"
local SHARED_DIR = ROOT .. "shared/"
local PLAN_NAME, BACKEND, SAMPLES_CSV = "coarse", "raw", nil

for _, value in ipairs(arg) do
	if value == "raw" or value == "winmm" then
		BACKEND = value
	elseif value:match("%.csv$") then
		SAMPLES_CSV = value
	else
		PLAN_NAME = value
	end
end

local now_ms = dofile(SHARED_DIR .. "clock.lua")(ffi)
local Hid = dofile(SHARED_DIR .. "hid.lua")(ffi, now_ms)
local WaveOut = dofile(PROBE_DIR .. "wave_out.lua")(ffi, now_ms)
local Wasapi = dofile(PROBE_DIR .. "wasapi.lua")(ffi, now_ms)
local C = ffi.C

local RIGHT_SLOT = 3 -- channel 4 in an interleaved frame
local FULL_SCALE = 32767
local FADE_S = 0.01
local EDGE_IN_S, EDGE_OUT_S = 0.08, 0.05 -- skip the device latency and the fades
local SPARE_S = 3
local GENERIC_READ, SHARE_READ_WRITE, OPEN_EXISTING = 0x80000000, 3, 3
local INVALID_HANDLE = -1
local REPORT_LENGTH, INPUT_REPORT_ID = 64, 0x01
local SEQUENCE, GYRO, ACCEL, SENSOR_TIME = 7, 16, 22, 28 -- USB input report 0x01, 0-based

local function build_segments(plan_name)
	local segments, cursor = {}, 0

	local function add(name, seconds, frequency, amplitude)
		segments[#segments + 1] = { name = name, start = cursor, stop = cursor + seconds, frequency = frequency, amplitude = amplitude }
		cursor = cursor + seconds
	end

	local function series(frequency, amplitudes, tone_s, gap_s)
		for _, amplitude in ipairs(amplitudes) do
			add(string.format("%dHz %g%%", frequency, amplitude * 100), tone_s, frequency, amplitude)
			add("gap", gap_s)
		end
	end

	add("silence", 1.0)

	if plan_name == "fine" then
		series(150, { 0.015, 0.02, 0.03, 0.04, 0.06, 0.08, 0.10, 0.12, 0.16, 1.0 }, 0.4, 0.4)
		series(80, { 0.03, 0.06, 0.12, 0.18, 0.25, 0.35 }, 0.4, 0.4)
		series(200, { 0.03, 0.06, 0.12, 0.25 }, 0.4, 0.4)
	elseif plan_name == "levels" then
		series(150, { 0.04, 0.08, 0.16, 0.25, 0.5, 0.75, 1.0 }, 0.4, 0.6)
		series(80, { 0.04, 0.08, 0.16, 0.25, 0.5, 0.75, 1.0 }, 0.4, 0.6)
	elseif plan_name == "ladder" then
		series(150, { 0.125, 0.25, 0.5, 1.0, 0.125, 0.25, 0.5, 1.0 }, 0.3, 0.375)
	elseif plan_name == "recovery" then
		add("25% fresh", 0.4, 150, 0.25)
		add("gap", 2.0)
		add("100% trigger", 0.4, 150, 1.0)

		local since = 0

		for _, delay in ipairs({ 0.2, 0.8, 1.8, 3.8, 7.8 }) do
			add("gap", delay - since)
			add(string.format("25%% +%.1fs", delay), 0.4, 150, 0.25)
			since = delay + 0.4
		end
	elseif plan_name == "coarse" then
		series(150, { 0.03, 0.06, 0.12, 0.25, 0.5, 1.0 }, 0.5, 0.5)
		series(80, { 0.03, 0.06, 0.12, 0.25, 0.5, 1.0 }, 0.5, 0.5)

		for _, frequency in ipairs({ 40, 60, 80, 100, 125, 150, 200, 250, 320 }) do
			series(frequency, { 0.5 }, 0.4, 0.3)
		end
	else
		error("unknown plan " .. tostring(plan_name) .. " (coarse, fine, levels, ladder or recovery)")
	end

	add("silence", 0.5)

	return segments, cursor
end

local function render(segments, seconds)
	local frames = math.floor(seconds * WaveOut.RATE)
	local samples = WaveOut.buffer(frames)

	for _, s in ipairs(segments) do
		if s.frequency then
			local first, last = math.floor(s.start * WaveOut.RATE), math.floor(s.stop * WaveOut.RATE) - 1
			local length = s.stop - s.start

			for i = first, last do
				local t = (i - first) / WaveOut.RATE
				local gain = math.min(1, t / FADE_S, (length - t) / FADE_S)

				samples[i * WaveOut.CHANNELS + RIGHT_SLOT] =
					math.floor(s.amplitude * FULL_SCALE * gain * math.sin(2 * math.pi * s.frequency * t) + 0.5)
			end
		end
	end

	return samples, frames
end

-- Plays the samples and returns one row per input report, tagged with the playback position.
local function record(pad, device, samples, frames, seconds)
	local handle = C.DTDS_CreateFileW(pad.wpath, GENERIC_READ, SHARE_READ_WRITE, nil, OPEN_EXISTING, 0, nil)

	if ffi.cast("intptr_t", handle) == INVALID_HANDLE then
		error("cannot open the pad for reading, error " .. tostring(C.DTDS_GetLastError()))
	end

	local output, stream, open_error = WaveOut, nil, nil

	if BACKEND == "winmm" then
		stream, open_error = WaveOut.open(device.index)
	else
		local endpoint_id, why = WaveOut.endpoint_id(device.index)

		output, open_error = Wasapi, why

		if endpoint_id then
			stream, open_error = Wasapi.open(endpoint_id, true)
		end
	end

	if not stream then
		C.DTDS_CloseHandle(handle)
		error("cannot open the pad's audio device (" .. BACKEND .. "): " .. tostring(open_error))
	end

	local buffer = ffi.new("uint8_t[?]", REPORT_LENGTH)
	local got = ffi.new("uint32_t[1]")
	local rows = {}

	local function i16(offset)
		return ffi.cast("int16_t *", buffer + offset)[0]
	end

	local played, play_error = output.play(stream, samples, frames, "measure")
	local started = now_ms()
	local reached = 0

	while played and now_ms() - started < (seconds + SPARE_S) * 1000 do
		if C.DTDS_ReadFile(handle, buffer, REPORT_LENGTH, got, nil) == 0 then
			play_error = "ReadFile error " .. tostring(C.DTDS_GetLastError())

			break
		end

		local position = output.position(stream)

		reached = position and tonumber(position) or reached

		if buffer[0] == INPUT_REPORT_ID and position then
			rows[#rows + 1] = {
				index = #rows + 1, ms = now_ms() - started, position = tonumber(position), sequence = buffer[SEQUENCE],
				sensor_time = tonumber(ffi.cast("uint32_t *", buffer + SENSOR_TIME)[0]),
				gx = i16(GYRO), gy = i16(GYRO + 2), gz = i16(GYRO + 4),
				ax = i16(ACCEL), ay = i16(ACCEL + 2), az = i16(ACCEL + 4),
			}
		end

		output.poll(stream)

		if position and position >= frames then
			break
		end
	end

	-- A stream that failed or stalled ends the loop without an error of its own.
	if played and not play_error then
		if stream.failed then
			play_error = "output failed: " .. tostring(stream.failed)
		elseif reached < frames then
			play_error = string.format("output stopped at frame %d of %d", reached, frames)
		end
	end

	output.close(stream, {})
	C.DTDS_CloseHandle(handle)

	if not played or play_error then
		error("measurement stopped: " .. tostring(play_error))
	end

	return rows
end

local function write_csv(path, rows)
	local file = assert(io.open(path, "w"))

	file:write("ms,position,sequence,sensor_time,gx,gy,gz,ax,ay,az\n")

	for _, r in ipairs(rows) do
		file:write(string.format("%.3f,%d,%d,%d,%d,%d,%d,%d,%d,%d\n", r.ms, r.position, r.sequence, r.sensor_time,
			r.gx, r.gy, r.gz, r.ax, r.ay, r.az))
	end

	file:close()
end

-- RMS of the deviation from the mean over the given axes, and of the change between
-- consecutive reports (divided by sqrt 2 so that both agree for white noise).
local function rms(list, axes)
	local mean = {}

	for _, axis in ipairs(axes) do
		local total = 0

		for _, r in ipairs(list) do
			total = total + r[axis]
		end

		mean[axis] = total / #list
	end

	local deviation, change, pairs_count = 0, 0, 0

	for i, r in ipairs(list) do
		local previous = list[i - 1]
		local consecutive = previous and r.index == previous.index + 1

		pairs_count = pairs_count + (consecutive and 1 or 0)

		for _, axis in ipairs(axes) do
			deviation = deviation + (r[axis] - mean[axis]) ^ 2
			change = change + (consecutive and (r[axis] - previous[axis]) ^ 2 or 0)
		end
	end

	return math.sqrt(deviation / #list), pairs_count > 0 and math.sqrt(change / pairs_count / 2) or 0
end

local function report(segments, rows, device)
	local span_ms = rows[#rows].ms - rows[1].ms

	print(string.format("plan=%s output=%s model=%s reports=%d report_rate_hz=%.1f", PLAN_NAME, BACKEND, device.model or "?", #rows,
		(#rows - 1) / span_ms * 1000))
	print(string.format("%-12s %4s %9s %9s %9s %9s", "tone", "n", "acc_rms", "acc_diff", "gyr_rms", "gyr_diff"))

	for _, s in ipairs(segments) do
		local first, last = (s.start + EDGE_IN_S) * WaveOut.RATE, (s.stop - EDGE_OUT_S) * WaveOut.RATE
		local list = {}

		for _, r in ipairs(rows) do
			if r.position >= first and r.position <= last then
				list[#list + 1] = r
			end
		end

		if #list < 3 then
			print(string.format("%-12s %4d (too few reports)", s.name, #list))
		else
			local acc_rms, acc_diff = rms(list, { "ax", "ay", "az" })
			local gyr_rms, gyr_diff = rms(list, { "gx", "gy", "gz" })

			print(string.format("%-12s %4d %9.1f %9.1f %9.1f %9.1f", s.name, #list, acc_rms, acc_diff, gyr_rms, gyr_diff))
		end
	end
end

local segments, seconds = build_segments(PLAN_NAME)
local devices = Hid.enumerate()
local pad = devices and devices[1]

if not pad or pad.bluetooth then
	error("no DualSense on USB")
end

local device = WaveOut.find()

if not device then
	error("no DualSense audio device")
end

local samples, frames = render(segments, seconds)
local rows = record(pad, device, samples, frames, seconds)

if #rows < 2 then
	error("no input reports were read")
end

if SAMPLES_CSV then
	write_csv(SAMPLES_CSV, rows)
end

report(segments, rows, device)
