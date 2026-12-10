-- The connection to the USB DualSense: when to look for the pad, what to write, what to announce,
-- and what to do when the pad goes away. All I/O is asynchronous; nothing here waits, except when
-- a handle is closed (shared/hid.lua bounds that: about 20 ms for a pad that stopped answering,
-- about 120 ms at most for the final Off report).
--
-- Writing: at most one write is in flight. When it is done, the triggers whose wanted effect
-- differs from what the pad was last given go out in one report, so a burst of changes costs
-- one write and the newest state wins. A trigger whose effect did not change is never written
-- again: rewriting a running vibration effect could restart it.
--
-- Losing the pad: a failed write, a failed read of the once-a-second input report (which tells
-- an idle, unplugged pad from an idle, connected one without sending it anything), or a write or
-- read that is still in flight after IO_TIMEOUT_MS closes the handle. A pad lost to a read may
-- still take writes, so it is sent Off first, or its triggers would keep the last effect; one
-- lost to a write is not.
--
-- Announcing: a connection counts as proven once it has completed a write and lasted STABLE_MS.
-- Only then is "connected" reported, and only a proven connection is reported "lost" and looked
-- for again at once. A pad that opens but does not last (it refuses writes, or its reads fail)
-- is reported once as "unstable" and retried like a missing pad, so it cannot fill the chat
-- with connected/lost pairs. After every failed attempt the delay doubles from 2 s up to 10 s.
-- One search costs about 1-2 ms (stage 0), so an absent pad costs one such frame every 10 s.
--
-- After every (re)connect the pad's state is unknown and both triggers are written.
--
-- deps: hid, finder (shared/pad_finder.lua instance), effects, output (core/output.lua instance),
--       now_ms, leak_table (kept alive across mod reloads), log(fmt, ...),
--       on_event(name, detail): "connected" (found_by), "lost" (error text),
--                               "missing" (reason, when it changes): a pad_finder reason,
--                               "error" (the search raised) or "unstable"

local RETRY_FIRST_MS = 2000
local RETRY_MAX_MS = 10000
local PING_MS = 1000
local PING_READS = 1
local STABLE_MS = 3000
local IO_TIMEOUT_MS = 2000

