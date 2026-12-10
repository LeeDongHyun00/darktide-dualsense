-- G0-12 probe: runs the game's own HapticTrigger code with the shared capture answering
-- (shared/trigger_capture.lua) and records what it sends, without touching any device. The
-- sweep compares every template with the values the game's code should produce and lists what
-- the encoder rejects.
--
-- deps: capture (an instance of shared/trigger_capture.lua), HapticTrigger,
--       HapticTriggerSettings, effects

local LEVELS = { "off", "subtle", "strong", "full" }
local AMMO_PERCENTAGES = { false, 25, 15, 0 } -- false: no ammo value set
local SIDES = { "left", "right" }
local RUNTIME_FREQUENCY = 1 / 0.12 -- 1 / auto_fire_time, as action_shoot computes it

return function (deps)
	local shared = deps.capture
	local HapticTrigger = deps.HapticTrigger
	local settings = deps.HapticTriggerSettings
	local effects = deps.effects
	local MODE = effects.MODE

	local Capture = {
		method = "not installed",
		detail = "",
	}

	local current -- calls that reached the proxy during record(), or nil

	local proxy = {
		active = function ()
			return true
		end,
		set_trigger_effect = function (index, mask, mode, params)
			if current then
				current[#current + 1] = { index = index, mask = mask, mode = mode, params = effects.copy_params(params) }
			end
		end,
	}

	-- Returns "upvalue", "fallback" or "failed"; Capture.detail says more. Outside the probe's
	-- own calls the game's output goes where it always went, so there is nothing to release.
	Capture.install = function ()
		Capture.method = shared.install(proxy)
		Capture.detail = shared.detail

		return Capture.method
	end

	local function round(value)
		if value >= 0 then
			return math.floor(value + 0.5)
		end

		return math.ceil(value - 0.5)
	end

	-- Mirrors HapticTrigger._apply_current_template and the _set_*_effect methods (1.14.1).
	local function expected_apply(side_settings, multiplier)
		if not side_settings then
			return MODE.off
		end

		local weapon = side_settings.weapon
		local slope = side_settings.slope_feedback
		local multi = side_settings.multi_position_feedback
		local feedback = side_settings.feedback

		if weapon then
			return MODE.weapon, { weapon.start_position, weapon.end_position, round(weapon.strength * multiplier) }
		elseif slope then
			return MODE.slope_feedback, {
				slope.start_position,
				slope.end_position,
				round(slope.start_strength * multiplier),
				round(slope.end_strength * multiplier),
			}
		elseif multi then
			local strengths = {}

			for i = 1, #multi.strength do
				strengths[i] = round(multi.strength[i] * multiplier)
			end

			return MODE.multi_position_feedback, strengths
		elseif feedback then
			return MODE.feedback, { feedback.position, round(feedback.strength * multiplier) }
		end

		return MODE.off
	end

	local function deep_copy(value)
		if type(value) ~= "table" then
			return value
		end

		local copy = {}

		for key, inner in pairs(value) do
			copy[key] = deep_copy(inner)
		end

		return copy
	end

	local function deep_equal(a, b)
		if type(a) ~= "table" or type(b) ~= "table" then
			return a == b
		end

		for key, value in pairs(a) do
			if not deep_equal(value, b[key]) then
				return false
			end
		end

		for key in pairs(b) do
			if a[key] == nil then
				return false
			end
		end

		return true
	end

	local function sorted_keys(t)
		local keys = {}

		for key in pairs(t) do
			keys[#keys + 1] = key
		end

		table.sort(keys, function (a, b)
			return tostring(a) < tostring(b)
		end)

		return keys
	end

	-- Calls a HapticTrigger method with the capture answering. Returns ok, error.
	local function call(trigger, method, ...)
		return shared.call(trigger[method], trigger, ...)
	end

	-- Like call, and also returns the calls that reached the proxy meanwhile.
	local function record(trigger, method, ...)
		current = {}

		local ok, err = call(trigger, method, ...)
		local calls = current

		current = nil

		return calls, ok, err
	end

	local function new_trigger(side)
		local ok, trigger = pcall(HapticTrigger.new, HapticTrigger, side)

		return ok and trigger or nil
	end

	-- The multiplier setters for a template's settings type.
	local function setters(template, group)
		local settings_type = template.settings_type or group

		return "set_haptic_trigger_" .. settings_type .. "_resistance_strength",
			"set_haptic_trigger_" .. settings_type .. "_vibration_strength"
	end

	-- Runs every template x multiplier level (and ammo level for vibration) through fresh
	-- HapticTrigger instances, records what reaches the proxy, compares the template output
	-- with the expected values and lists the combinations the encoder rejects.
	Capture.sweep = function (templates)
		local result = {
			rows = 0,
			calls = 0,
			invalid_calls = 0,
			mismatches = {},
			unique_invalid = {},
			errors = {},
		}
		local seen_invalid = {}

		local function note_error(method, ok, err)
			if not ok and #result.errors < 20 then
				result.errors[#result.errors + 1] = method .. ": " .. tostring(err)
			end
		end

		local function run(trigger, method, ...)
			note_error(method, call(trigger, method, ...))
		end

		local function recorded(trigger, method, ...)
			local calls, ok, err = record(trigger, method, ...)

			note_error(method, ok, err)
			result.rows = result.rows + 1

			return calls
		end

		local function check_validity(calls, where)
			for _, call in ipairs(calls) do
				result.calls = result.calls + 1

				local status, _, reason = effects.encode(call.mode, call.params)

				if status == "invalid" then
					result.invalid_calls = result.invalid_calls + 1

					local key = effects.describe(call.mode, call.params) .. " " .. reason
					local entry = seen_invalid[key]

					if not entry then
						entry = { key = key, count = 0, first = where }
						seen_invalid[key] = entry
						result.unique_invalid[#result.unique_invalid + 1] = entry
					end

					entry.count = entry.count + 1
				end
			end
		end

		for _, group in ipairs(sorted_keys(templates)) do
			for _, name in ipairs(sorted_keys(templates[group])) do
				local template = deep_copy(templates[group][name])
				local resistance_setter, vibration_setter = setters(template, group)

				for _, side in ipairs(SIDES) do
					for _, level in ipairs(LEVELS) do
						local trigger = new_trigger(side)

						if trigger then
							run(trigger, resistance_setter, level)
							run(trigger, "enable_haptics")

							local calls = recorded(trigger, "set_haptic_trigger_template", template)
							local where = string.format("%s/%s/%s resistance=%s", group, name, side, level)
							local mode, params = expected_apply(template[side], settings.resistance_multiplier[level])
							local got = calls[1]

							if #calls ~= 1 or got.mode ~= mode or not deep_equal(got.params, params) then
								result.mismatches[#result.mismatches + 1] = string.format("%s expected %s got %s (%d calls)", where,
									effects.describe(mode, params), got and effects.describe(got.mode, got.params) or "nothing", #calls)
							end

							check_validity(calls, where)
						end
					end

					for _, level in ipairs(LEVELS) do
						for _, ammo in ipairs(AMMO_PERCENTAGES) do
							local trigger = new_trigger(side)

							if trigger then
								run(trigger, vibration_setter, level)
								run(trigger, "enable_haptics")
								run(trigger, "set_haptic_trigger_template", template)

								if ammo then
									run(trigger, "set_ammo_count_percentage", ammo)
								end

								local calls = recorded(trigger, "trigger_vibration", RUNTIME_FREQUENCY)
								local where = string.format("%s/%s/%s vibration=%s ammo=%s", group, name, side, level, tostring(ammo))

								check_validity(calls, where)
							end
						end
					end
				end
			end
		end

		return result
	end

	-- Runs one side of one template through a fresh HapticTrigger at one multiplier level and
	-- returns the first call it sends, or nil and a reason. kind "resistance" records
	-- set_haptic_trigger_template; kind "vibration" records trigger_vibration at the runtime
	-- fire rate. Call after install().
	Capture.sample = function (templates, group, name, side, kind, level)
		local source = templates[group] and templates[group][name]

		if type(source) ~= "table" then
			return nil, string.format("no template %s.%s", tostring(group), tostring(name))
		end

		local trigger = new_trigger(side)

		if not trigger then
			return nil, "HapticTrigger.new failed"
		end

		local template = deep_copy(source)
		local resistance_setter, vibration_setter = setters(template, group)
		local calls, ok, err

		if kind == "vibration" then
			call(trigger, vibration_setter, level)
			call(trigger, "enable_haptics")
			call(trigger, "set_haptic_trigger_template", template)
			calls, ok, err = record(trigger, "trigger_vibration", RUNTIME_FREQUENCY)
		else
			call(trigger, resistance_setter, level)
			call(trigger, "enable_haptics")
			calls, ok, err = record(trigger, "set_haptic_trigger_template", template)
		end

		if not ok then
			return nil, tostring(err)
		elseif not calls[1] then
			return nil, "no call"
		end

		return calls[1]
	end

	return Capture
end
