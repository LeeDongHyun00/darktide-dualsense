-- Output layer: the effect the game wants on each trigger, and what still has to be written to
-- the pad. Pure logic, no I/O.
--
-- The game's HapticTrigger reuses its parameter tables, so a request is validated and encoded
-- the moment it arrives and only the bytes are kept. A request the encoder rejects becomes Off
-- and is reported once per combination: clamping it would quietly produce an effect the PS5
-- version never plays. Only the first MAX_INVALID_REPORTS combinations are reported, so rejected
-- values that change every frame cannot fill the log.
--
-- deps: effects (shared/effects.lua)
--       trigger_index { l2 = n, r2 = n }, the game's HapticTriggerSettings.trigger_index
--       on_invalid(text), optional, called once per rejected combination
--       on_change(side, status, mode, params), optional, called when a trigger's wanted effect
--         changes; side is "right" or "left", status is what the encoder said

local MAX_INVALID_REPORTS = 32

return function (deps)
	local effects = deps.effects
	local on_invalid, on_change = deps.on_invalid, deps.on_change
	local side_of_index = {
		[deps.trigger_index.l2] = "left",
		[deps.trigger_index.r2] = "right",
	}

	-- wanted: what the game asked for last. sent: what the pad was last given, nil when unknown.
	local wanted = { right = effects.off(), left = effects.off() }
	local sent = {}
	local reported, reports = {}, 0
	local submits, invalid = 0, 0

	local Output = {}

	-- Callers check this before they build a report's text: past the limit nothing is formatted.
	local function still_reporting()
		return reports < MAX_INVALID_REPORTS
	end

	local function report_once(text)
		if reported[text] then
			return
		end

		reported[text] = true
		reports = reports + 1

		if on_invalid then
			on_invalid(text)

			if not still_reporting() then
				on_invalid("more rejected effects are not reported")
			end
		end
	end

	local function same(a, b)
		if not (a and b) then
			return false
		end

		for i = 1, effects.EFFECT_LENGTH do
			if a[i] ~= b[i] then
				return false
			end
		end

		return true
	end

	-- The proxy device's set_trigger_effect, without the mask: the index already names the side.
	Output.submit = function (trigger_index, mode, params)
		submits = submits + 1

		local side = side_of_index[trigger_index]

		if not side then
			invalid = invalid + 1

			if still_reporting() then
				report_once(string.format("trigger index %s is not L2 or R2", tostring(trigger_index)))
			end

			return
		end

		local status, bytes, reason = effects.encode(mode, params)

		if status == "invalid" then
			invalid = invalid + 1

			if still_reporting() then
				report_once(string.format("%s rejected: %s", effects.describe(mode, params), tostring(reason)))
			end
		end

		local changed = not same(wanted[side], bytes)

		wanted[side] = bytes

		if changed and on_change then
			on_change(side, status, mode, params)
		end
	end

	-- The effects to write now: right, left. A side that already matches the pad is nil.
	Output.pending = function ()
		local right = not same(wanted.right, sent.right) and wanted.right or nil
		local left = not same(wanted.left, sent.left) and wanted.left or nil

		return right, left
	end

	-- Records what a write carried. Pass what pending() returned.
	Output.mark_sent = function (right, left)
		sent.right = right or sent.right
		sent.left = left or sent.left
	end

	-- The pad's state is unknown again (reconnect, or a failed write): everything is pending.
	Output.forget_sent = function ()
		sent.right, sent.left = nil, nil
	end

	Output.status = function ()
		return {
			right = effects.hex(wanted.right),
			left = effects.hex(wanted.left),
			submits = submits,
			invalid = invalid,
		}
	end

	return Output
end
