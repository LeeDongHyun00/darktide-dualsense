-- What the player is told in chat, and how often.
--
-- Most notices are told once per session. The pad connection is the exception: "connected" and
-- "disconnected" are told every time (core/device_link.lua reports them only for a connection
-- that had proven itself, so they cannot repeat quickly), and a proven connection ends the
-- "told once" of the pad problems, so the next one is told again.
--
-- deps: notify(message_id)

local MISSING_MESSAGE = {
	absent = "msg_missing_absent",
	bluetooth = "msg_missing_bluetooth",
	open = "msg_missing_open",
	unstable = "msg_missing_unstable",
}
local MISSING_OTHER = "msg_missing_error"

return function (deps)
	local notify = deps.notify
	local told = {}
	local lost_told = false

	local Notices = {}

	Notices.once = function (message_id)
		if not told[message_id] then
			told[message_id] = true

			notify(message_id)
		end
	end

	local function forget_pad_problems()
		for _, message_id in pairs(MISSING_MESSAGE) do
			told[message_id] = nil
		end

		told[MISSING_OTHER] = nil
	end

	-- The events of core/device_link.lua: "connected", "lost", and "missing" with a reason.
	Notices.link_event = function (name, detail)
		if name == "connected" then
			forget_pad_problems()

			lost_told = false

			notify("msg_connected")
		elseif name == "lost" then
			lost_told = true

			notify("msg_lost")
		elseif name == "missing" and not (detail == "absent" and lost_told) then
			-- Right after "disconnected", "not found" adds nothing.
			Notices.once(MISSING_MESSAGE[detail] or MISSING_OTHER)
		end
	end

	return Notices
end
