-- Captures what the game's own HapticTrigger code sends, so the game's PS5 trigger logic can run
-- on PC unchanged. HapticTrigger's output goes through one local function that asks
-- InputUtils.platform_device_list() for the devices on every call. That function's InputUtils
-- upvalue is replaced, once per Lua state, by a table that answers with the caller's proxy device
-- while the caller is inside Capture.call, and passes through to the game otherwise. So only
-- calls a mod makes itself are captured; anything the game does on its own is left alone.
--
-- The function and its upvalue are found by value identity: shipped bytecode may carry no
-- upvalue names. If they cannot be found, the fallback hooks InputUtils.platform_device_list with
-- the same rule.
--
-- The table and the "call in progress" slot live in one global record, shared by every user of
-- this module in the Lua state (a reloaded mod, or the probe next to the mod). A later user
-- reuses the table only if the output function still holds it, and every replacement is read
-- back: a capture that is reported as installed does capture.
--
-- deps: debug             the Lua debug library (Mods.lua.debug), or nil
--       InputUtils        the game's scripts/managers/input/input_utils module
--       HapticTrigger     the game's scripts/managers/input/haptic_trigger class
--       install_fallback  function (handler), hooks InputUtils.platform_device_list; optional
--       globals           table that holds the shared record; defaults to _G

local RECORD_NAME = "DTDS_TRIGGER_CAPTURE"
local MAX_UPVALUES = 255
-- Methods whose upvalues include the output function. Several, in case another mod wrapped one.
local ANCHORS = { "_set_no_effect", "_set_weapon_effect", "_set_feedback_effect", "_set_vibration_effect" }

return function (deps)
	local debug = deps.debug or nil
	local InputUtils = deps.InputUtils
	local HapticTrigger = deps.HapticTrigger
	local globals = deps.globals or _G

	local Capture = {
		method = "not installed",
		detail = "",
	}

	local record = rawget(globals, RECORD_NAME)

	if type(record) ~= "table" then
		record = {}

		rawset(globals, RECORD_NAME, record)
	end

	local device_list = {}

	-- The upvalue of fn that holds the game's InputUtils, or the shared capture table put there by
	-- an earlier install: index, name, value.
	local function input_utils_upvalue(fn)
		for i = 1, MAX_UPVALUES do
			local name, value = debug.getupvalue(fn, i)

			if name == nil then
				return nil
			elseif value == InputUtils or (value ~= nil and value == record.table) then
				return i, name, value
			end
		end

		return nil
	end

	-- The output function: an upvalue of an anchor method that itself has such an upvalue.
	local function find_output_function()
		local seen_anchor = false

		for _, anchor_name in ipairs(ANCHORS) do
			local anchor = rawget(HapticTrigger, anchor_name)

			if type(anchor) == "function" then
				seen_anchor = true

				for i = 1, MAX_UPVALUES do
					local name, value = debug.getupvalue(anchor, i)

					if name == nil then
						break
					elseif type(value) == "function" then
						local index, upvalue_name, held = input_utils_upvalue(value)

						if index then
							return value, index, upvalue_name, held
						end
					end
				end
			end
		end

		return nil, nil, seen_anchor and "no output function with an InputUtils upvalue" or "HapticTrigger has none of the expected methods"
	end

	local function install_upvalue()
		if not debug then
			return false, "no debug library"
		end

		local fn, index, name_or_reason, held = find_output_function()

		if not fn then
			return false, name_or_reason
		elseif held ~= InputUtils then
			return true, "reused from an earlier install"
		end

		-- The table answers through the record, never through a mod instance, so it stays correct
		-- after the mod that installed it is reloaded or removed.
		local capture_table = setmetatable({
			platform_device_list = function ()
				local current = record.current

				if current then
					return current
				end

				return InputUtils.platform_device_list()
			end,
		}, { __index = InputUtils })

		debug.setupvalue(fn, index, capture_table)

		local _, now_held = debug.getupvalue(fn, index)

		if now_held ~= capture_table then
			return false, string.format("upvalue %d name=%q was not replaced", index, tostring(name_or_reason))
		end

		record.table = capture_table

		return true, string.format("upvalue %d name=%q", index, tostring(name_or_reason))
	end

	-- device: { active = function, set_trigger_effect = function (index, mask, mode, params) }.
	-- Returns "upvalue", "fallback" or "failed"; Capture.detail says more.
	Capture.install = function (device)
		device_list[1] = device

		local ok, detail = install_upvalue()

		if ok then
			Capture.method, Capture.detail = "upvalue", detail
		elseif deps.install_fallback then
			deps.install_fallback(function (func, ...)
				local current = record.current

				if current then
					return current
				end

				return func(...)
			end)

			Capture.method, Capture.detail = "fallback", detail
		else
			Capture.method, Capture.detail = "failed", detail
		end

		return Capture.method
	end

	-- Calls fn(...) with this capture's device answering the game's output function.
	-- Returns true, or false and the error.
	Capture.call = function (fn, ...)
		local previous = record.current

		record.current = device_list

		local ok, err = pcall(fn, ...)

		record.current = previous

		if ok then
			return true
		end

		return false, err
	end

	-- True while one of this capture's own guarded calls is running.
	Capture.active = function ()
		return record.current == device_list
	end

	return Capture
end
