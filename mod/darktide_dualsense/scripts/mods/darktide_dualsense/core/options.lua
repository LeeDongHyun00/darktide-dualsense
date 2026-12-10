-- The mod's option ids and values, in one place for the options screen (darktide_dualsense_data),
-- the settings reader (core/settings.lua) and the tests that check the localization against them.
--
-- The four strength options mirror the PS5 build's own settings: same four levels, same default,
-- and each one feeds the HapticTriggerEffects setter named here.

return {
	ENABLED = "trigger_effects_enabled",
	RESPECT_LAYOUT = "respect_controller_layout",
	DEBUG_LOG = "debug_log",
	STRENGTH_GROUP = "trigger_strength",
	STRENGTHS = { "off", "subtle", "strong", "full" },
	DEFAULT_STRENGTH = "strong",
	STRENGTH_SETTINGS = {
		{ id = "melee_resistance_strength", setter = "set_haptic_trigger_melee_resistance_strength" },
		{ id = "ranged_resistance_strength", setter = "set_haptic_trigger_ranged_resistance_strength" },
		{ id = "melee_vibration_strength", setter = "set_haptic_trigger_melee_vibration_strength" },
		{ id = "ranged_vibration_strength", setter = "set_haptic_trigger_ranged_vibration_strength" },
	},
	-- Localization id of a strength level's label.
	strength_label = function (strength)
		return "strength_" .. strength
	end,
}
