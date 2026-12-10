local mod = get_mod("darktide_dualsense")
local Options = mod:io_dofile("darktide_dualsense/scripts/mods/darktide_dualsense/core/options")

-- DMF replaces each option's text with its translation in place, so every dropdown gets a list
-- of its own.
local function strength_choices()
	local choices = {}

	for i, strength in ipairs(Options.STRENGTHS) do
		choices[i] = { text = Options.strength_label(strength), value = strength }
	end

	return choices
end

local function haptics_strength_choices()
	local choices = {}

	for i, strength in ipairs(Options.HAPTICS_STRENGTHS) do
		choices[i] = { text = Options.strength_label(strength), value = strength }
	end

	return choices
end

local strength_widgets = {}

for i, setting in ipairs(Options.STRENGTH_SETTINGS) do
	strength_widgets[i] = {
		setting_id = setting.id,
		type = "dropdown",
		default_value = Options.DEFAULT_STRENGTH,
		options = strength_choices(),
	}
end

return {
	name = mod:localize("mod_name"),
	description = mod:localize("mod_description"),
	is_togglable = true,
	options = {
		widgets = {
			{ setting_id = Options.ENABLED, type = "checkbox", default_value = true },
			{ setting_id = Options.RESPECT_LAYOUT, type = "checkbox", default_value = true },
			{ setting_id = Options.STRENGTH_GROUP, type = "group", sub_widgets = strength_widgets },
			{ setting_id = Options.HAPTICS, type = "checkbox", default_value = false },
			{
				setting_id = Options.HAPTICS_STRENGTH,
				type = "dropdown",
				default_value = Options.DEFAULT_STRENGTH,
				options = haptics_strength_choices(),
			},
			{ setting_id = Options.DEBUG_LOG, type = "checkbox", default_value = false },
		},
	},
}
