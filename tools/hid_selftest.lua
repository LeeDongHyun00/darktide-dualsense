-- Hardware self-test for the probe's path C module, run in a standalone LuaJIT on the dev PC.
-- Writes each effect type to a USB DualSense, reads the trigger status back from the input
-- report and times every step (G0-7, G0-8, G0-10, G0-13 outside the game). Ends with Off.
--
-- Run: luajit tools/hid_selftest.lua <repo_root>

local ffi = require("ffi")
local repo_root = arg[1] or "."
local shared_dir = repo_root .. "/shared/"
local now_ms = dofile(shared_dir .. "clock.lua")(ffi)
local Hid = dofile(shared_dir .. "hid.lua")(ffi, now_ms)
local Effects = dofile(shared_dir .. "effects.lua")
local MODE = Effects.MODE

local SETTLE_MS = 150
local STATUS_READS = 3
local IO_TIMEOUT_MS = 1000

local failures = 0

local function wait_ms(duration)
	local deadline = now_ms() + duration

	while now_ms() < deadline do
	end
end

local function drive(pad, is_done)
	local deadline = now_ms() + IO_TIMEOUT_MS

	while not is_done() and now_ms() < deadline do
		Hid.poll(pad)
	end

	return is_done()
end

local function write_and_wait(pad, report, label)
	local done

	local state, err = Hid.write(pad, report, function (result)
		done = result
	end)

	if not drive(pad, function () return done ~= nil end) then
		print(string.format("%s write %s: no completion within %d ms", label, state, IO_TIMEOUT_MS))
		failures = failures + 1

		return
	end

	print(string.format("%s write state=%s ok=%s err=%s submit_ms=%.3f complete_ms=%.2f",
		label, state, tostring(done.ok), tostring(done.error or err), done.submit_ms, done.total_ms))
end

local function read_status(pad, label)
	local status, info

	Hid.request_status(pad, STATUS_READS, function (s, i)
		status, info = s, i or {}
	end)

	if not drive(pad, function () return info ~= nil end) then
		print(label .. " status: no completion")
		failures = failures + 1

		return nil
	end

	if not status then
		print(string.format("%s status read failed err=%s", label, tostring(info.error)))
		failures = failures + 1

		return nil
	end

	print(string.format("%s status %s read_ms=%.2f", label, Hid.status_text(status), info.total_ms))

	return status
end

local function effect(mode, params)
	local status, bytes, reason = Effects.encode(mode, params)

	assert(status == "effect", "test vector must be a real effect: " .. tostring(reason))

	return bytes
end

local devices, total, enumerate_ms = Hid.enumerate()

assert(devices, total)
print(string.format("G0-7 enumerate hid_interfaces=%d dualsense=%d ms=%.2f", total, #devices, enumerate_ms))

local usb

for i, device in ipairs(devices) do
	print(string.format("G0-7 device=%d model=%s product=%04X transport=%s", i, device.model, device.product, device.bluetooth and "bluetooth" or "usb"))

	if not device.bluetooth and not usb then
		usb = device
	end
end

assert(usb, "no USB DualSense found")

local firmware, firmware_err = Hid.firmware(usb)

if firmware then
	print(string.format("G0-7 firmware build=%q hw=0x%08X fw=0x%08X update=0x%04X ms=%.2f", firmware.build, firmware.hardware, firmware.firmware, firmware.update, firmware.ms))
else
	print("G0-7 firmware read failed: " .. tostring(firmware_err))
end

local pad, open_err = Hid.open(usb)

assert(pad, open_err and (open_err.reason .. " " .. tostring(open_err.error)))
print(string.format("G0-7 open ok open_ms=%.3f caps_ms=%.3f usage_page=0x%X usage=0x%X input=%d output=%d feature=%d",
	pad.open_ms, pad.caps_ms, pad.usage_page, pad.usage, pad.input_length, pad.output_length, pad.feature_length))
print(string.format("ENV steam_overlay_module_loaded=%s (expected false outside the game)", tostring(Hid.module_loaded("GameOverlayRenderer64.dll"))))

-- Each case: label, right effect, left effect, expected {side = {effect, stop}}.
local cases = {
	{ "off both", Effects.off(), Effects.off(), { right = { 0 }, left = { 0 } } },
	{ "R2 feedback(3,4)", effect(MODE.feedback, { 3, 4 }), nil, { right = { 1, 3 } } },
	{ "R2 weapon(2,5,6)", effect(MODE.weapon, { 2, 5, 6 }), nil, { right = { 2 } } },
	{ "R2 vibration(2,8,30)", effect(MODE.vibration, { 2, 8, 30 }), nil, { right = { 3 } } },
	{ "R2 multi_position_feedback", effect(MODE.multi_position_feedback, { 0, 0, 0, 0, 0, 0, 2, 4, 6, 8 }), nil, { right = { 1 } } },
	{ "R2 slope(0,9,1,5)", effect(MODE.slope_feedback, { 0, 9, 1, 5 }), nil, { right = { 1 } } },
	{ "L2 feedback(3,4)", nil, effect(MODE.feedback, { 3, 4 }), { left = { 1, 3 } } },
	{ "off both again", Effects.off(), Effects.off(), { right = { 0 }, left = { 0 } } },
}

for _, case in ipairs(cases) do
	local label, right, left, expected = case[1], case[2], case[3], case[4]

	write_and_wait(pad, Effects.usb_report(pad.output_length, right, left), label)
	wait_ms(SETTLE_MS)

	local status = read_status(pad, label)

	if status then
		for side, want in pairs(expected) do
			local got_effect = status[side .. "_effect"]
			local got_stop = status[side .. "_stop"]
			local pass = got_effect == want[1] and (want[2] == nil or got_stop == want[2])

			print(string.format("G0-10 %s %s expected effect=%d%s -> %s", label, side, want[1],
				want[2] and (" stop=" .. want[2]) or "", pass and "PASS" or "FAIL"))

			if not pass then
				failures = failures + 1
			end
		end
	end
end

local leaks = {}
local close_started = now_ms()
local leaked = Hid.close(pad, Effects.usb_report(pad.output_length, Effects.off(), Effects.off()), leaks)

print(string.format("close leaked=%d ms=%.2f", leaked, now_ms() - close_started))
print(string.format("%d failures", failures))
os.exit(failures == 0 and 0 or 1)
