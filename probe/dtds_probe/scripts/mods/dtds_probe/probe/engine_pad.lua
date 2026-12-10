-- Path A2 (G0-4, G0-5). On PC the engine's PS5Pad1 has no set_trigger_effect, the call the game
-- makes on PS5, but it does expose set_trigger_effect_off/_feedback/_weapon/_vibration/
-- _slope_feedback. Their arguments are undocumented, so discover() reads each signature from the
-- engine's own argument errors ("bad argument #2 to 'f' (number expected, got no value)"),
-- calling with neutral placeholders: zeros and empty tables, which select no trigger or ask
-- for zero strength. feedback_candidates() turns the feedback signature into argument lists
-- for "R2 feedback at (position, strength)". Read-back happens in the probe.
--
-- Returns a factory: function () -> EnginePad.

local FUNCTION_PREFIX = "set_trigger_effect_"
local FUNCTIONS = { "off", "feedback", "weapon", "vibration", "slope_feedback" }
local MAX_ARGS = 6
local BLIND_SHAPES = {
	{ "number", "number", "number" },
	{ "number", "number", "number", "number" },
}

local unpack_args = rawget(_G, "unpack") or table.unpack

return function ()
	local EnginePad = {
		FUNCTIONS = FUNCTIONS,
	}

	local function placeholder(kind)
		if kind == "number" then
			return 0
		elseif kind == "table" then
			return {}
		elseif kind == "boolean" then
			return false
		elseif kind == "string" then
			return ""
		end

		return nil
	end

	local function parse_arg_error(message)
		return tonumber(message:match("bad argument #(%d+)")), message:match("%((%a+) expected")
	end

	EnginePad.function_name = function (short_name)
		return FUNCTION_PREFIX .. short_name
	end

	-- Calls fn with 0, 1, 2 ... placeholder arguments until it accepts them. Returns
	-- { arity, types, trail } on success, { types, trail, error } when an error does not name
	-- the next argument. trail[k + 1] is the error for the call with k arguments.
	EnginePad.discover = function (fn)
		local args, types, trail = {}, {}, {}

		for count = 0, MAX_ARGS do
			local ok, err = pcall(fn, unpack_args(args, 1, count))

			if ok then
				return { arity = count, types = types, trail = trail }
			end

			local message = tostring(err)
			local index, kind = parse_arg_error(message)
			local value = kind and placeholder(kind)

			trail[#trail + 1] = message

			if index ~= count + 1 or value == nil then
				return { types = types, trail = trail, error = message }
			end

			types[index] = kind
			args[index] = value
		end

		return { types = types, trail = trail, error = string.format("no success with %d arguments", MAX_ARGS) }
	end

	-- Argument lists for R2 feedback, one per reading of the leading trigger argument: a trigger
	-- index (r2 = 1), a trigger mask (r2 = 2), or both like the PS5 call. selector holds the
	-- leading arguments, for the matching off call. An unknown shape gives no candidates.
	EnginePad.feedback_candidates = function (signature, settings, position, strength)
		local index_r2 = settings.trigger_index.r2
		local mask_r2 = settings.trigger_mask.r2
		local shape = table.concat(signature.types or {}, ",")

		if shape == "number,number,number" then
			return {
				{ reading = "index", selector = { index_r2 }, args = { index_r2, position, strength } },
				{ reading = "mask", selector = { mask_r2 }, args = { mask_r2, position, strength } },
			}
		elseif shape == "number,number,number,number" then
			return {
				{ reading = "index+mask", selector = { index_r2, mask_r2 }, args = { index_r2, mask_r2, position, strength } },
			}
		elseif shape == "number,table" then
			return {
				{ reading = "index", selector = { index_r2 }, args = { index_r2, { position, strength } } },
				{ reading = "mask", selector = { mask_r2 }, args = { mask_r2, { position, strength } } },
			}
		elseif shape == "number,number,table" then
			return {
				{ reading = "index+mask", selector = { index_r2, mask_r2 }, args = { index_r2, mask_r2, { position, strength } } },
			}
		end

		return {}
	end

	-- Candidates for a feedback function that takes any arguments without complaint, so no error
	-- names its shape (run 2: all five functions returned even with no arguments). Only the
	-- all-number shapes are tried. The functions already handled missing arguments safely, and
	-- a trigger, position or strength is a number in every reading. The pad's read-back decides.
	EnginePad.blind_candidates = function (settings, position, strength)
		local candidates = {}

		for _, types in ipairs(BLIND_SHAPES) do
			for _, candidate in ipairs(EnginePad.feedback_candidates({ types = types }, settings, position, strength)) do
				candidates[#candidates + 1] = {
					reading = candidate.reading,
					selector = candidate.selector,
					args = candidate.args,
					blind = true,
				}
			end
		end

		return candidates
	end

	-- Off arguments for a candidate: its selector cut to the off signature's arity, or nil when
	-- that arity is unknown or longer than the selector. An off function that accepts no
	-- arguments without complaint may still read a trigger selector, so it gets the whole one.
	EnginePad.off_args = function (off_signature, candidate)
		local arity = off_signature and off_signature.arity

		if not arity or arity > #candidate.selector then
			return nil
		end

		local count = arity == 0 and #candidate.selector or arity
		local args = {}

		for i = 1, count do
			args[i] = candidate.selector[i]
		end

		return args
	end

	EnginePad.call = function (fn, args)
		return pcall(fn, unpack_args(args, 1, #args))
	end

	EnginePad.args_text = function (args)
		local parts = {}

		for i, value in ipairs(args) do
			if type(value) == "table" then
				parts[i] = "{" .. EnginePad.args_text(value) .. "}"
			else
				parts[i] = tostring(value)
			end
		end

		return table.concat(parts, ",")
	end

	return EnginePad
end
