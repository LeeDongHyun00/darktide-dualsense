-- Reads a USB output report the way the tests need it: which triggers it sets, and with which
-- effect bytes. The layout is the one shared/effects.lua writes (trigger flags in byte 2, the
-- right trigger's 11 effect bytes from byte 12, the left one's from byte 23). It is written out
-- here a second time on purpose: a test that read reports with the encoder's own constants could
-- not catch a wrong offset.

local FLAG_RIGHT, FLAG_LEFT = 0x04, 0x08
local RIGHT_FIRST, LEFT_FIRST = 12, 23
local EFFECT_LENGTH = 11

local function effect_hex(report, first)
	local parts = {}

	for i = first, first + EFFECT_LENGTH - 1 do
		parts[#parts + 1] = string.format("%02X", report[i])
	end

	return table.concat(parts, " ")
end

local function has_flag(report, flag)
	return math.floor(report[2] / flag) % 2 == 1
end

local PadReport = { FLAG_RIGHT = FLAG_RIGHT, FLAG_LEFT = FLAG_LEFT }

-- The effect bytes of one trigger as hex text, whether or not the report's flags set that trigger.
PadReport.right = function (report)
	return effect_hex(report, RIGHT_FIRST)
end

PadReport.left = function (report)
	return effect_hex(report, LEFT_FIRST)
end

-- The effect each trigger of `pad` was last sent by `reports` (in the order written, each tagged
-- with report.pad as tests/support/fake_hid.lua does); `none` for a trigger no report has set.
PadReport.last = function (reports, pad, none)
	local right, left = none, none

	for _, report in ipairs(reports) do
		if report.pad == pad then
			right = has_flag(report, FLAG_RIGHT) and PadReport.right(report) or right
			left = has_flag(report, FLAG_LEFT) and PadReport.left(report) or left
		end
	end

	return right, left
end

return PadReport
