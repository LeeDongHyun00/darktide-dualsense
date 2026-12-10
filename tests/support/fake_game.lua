-- A stand-in for the parts of Darktide that the trigger feature touches, for tests that must run
-- without any game file. It keeps the shapes the mod relies on:
--   * haptic_trigger: every output goes through one local function that asks
--     InputUtils.platform_device_list() for the devices on each call;
--   * HapticTriggerEffects: the methods the PS5 call sites use, with simplified behavior
--     (template in, effect out, menu and character suppression, a vibration stop timer);
--   * the six call-site classes with their PS5 calls absent, as in the PC build, and subclasses
--     that copy or override the base methods the way the game's do.
-- The real classes run in tests/mod_smoke_test.lua, which needs a source mirror. That test passes
-- the game's own class() and registry, and leaves the haptics stand-ins out.
--
-- Returns a factory: game = make(options)
--   options.class, options.classes: the class function and its registry; a stand-in by default
--   options.haptics = false: do not define HapticTrigger, HapticTriggerEffects and their settings

local make_classes = dofile((debug.getinfo(1, "S").source:sub(2):gsub("\\", "/"):match("^(.*)/[^/]+$")) .. "/fake_class.lua")

local MODE = { off = 0, feedback = 1, weapon = 2, vibration = 3 }

local function noop()
end

-- The modules both kinds of test need stand-ins for: they depend on the engine or on save data.
local function define_engine_modules(game)
	game.modules["scripts/managers/input/input_utils"] = {
		platform_device_list = function ()
			return { game.engine_device }
		end,
	}
	game.modules["scripts/settings/input/gamepad_input_layouts"] = {
		default = { haptic_trigger_effects_allowed = true },
		BumperAttackerBlocker = { haptic_trigger_effects_allowed = false },
	}
end

