-- The game's PS5-only trigger calls, as hook handlers.
--
-- NOTICE: the conditions and expressions in this file are transcribed from Warhammer 40,000:
-- Darktide's own Lua (game version 1.14.1). They are the game's logic, not this project's, and
-- the repository's MIT license does not cover them. Each handler names the game file and
-- function it follows. The game guards these calls with IS_PLAYSTATION, so on PC they never
-- run; the hooks run them after the game's method instead and send them to the mod's own
-- HapticTriggerEffects instance.
--
-- Sources (under scripts/extension_systems/):
--   weapon/actions/action_weapon_base.lua                  _set_haptic_trigger_template
--   weapon/actions/action_shoot.lua                        fixed_update, _set_fire_state,
--                                                          server_correction_occurred, finish
--   weapon/actions/action_unwield.lua                      start
--   visual_loadout/wieldable_slot_scripts/chain_weapon_effects.lua   _update_intensity
--   visual_loadout/wieldable_slot_scripts/ammo_count_effects.lua     update
--   character_state_machine/character_states/player_character_state_base.lua   on_enter, on_exit
--
-- Two places differ from the PS5 build, both forced by hooking from outside:
--   * chain weapons: the game computes the vibration frequency from a local intensity value.
--     The handler reads self._intensity, which the game updates from that value whenever it
--     moved by more than the template's intensity_epsilon, so the frequency can lag by that
--     much.
--   * ammo: the game forwards the new percentage inside update(); the handler compares the
--     field before and after the call, which gives the same condition.
--
-- A handler is { before = function (self, a1, a2) -> value, after = function (self, value, a1, a2) }
-- where a1, a2 are the first two arguments of the hooked method. Keys are "Class.method" as in
-- shared/class_scan.lua. Where the game's PS5 call is not inside the hooked method itself, the
-- handler names the game function that holds it (source); tests/call_site_audit_test.lua
-- checks every handler against the game's files.
--
-- deps: effects_call(method_name, ...)   calls the mod's HapticTriggerEffects instance

return function (deps)
	local effects_call = deps.effects_call

	local function is_local_human(self)
		return self._is_local_unit and self._is_human_controlled
	end

	local Derived = {}

	-- ActionWeaponBase._set_haptic_trigger_template(self, action_settings, weapon_template)
	Derived["ActionWeaponBase._set_haptic_trigger_template"] = {
		after = function (self, _, action_settings, weapon_template)
			if not self._is_local_unit or not self._is_human_controlled then
				return
			end

			local wielded_slot = self._inventory_component.wielded_slot

			if wielded_slot == self._wielded_slot then
				local condition_func_params = self._weapon_extension:condition_func_params(wielded_slot)

				effects_call("set_haptic_trigger_template", action_settings, weapon_template, condition_func_params)

				return
			end

			if wielded_slot == "none" then
				effects_call("set_haptic_trigger_template", nil, nil, nil)
			end
		end,
	}

	-- ActionShoot.fixed_update, right after self:_shoot(...).
	Derived["ActionShoot._shoot"] = {
		source = "ActionShoot.fixed_update",
		after = function (self)
			if not is_local_human(self) then
				return
			end

			local fire_rate_settings = self:_fire_rate_settings()
			local auto_fire_time = fire_rate_settings.auto_fire_time_haptics or fire_rate_settings.auto_fire_time

			auto_fire_time = auto_fire_time and self:_scale_auto_fire_time_with_buffs(auto_fire_time)

			local frequency = auto_fire_time and 1 / auto_fire_time or 0

			effects_call("trigger_vibration", frequency)
		end,
	}

	-- ActionShoot._set_fire_state(self, t, new_fire_state), at its end.
	Derived["ActionShoot._set_fire_state"] = {
		after = function (self, _, _, new_fire_state)
			if new_fire_state == "shot" and is_local_human(self) then
				effects_call("stop_vibration")
			end
		end,
	}

	-- ActionShoot.server_correction_occurred(self, ...), after the parent's.
	Derived["ActionShoot.server_correction_occurred"] = {
		after = function (self)
			local fire_state = self._action_shoot_component.fire_state

			if fire_state == "shot" and is_local_human(self) then
				effects_call("stop_vibration")
			end
		end,
	}

	-- ActionShoot.finish(self, reason, data, t, time_in_action), at its end.
	Derived["ActionShoot.finish"] = {
		after = function (self)
			if is_local_human(self) then
				effects_call("stop_vibration")
			end
		end,
	}

	-- ActionUnwield.start(self, action_settings, t, time_scale, action_start_params).
	Derived["ActionUnwield.start"] = {
		after = function (self)
			if is_local_human(self) then
				effects_call("unwield")
			end
		end,
	}

	-- ChainWeaponEffects._update_intensity(self, dt, t). The game's math.lerp(a, b, p) is
	-- a * (1 - p) + b * p; it is written out here in the same form.
	Derived["ChainWeaponEffects._update_intensity"] = {
		after = function (self)
			if not self._is_local_unit then
				return
			end

			local vibration_intensity = self._chain_speed_template.haptic_vibration_intensity
			local intensity = self._intensity or 0
			local frequency = vibration_intensity.min * (1 - intensity) + vibration_intensity.max * intensity

			effects_call("trigger_vibration", frequency)
		end,
	}

	-- AmmoCountEffects.update(self, unit, dt, t).
	Derived["AmmoCountEffects.update"] = {
		before = function (self)
			return self._ammo_percentage
		end,
		after = function (self, current_ammo_percentage)
			local new_ammo_percentage = self._ammo_percentage

			if new_ammo_percentage and current_ammo_percentage ~= new_ammo_percentage and self._is_local_unit then
				effects_call("set_ammo_count_percentage", new_ammo_percentage)
			end
		end,
	}

	-- PlayerCharacterStateBase.on_enter(self, unit, dt, t, previous_state, params). The game has
	-- no local-player check here, so neither does this.
	Derived["PlayerCharacterStateBase.on_enter"] = {
		after = function (self)
			effects_call("on_character_state_enter", self._character_state_component)
		end,
	}

	-- PlayerCharacterStateBase.on_exit(self, unit, t, next_state).
	Derived["PlayerCharacterStateBase.on_exit"] = {
		after = function ()
			effects_call("on_character_state_exit")
		end,
	}

	return Derived
end