return function (deps)
	local hid, finder, effects, output = deps.hid, deps.finder, deps.effects, deps.output
	local now_ms, log, on_event = deps.now_ms, deps.log, deps.on_event

	local Link = {}

	local wanted = false

	-- The open pad. write_started and ping_started say when the I/O in flight was submitted.
	local pad, found_by, pad_status = nil, nil, nil
	local connected_at, last_ping = 0, 0
	local write_started, ping_started = nil, nil
	local healthy = false -- a write has completed on this connection
	local stable = false -- healthy for STABLE_MS, and announced
	local failure, failed_io = nil, nil -- the first I/O failure, acted on in update(): text, "read" or "write"

	-- The search.
	local next_attempt, retry_ms = 0, RETRY_FIRST_MS
	local missing = nil -- why there is no proven connection, as last reported
	local last_attempt_text = nil

	local counters = { attempts = 0, connects = 0, writes = 0, losses = 0, leaked = 0 }

	local function forget_pad()
		pad, pad_status, write_started, ping_started, healthy, stable = nil, nil, nil, nil, false, false
		failure, failed_io = nil, nil
	end

	-- kind: "read" or "write". Only the first failure counts.
	local function io_failed(kind, why)
		if not failure then
			failure, failed_io = kind .. " " .. why, kind
		end
	end

	local function off_report(target)
		return effects.usb_report(target.output_length, effects.off(), effects.off())
	end

	local function schedule_retry(now)
		next_attempt = now + retry_ms
		retry_ms = math.min(retry_ms * 2, RETRY_MAX_MS)
	end

	local function report_missing(reason)
		if missing ~= reason then
			missing = reason

			on_event("missing", reason)
		end
	end

	-- An absent pad is searched for every 10 s for as long as the game runs: the same outcome is
	-- logged once.
	local function attempt_failed(now, reason, text)
		schedule_retry(now)

		if text ~= last_attempt_text then
			last_attempt_text = text

			log("%s", text)
		end

		report_missing(reason)
	end

	local function connect(now)
		counters.attempts = counters.attempts + 1

		local ok, opened, info = pcall(finder.open)

		if not ok then
			return attempt_failed(now, "error", "connect error: " .. tostring(opened))
		end

		if not opened then
			local open_error = info.open_error or {}

			return attempt_failed(now, info.reason or "error", string.format("connect failed reason=%s error=%s found_by=%s %s",
				tostring(info.reason), tostring(info.error or open_error.error or open_error.reason), tostring(info.found_by),
				finder.summary(info)))
		end

		forget_pad()

		pad, found_by, last_attempt_text = opened, info.found_by, nil
		connected_at, last_ping = now, now
		counters.connects = counters.connects + 1

		output.forget_sent()
		log("connect ok found_by=%s open_ms=%.3f caps_ms=%.3f output=%d caps=%s", tostring(found_by), pad.open_ms or 0,
			pad.caps_ms or 0, pad.output_length, tostring(pad.caps_source))
	end

	-- Closes a pad that stopped answering, with Off when it failed a read (hid.close bounds the wait).
	local function drop(now)
		local old, was_stable, reason = pad, stable, failure
		local final_report = failed_io == "read" and off_report(old) or nil

		forget_pad()

		counters.losses = counters.losses + 1

		local leaked, final_state = hid.close(old, final_report, deps.leak_table)

		counters.leaked = counters.leaked + leaked

		output.forget_sent()
		log("lost reason=%s proven=%s after_ms=%.0f final_off=%s leaked=%d", reason, tostring(was_stable), now - connected_at,
			final_state, leaked)

		if was_stable then
			next_attempt, retry_ms = now, RETRY_FIRST_MS

			on_event("lost", reason)
		else
			schedule_retry(now)
			report_missing("unstable")
		end
	end

	-- write_started and ping_started are set before the call: the I/O can complete, and its
	-- callback run, before the call returns.
	local function write(now, right, left)
		local target = pad

		write_started = now

		hid.write(target, effects.usb_report(target.output_length, right, left), function (done)
			if pad ~= target then
				return
			end

			write_started = nil

			if done.ok then
				counters.writes = counters.writes + 1
				healthy = true

				output.mark_sent(right, left)
			else
				io_failed("write", "error " .. tostring(done.error))
			end
		end)
	end

	local function ping(now)
		local target = pad

		last_ping, ping_started = now, now

		local accepted = hid.request_status(target, PING_READS, function (status, info)
			if pad ~= target then
				return
			end

			ping_started = nil

			if status then
				pad_status = status
			elseif info and info.error then
				io_failed("read", "error " .. tostring(info.error))
			end
		end)

		if not accepted then
			ping_started = nil
		end
	end

	local function service(now)
		hid.poll(pad)

		-- The HID module keeps an error raised inside a callback instead of raising it. Such an
		-- error is a fault in this mod, not a lost pad: the caller decides what to do.
		local callback_error = hid.last_callback_error

		if callback_error then
			hid.last_callback_error = nil

			error("I/O callback failed: " .. tostring(callback_error), 0)
		end

		-- Looked at after the poll, so a long frame is not taken for slow I/O.
		if write_started and now - write_started >= IO_TIMEOUT_MS then
			io_failed("write", "timeout")
		elseif ping_started and now - ping_started >= IO_TIMEOUT_MS then
			io_failed("read", "timeout")
		end

		if not failure and not write_started then
			local right, left = output.pending()

			if right or left then
				write(now, right, left)
			end
		end

		if not failure and not ping_started and now - last_ping >= PING_MS then
			ping(now)
		end

		if failure then
			return drop(now)
		end

		if healthy and not stable and now - connected_at >= STABLE_MS then
			stable, retry_ms, missing = true, RETRY_FIRST_MS, nil

			on_event("connected", found_by)
		end
	end

	-- Sends Off to both triggers and closes the pad.
	local function close_pad(reason)
		if not pad then
			return
		end

		local old = pad
		local started = now_ms()

		-- Cleared first, so a failure inside close cannot lead to a second close of the handle.
		forget_pad()

		local leaked, final_state = hid.close(old, off_report(old), deps.leak_table)

		counters.leaked = counters.leaked + leaked

		output.forget_sent()
		log("close reason=%s final_off=%s leaked=%d ms=%.2f", tostring(reason), tostring(final_state), leaked, now_ms() - started)
	end

	-- true: connect on the next update and stay connected. false: Off, close, stop looking.
	Link.set_wanted = function (flag)
		flag = flag and true or false

		if flag == wanted then
			return
		end

		wanted = flag

		if flag then
			next_attempt, retry_ms, missing, last_attempt_text = now_ms(), RETRY_FIRST_MS, nil, nil
		else
			close_pad("not wanted")
		end
	end

	-- Call once per frame. Raises only for a fault in the mod itself (see service()).
	Link.update = function ()
		if not wanted then
			return
		end

		local now = now_ms()

		if not pad and now >= next_attempt then
			connect(now)
		end

		if pad then
			service(now)
		end
	end

	-- Off, close, and stop looking (unload, or the feature stopped).
	Link.close = function (reason)
		wanted = false

		close_pad(reason)
	end

	-- state: "off", "searching", "connecting" (open, not proven yet) or "connected".
	Link.status = function ()
		return {
			state = not wanted and "off" or (not pad and "searching" or (stable and "connected" or "connecting")),
			found_by = pad and found_by or nil,
			missing = not stable and missing or nil,
			caps_source = pad and pad.caps_source or nil,
			pad_status = pad_status,
			attempts = counters.attempts,
			connects = counters.connects,
			writes = counters.writes,
			losses = counters.losses,
			leaked = counters.leaked,
		}
	end

	return Link
end
