-- Offline G0-12: runs the game's own HapticTrigger code from a source mirror through the
-- probe's capture and validation, then reports the template x multiplier combinations whose
-- values break the effect rules. The stub InputUtils fails if anything bypasses the capture.
--
-- Run: luajit tools/template_audit.lua <mirror_root> <repo_root> [report.md]

local mirror_root, repo_root, report_path = arg[1], arg[2], arg[3]

if not mirror_root or not repo_root then
	io.stderr:write("usage: luajit template_audit.lua <mirror_root> <repo_root> [report.md]\n")
	os.exit(2)
end

local PROBE_DIR = repo_root .. "/probe/dtds_probe/scripts/mods/dtds_probe/probe/"
local TEMPLATES_PATH = "scripts/settings/equipment/haptic_trigger_templates"
local TRIGGER_PATH = "scripts/managers/input/haptic_trigger"
local SETTINGS_PATH = "scripts/settings/equipment/haptic_trigger_settings"
local INPUT_UTILS_PATH = "scripts/managers/input/input_utils"

local sounds = {}

local stub_input_utils = {
	platform_device_list = function ()
		error("platform_device_list reached the stub: the capture did not intercept this call")
	end,
}

-- The game's class(), math and table helpers come from the mirror itself.
local env = dofile(repo_root .. "/tests/support/mirror_env.lua")(mirror_root, { [INPUT_UTILS_PATH] = stub_input_utils })

-- HapticTrigger plays the dual stub pistols' rumble sound event through the UI manager.
Managers = {
	ui = {
		play_2d_sound = function (_, event_name)
			sounds[event_name] = (sounds[event_name] or 0) + 1
		end,
	},
}

local templates = env.require(TEMPLATES_PATH)
local HapticTrigger = env.require(TRIGGER_PATH)
local HapticTriggerSettings = env.require(SETTINGS_PATH)
local effects = dofile(repo_root .. "/shared/effects.lua")
local capture = dofile(PROBE_DIR .. "capture.lua")({
	capture = dofile(repo_root .. "/shared/trigger_capture.lua")({
		debug = debug,
		InputUtils = stub_input_utils,
		HapticTrigger = HapticTrigger,
	}),
	HapticTrigger = HapticTrigger,
	HapticTriggerSettings = HapticTriggerSettings,
	effects = effects,
})

local method = capture.install()
local result = capture.sweep(templates)

-- Template inventory: which effect modes each template side uses.
local function template_inventory()
	local counts, specials, total = {}, {}, 0

	for group, group_templates in pairs(templates) do
		for name, template in pairs(group_templates) do
			total = total + 1

			for _, side in ipairs({ "left", "right" }) do
				local side_settings = template[side]

				if side_settings then
					for _, field in ipairs({ "off", "weapon", "feedback", "slope_feedback", "multi_position_feedback", "vibration", "multi_position_vibration" }) do
						if side_settings[field] then
							counts[field] = (counts[field] or 0) + 1
						end
					end

					for _, field in ipairs({ "optional_wwise_vibration_event", "use_template_vibration_frequency" }) do
						if side_settings[field] then
							specials[#specials + 1] = string.format("%s/%s/%s %s", group, name, side, field)
						end
					end
				end
			end
		end
	end

	table.sort(specials)

	return total, counts, specials
end

local lines = {}

local function out(fmt, ...)
	lines[#lines + 1] = string.format(fmt, ...)
end

local total_templates, mode_counts, specials = template_inventory()

out("# G0-12 template audit (offline)")
out("")
out("- mirror: `%s`", mirror_root)
out("- capture method: %s (%s)", method, capture.detail)
out("- templates: %d, recorded rows: %d, effect calls: %d", total_templates, result.rows, result.calls)
out("- expected-value mismatches: %d, errors: %d", #result.mismatches, #result.errors)
out("- invalid calls: %d (unique combinations: %d)", result.invalid_calls, #result.unique_invalid)
out("")
out("## Effect modes per template side")
out("")

local mode_names = {}

for name in pairs(mode_counts) do
	mode_names[#mode_names + 1] = name
end

table.sort(mode_names)

for _, name in ipairs(mode_names) do
	out("- %s: %d", name, mode_counts[name])
end

out("")
out("## Template-side special fields")
out("")

for _, entry in ipairs(specials) do
	out("- %s", entry)
end

out("")
out("## Invalid combinations (encoder writes Off)")
out("")
out("| effect and reason | count | first seen |")
out("|---|---|---|")

for _, entry in ipairs(result.unique_invalid) do
	out("| `%s` | %d | %s |", entry.key, entry.count, entry.first)
end

if #result.mismatches > 0 then
	out("")
	out("## Mismatches")
	out("")

	for _, entry in ipairs(result.mismatches) do
		out("- %s", entry)
	end
end

if #result.errors > 0 then
	out("")
	out("## Errors")
	out("")

	for _, entry in ipairs(result.errors) do
		out("- %s", entry)
	end
end

out("")
out("## Sound events reached during the sweep")
out("")

for event_name, count in pairs(sounds) do
	out("- %s: %d", event_name, count)
end

local text = table.concat(lines, "\n") .. "\n"

io.write(text)

if report_path then
	local file = assert(io.open(report_path, "w"))

	file:write(text)
	file:close()
end

os.exit((#result.mismatches == 0 and #result.errors == 0) and 0 or 1)
