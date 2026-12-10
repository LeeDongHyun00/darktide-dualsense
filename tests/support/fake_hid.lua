-- A stand-in for shared/hid.lua with scripted devices and I/O results, for tests of the code
-- that finds, opens and writes to the pad. It follows the real module's contracts:
--   * write() answers "done", "pending" or "failed"; its callback runs at once for "done" and
--     "failed", and from a later poll() for "pending";
--   * while a write is in flight a second write is "queued" (the code under test must not
--     rely on that, so the fake counts it);
--   * request_status() answers false while a read is in flight; its callback runs from a later
--     poll(), or inside request_status() itself when the read completes at once (the real
--     module does that when a report is already waiting; fake.read_mode = "sync");
--   * close() takes an optional final report and returns leaked, final_state.
--
-- Test controls:
--   fake.setupapi / fake.cfgmgr   device lists ({ bluetooth = bool }), false to make the call fail
--   fake.open_error               set to make open() fail: { reason = ..., error = ... }
--   fake.write_mode               "done" | "pending" | "failed"
--   fake.write_error              error code for failed writes and failed completions
--   fake.complete_writes(ok)      finishes the pending write on the next poll
--   fake.read_mode                "pending" (default) | "sync"
--   fake.read_error               set to make the next status read fail with this error
--   fake.fail_reads               true: every status read fails with fake.write_error
--   fake.hold_reads               true: status reads stay in flight
--   fake.hid.last_callback_error  as in the real module; tests set it to stand in for a callback
--                                 that raised
--   fake.unplug()                 every later write and read fails with error 1167

local DEVICE_NOT_CONNECTED = 1167

return function ()
	local fake = {
		setupapi = { { bluetooth = false, product = 0x0CE6, model = "DualSense" } },
		cfgmgr = {},
		write_mode = "done",
		write_error = 31,
		read_mode = "pending",
		enumerations = 0,
		cfgmgr_enumerations = 0,
		opens = 0,
		closes = 0,
		queued_writes = 0,
		polls = 0,
		reports = {}, -- every report written, as { bytes..., pad = pad }
		final_reports = {},
		status = { right_effect = 0, left_effect = 0, right_stop = 0, left_stop = 0, right_state = 0, left_state = 0, right_analog = 0, left_analog = 0 },
	}

	local Hid = {}

	fake.hid = Hid

	Hid.enumerate = function ()
		fake.enumerations = fake.enumerations + 1

		if not fake.setupapi then
			return nil, "SetupDiGetClassDevsW error 5"
		end

		return fake.setupapi, 20, 0.9
	end

	Hid.enumerate_cfgmgr = function ()
		fake.cfgmgr_enumerations = fake.cfgmgr_enumerations + 1

		if fake.cfgmgr == "raise" then
			error("cfgmgr32 exploded", 0)
		elseif not fake.cfgmgr then
			return nil, "cfgmgr32 load error"
		end

		return fake.cfgmgr, 20, 0.7
	end

	Hid.missing_reason = function (devices, usb_audio_present)
		if usb_audio_present then
			return "hidden"
		end

		for _, device in ipairs(devices or {}) do
			if device.bluetooth then
				return "bluetooth"
			end
		end

		return "absent"
	end

	Hid.open = function (device)
		fake.opens = fake.opens + 1

		if fake.open_error then
			return nil, fake.open_error
		end

		local pad = {
			handle = {},
			device = device,
			input_length = 64,
			output_length = 48,
			feature_length = 64,
			caps_source = "read",
			open_ms = 0.005,
			caps_ms = 0.013,
		}

		fake.pad = pad

		return pad
	end

	local function finish_write(pad, ok, err)
		local op = pad.write_pending

		pad.write_pending = nil

		if op.on_done then
			op.on_done({ ok = ok, error = err, submit_ms = 0.01, total_ms = 0.5 })
		end
	end

	Hid.write = function (pad, report, on_done)
		assert(pad.handle, "write to a closed pad")

		if pad.write_pending then
			fake.queued_writes = fake.queued_writes + 1
			pad.queued = { report = report, on_done = on_done }

			return "queued"
		end

		local copy = { pad = pad }

		for i = 1, #report do
			copy[i] = report[i]
		end

		fake.reports[#fake.reports + 1] = copy
		pad.write_pending = { on_done = on_done }

		local mode = fake.unplugged and "failed" or fake.write_mode

		if mode == "done" then
			finish_write(pad, true, 0)

			return "done"
		elseif mode == "failed" then
			local err = fake.unplugged and DEVICE_NOT_CONNECTED or fake.write_error

			finish_write(pad, false, err)

			return "failed", err
		end

		return "pending"
	end

	-- The pending write completes on the next poll: ok, or not ok with fake.write_error.
	fake.complete_writes = function (ok)
		fake.completion = { ok = ok }
	end

	local function finish_read(pad)
		local read = pad.read_pending

		pad.read_pending = nil

		if fake.unplugged then
			read.on_status(nil, { error = DEVICE_NOT_CONNECTED, total_ms = 1 })
		elseif fake.read_error or fake.fail_reads then
			local err = fake.read_error or fake.write_error

			fake.read_error = nil

			read.on_status(nil, { error = err, total_ms = 1 })
		else
			read.on_status(fake.status, { total_ms = 1 })
		end
	end

	Hid.request_status = function (pad, reads, on_status)
		assert(pad.handle, "read from a closed pad")

		if pad.read_pending then
			return false
		end

		pad.read_pending = { on_status = on_status, reads = reads }
		fake.status_requests = (fake.status_requests or 0) + 1

		if fake.read_mode == "sync" and not fake.hold_reads then
			finish_read(pad)
		end

		return true
	end

	Hid.poll = function (pad)
		assert(pad.handle, "poll of a closed pad")

		fake.polls = fake.polls + 1

		if pad.write_pending then
			if fake.unplugged then
				finish_write(pad, false, DEVICE_NOT_CONNECTED)
			elseif fake.completion then
				local completion = fake.completion

				fake.completion = nil

				finish_write(pad, completion.ok, completion.ok and 0 or fake.write_error)
			end
		end

		if pad.read_pending and not fake.hold_reads then
			finish_read(pad)
		end
	end

	Hid.status_text = function (status)
		return string.format("R2 effect=%d | L2 effect=%d", status.right_effect, status.left_effect)
	end

	Hid.close = function (pad, final_report, leak_table)
		if not pad.handle then
			return 0, "none"
		end

		fake.closes = fake.closes + 1

		local final_state = "none"

		if final_report then
			local copy = { pad = pad }

			for i = 1, #final_report do
				copy[i] = final_report[i]
			end

			fake.final_reports[#fake.final_reports + 1] = copy
			final_state = fake.unplugged and ("failed " .. DEVICE_NOT_CONNECTED) or "sent"
		end

		local leaked = 0

		if fake.leak_on_close and (pad.write_pending or pad.read_pending) then
			leak_table[#leak_table + 1] = pad.write_pending or pad.read_pending
			leaked = 1
		end

		pad.write_pending, pad.read_pending, pad.queued = nil, nil, nil
		pad.handle = nil

		return leaked, final_state
	end

	fake.unplug = function ()
		fake.unplugged = true
		fake.setupapi = {}
	end

	fake.replug = function ()
		fake.unplugged = false
		fake.setupapi = { { bluetooth = false, product = 0x0CE6, model = "DualSense" } }
	end

	return fake
end
