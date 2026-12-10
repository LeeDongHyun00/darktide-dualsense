-- Tests for the chat notices (core/notices.lua): what the player is told, and how often.
-- Run: luajit tests/notices_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("notices")
local make_notices = dofile(t.root .. "/mod/darktide_dualsense/scripts/mods/darktide_dualsense/core/notices.lua")

local function setup()
	local told = {}
	local notices = make_notices({
		notify = function (message_id)
			told[#told + 1] = message_id
		end,
	})

	return notices, function ()
		return table.concat(told, " ")
	end
end

-- once(): a notice is told the first time only.
do
	local notices, told = setup()

	notices.once("msg_failed")
	notices.once("msg_failed")
	notices.once("msg_unavailable_ffi")

	t.eq(told(), "msg_failed msg_unavailable_ffi", "once: each notice is told one time")
end

-- Every reason for a missing pad has its own notice, told once; an unknown reason gets the
-- general one.
do
	local notices, told = setup()

	for _, reason in ipairs({ "absent", "bluetooth", "open", "unstable", "error", "enumerate", "something new" }) do
		notices.link_event("missing", reason)
		notices.link_event("missing", reason)
	end

	t.eq(told(), "msg_missing_absent msg_missing_bluetooth msg_missing_open msg_missing_unstable msg_missing_error",
		"missing: one notice per reason, the general one for the rest")
end

-- Connecting and disconnecting are told every time.
do
	local notices, told = setup()

	notices.link_event("connected", "setupapi")
	notices.link_event("lost", "write error 1167")
	notices.link_event("connected", "cfgmgr")
	notices.link_event("lost", "read error 1167")

	t.eq(told(), "msg_connected msg_lost msg_connected msg_lost", "connected and lost: told each time")
end

-- Right after "disconnected", "not found" adds nothing; other reasons still do.
do
	local notices, told = setup()

	notices.link_event("connected", "setupapi")
	notices.link_event("lost", "read error 1167")
	notices.link_event("missing", "absent")

	t.eq(told(), "msg_connected msg_lost", "after a disconnect: not-found is not added")

	notices.link_event("missing", "bluetooth")

	t.eq(told(), "msg_connected msg_lost msg_missing_bluetooth", "after a disconnect: a Bluetooth pad is still pointed out")
end

-- A proven connection ends the "told once": the next problem of the same kind is told again.
do
	local notices, told = setup()

	notices.link_event("missing", "bluetooth")
	notices.link_event("connected", "setupapi")
	notices.link_event("lost", "write error 1167")
	notices.link_event("missing", "bluetooth")

	t.eq(told(), "msg_missing_bluetooth msg_connected msg_lost msg_missing_bluetooth", "after a connection: told again")

	notices.link_event("missing", "bluetooth")

	t.eq(told(), "msg_missing_bluetooth msg_connected msg_lost msg_missing_bluetooth", "after a connection: and again only once")
end

-- "Not found" without a disconnect before it (the feature was switched off and on while the pad
-- was unplugged) is told.
do
	local notices, told = setup()

	notices.link_event("missing", "absent")
	notices.link_event("connected", "setupapi")
	notices.link_event("missing", "absent")

	t.eq(told(), "msg_missing_absent msg_connected msg_missing_absent", "not found after a closed connection: told")
end

-- Notices that are not about the pad are not forgotten by a connection.
do
	local notices, told = setup()

	notices.once("msg_hooks_missing")
	notices.link_event("connected", "setupapi")
	notices.once("msg_hooks_missing")

	t.eq(told(), "msg_hooks_missing msg_connected", "other notices: still told once")
end

t.finish()
