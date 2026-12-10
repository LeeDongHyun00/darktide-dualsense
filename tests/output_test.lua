-- Tests for the output layer: what the game asked for per trigger, and what still has to be
-- written to the pad.
-- Run: luajit tests/output_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("output")
local Effects = dofile(t.root .. "/shared/effects.lua")
local make_output = dofile(t.root .. "/mod/darktide_dualsense/scripts/mods/darktide_dualsense/core/output.lua")
local MODE = Effects.MODE

local L2, R2 = 0, 1
local OFF = "05 00 00 00 00 00 00 00 00 00 00"
local FEEDBACK_3_4 = "21 F8 03 00 B6 6D 1B 00 00 00 00"
local WEAPON_2_5_6 = "25 24 00 05 00 00 00 00 00 00 00"

local function hex(bytes)
	return bytes and Effects.hex(bytes) or nil
end

local function new_output(notes)
	return make_output({
		effects = Effects,
		trigger_index = { l2 = L2, r2 = R2 },
		on_invalid = function (text)
			notes[#notes + 1] = text
		end,
	})
end

-- A fresh output wants both triggers Off and has sent nothing, so the first flush is a full Off.
do
	local output = new_output({})
	local right, left = output.pending()

	t.eq(hex(right), OFF, "fresh: right pending Off")
	t.eq(hex(left), OFF, "fresh: left pending Off")

	output.mark_sent(right, left)
	right, left = output.pending()

	t.check(right == nil and left == nil, "fresh: nothing pending after the first flush")
end

-- One trigger changes: only that side is pending.
do
	local output = new_output({})

	output.mark_sent(output.pending())
	output.submit(R2, MODE.feedback, { 3, 4 })

	local right, left = output.pending()

	t.eq(hex(right), FEEDBACK_3_4, "right change: right pending")
	t.check(left == nil, "right change: left untouched")

	output.mark_sent(right, left)
	output.submit(R2, MODE.feedback, { 3, 4 })
	right, left = output.pending()

	t.check(right == nil and left == nil, "same effect again: nothing pending")

	output.submit(L2, MODE.weapon, { 2, 5, 6 })
	right, left = output.pending()

	t.check(right == nil, "left change: right untouched")
	t.eq(hex(left), WEAPON_2_5_6, "left change: left pending")
end

-- Both triggers change in one frame: one flush carries both.
do
	local output = new_output({})

	output.mark_sent(output.pending())
	output.submit(L2, MODE.feedback, { 3, 4 })
	output.submit(R2, MODE.weapon, { 2, 5, 6 })

	local right, left = output.pending()

	t.eq(hex(right), WEAPON_2_5_6, "both change: right pending")
	t.eq(hex(left), FEEDBACK_3_4, "both change: left pending")
end

-- Only the newest request per trigger counts, and a change that returns to what the pad already
-- has needs no write.
do
	local output = new_output({})

	output.mark_sent(output.pending())
	output.submit(R2, MODE.feedback, { 3, 4 })
	output.submit(R2, MODE.weapon, { 2, 5, 6 })

	t.eq(hex((output.pending())), WEAPON_2_5_6, "coalesce: newest request wins")

	output.submit(R2, MODE.off)

	local right, left = output.pending()

	t.check(right == nil and left == nil, "coalesce: back to the sent state needs no write")
end

-- The game reuses its parameter tables, so the bytes are taken at submit time.
do
	local output = new_output({})
	local params = { 3, 4 }

	output.mark_sent(output.pending())
	output.submit(R2, MODE.feedback, params)

	params[1], params[2] = 9, 8

	t.eq(hex((output.pending())), FEEDBACK_3_4, "reused params: bytes fixed at submit")
end

-- Invalid combinations become Off and are reported once each.
do
	local notes = {}
	local output = new_output(notes)

	output.mark_sent(output.pending())
	output.submit(R2, MODE.feedback, { 3, 4 })
	output.mark_sent(output.pending())
	output.submit(R2, MODE.slope_feedback, { 3, 5, 0, 0 })

	t.eq(hex((output.pending())), OFF, "invalid: becomes Off")
	t.eq(#notes, 1, "invalid: reported")
	t.check(notes[1]:find("slope_feedback(3,5,0,0)", 1, true) ~= nil, "invalid: report names the effect", notes[1])
	t.check(notes[1]:find("start_strength", 1, true) ~= nil, "invalid: report names the reason", notes[1])

	output.submit(L2, MODE.slope_feedback, { 3, 5, 0, 0 })
	output.submit(R2, MODE.slope_feedback, { 3, 5, 0, 0 })

	t.eq(#notes, 1, "invalid: the same combination is reported once")

	output.submit(R2, MODE.slope_feedback, { 3, 5, 1, 0 })

	t.eq(#notes, 2, "invalid: a different combination is reported")
	t.eq(output.status().invalid, 4, "invalid: every invalid request is counted")
end

-- A documented Off case (strength 0) is not an error.
do
	local notes = {}
	local output = new_output(notes)

	output.mark_sent(output.pending())
	output.submit(R2, MODE.feedback, { 3, 4 })
	output.mark_sent(output.pending())
	output.submit(R2, MODE.feedback, { 3, 0 })

	t.eq(hex((output.pending())), OFF, "strength 0: Off")
	t.eq(#notes, 0, "strength 0: not reported as invalid")
end

-- Rejected effects whose values keep changing cannot fill the log or the memory: after a fixed
-- number of different reports there is one closing note, and then silence.
do
	local notes = {}
	local output = new_output(notes)
	local LIMIT = 32

	for start = 1, LIMIT + 20 do
		-- slope_feedback needs start < end; each start position past the range is a new text.
		output.submit(R2, MODE.slope_feedback, { 100 + start, 5, 1, 1 })
	end

	t.eq(#notes, LIMIT + 1, "report limit: the limit, plus one closing note")
	t.check(notes[LIMIT]:find("slope_feedback(132,5,1,1)", 1, true) ~= nil, "report limit: the last report before the limit", notes[LIMIT])
	t.check(notes[LIMIT + 1]:find("not reported", 1, true) ~= nil, "report limit: the closing note says so", notes[LIMIT + 1])
	t.eq(output.status().invalid, LIMIT + 20, "report limit: every rejected request is still counted")
	t.eq(hex((output.pending())), OFF, "report limit: rejected effects still become Off")

	output.submit(7, MODE.feedback, { 3, 4 })

	t.eq(#notes, LIMIT + 1, "report limit: holds for an unknown trigger index too")
end

-- A trigger index the game does not define is ignored and reported once.
do
	local notes = {}
	local output = new_output(notes)

	output.mark_sent(output.pending())
	output.submit(7, MODE.feedback, { 3, 4 })
	output.submit(7, MODE.feedback, { 3, 4 })

	local right, left = output.pending()

	t.check(right == nil and left == nil, "unknown trigger: nothing pending")
	t.eq(#notes, 1, "unknown trigger: reported once")
end

-- After a reconnect the pad's state is unknown: both sides are pending again.
do
	local output = new_output({})

	output.mark_sent(output.pending())
	output.submit(R2, MODE.feedback, { 3, 4 })
	output.mark_sent(output.pending())
	output.forget_sent()

	local right, left = output.pending()

	t.eq(hex(right), FEEDBACK_3_4, "forget: right pending again")
	t.eq(hex(left), OFF, "forget: left pending again")
end

-- mark_sent with one side leaves the other side pending.
do
	local output = new_output({})
	local right = output.pending()

	output.mark_sent(right, nil)

	local right_after, left_after = output.pending()

	t.check(right_after == nil, "partial flush: sent side is done")
	t.eq(hex(left_after), OFF, "partial flush: other side still pending")
end

-- The change callback fires when a trigger's wanted effect changes, not on repeats.
do
	local changes = {}
	local output = make_output({
		effects = Effects,
		trigger_index = { l2 = L2, r2 = R2 },
		on_change = function (side, status, mode, params)
			changes[#changes + 1] = string.format("%s %s %s", side, status, Effects.describe(mode, params))
		end,
	})

	output.submit(R2, MODE.off)

	t.eq(#changes, 0, "change: Off on a fresh output is no change")

	output.submit(R2, MODE.feedback, { 3, 4 })
	output.submit(R2, MODE.feedback, { 3, 4 })
	output.submit(L2, MODE.slope_feedback, { 3, 5, 0, 0 })
	output.submit(L2, MODE.weapon, { 2, 5, 6 })
	output.submit(R2, MODE.slope_feedback, { 3, 5, 0, 0 })

	t.eq(table.concat(changes, " | "),
		"right effect feedback(3,4) | left effect weapon(2,5,6) | right invalid slope_feedback(3,5,0,0)",
		"change: one call per real change, with the side and the encoder's verdict")
end

-- Status for the diagnostics command.
do
	local output = new_output({})

	output.submit(R2, MODE.feedback, { 3, 4 })

	local status = output.status()

	t.eq(status.right, FEEDBACK_3_4, "status: wanted right effect")
	t.eq(status.left, OFF, "status: wanted left effect")
	t.eq(status.submits, 1, "status: submit count")
	t.eq(status.invalid, 0, "status: invalid count")
end

t.finish()
