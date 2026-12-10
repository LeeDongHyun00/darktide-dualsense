-- Tests for the pad connection (core/device_link.lua): when it looks for the pad, what it
-- writes, what it announces, and what it does when the pad goes away. HID and the clock are
-- scripted.
-- Run: luajit tests/device_link_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("device_link")
local MOD_DIR = t.root .. "/mod/darktide_dualsense/scripts/mods/darktide_dualsense/"
local Effects = dofile(t.root .. "/shared/effects.lua")
local make_finder = dofile(t.root .. "/shared/pad_finder.lua")
local make_fake_hid = dofile(t.root .. "/tests/support/fake_hid.lua")
local make_output = dofile(MOD_DIR .. "core/output.lua")
local make_link = dofile(MOD_DIR .. "core/device_link.lua")
local MODE = Effects.MODE

local L2, R2 = 0, 1
local PadReport = dofile(t.root .. "/tests/support/pad_report.lua")
local FLAG_RIGHT, FLAG_LEFT = PadReport.FLAG_RIGHT, PadReport.FLAG_LEFT
local right_of, left_of = PadReport.right, PadReport.left
local OFF = "05 00 00 00 00 00 00 00 00 00 00"
local FEEDBACK_3_4 = "21 F8 03 00 B6 6D 1B 00 00 00 00"
local WEAPON_2_5_6 = "25 24 00 05 00 00 00 00 00 00 00"
-- The module's own limits, restated: a change to one of them should be a deliberate one.
local STABLE_MS = 3000
local IO_TIMEOUT_MS = 2000

