-- Checks the mod's texts against its options and its code: every option, tooltip, strength level
-- and chat notice has an English and a Korean text, and no text holds a percent sign (DMF passes
-- every text through string.format).
-- Run: luajit tests/localization_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("localization")
local MOD_DIR = t.root .. "/mod/darktide_dualsense/scripts/mods/darktide_dualsense/"
local LANGUAGES = { "en", "ko" }
-- Notices whose id the code builds from a reason: "msg_unavailable_" .. reason.
local UNAVAILABLE_REASONS = { "ffi", "hid", "native", "game", "capture" }
local SOURCES = { "darktide_dualsense.lua", "darktide_dualsense_data.lua", "core/trigger_feature.lua", "core/notices.lua" }

local texts = dofile(MOD_DIR .. "darktide_dualsense_localization.lua")
local Options = dofile(MOD_DIR .. "core/options.lua")
local needed, used = {}, {}

local function need(id, why)
	if not used[id] then
		used[id] = true
		needed[#needed + 1] = { id = id, why = why }
	end
end

for _, id in ipairs({ Options.ENABLED, Options.RESPECT_LAYOUT, Options.HAPTICS, Options.HAPTICS_STRENGTH, Options.DEBUG_LOG, Options.STRENGTH_GROUP }) do
	need(id, "option")
	need(id .. "_description", "tooltip")
end

for _, setting in ipairs(Options.STRENGTH_SETTINGS) do
	need(setting.id, "option")
	need(setting.id .. "_description", "tooltip")
end

for _, strength in ipairs(Options.STRENGTHS) do
	need(Options.strength_label(strength), "strength level")
end

for _, reason in ipairs(UNAVAILABLE_REASONS) do
	need("msg_unavailable_" .. reason, "notice")
end

-- Every text id written out in the code: notices ("msg_...") and what the data file and the
-- command ask for by name.
for _, name in ipairs(SOURCES) do
	local file = assert(io.open(MOD_DIR .. name, "r"))
	local source = file:read("*a")

	file:close()

	for id in source:gmatch('"(msg_[%w_]+)"') do
		if id ~= "msg_unavailable_" then
			need(id, "notice in " .. name)
		end
	end

	for id in source:gmatch('localize%("([%w_]+)"%)') do
		need(id, "text in " .. name)
	end
end

-- The list of reasons above must hold every reason the code passes: the literal ones in the feature,
-- and the HID ones the glue sets.
do
	local listed = {}

	for _, reason in ipairs(UNAVAILABLE_REASONS) do
		listed[reason] = true
	end

	local function reasons_in(name, pattern)
		local file = assert(io.open(MOD_DIR .. name, "r"))
		local source = file:read("*a")
		local found = {}

		file:close()

		for reason in source:gmatch(pattern) do
			found[#found + 1] = reason
		end

		return found
	end

	local feature_reasons = reasons_in("core/trigger_feature.lua", 'unavailable%("([%w_]+)"')
	local hid_reasons = reasons_in("darktide_dualsense.lua", 'hid_reason[%w_, ]*=%s*"([%w_]+)"')

	t.check(#feature_reasons >= 3 and #hid_reasons == 2, "the scan found the unavailable reasons",
		table.concat(feature_reasons, ",") .. " / " .. table.concat(hid_reasons, ","))

	for _, reason in ipairs(feature_reasons) do
		t.check(listed[reason], "unavailable reason " .. reason .. " (feature) is listed, so its notice is checked")
	end

	for _, reason in ipairs(hid_reasons) do
		t.check(listed[reason], "unavailable reason " .. reason .. " (glue) is listed, so its notice is checked")
	end
end

t.check(#needed >= 30, "the scan found the texts the mod uses", #needed)

for _, entry in ipairs(needed) do
	local text = texts[entry.id]

	t.check(type(text) == "table", entry.id .. " (" .. entry.why .. ") has an entry")

	for _, language in ipairs(LANGUAGES) do
		local value = type(text) == "table" and text[language]

		t.check(type(value) == "string" and #value > 0, entry.id .. " has a text in " .. language)
	end
end

for id, text in pairs(texts) do
	t.check(used[id], id .. " is used by the mod")

	for language, value in pairs(text) do
		t.check(not value:find("%", 1, true), id .. "." .. language .. " has no percent sign")
	end
end

-- The Korean texts are really Korean: at least one Hangul syllable, except for the product name.
for id, text in pairs(texts) do
	if id ~= "mod_name" then
		t.check(text.ko and text.ko:find("[\234-\237][\128-\191][\128-\191]") ~= nil, id .. ".ko is written in Korean")
	end
end

t.finish()
