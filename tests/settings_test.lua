-- Tests for the settings reader (core/settings.lua): the mod's options plus the game's
-- controller layout decide what the game's HapticTriggerEffects is told.
-- Run: luajit tests/settings_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("settings")
local MOD_DIR = t.root .. "/mod/darktide_dualsense/scripts/mods/darktide_dualsense/"
local Options = dofile(MOD_DIR .. "core/options.lua")
local make_settings = dofile(MOD_DIR .. "core/settings.lua")

local LAYOUTS = {
	default = { haptic_trigger_effects_allowed = true },
	BumperAttackerBlocker = { haptic_trigger_effects_allowed = false },
	no_flag = {},
}

local function make_world(values, layout_name)
	local world = {
		values = values or {},
		layout_name = layout_name,
		layouts = LAYOUTS,
	}

	world.settings = make_settings({
		options = Options,
		get = function (id)
			return world.values[id]
		end,
		controller_layout = function ()
			if world.layout_error then
				error(world.layout_error == true and "save data not ready" or world.layout_error, 0)
			end

			return world.layout_name
		end,
		layouts = function ()
			return world.layouts
		end,
	})

	return world
end

local function applied(settings, snapshot, previous)
	local calls = {}

	settings.apply(snapshot, function (method, value)
		calls[#calls + 1] = method .. "=" .. tostring(value)
	end, previous)

	return table.concat(calls, " ")
end

-- Nothing stored yet: the PS5 defaults.
do
	local world = make_world({}, "default")
	local snapshot = world.settings.read()

	t.eq(snapshot.enabled, true, "defaults: enabled")
	t.eq(snapshot.debug_log, false, "defaults: debug log off")
	t.eq(snapshot.layout, "default", "defaults: layout name")
	t.eq(snapshot.layout_allowed, true, "defaults: layout allows the effects")
	t.eq(applied(world.settings, snapshot),
		"set_haptic_trigger_effects_enabled=true"
		.. " set_haptic_trigger_melee_resistance_strength=strong"
		.. " set_haptic_trigger_ranged_resistance_strength=strong"
		.. " set_haptic_trigger_melee_vibration_strength=strong"
		.. " set_haptic_trigger_ranged_vibration_strength=strong",
		"defaults: what the effects instance is told")
end

-- Stored values are passed on; an unknown strength falls back to the default.
do
	local world = make_world({
		trigger_effects_enabled = true,
		melee_resistance_strength = "off",
		ranged_resistance_strength = "full",
		melee_vibration_strength = "subtle",
		ranged_vibration_strength = "loudest",
		debug_log = true,
	}, "default")
	local snapshot = world.settings.read()

	t.eq(snapshot.debug_log, true, "stored: debug log")
	t.eq(applied(world.settings, snapshot),
		"set_haptic_trigger_effects_enabled=true"
		.. " set_haptic_trigger_melee_resistance_strength=off"
		.. " set_haptic_trigger_ranged_resistance_strength=full"
		.. " set_haptic_trigger_melee_vibration_strength=subtle"
		.. " set_haptic_trigger_ranged_vibration_strength=strong",
		"stored: strengths, with the unknown one replaced")
end

-- The option switches the effects off.
do
	local world = make_world({ trigger_effects_enabled = false }, "default")
	local snapshot = world.settings.read()

	t.eq(snapshot.enabled, false, "option off: disabled")
	t.eq(snapshot.option_enabled, false, "option off: the option is the cause")
	t.check(applied(world.settings, snapshot):find("set_haptic_trigger_effects_enabled=false", 1, true) ~= nil,
		"option off: the effects instance is told")
end

-- A layout that moves attack and block off the triggers switches the effects off, as on PS5.
do
	local world = make_world({}, "BumperAttackerBlocker")
	local snapshot = world.settings.read()

	t.eq(snapshot.enabled, false, "layout: disabled")
	t.eq(snapshot.option_enabled, true, "layout: the option itself is on")
	t.eq(snapshot.layout_allowed, false, "layout: the layout is the cause")

	world.values.respect_controller_layout = false
	snapshot = world.settings.read()

	t.eq(snapshot.enabled, true, "layout ignored on request: enabled")
	t.eq(snapshot.layout_allowed, false, "layout ignored on request: the flag is still reported")
end

-- A layout that cannot be read does not switch anything off.
do
	local world = make_world({}, "unknown_layout")

	t.eq(world.settings.read().enabled, true, "unknown layout: enabled")
	t.eq(world.settings.read().layout_allowed, true, "unknown layout: counts as allowed")

	world.layout_name = "no_flag"

	t.eq(world.settings.read().layout_allowed, true, "layout without the flag: counts as allowed")

	world.layout_name = nil

	t.eq(world.settings.read().enabled, true, "no layout name: enabled")

	world.layout_error = true

	local snapshot = world.settings.read()

	t.eq(snapshot.enabled, true, "layout lookup raises: enabled")
	t.eq(snapshot.layout, nil, "layout lookup raises: no name")
	t.eq(snapshot.layout_error, "save data not ready", "layout lookup raises: the error text is kept, not swallowed")

	world.layout_error = false

	t.eq(world.settings.read().layout_error, nil, "layout lookup works: no error text")

	world.layouts = nil
	world.layout_name = "BumperAttackerBlocker"

	t.eq(world.settings.read().enabled, true, "no layout table: enabled")
end

-- A layout read that starts failing is a change (it gets logged), but its text changing is not.
do
	local world = make_world({}, nil)
	local unread = world.settings.read()

	world.layout_error = true

	local failed = world.settings.read()

	t.check(not world.settings.same(unread, failed), "same: a read that starts failing differs from one that found no name")

	world.layout_error = "save data not ready (attempt 2)"

	t.check(world.settings.same(failed, world.settings.read()), "same: a different error text is not a change")

	world.layout_error = false

	t.check(world.settings.same(unread, world.settings.read()), "same: back to a working read")
end

-- Comparing snapshots, to apply only on change.
do
	local world = make_world({}, "default")
	local first = world.settings.read()
	local second = world.settings.read()

	t.check(world.settings.same(first, second), "same: equal snapshots")
	t.check(not world.settings.same(first, nil), "same: nil differs")

	world.values.melee_vibration_strength = "off"

	t.check(not world.settings.same(first, world.settings.read()), "same: a strength change differs")

	world.values.melee_vibration_strength = nil
	world.layout_name = "BumperAttackerBlocker"

	t.check(not world.settings.same(first, world.settings.read()), "same: a layout change differs")

	world.layout_name = "default"
	world.values.debug_log = true

	t.check(not world.settings.same(first, world.settings.read()), "same: the debug switch differs")
end

-- Applying against the previous snapshot: one setter per changed setting, as the PS5 build's
-- input manager does. The on/off setter re-applies the current effect, so it must not run for a
-- strength change made while a menu is open.
do
	local world = make_world({}, "default")
	local first = world.settings.read()

	t.eq(applied(world.settings, first, first), "", "apply: nothing changed, nothing called")

	world.values.ranged_resistance_strength = "full"

	local second = world.settings.read()

	t.eq(applied(world.settings, second, first), "set_haptic_trigger_ranged_resistance_strength=full",
		"apply: a strength change calls only its own setter")

	world.values.trigger_effects_enabled = false
	world.values.debug_log = true

	local third = world.settings.read()

	t.eq(applied(world.settings, third, second), "set_haptic_trigger_effects_enabled=false",
		"apply: the on/off change calls only the on/off setter")
	t.eq(applied(world.settings, third, third), "", "apply: the debug switch alone calls nothing")
end

t.finish()