local function define_haptics(game, class)
	local InputUtils = game.modules["scripts/managers/input/input_utils"]

	local function set_trigger_effect(index, mask, mode, params)
		local list = InputUtils.platform_device_list()

		for i = 1, #list do
			local device = list[i]

			if device.active() then
				device.set_trigger_effect(index, mask, mode, params)

				break
			end
		end
	end

	local HapticTrigger = class("HapticTrigger")

	HapticTrigger.init = function (self, side)
		self._side = side
		self._index = side == "left" and 0 or 1
		self._mask = side == "left" and 1 or 2
	end

	HapticTrigger._set_no_effect = function (self)
		set_trigger_effect(self._index, self._mask, MODE.off)
	end

	HapticTrigger._set_weapon_effect = function (self, params)
		set_trigger_effect(self._index, self._mask, MODE.weapon, params)
	end

	HapticTrigger._set_feedback_effect = function (self, params)
		set_trigger_effect(self._index, self._mask, MODE.feedback, params)
	end

	HapticTrigger._set_vibration_effect = function (self, params)
		set_trigger_effect(self._index, self._mask, MODE.vibration, params)
	end

	HapticTrigger.apply = function (self, template, active)
		local settings = active and template and template[self._side]

		if settings and settings.weapon then
			self:_set_weapon_effect(settings.weapon)
		elseif settings and settings.feedback then
			self:_set_feedback_effect(settings.feedback)
		else
			self:_set_no_effect()
		end
	end

	local HapticTriggerEffects = class("HapticTriggerEffects")

	HapticTriggerEffects.init = function (self)
		self._left, self._right = HapticTrigger:new("left"), HapticTrigger:new("right")
		self.strengths = {}

		game.effects_instances[#game.effects_instances + 1] = self
	end

	HapticTriggerEffects._apply = function (self)
		local active = self._enabled and not self._suppressed

		self._left:apply(self._template, active)
		self._right:apply(self._template, active)
	end

	HapticTriggerEffects.update = function (self, dt)
		if game.update_error then
			error(game.update_error, 0)
		end

		if not self._enabled then
			return
		end

		local suppressed = game.Managers.ui:has_active_view() or self._character_disabled or false

		if suppressed ~= (self._suppressed or false) then
			self._suppressed = suppressed

			self:_apply()
		end

		if self._stop_in then
			self._stop_in = self._stop_in - dt

			if self._stop_in <= 0 then
				self._stop_in, self._vibrating = nil, false

				self:_apply()
			end
		end
	end

	HapticTriggerEffects.set_haptic_trigger_template = function (self, action_settings, weapon_template)
		self._template = action_settings and action_settings.haptic_trigger_template
			or weapon_template and weapon_template.haptic_trigger_template

		self:_apply()
	end

	HapticTriggerEffects.trigger_vibration = function (self, frequency)
		local settings = self._enabled and self._template and self._template.right

		if not (settings and settings.vibration and frequency > 0) then
			return
		end

		self._right:_set_vibration_effect({ settings.vibration.position, settings.vibration.amplitude, frequency })

		self._vibrating, self._frequency = true, frequency

		if settings.sound then
			game.Managers.ui:play_2d_sound(settings.sound)
		end
	end

	HapticTriggerEffects.stop_vibration = function (self)
		if self._vibrating then
			self._stop_in = 1 / self._frequency
		end
	end

	HapticTriggerEffects.unwield = function (self)
		self.ammo = nil

		self._left:_set_no_effect()
		self._right:_set_no_effect()
	end

	HapticTriggerEffects.on_character_state_enter = function (self, component)
		self._character_disabled = component.disabled
	end

	HapticTriggerEffects.on_character_state_exit = function (self)
		self._character_disabled = false
	end

	HapticTriggerEffects.set_ammo_count_percentage = function (self, percentage)
		self.ammo = percentage
	end

	HapticTriggerEffects.set_haptic_trigger_effects_enabled = function (self, enabled)
		self._enabled = enabled

		self:_apply()
	end

	for _, name in ipairs({ "melee_resistance", "ranged_resistance", "melee_vibration", "ranged_vibration" }) do
		HapticTriggerEffects["set_haptic_trigger_" .. name .. "_strength"] = function (self, value)
			self.strengths[name] = value
		end
	end

	game.modules["scripts/managers/input/haptic_trigger"] = HapticTrigger
	game.modules["scripts/managers/input/haptic_trigger_effects"] = HapticTriggerEffects
	game.modules["scripts/settings/equipment/haptic_trigger_settings"] = {
		trigger_index = { l2 = 0, r2 = 1 },
		trigger_mask = { l2 = 1, r2 = 2 },
		effect_mode = MODE,
	}
end

local function define_actions(class)
	local ActionWeaponBase = class("ActionWeaponBase")

	ActionWeaponBase.init = function (self, fields)
		for key, value in pairs(fields) do
			self[key] = value
		end
	end

	ActionWeaponBase._set_haptic_trigger_template = noop

	ActionWeaponBase.start = function (self, action_settings)
		self._action_settings = action_settings

		self:_set_haptic_trigger_template(action_settings, self._weapon_template)
	end

	ActionWeaponBase.finish = function (self)
		self:_set_haptic_trigger_template(nil, self._weapon_template)
	end

	ActionWeaponBase.server_correction_occurred = function (self)
		self:_set_haptic_trigger_template(self._action_settings, self._weapon_template)
	end

	local ActionShoot = class("ActionShoot", "ActionWeaponBase")

	ActionShoot._shoot = noop

	ActionShoot.fixed_update = function (self, dt, t)
		self:_shoot(dt, t)
	end

	ActionShoot._set_fire_state = function (self, _, new_fire_state)
		self._action_shoot_component.fire_state = new_fire_state
	end

	ActionShoot.server_correction_occurred = function (self, ...)
		ActionShoot.super.server_correction_occurred(self, ...)
	end

	ActionShoot.finish = function (self, ...)
		ActionShoot.super.finish(self, ...)
	end

	ActionShoot._fire_rate_settings = function (self)
		return self._fire_rate
	end

	ActionShoot._scale_auto_fire_time_with_buffs = function (_, auto_fire_time)
		return auto_fire_time
	end

	local ActionShootHitScan = class("ActionShootHitScan", "ActionShoot")

	ActionShootHitScan._shoot = function (self)
		self.shots = (self.shots or 0) + 1
	end

	ActionShootHitScan.finish = function (self, ...)
		ActionShootHitScan.super.finish(self, ...)

		self.finished = true
	end

	local ActionUnwield = class("ActionUnwield", "ActionWeaponBase")

	ActionUnwield.start = function (self, ...)
		ActionUnwield.super.start(self, ...)
	end

	class("ActionUnwieldToPrevious", "ActionUnwield")
end

local function define_other_call_sites(class)
	local ChainWeaponEffects = class("ChainWeaponEffects")

	ChainWeaponEffects.init = function (self, fields)
		for key, value in pairs(fields) do
			self[key] = value
		end
	end

	ChainWeaponEffects._update_intensity = function (self)
		self._intensity = self.next_intensity
	end

	local AmmoCountEffects = class("AmmoCountEffects")

	AmmoCountEffects.init = function (self, fields)
		for key, value in pairs(fields) do
			self[key] = value
		end
	end

	AmmoCountEffects.update = function (self)
		self._ammo_percentage = self.next_percentage
	end

	class("MeltagunAmmoCountEffects", "AmmoCountEffects")

	local PlayerCharacterStateBase = class("PlayerCharacterStateBase")

	PlayerCharacterStateBase.init = function (self, component)
		self._character_state_component = component
	end

	PlayerCharacterStateBase.on_enter = noop
	PlayerCharacterStateBase.on_exit = noop

	local PlayerCharacterStateNetted = class("PlayerCharacterStateNetted", "PlayerCharacterStateBase")

	PlayerCharacterStateNetted.on_enter = function (self, ...)
		PlayerCharacterStateNetted.super.on_enter(self, ...)
	end

	PlayerCharacterStateNetted.on_exit = function (self, ...)
		PlayerCharacterStateNetted.super.on_exit(self, ...)
	end
end

return function (options)
	options = options or {}

	local registry, class = options.classes, options.class

	if not class then
		registry, class = make_classes()
	end

	local game = {
		classes = registry,
		class = class,
		modules = {},
		engine_calls = {},
		effects_instances = {},
		sounds = {},
		menu_open = false,
		save_data = { input_settings = { controller_layout = "default" } },
	}

	-- What the game's output reaches when nothing captures it.
	game.engine_device = {
		active = function ()
			return true
		end,
		set_trigger_effect = function (index, mask, mode, params)
			game.engine_calls[#game.engine_calls + 1] = { index = index, mask = mask, mode = mode, params = params }
		end,
	}

	define_engine_modules(game)

	if options.haptics ~= false then
		define_haptics(game, class)
	end

	define_actions(class)
	define_other_call_sites(class)

	local UIManager = class("UIManager")

	UIManager.play_2d_sound = function (_, event_name)
		game.sounds[#game.sounds + 1] = event_name

		return 0
	end

	UIManager.has_active_view = function ()
		return game.menu_open
	end

	game.Managers = {
		ui = UIManager:new(),
		input = {},
		save = {
			account_data = function ()
				return game.save_data
			end,
		},
	}

	game.require = function (path)
		return game.modules[path]
	end

	-- A weapon action of the local human player, wielding the slot the action belongs to.
	game.new_action = function (class_name, overrides)
		local fields = {
			_is_local_unit = true,
			_is_human_controlled = true,
			_wielded_slot = "slot_primary",
			_inventory_component = { wielded_slot = "slot_primary" },
			_weapon_extension = {
				condition_func_params = function ()
					if game.condition_error then
						error(game.condition_error, 0)
					end

					return {}
				end,
			},
			_action_shoot_component = { fire_state = "waiting" },
			_fire_rate = { auto_fire_time = 0.1 },
			_weapon_template = nil,
		}

		for key, value in pairs(overrides or {}) do
			fields[key] = value
		end

		return registry[class_name]:new(fields)
	end

	return game
end
