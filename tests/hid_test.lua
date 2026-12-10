-- Tests for the HID layer (shared/hid.lua) on a fake Win32 (tests/support/fake_win32.lua): the
-- real module, its real FFI types and buffers, and Lua in place of the system DLLs. The real
-- pad runs it in mod_smoke_test and probe_smoke_test with --real-pad; this covers the rest,
-- failures included, on any machine.
-- Run: luajit tests/hid_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("hid")
local ffi = require("ffi")
local make_win = dofile(t.root .. "/tests/support/fake_win32.lua")
local make_hid = dofile(t.root .. "/shared/hid.lua")

local USB = [[\\?\hid#vid_054c&pid_0ce6&mi_03#7&1a2b3c4d&0&0000#{4d1e55b2-f16f-11cf-88cb-001111000030}]]
local EDGE = [[\\?\hid#vid_054c&pid_0df2&mi_03#7&5e6f7a8b&0&0000#{4d1e55b2-f16f-11cf-88cb-001111000030}]]
local BLUETOOTH = [[\\?\hid#{00001124-0000-1000-8000-00805f9b34fb}_vid&0002054c_pid&0ce6#9&2c3d4e5f&0&0000#{4d1e55b2-f16f-11cf-88cb-001111000030}]]
local DUALSHOCK = [[\\?\hid#vid_054c&pid_09cc&mi_03#7&11223344&0&0000#{4d1e55b2-f16f-11cf-88cb-001111000030}]]
local MOUSE = [[\\?\hid#vid_046d&pid_c52b&mi_01#8&55667788&0&0000#{4d1e55b2-f16f-11cf-88cb-001111000030}]]

-- A fake Win32 with these SetupAPI entries, the HID module on it, and its clock (1 ms per read).
local function setup(devices)
	local clock = 0
	local win, fake_ffi = make_win(ffi)

	win.devices = devices or { USB }

	local Hid = make_hid(fake_ffi, function ()
		clock = clock + 1

		return clock
	end)

	return win, Hid, function ()
		return clock
	end
end

local function open_first(Hid)
	return Hid.open(Hid.enumerate()[1])
end

-- Enumeration ---------------------------------------------------------------------------------

do
	local win, Hid = setup({ MOUSE, USB, BLUETOOTH, DUALSHOCK, EDGE })
	local devices, total, ms = Hid.enumerate()

	t.eq(total, 5, "enumerate: every HID interface is counted")
	t.eq(#devices, 3, "enumerate: only DualSense interfaces are kept")
	t.eq(devices[1].model .. " " .. tostring(devices[1].bluetooth), "DualSense false", "enumerate: the USB DualSense")
	t.eq(devices[2].bluetooth, true, "enumerate: a Bluetooth DualSense is recognised by its path")
	t.eq(devices[3].model .. " " .. devices[3].product, "DualSense Edge " .. 0x0DF2, "enumerate: the DualSense Edge")
	t.check(type(ms) == "number", "enumerate: timed")

	Hid.open(devices[1])

	t.eq(win.opened[1].path, USB, "enumerate: the kept path opens the same interface")
	t.eq(win.opened[1].overlapped, true, "open: an overlapped handle")
end

do
	local win, Hid = setup({ USB, EDGE })

	win.fail.SetupDiGetClassDevsW = 5

	local devices, err = Hid.enumerate()

	t.eq(devices, nil, "enumerate: no list when SetupAPI fails")
	t.eq(err, "SetupDiGetClassDevsW error 5", "enumerate: the error")

	win.fail.SetupDiGetClassDevsW = nil
	win.skip_detail[1] = true

	local total

	devices, total = Hid.enumerate()

	t.eq(#devices .. "/" .. total, "1/2", "enumerate: an interface whose details cannot be read is skipped")
end

do
	local win, Hid = setup({})

	win.cfgmgr_devices = { MOUSE, USB }

	local devices, total = Hid.enumerate_cfgmgr()

	t.eq(#devices .. "/" .. tostring(total), "1/2", "cfgmgr: a pad hidden from SetupAPI is listed")
	t.check(Hid.open(devices[1]) ~= nil, "cfgmgr: the listed pad opens")

	win.cfgmgr_grow = 1
	devices = Hid.enumerate_cfgmgr()

	t.eq(devices and #devices, 1, "cfgmgr: a list that grew in between is read again")

	win.cfgmgr_grow = 3

	local _, err = Hid.enumerate_cfgmgr()

	t.eq(err, "list kept growing", "cfgmgr: a list that keeps growing gives up")

	win.cfgmgr_grow = 0
	win.fail.CM_Get_Device_Interface_List_SizeW = 31
	_, err = Hid.enumerate_cfgmgr()

	t.eq(err, "list size error 31", "cfgmgr: size error")

	win.fail.CM_Get_Device_Interface_List_SizeW = nil
	win.fail.CM_Get_Device_Interface_ListW = 19
	_, err = Hid.enumerate_cfgmgr()

	t.eq(err, "list error 19", "cfgmgr: list error")

	local no_cfgmgr, Hid2 = setup({})

	no_cfgmgr.no_cfgmgr = true
	_, err = Hid2.enumerate_cfgmgr()

	t.check(tostring(err):find("cfgmgr32 load error", 1, true) ~= nil, "cfgmgr: a library that does not load", err)
end

do
	local win, Hid = setup()

	win.modules["GameOverlayRenderer64.dll"] = true

	t.eq(Hid.module_loaded("GameOverlayRenderer64.dll"), true, "module_loaded: a loaded module")
	t.eq(Hid.module_loaded("missing.dll"), false, "module_loaded: a missing module")
	t.eq(Hid.missing_reason({}, true), "hidden", "missing_reason: USB audio present, HID not listed")
	t.eq(Hid.missing_reason({ { bluetooth = true } }, false), "bluetooth", "missing_reason: only Bluetooth")
	t.eq(Hid.missing_reason(nil, false), "absent", "missing_reason: nothing")
end

-- Firmware, open, caps --------------------------------------------------------------------------

do
	local win, Hid = setup({ USB, BLUETOOTH })
	local devices = Hid.enumerate()
	local info = Hid.firmware(devices[1])

	t.eq(info and info.build, "Jun 10 2026 12:34:56", "firmware: build date and time")
	t.eq(info and info.hardware, 0x00010215, "firmware: hardware version")
	t.eq(info and info.firmware, 0x01000640, "firmware: firmware version")
	t.eq(info and info.update, 0x0630, "firmware: update number")
	t.eq(win.opened[1].overlapped, false, "firmware: a plain synchronous handle")
	t.eq(win.closed, 1, "firmware: the handle is closed")

	local _, why = Hid.firmware(devices[2])

	t.eq(why, "bluetooth", "firmware: never on Bluetooth")

	win.fail.HidD_GetFeature = 1167
	_, why = Hid.firmware(devices[1])

	t.eq(why, "feature error 1167", "firmware: a failed read")
	t.eq(win.closed, 2, "firmware: the handle is closed after a failed read too")

	win.fail.CreateFileW = 5
	_, why = Hid.firmware(devices[1])

	t.eq(why, "open error 5", "firmware: a failed open")
end

do
	local win, Hid = setup({ USB, EDGE, BLUETOOTH })
	local devices = Hid.enumerate()
	local pad = Hid.open(devices[1])

	t.eq(pad.caps_source .. " " .. pad.input_length .. "/" .. pad.output_length, "read 64/48", "open: report lengths from the caps")
	t.eq(win.input_buffers, 2, "open: two input buffers")

	win.fail.HidD_GetPreparsedData = 87
	pad = Hid.open(devices[1])

	t.eq(pad and pad.caps_source, "assumed", "open without caps: the DualSense's known lengths")
	t.eq(pad and pad.caps_error, "preparsed error 87", "open without caps: the reason is kept")
	t.eq(pad and pad.output_length, 48, "open without caps: output length")

	local closed = win.closed
	local none, why = Hid.open(devices[2])

	t.eq(none, nil, "open without caps: a DualSense Edge is not guessed at")
	t.eq(why.reason, "caps", "open without caps: the reason")
	t.eq(win.closed, closed + 1, "open without caps: the Edge's handle is closed")

	win.fail.HidD_GetPreparsedData = nil
	win.caps_status = 0xC0110001
	pad = Hid.open(devices[1])

	t.eq(pad and pad.caps_error, "caps status 0xc0110001", "open: a caps call that fails")

	win.caps_status = 0x00110000
	win.caps.output = 0
	pad = Hid.open(devices[1])

	t.eq(pad and pad.caps_error, "caps lengths input=64 output=0", "open: caps that make no sense")

	none, why = Hid.open(devices[3])

	t.eq(why.reason, "bluetooth", "open: never on Bluetooth")

	win.fail.CreateFileW = 5
	none, why = Hid.open(devices[1])

	t.eq(why.reason .. " " .. tostring(why.error), "open 5", "open: a failed open")
end

-- Writes ------------------------------------------------------------------------------------------

do
	local win, Hid = setup()
	local pad = open_first(Hid)
	local results = {}

	local function on_done(done)
		results[#results + 1] = done.ok and "ok" or ("error " .. tostring(done.error))
	end

	t.eq(Hid.write(pad, { 0x02, 0x04 }, on_done), "done", "write: done at once")
	t.eq(#win.writes[1], 48, "write: padded to the output report length")
	t.eq(win.writes[1][1] .. "," .. win.writes[1][2] .. "," .. win.writes[1][48], "2,4,0", "write: the report's bytes")

	win.write_mode = "pending"

	t.eq(Hid.write(pad, { 0x02, 1 }, on_done), "pending", "write: in flight")
	t.eq(Hid.write(pad, { 0x02, 2 }, on_done), "queued", "write: queued behind it")
	t.eq(Hid.write(pad, { 0x02, 3 }, on_done), "queued", "write: a newer report replaces the queued one")

	Hid.poll(pad)

	t.eq(table.concat(results, " "), "ok", "poll: nothing ends while the write is in flight")

	win.complete("write", true)
	Hid.poll(pad)

	t.eq(table.concat(results, " "), "ok ok", "poll: the write in flight ends")
	t.eq(win.writes[#win.writes][2], 3, "poll: the newest queued report goes out next")
	t.eq(#win.writes, 3, "poll: the replaced report never goes out")

	win.complete("write", false, 1167)
	Hid.poll(pad)

	t.eq(results[#results], "error 1167", "poll: a write that ends with an error is reported")

	win.write_mode, win.error = "failed", 1167

	local state, err = Hid.write(pad, { 0x02 }, on_done)

	t.eq(state .. " " .. tostring(err), "failed 1167", "write: failed at once")
	t.eq(results[#results], "error 1167", "write: the callback hears the failure")
end

do
	local _, Hid = setup()
	local pad = open_first(Hid)

	Hid.last_callback_error = nil
	Hid.write(pad, { 0x02 }, function ()
		error("callback broke", 0)
	end)

	t.eq(Hid.last_callback_error, "callback broke", "callback error: kept for the caller")
	t.eq(Hid.write(pad, { 0x02 }), "done", "callback error: the next write goes out")
end

-- Status reads ------------------------------------------------------------------------------------

do
	local win, Hid = setup()
	local pad = open_first(Hid)
	local got

	local function on_status(status, info)
		got = { status = status, info = info }
	end

	win.input = { [5] = 10, [6] = 200, [42] = 0x21, [43] = 0x13, [48] = 0x21 }

	t.eq(Hid.request_status(pad, 3, on_status), true, "status: requested")
	t.eq(win.reads, 3, "status: three reads in a row when each completes at once")
	t.eq(win.flushes, 1, "status: the input queue is flushed first")
	t.eq(got and got.status and Hid.status_text(got.status), "R2 effect=feedback stop=1 state=2 analog=200 | L2 effect=weapon stop=3 state=1",
		"status: decoded from the last report")

	win.read_mode, got = "pending", nil

	t.eq(Hid.request_status(pad, 1, on_status), true, "status: a read in flight")
	t.eq(Hid.request_status(pad, 1, on_status), false, "status: one request at a time")

	Hid.poll(pad)

	t.eq(got, nil, "status: nothing while the read is in flight")

	win.complete("read", true)
	Hid.poll(pad)

	t.eq(got and got.status and got.status.left_effect, 2, "status: answered by a later poll")

	win.read_mode, win.error = "failed", 1167
	Hid.request_status(pad, 1, on_status)

	t.eq(tostring(got.status) .. " " .. tostring(got.info.error), "nil 1167", "status: a read that fails at once")

	win.read_mode = "pending"
	Hid.request_status(pad, 1, on_status)
	win.complete("read", false, 1167)
	Hid.poll(pad)

	t.eq(tostring(got.status) .. " " .. tostring(got.info.error), "nil 1167", "status: a read that ends with an error")

	win.read_mode, win.input = "done", { [0] = 0x31 }
	Hid.request_status(pad, 1, on_status)

	t.eq(got.status, nil, "status: a report of another id gives no status")
	t.eq(got.info.error, nil, "status: and no error")
end

-- Close -------------------------------------------------------------------------------------------

do
	local win, Hid = setup()
	local pad = open_first(Hid)
	local leaked, final = Hid.close(pad, { 0x02, 0x0C }, {})

	t.eq(final, "sent", "close: the final report is sent")
	t.eq(win.writes[#win.writes][2], 0x0C, "close: with its bytes")
	t.eq(leaked, 0, "close: nothing leaked")
	t.eq(win.closed, 1, "close: the handle is closed")
	t.eq(pad.handle, nil, "close: and forgotten")
	t.eq(select(2, Hid.close(pad)), "none", "close twice: nothing to do")
end

do
	local win, Hid = setup()
	local pad = open_first(Hid)

	win.write_mode = "pending"
	Hid.write(pad, { 0x02, 1 })
	win.complete_after = 3

	local leaked, final = Hid.close(pad, { 0x02, 2 }, {})

	t.eq(final, "sent", "close: the final report goes out after the write in flight")
	t.eq(win.writes[#win.writes][2], 2, "close: the final report is the last one written")
	t.eq(leaked .. " " .. win.cancels, "0 0", "close: nothing left to cancel")
end

do
	local win, Hid, clock = setup()
	local pad = open_first(Hid)

	win.write_mode = "pending"

	local started = clock()
	local leaked, final = Hid.close(pad, { 0x02 }, {})

	t.eq(final, "dropped", "close: a final report that does not go out in time is dropped")
	t.check(clock() - started >= 100, "close: after waiting for it", clock() - started)
	t.eq(win.cancels, 1, "close: then the write is cancelled")
	t.eq(leaked, 0, "close: cancelled I/O that ended is not leaked")
	t.eq(win.closed, 1, "close: the handle is closed")
end

do
	local win, Hid, clock = setup()
	local pad = open_first(Hid)

	win.read_mode = "pending"
	Hid.request_status(pad, 1, function ()
	end)

	local started = clock()
	local leaked, final = Hid.close(pad, nil, {})

	t.check(clock() - started < 20, "close without a final report: no waiting before the cancel", clock() - started)
	t.eq(leaked .. " " .. final, "0 none", "close without a final report: the read is cancelled, nothing leaked")
end

do
	local win, Hid = setup()
	local pad = open_first(Hid)
	local leak_table = {}

	win.write_mode, win.read_mode, win.cancel_mode = "pending", "pending", "stuck"
	Hid.write(pad, { 0x02 })
	Hid.request_status(pad, 1, function ()
	end)

	local leaked = Hid.close(pad, nil, leak_table)

	t.eq(leaked, 2, "close: I/O that does not end even after the cancel is leaked")
	t.check(#leak_table == 2 and leak_table[1].buffer ~= nil and leak_table[2].buffer ~= nil,
		"close: the leak table keeps its buffers alive", #leak_table)
	t.eq(win.closed, 1, "close: the handle is closed anyway")

	local stuck, Hid2 = setup()
	local pad2 = open_first(Hid2)

	stuck.write_mode, stuck.cancel_mode = "pending", "stuck"
	Hid2.write(pad2, { 0x02 })

	local ok, leaked2 = pcall(Hid2.close, pad2)

	t.check(ok, "close without a leak table: no error", leaked2)
	t.eq(ok and leaked2, 1, "close without a leak table: the stuck write is still counted")
	t.eq(stuck.closed, 1, "close without a leak table: the handle is closed")
end

do
	local win, Hid = setup()
	local pad = open_first(Hid)
	local error_seen

	win.read_mode = "pending"
	Hid.request_status(pad, 2, function (_, info)
		error_seen = info.error
	end)
	win.cancel_mode, win.complete_after = "stuck", 1
	Hid.close(pad, nil, {})

	t.eq(error_seen, "closing", "close: a read that ends while closing starts no next one")
	t.eq(win.reads, 1, "close: one read only")
	t.eq(win.pending_count(), 0, "close: nothing left in flight")
end

t.finish()
