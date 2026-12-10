-- Tests for the handlers that stand in for the game's PS5-only trigger calls (core/derived.lua).
-- Each one must call the game's HapticTriggerEffects exactly when the PS5 build does.
-- Run: luajit tests/derived_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("derived")
local ClassScan = dofile(t.root .. "/shared/class_scan.lua")
local make_derived = dofile(t.root .. "/mod/darktide_dualsense/scripts/mods/darktide_dualsense/core/derived.lua")

local calls = {}

local function show(value)
	if type(value) == "table" then
		return value.name or "table"
	end

	return tostring(value)
end

local events = make_derived({
	effects_call = function (method, ...)
		local parts = { method }

		for i = 1, select("#", ...) do
			parts[#parts + 1] = show((select(i, ...)))
		end

		calls[#calls + 1] = table.concat(parts, " ")
	end,
})

local function take()
	local text = table.concat(calls, " | ")

	calls = {}

	return text
end

local function after(key, self, value, a1, a2)
	events[key].after(self, value, a1, a2)

	return take()
end

-- Every call site of the target list has a handler, and nothing else does.
do
	local keys = ClassScan.keys(ClassScan.TARGETS)
	local wanted = {}

	for _, key in ipairs(keys) do
		wanted[key] = true

		t.check(type(events[key]) == "table" and type(events[key].after) == "function", "handler for " .. key)
	end

	for key in pairs(events) do
		t.check(wanted[key], "no handler without a target: " .. tostring(key))
	end
end

local ACTION_SETTINGS = { name = "action_settings" }
local WEAPON_TEMPLATE = { name = "weapon_template" }
local CONDITION_PARAMS = { name = "condition_params" }

local function action(overrides)
	local self = {
		_is_local_unit = true,
		_is_human_controlled = true,
		_wielded_slot = "slot_primary",
		_inventory_component = { wielded_slot = "slot_primary" },
		_weapon_extension = {
			condition_func_params = function (_, slot)
				CONDITION_PARAMS.slot = slot

				return CONDITION_PARAMS
			end,
		},
		_action_shoot_component = { fire_state = "shot" },
		_fire_rate = { auto_fire_time = 0.1 },
		_fire_rate_settings = function (self)
			return self._fire_rate
		end,
		_scale_auto_fire_time_with_buffs = function (_, auto_fire_time)
			return auto_fire_time / 2
		end,
	}

	for key, value in pairs(overrides or {}) do
		self[key] = value
	end

	return self
end

-- ActionWeaponBase._set_haptic_trigger_template
do
	local key = "ActionWeaponBase._set_haptic_trigger_template"

	t.eq(after(key, action(), nil, ACTION_SETTINGS, WEAPON_TEMPLATE),
		"set_haptic_trigger_template action_settings weapon_template condition_params", "template: wielded slot")
	t.eq(CONDITION_PARAMS.slot, "slot_primary", "template: condition params asked for the wielded slot")
	t.eq(after(key, action(), nil, nil, WEAPON_TEMPLATE),
		"set_haptic_trigger_template nil weapon_template condition_params", "template: finish passes no action settings")
	t.eq(after(key, action({ _inventory_component = { wielded_slot = "none" } }), nil, ACTION_SETTINGS, WEAPON_TEMPLATE),
		"set_haptic_trigger_template nil nil nil", "template: nothing wielded clears the template")
	t.eq(after(key, action({ _inventory_component = { wielded_slot = "slot_secondary" } }), nil, ACTION_SETTINGS, WEAPON_TEMPLATE),
		"", "template: an action of another slot is ignored")
	t.eq(after(key, action({ _is_local_unit = false }), nil, ACTION_SETTINGS, WEAPON_TEMPLATE), "", "template: not the local unit")
	t.eq(after(key, action({ _is_human_controlled = false }), nil, ACTION_SETTINGS, WEAPON_TEMPLATE), "", "template: a bot")
end

-- ActionShoot._shoot: the fire vibration, at the weapon's rate of fire.
do
	local key = "ActionShoot._shoot"

	t.eq(after(key, action()), "trigger_vibration 20", "shoot: 1 / buffed auto fire time")
	t.eq(after(key, action({ _fire_rate = { auto_fire_time = 0.1, auto_fire_time_haptics = 0.25 } })),
		"trigger_vibration 8", "shoot: the haptics fire time wins")
	t.eq(after(key, action({ _fire_rate = {} })), "trigger_vibration 0", "shoot: no auto fire time gives frequency 0")
	t.eq(after(key, action({ _is_local_unit = false })), "", "shoot: not the local unit")
	t.eq(after(key, action({ _is_human_controlled = false })), "", "shoot: a bot")
end

-- ActionShoot._set_fire_state: stop when the state becomes "shot".
do
	local key = "ActionShoot._set_fire_state"

	t.eq(after(key, action(), nil, 12.5, "shot"), "stop_vibration", "fire state: shot stops the vibration")
	t.eq(after(key, action(), nil, 12.5, "shooting"), "", "fire state: other states do nothing")
	t.eq(after(key, action({ _is_local_unit = false }), nil, 12.5, "shot"), "", "fire state: not the local unit")
	t.eq(after(key, action({ _is_human_controlled = false }), nil, 12.5, "shot"), "", "fire state: a bot")
end

-- ActionShoot.server_correction_occurred: stop when the corrected state is "shot".
do
	local key = "ActionShoot.server_correction_occurred"

	t.eq(after(key, action()), "stop_vibration", "correction: shot stops the vibration")
	t.eq(after(key, action({ _action_shoot_component = { fire_state = "shooting" } })), "", "correction: other states do nothing")
	t.eq(after(key, action({ _is_local_unit = false })), "", "correction: not the local unit")
	t.eq(after(key, action({ _is_human_controlled = false })), "", "correction: a bot")
end

-- ActionShoot.finish and ActionUnwield.start
do
	t.eq(after("ActionShoot.finish", action()), "stop_vibration", "finish: stops the vibration")
	t.eq(after("ActionShoot.finish", action({ _is_local_unit = false })), "", "finish: not the local unit")
	t.eq(after("ActionShoot.finish", action({ _is_human_controlled = false })), "", "finish: a bot")
	t.eq(after("ActionUnwield.start", action()), "unwield", "unwield: clears the triggers")
	t.eq(after("ActionUnwield.start", action({ _is_local_unit = false })), "", "unwield: not the local unit")
	t.eq(after("ActionUnwield.start", action({ _is_human_controlled = false })), "", "unwield: a bot")
end

-- ChainWeaponEffects._update_intensity: frequency follows the chain's intensity.
do
	local key = "ChainWeaponEffects._update_intensity"
	local chain = {
		_is_local_unit = true,
		_intensity = 0.5,
		_chain_speed_template = { haptic_vibration_intensity = { min = 10, max = 30 } },
	}

	t.eq(after(key, chain), "trigger_vibration 20", "chain: lerp(min, max, intensity)")

	chain._intensity = 0

	t.eq(after(key, chain), "trigger_vibration 10", "chain: idle gives the minimum")

	chain._intensity = nil

	t.eq(after(key, chain), "trigger_vibration 10", "chain: no intensity yet counts as 0")

	chain._is_local_unit = false

	t.eq(after(key, chain), "", "chain: not the local unit")
end

-- AmmoCountEffects.update: forward a changed, known percentage.
do
	local key = "AmmoCountEffects.update"
	local ammo = { _is_local_unit = true, _ammo_percentage = 80 }

	t.eq(events[key].before(ammo), 80, "ammo: before reads the percentage")
	t.eq(after(key, ammo, 100), "set_ammo_count_percentage 80", "ammo: a change is forwarded")
	t.eq(after(key, ammo, 80), "", "ammo: no change, no call")
	t.eq(after(key, ammo, nil), "set_ammo_count_percentage 80", "ammo: known again after an unknown frame")

	ammo._ammo_percentage = nil

	t.eq(events[key].before(ammo), nil, "ammo: before reads an unknown percentage")
	t.eq(after(key, ammo, 80), "", "ammo: unknown is never forwarded")

	ammo._ammo_percentage = 0

	t.eq(after(key, ammo, 10), "set_ammo_count_percentage 0", "ammo: zero is a value")

	ammo._is_local_unit = false
	ammo._ammo_percentage = 50

	t.eq(after(key, ammo, 0), "", "ammo: not the local unit")
end

-- PlayerCharacterStateBase.on_enter / on_exit: every call, as on PS5.
do
	local component = { name = "character_state_component" }
	local state = { _character_state_component = component }

	t.eq(after("PlayerCharacterStateBase.on_enter", state), "on_character_state_enter character_state_component",
		"state enter: forwarded with the component")
	t.eq(after("PlayerCharacterStateBase.on_exit", state), "on_character_state_exit", "state exit: forwarded")
end

t.finish()