local function make_world()
	local world = { clock = 0, events = {}, leaks = {}, logs = {} }

	world.fake = make_fake_hid()
	world.output = make_output({ effects = Effects, trigger_index = { l2 = L2, r2 = R2 } })
	world.link = make_link({
		hid = world.fake.hid,
		finder = make_finder(world.fake.hid),
		effects = Effects,
		output = world.output,
		now_ms = function ()
			return world.clock
		end,
		leak_table = world.leaks,
		log = function (fmt, ...)
			world.logs[#world.logs + 1] = string.format(fmt, ...)
		end,
		on_event = function (name, detail)
			world.events[#world.events + 1] = name .. ":" .. tostring(detail)
		end,
	})

	world.advance = function (ms)
		world.clock = world.clock + ms
		world.link.update()
	end

	-- Connects and lets the connection prove itself.
	world.connect = function ()
		world.link.set_wanted(true)
		world.link.update()
		world.advance(STABLE_MS)
	end

	world.event_text = function ()
		return table.concat(world.events, " | ")
	end

	world.logged = function (fragment)
		for _, line in ipairs(world.logs) do
			if line:find(fragment, 1, true) then
				return true
			end
		end

		return false
	end

	return world
end

local function last_report(world)
	return world.fake.reports[#world.fake.reports]
end

-- Seconds (whole, from 0) at which an update started a new search.
local function attempt_seconds(world, last_second)
	local seconds = {}

	for second = 0, last_second do
		world.clock = second * 1000

		local before = world.fake.enumerations

		world.link.update()

		if world.fake.enumerations > before then
			seconds[#seconds + 1] = second
		end
	end

	return table.concat(seconds, ",")
end

-- Not wanted: nothing is touched.
do
	local world = make_world()

	world.link.update()

	t.eq(world.fake.enumerations, 0, "not wanted: no search")
	t.eq(world.link.status().state, "off", "not wanted: state")
end

-- Wanted: the first update connects and writes both triggers.
do
	local world = make_world()

	world.output.submit(R2, MODE.feedback, { 3, 4 })
	world.link.set_wanted(true)
	world.link.update()

	t.eq(world.fake.opens, 1, "connect: opened")
	t.eq(#world.fake.reports, 1, "connect: one report")

	local report = last_report(world)

	t.eq(#report, 48, "connect: report length from the pad")
	t.eq(report[1], 0x02, "connect: report id")
	t.eq(report[2], FLAG_RIGHT + FLAG_LEFT, "connect: both trigger flags")
	t.eq(right_of(report), FEEDBACK_3_4, "connect: right effect")
	t.eq(left_of(report), OFF, "connect: left effect")

	world.link.update()

	t.eq(#world.fake.reports, 1, "idle: nothing more is written")

	world.output.submit(L2, MODE.weapon, { 2, 5, 6 })
	world.link.update()

	report = last_report(world)

	t.eq(#world.fake.reports, 2, "change: one more report")
	t.eq(report[2], FLAG_LEFT, "change: only the changed trigger's flag")
	t.eq(left_of(report), WEAPON_2_5_6, "change: the new effect")
	t.eq(right_of(report), "00 00 00 00 00 00 00 00 00 00 00", "change: the other trigger's bytes stay empty")
end

-- A connection is announced once it has taken a write and lasted a few seconds, not when the
-- handle opens.
do
	local world = make_world()

	world.link.set_wanted(true)
	world.link.update()

	t.eq(#world.events, 0, "announce: nothing when the pad opens")
	t.eq(world.link.status().state, "connecting", "announce: state while the connection is unproven")
	t.eq(world.link.status().found_by, "setupapi", "announce: how the pad was found is known at once")

	world.advance(STABLE_MS - 1)

	t.eq(#world.events, 0, "announce: nothing before the connection has lasted")

	world.advance(1)

	t.eq(world.event_text(), "connected:setupapi", "announce: connected, with how the pad was found")
	t.eq(world.link.status().state, "connected", "announce: state")

	world.advance(60000)

	t.eq(#world.events, 1, "announce: once per connection")
end

-- A pad whose first write is still in flight is not announced, whatever the clock says.
do
	local world = make_world()

	world.fake.write_mode = "pending"
	world.link.set_wanted(true)
	world.link.update()
	world.advance(IO_TIMEOUT_MS - 1)

	t.eq(world.link.status().state, "connecting", "slow first write: still waiting just before the limit")
	t.eq(world.fake.closes, 0, "slow first write: not closed before the limit")

	world.advance(1)

	t.eq(world.fake.closes, 1, "write timeout: a write that never completes closes the pad")
	t.eq(#world.fake.final_reports, 0, "write timeout: no final report to a pad that does not take writes")
	t.check(world.logged("lost reason=write timeout"), "write timeout: logged", table.concat(world.logs, " / "))
	t.eq(world.event_text(), "missing:unstable", "write timeout: reported as an unstable pad, never as connected")
	t.eq(world.link.status().state, "searching", "write timeout: searching again")
end

-- While a write is in flight nothing is queued; the newest state goes out afterwards.
do
	local world = make_world()

	world.fake.write_mode = "pending"
	world.link.set_wanted(true)
	world.link.update()

	t.eq(#world.fake.reports, 1, "in flight: first report submitted")

	world.output.submit(R2, MODE.feedback, { 3, 4 })
	world.link.update()
	world.output.submit(R2, MODE.weapon, { 2, 5, 6 })
	world.link.update()

	t.eq(#world.fake.reports, 1, "in flight: no second submit")
	t.eq(world.fake.queued_writes, 0, "in flight: the HID queue is never used")

	world.fake.complete_writes(true)
	world.link.update()

	t.eq(#world.fake.reports, 2, "after completion: the next report goes out in the same update")
	t.eq(last_report(world)[2], FLAG_RIGHT, "after completion: only the right trigger changed")
	t.eq(right_of(last_report(world)), WEAPON_2_5_6, "after completion: the newest state, skipping the one in between")

	world.fake.complete_writes(true)
	world.link.update()
	world.link.update()

	t.eq(#world.fake.reports, 2, "settled: nothing more")
	t.eq(world.link.status().writes, 2, "status: completed writes are counted")
end

-- A long frame is not a slow write: completion is looked at before the clock.
do
	local world = make_world()

	world.fake.write_mode = "pending"
	world.link.set_wanted(true)
	world.link.update()
	world.fake.complete_writes(true)
	world.advance(IO_TIMEOUT_MS * 5)

	t.eq(world.fake.closes, 0, "long frame: a write that completed meanwhile is not a timeout")
	t.eq(world.link.status().writes, 1, "long frame: the write is counted")
end

-- A write that fails on a proven connection: close, tell, look again at once, write everything.
do
	local world = make_world()

	world.connect()
	world.output.submit(R2, MODE.feedback, { 3, 4 })
	world.fake.write_mode = "failed"
	world.link.update()

	t.eq(world.fake.closes, 1, "write failure: the pad is closed")
	t.eq(#world.fake.final_reports, 0, "write failure: no final report to a broken pad")
	t.eq(world.events[2], "lost:write error 31", "write failure: event with the error")
	t.eq(world.link.status().state, "searching", "write failure: searching")

	world.fake.write_mode = "done"
	world.link.update()

	t.eq(world.fake.opens, 2, "write failure: reconnect on the next update")

	local report = last_report(world)

	t.eq(report[2], FLAG_RIGHT + FLAG_LEFT, "reconnect: both triggers are written again")
	t.eq(right_of(report), FEEDBACK_3_4, "reconnect: with the current effect")
	t.eq(#world.events, 2, "reconnect: not announced before it has lasted")

	world.advance(STABLE_MS)

	t.eq(world.events[3], "connected:setupapi", "reconnect: announced once it has lasted")
end

-- A pad that opens but never takes a write is retried with a growing delay, not every frame,
-- and is never announced as connected or lost.
do
	local world = make_world()

	world.fake.write_mode = "failed"
	world.link.set_wanted(true)

	t.eq(attempt_seconds(world, 40), "0,2,6,14,24,34", "dead pad: backoff from 2 s to a 10 s ceiling")
	t.eq(world.event_text(), "missing:unstable", "dead pad: reported once, as unstable")
	t.eq(world.link.status().missing, "unstable", "dead pad: the status carries the reason")
	t.eq(world.link.status().losses, 6, "dead pad: every drop is counted")
end

-- A pad that takes writes but fails every read drops after a second each time. It must not be
-- announced as connected and lost over and over.
do
	local world = make_world()

	world.fake.fail_reads = true
	world.link.set_wanted(true)

	local attempts = attempt_seconds(world, 60)

	t.eq(world.event_text(), "missing:unstable", "flapping pad: one notice, no connected/lost pairs")
	t.eq(attempts, "0,4,10,20,32,44,56", "flapping pad: the delay between attempts grows to its ceiling")
	t.check(world.link.status().writes >= 7, "flapping pad: its writes did work", world.link.status().writes)

	-- Its triggers must not keep the last effect until a retry gets through, if one ever does.
	local final = world.fake.final_reports[1]

	t.eq(#world.fake.final_reports, world.link.status().losses, "flapping pad: Off before every close, as it still takes writes")
	t.eq(final and (right_of(final) .. " | " .. left_of(final)), OFF .. " | " .. OFF, "flapping pad: the closing report is Off on both triggers")
end

-- A pad that was unstable and then holds is announced, and the next search starts afresh.
do
	local world = make_world()

	world.fake.write_mode = "failed"
	world.link.set_wanted(true)
	world.link.update()
	world.advance(2000)
	world.fake.write_mode = "done"
	world.advance(4000)

	t.eq(world.fake.opens, 3, "recovered pad: third attempt")
	t.eq(world.link.status().state, "connecting", "recovered pad: unproven at first")
	t.eq(world.link.status().missing, "unstable", "recovered pad: the reason stays until the connection is proven")

	world.advance(STABLE_MS)

	t.eq(world.event_text(), "missing:unstable | connected:setupapi", "recovered pad: announced")
	t.eq(world.link.status().missing, nil, "recovered pad: no reason left")

	world.advance(16)
	world.fake.unplug()
	world.output.submit(R2, MODE.feedback, { 3, 4 })
	world.link.update()
	world.link.update()

	t.eq(world.events[3], "lost:write error 1167", "recovered pad: its loss is announced")
	t.eq(world.events[4], "missing:absent", "recovered pad: the search right after the loss")

	world.advance(1999)

	t.eq(world.fake.enumerations, 4, "recovered pad: the retry delay starts from 2 s again, not before")

	world.advance(1)

	t.eq(world.fake.enumerations, 5, "recovered pad: the retry delay starts from 2 s again")
end

-- No pad: attempts at 0, 2, 6, 14, 24, 34 s; the reason is reported when it changes.
do
	local world = make_world()

	world.fake.setupapi = {}
	world.link.set_wanted(true)

	t.eq(attempt_seconds(world, 40), "0,2,6,14,24,34", "no pad: backoff from 2 s to a 10 s ceiling")
	t.eq(#world.events, 1, "no pad: reported once")
	t.eq(world.events[1], "missing:absent", "no pad: reason")
	t.eq(world.link.status().state, "searching", "no pad: state")
	t.eq(world.link.status().missing, "absent", "no pad: status carries the reason")

	local failures = 0

	for _, line in ipairs(world.logs) do
		failures = failures + (line:find("connect failed", 1, true) and 1 or 0)
	end

	t.eq(failures, 1, "no pad: the same outcome is logged once, not at every attempt")
	t.check(world.logged("reason=absent") and world.logged("setupapi=0/20 cfgmgr=0/20"),
		"no pad: the log says what each list held", table.concat(world.logs, " / "))

	world.fake.setupapi = { { bluetooth = true } }
	world.clock = 44000
	world.link.update()

	t.eq(world.events[2], "missing:bluetooth", "bluetooth: a new reason is reported")
	t.check(world.logged("reason=bluetooth"), "bluetooth: a new outcome is logged")

	world.fake.setupapi = { { bluetooth = false } }
	world.clock = 54000
	world.link.update()

	t.eq(world.link.status().state, "connecting", "plugged in: opened at the next attempt")

	world.advance(STABLE_MS)

	t.eq(world.events[3], "connected:setupapi", "plugged in: announced")
	t.eq(world.link.status().missing, nil, "plugged in: no reason left")
end

-- A pad hidden by Steam Input is found through the second list.
do
	local world = make_world()

	world.fake.setupapi, world.fake.cfgmgr = {}, { { bluetooth = false } }
	world.connect()

	t.eq(world.events[1], "connected:cfgmgr", "hidden pad: connected through cfgmgr32")
end

-- A pad that is found but does not open.
do
	local world = make_world()

	world.fake.open_error = { reason = "open", error = 5 }
	world.link.set_wanted(true)
	world.link.update()

	t.eq(world.events[1], "missing:open", "open failure: reported")
	t.check(world.logs[#world.logs]:find("error=5", 1, true) ~= nil, "open failure: the error code is logged", world.logs[#world.logs])
end

-- The search itself raising an error counts as a failed attempt.
do
	local world = make_world()
	local raised = false

	world.fake.hid.enumerate = function ()
		raised = true

		error("ffi exploded", 0)
	end

	world.link.set_wanted(true)
	world.link.update()

	t.check(raised, "search error: the search ran")
	t.eq(world.events[1], "missing:error", "search error: reported")
	t.check(world.logged("ffi exploded"), "search error: the error text is logged")

	world.advance(16)

	t.eq(#world.events, 1, "search error: no retry on the next frame")
end

-- Unplugged while idle: the once-a-second read notices, and the replugged pad gets the state back.
do
	local world = make_world()

	world.output.submit(R2, MODE.feedback, { 3, 4 })
	world.link.set_wanted(true)
	world.link.update()

	t.eq(world.fake.status_requests, nil, "ping: none right after connecting")

	world.advance(999)

	t.eq(world.fake.status_requests, nil, "ping: none before 1 s")

	world.advance(1)

	t.eq(world.fake.status_requests, 1, "ping: one read after 1 s")

	world.advance(16)

	t.check(world.link.status().pad_status ~= nil, "ping: the pad's answer is kept for the status command")

	world.advance(1000)

	t.eq(world.fake.status_requests, 2, "ping: one read per second")

	world.advance(STABLE_MS)

	t.eq(world.event_text(), "connected:setupapi", "ping: the connection is proven by now")

	world.advance(16)
	world.fake.unplug()
	world.advance(1000)
	world.advance(16)

	t.eq(world.events[2], "lost:read error 1167", "unplug: noticed by the read")
	t.eq(world.fake.closes, 1, "unplug: handle closed")
	t.eq(#world.fake.final_reports, 1, "unplug noticed by a read: Off is tried, a pad that fails a read may still take writes")
	t.check(world.logged("final_off=failed 1167"), "unplug: the Off report fails at once, and the log says so", table.concat(world.logs, " / "))

	world.advance(16)

	t.eq(world.events[3], "missing:absent", "unplug: the immediate retry finds nothing")

	world.fake.replug()
	world.advance(1000)

	t.eq(world.fake.opens, 1, "replug: not before the retry delay")

	world.advance(1000)

	t.eq(world.fake.opens, 2, "replug: reconnected after the retry delay")
	t.eq(right_of(last_report(world)), FEEDBACK_3_4, "replug: the current effect is written again")
	t.eq(last_report(world)[2], FLAG_RIGHT + FLAG_LEFT, "replug: both triggers")
end

-- A read that completes inside the request (a report was already waiting) must not stop the
-- pings: the next one is due a second later like any other.
do
	local world = make_world()

	world.fake.read_mode = "sync"
	world.link.set_wanted(true)
	world.link.update()

	for _ = 1, 5 do
		world.advance(1000)
	end

	t.eq(world.fake.status_requests, 5, "sync read: one ping per second goes on")
	t.check(world.link.status().pad_status ~= nil, "sync read: the answer is kept")

	world.fake.unplug()
	world.advance(1000)

	t.eq(world.events[#world.events], "lost:read error 1167", "sync read: an unplugged pad is still noticed")
end

-- A read that comes back without a status and without an error is not a failure.
do
	local world = make_world()

	world.connect()
	world.fake.status = nil
	world.advance(1000)
	world.advance(16)

	t.eq(world.link.status().state, "connected", "empty read: still connected")
	t.eq(#world.events, 1, "empty read: no event")
end

-- A read still in flight does not start a second one, and one that never completes closes the pad.
do
	local world = make_world()

	world.connect()
	world.advance(16)

	local reads = world.fake.status_requests

	world.fake.hold_reads = true
	world.advance(1000)

	t.eq(world.fake.status_requests, reads + 1, "slow read: started")

	world.advance(1000)

	t.eq(world.fake.status_requests, reads + 1, "slow read: no second read while one is in flight")
	t.eq(world.fake.closes, 0, "slow read: not closed before the limit")

	world.advance(IO_TIMEOUT_MS - 1000)

	t.eq(world.fake.closes, 1, "read timeout: a read that never completes closes the pad")
	t.eq(world.events[2], "lost:read timeout", "read timeout: event")
	t.eq(#world.fake.final_reports, 1, "read timeout: Off is sent, the pad may still take writes")
end

-- An error inside an I/O callback is a bug in the mod, not a lost pad: it is raised to the caller.
do
	local world = make_world()

	world.connect()
	world.fake.hid.last_callback_error = "callback exploded"

	local ok, err = pcall(world.link.update)

	t.check(not ok and tostring(err):find("callback exploded", 1, true) ~= nil, "callback error: raised with the text", tostring(err))
	t.eq(world.fake.hid.last_callback_error, nil, "callback error: taken, so it is raised once")
	t.eq(world.fake.closes, 0, "callback error: the pad is left for the caller to close")

	world.link.close("failed")

	t.eq(#world.fake.final_reports, 1, "callback error: close still sends the final Off report")
end

-- Switched off: both triggers Off through the closing report, and no more searching.
do
	local world = make_world()

	world.output.submit(R2, MODE.feedback, { 3, 4 })
	world.connect()
	world.link.set_wanted(false)

	t.eq(world.fake.closes, 1, "switched off: closed")
	t.eq(#world.fake.final_reports, 1, "switched off: final report")

	local final = world.fake.final_reports[1]

	t.eq(final[2], FLAG_RIGHT + FLAG_LEFT, "switched off: both flags")
	t.eq(right_of(final), OFF, "switched off: right Off")
	t.eq(left_of(final), OFF, "switched off: left Off")
	t.eq(world.link.status().state, "off", "switched off: state")
	t.eq(#world.events, 1, "switched off: closing on purpose is not a lost pad")

	local searches = world.fake.enumerations

	world.advance(60000)

	t.eq(world.fake.enumerations, searches, "switched off: no searching")

	world.link.set_wanted(true)
	world.link.update()

	t.eq(world.fake.opens, 2, "switched on again: reconnects at once")
	t.eq(right_of(last_report(world)), FEEDBACK_3_4, "switched on again: the wanted effect is written")

	world.advance(STABLE_MS)

	t.eq(world.events[2], "connected:setupapi", "switched on again: announced like any new connection")
end

-- Closing with I/O in flight: unfinished blocks are kept alive, and late callbacks are ignored.
do
	local world = make_world()

	world.fake.write_mode = "pending"
	world.fake.leak_on_close = true
	world.link.set_wanted(true)
	world.link.update()

	local stale_pad = world.fake.pad
	local stale_op = stale_pad.write_pending

	world.link.close("test")

	t.eq(#world.leaks, 1, "close in flight: the unfinished block is kept")
	t.eq(world.link.status().state, "off", "close: state")
	t.eq(world.link.status().leaked, 1, "close: leak count in the status")

	world.link.set_wanted(true)
	world.fake.write_mode = "done"
	world.link.update()
	stale_op.on_done({ ok = false, error = 995 })
	world.advance(STABLE_MS)

	t.eq(world.link.status().state, "connected", "late callback of a closed pad does not disturb the new connection")
	t.eq(world.event_text(), "connected:setupapi", "late callback: no lost event")
end

-- close() without a pad is harmless, and close() ends the wish to connect.
do
	local world = make_world()

	world.link.close("nothing open")
	world.link.set_wanted(true)
	world.link.update()
	world.link.close("unload")
	world.advance(5000)

	t.eq(world.fake.opens, 1, "close: no reconnect afterwards")
	t.eq(#world.fake.final_reports, 1, "close: final Off report")
end

t.finish()
