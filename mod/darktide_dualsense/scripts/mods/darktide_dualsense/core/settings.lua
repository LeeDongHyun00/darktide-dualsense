-- Reads the mod's options and the game's controller layout, and passes them to the game's
-- HapticTriggerEffects the way the PS5 build's input manager does:
--   enabled = layout.haptic_trigger_effects_allowed and the on/off option
--   four strength settings, each "off" | "subtle" | "strong" | "full"
-- The PS5 build reads these from its own save data; on PC the game has no such options, so they
-- are the mod's.
--
-- A layout that cannot be read never switches the effects off. When reading it raises, the
-- snapshot says so (layout_failed, layout_error) instead of looking like "no layout yet".
--
-- deps: options (core/options.lua), get(setting_id) -> stored value or nil,
--       controller_layout() -> the saved layout name or nil (may raise),
--       layouts() -> the game's GamepadInputLayouts table or nil

-- What makes two snapshots differ. layout_error is left out: its text may change from read to
-- read, layout_failed says the same without that.
local SNAPSHOT_FLAGS = { "option_enabled", "respect_layout", "layout", "layout_allowed", "layout_failed", "enabled", "debug_log" }

return function (deps)
	local options = deps.options
	local known_strength = {}

	for _, strength in ipairs(options.STRENGTHS) do
		known_strength[strength] = true
	end

	local Settings = {}

	local function stored_flag(id, default)
		local value = deps.get(id)

		if value == nil then
			return default
		end

		return value and true or false
	end

	-- The layout's name, whether it allows trigger effects, and the error text if reading the
	-- name raised.
	local function layout_state()
		local ok, name = pcall(deps.controller_layout)

		if not ok then
			return nil, true, tostring(name)
		elseif name == nil then
			return nil, true
		end

		local layouts = deps.layouts()
		local layout = type(layouts) == "table" and layouts[name] or nil

		return name, not (type(layout) == "table" and layout.haptic_trigger_effects_allowed == false)
	end

	Settings.read = function ()
		local option_enabled = stored_flag(options.ENABLED, true)
		local respect_layout = stored_flag(options.RESPECT_LAYOUT, true)
		local layout, layout_allowed, layout_error = layout_state()
		local snapshot = {
			option_enabled = option_enabled,
			respect_layout = respect_layout,
			layout = layout,
			layout_allowed = layout_allowed,
			layout_failed = layout_error ~= nil,
			layout_error = layout_error,
			enabled = option_enabled and (layout_allowed or not respect_layout),
			debug_log = stored_flag(options.DEBUG_LOG, false),
			strengths = {},
		}

		for _, setting in ipairs(options.STRENGTH_SETTINGS) do
			local value = deps.get(setting.id)

			snapshot.strengths[setting.id] = known_strength[value] and value or options.DEFAULT_STRENGTH
		end

		return snapshot
	end

	Settings.same = function (a, b)
		if not (a and b) then
			return false
		end

		for _, key in ipairs(SNAPSHOT_FLAGS) do
			if a[key] ~= b[key] then
				return false
			end
		end

		for _, setting in ipairs(options.STRENGTH_SETTINGS) do
			if a.strengths[setting.id] ~= b.strengths[setting.id] then
				return false
			end
		end

		return true
	end

	-- Tells the HapticTriggerEffects instance, through effects_call(method_name, value), what
	-- differs from the previous snapshot; everything when there is none. One setter per changed
	-- setting, as the PS5 build does: its on/off setter re-applies the current effect at once,
	-- menu or not, so it must not run for a change to something else.
	Settings.apply = function (snapshot, effects_call, previous)
		if not previous or previous.enabled ~= snapshot.enabled then
			effects_call("set_haptic_trigger_effects_enabled", snapshot.enabled)
		end

		for _, setting in ipairs(options.STRENGTH_SETTINGS) do
			local value = snapshot.strengths[setting.id]

			if not previous or previous.strengths[setting.id] ~= value then
				effects_call(setting.setter, value)
			end
		end
	end

	return Settings
end
