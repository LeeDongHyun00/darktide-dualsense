-- The adaptive trigger feature: the game's own PS5 trigger code, run on PC.
--
--   hooks on the game's PS5-only call sites (class_hooks + derived)
--     -> the mod's own instance of the game's HapticTriggerEffects class, unchanged
--     -> the game's output function, answered by a proxy device (shared/trigger_capture)
--     -> wanted effect per trigger (output) -> USB writes (device_link)
--
-- The feature never touches IS_PLAYSTATION, Managers.input or any other game state. If the game
-- ever runs its own HapticTriggerEffects (Managers.input.haptic_trigger_effects), the feature
-- stays off. A failure anywhere switches the feature off, sends Off to both triggers and tells
-- the player once; the hooks then pass straight through.
--
-- Nothing starts while DMF has the mod disabled: no hooks, no capture, no pad, no notices.
--
-- deps.modules: effects, hid (nil without the FFI), trigger_capture, class_scan, pad_finder,
--               sound_guard, output, device_link, class_hooks, derived, options, settings, notices
-- deps.services:
--   log(tag, fmt, ...), notify(message_id), now_ms(), get_setting(id),
--   hook(object, method, handler)   DMF's mod:hook
--   game_require(path)              the game module or nil
--   classes()                       the game's class registry or nil
--   managers()                      the game's Managers table or nil
--   is_playstation()                the game's platform flag
--   debug, globals                  for the capture (see shared/trigger_capture.lua)
--   leak_table                      survives mod reloads
--   hid_reason, hid_error           why modules.hid is nil: "ffi" (the loader has none) or "hid"
--                                   (the Windows HID functions did not load), and the error text

local SETTINGS_POLL_S = 1
local LAYOUTS_MODULE = "scripts/settings/input/gamepad_input_layouts"
local GAME_MODULES = {
	input_utils = "scripts/managers/input/input_utils",
	haptic_trigger = "scripts/managers/input/haptic_trigger",
	haptic_trigger_settings = "scripts/settings/equipment/haptic_trigger_settings",
	haptic_trigger_effects = "scripts/managers/input/haptic_trigger_effects",
}
-- The game state by which every call-site class exists: the weapon classes are defined during
-- the first mission load (stage 0: all six families by GameplayInitStepExtensions), and this
-- state follows the init steps.
local CLASSES_COMPLETE_STATE = "GameplayStateRun"
local NOTHING_MISSING = "none"
local NO_CLASS_REGISTRY = "the class registry"

local function index(object, key)
	return object[key]
end

-- object[key], or nil when there is no object or reading it raises (a strict game table).
-- No closure is made: this runs every frame.
local function field(object, key)
	if object == nil then
		return nil
	end

	local ok, value = pcall(index, object, key)

	return ok and value or nil
end

return function (deps)
	local modules, services = deps.modules, deps.services
	local log, effects = services.log, modules.effects

	local Feature = {
		state = "init", -- "running", "unavailable", "failed" or "stopped" after start()
		reason = nil,
	}

	local game = {}
	local output, capture, link, hooks, scan, settings, sound_guard
	local notices = modules.notices({ notify = services.notify })
	local effects_instance, snapshot
	local mod_enabled = true
	local native_checked = false
	local seconds, poll_in = 0, 0
	local missing_bases = nil -- the call-site classes the last scan did not find, as text
	local counters = { effects_calls = 0, handler_errors = 0 }

	local function is_running()
		return Feature.state == "running"
	end

	local function shutdown(reason)
		if link then
			local ok, err = pcall(link.close, reason)

			if not ok then
				log("FEATURE", "close failed: %s", tostring(err))
			end
		end
	end

	local function unavailable(reason, detail)
		Feature.state, Feature.reason = "unavailable", reason

		log("FEATURE", "unavailable reason=%s detail=%s", reason, tostring(detail))
		shutdown("unavailable")
		notices.once("msg_unavailable_" .. reason)
	end

	local function enter_failed(reason)
		Feature.state, Feature.reason = "failed", tostring(reason)

		log("FEATURE", "failed: %s", Feature.reason)
		shutdown("failed")
		notices.once("msg_failed")
	end

	-- An error while running. Once the feature is off a later error changes nothing; it is
	-- logged, not dropped.
	local function fail(reason)
		if is_running() then
			enter_failed(reason)
		else
			log("FEATURE", "error in state %s: %s", Feature.state, tostring(reason))
		end
	end

	-- Runs the body of one of the calls DMF makes. An error fails the feature and never reaches DMF.
	local function protected(what, fn, ...)
		local ok, err = pcall(fn, ...)

		if not ok then
			fail(what .. ": " .. tostring(err))
		end
	end

	-- Runs fn with the proxy device answering the game's output function. An error fails the feature.
	local function guarded(what, fn, ...)
		local ok, err = capture.call(fn, ...)

		if not ok then
			fail(what .. ": " .. tostring(err))
		end

		return ok
	end

	-- Only called from inside a guarded call.
	local function effects_call(method, ...)
		counters.effects_calls = counters.effects_calls + 1

		return effects_instance[method](effects_instance, ...)
	end

	local function apply_wanted()
		link.set_wanted(is_running() and mod_enabled and snapshot ~= nil and snapshot.enabled)
	end

	local function settings_text(snap)
		local parts = {
			string.format("enabled=%s option=%s layout=%s layout_allowed=%s debug_log=%s", tostring(snap.enabled),
				tostring(snap.option_enabled), tostring(snap.layout), tostring(snap.layout_allowed), tostring(snap.debug_log)),
		}

		if snap.layout_error then
			parts[#parts + 1] = string.format("layout_error=%q", snap.layout_error)
		end

		for _, setting in ipairs(modules.options.STRENGTH_SETTINGS) do
			parts[#parts + 1] = setting.id .. "=" .. snap.strengths[setting.id]
		end

		return table.concat(parts, " ")
	end

	-- everything: a new effects instance knows none of the settings yet.
	local function apply_settings(everything)
		local fresh = settings.read()
		local previous = not everything and snapshot or nil

		if previous and settings.same(fresh, previous) then
			return
		end

		snapshot = fresh

		log("SETTINGS", "%s", settings_text(fresh))

		if guarded("apply settings", settings.apply, fresh, effects_call, previous) then
			apply_wanted()
		end
	end

	-- A fresh instance of the game's class: no template until the next game event sets one.
	local function new_effects()
		local created = guarded("create effects", function ()
			effects_instance = game.haptic_trigger_effects:new()
		end)

		if created then
			apply_settings(true)
		end
	end

	local function native_present()
		if services.is_playstation() then
			return true
		end

		local input = field(services.managers(), "input")

		native_checked = input ~= nil

		return type(input) == "table" and rawget(input, "haptic_trigger_effects") ~= nil
	end

	local function missing_text(base_names)
		if #base_names == 0 then
			return NOTHING_MISSING
		end

		table.sort(base_names)

		return table.concat(base_names, ",")
	end

	-- Hooks the call-site classes that appeared since the last scan. A scan is logged when it
	-- hooked something and whenever the set of classes it did not find changes: a game update that
	-- renames one must not pass unnoticed.
	Feature.scan = function (why)
		if not is_running() then
			return
		end

		local classes = services.classes()

		if type(classes) ~= "table" then
			if missing_bases ~= NO_CLASS_REGISTRY then
				missing_bases = NO_CLASS_REGISTRY

				log("HOOKS", "why=%s the game's class registry was not found, nothing can be hooked", tostring(why))
			end

			return
		end

		local started = services.now_ms()
		local ok, summary = pcall(hooks.scan, classes)

		if not ok then
			return fail("hook scan: " .. tostring(summary))
		end

		local missing = missing_text(summary.missing_bases)

		if summary.visited > 0 or missing ~= missing_bases then
			log("HOOKS", "scan=%d why=%s hooked=%d total=%d new_classes=%d missing_bases=%s ms=%.2f", scan.scans, tostring(why),
				summary.visited, hooks.installed, #summary.new_classes, missing, services.now_ms() - started)
		end

		missing_bases = missing
		ok, summary = pcall(sound_guard.install, classes)

		if not ok then
			fail("sound guard: " .. tostring(summary))
		end
	end

	local function load_game_modules()
		local missing = {}

		for name, path in pairs(GAME_MODULES) do
			game[name] = services.game_require(path)

			if type(game[name]) ~= "table" then
				missing[#missing + 1] = name
			end
		end

		local trigger_index = field(game.haptic_trigger_settings, "trigger_index")

		if #missing == 0 and not (type(trigger_index) == "table" and trigger_index.l2 ~= nil and trigger_index.r2 ~= nil) then
			missing[1] = "trigger_index"
		end

		table.sort(missing)

		return #missing == 0, table.concat(missing, ",")
	end

	local function build_output()
		return modules.output({
			effects = effects,
			trigger_index = game.haptic_trigger_settings.trigger_index,
			on_invalid = function (text)
				log("OUTPUT", "invalid effect, sent Off instead: %s", text)
			end,
			on_change = function (side, status, mode, params)
				if snapshot and snapshot.debug_log then
					log("FX", "%s %s%s", side, effects.describe(mode, params), status == "invalid" and " -> off (rejected)" or "")
				end
			end,
		})
	end

	local function build_capture()
		capture = modules.trigger_capture({
			debug = services.debug,
			globals = services.globals,
			InputUtils = game.input_utils,
			HapticTrigger = game.haptic_trigger,
			install_fallback = function (handler)
				services.hook(game.input_utils, "platform_device_list", handler)
			end,
		})

		local method = capture.install({
			active = function ()
				return true
			end,
			set_trigger_effect = function (trigger_index, _, effect_mode, params)
				output.submit(trigger_index, effect_mode, params)
			end,
		})

		log("CAPTURE", "method=%s %s", method, capture.detail)

		return method ~= "failed"
	end

	local function build_parts()
		settings = modules.settings({
			options = modules.options,
			get = services.get_setting,
			-- Read the way the game reads it. It raises while the save data is not there; the
			-- settings module keeps the effects on and says why.
			controller_layout = function ()
				local data = field(services.managers(), "save"):account_data()

				return data.input_settings.controller_layout
			end,
			layouts = function ()
				return game.layouts
			end,
		})
		link = modules.device_link({
			hid = modules.hid,
			finder = modules.pad_finder(modules.hid),
			effects = effects,
			output = output,
			now_ms = services.now_ms,
			leak_table = services.leak_table,
			log = function (fmt, ...)
				log("LINK", fmt, ...)
			end,
			on_event = notices.link_event,
		})
		-- The dual stub pistol templates ask for a PS5 rumble sound event that the PC build has no
		-- use for. It is dropped only when the mod's own call into the game's code asked for it.
		sound_guard = modules.sound_guard({ hook = services.hook, should_drop = capture.active })
		scan = modules.class_scan.new()
		hooks = modules.class_hooks({
			scan = scan,
			targets = modules.class_scan.TARGETS,
			events = modules.derived({ effects_call = effects_call }),
			hook = services.hook,
			-- DMF silences a disabled mod's hooks itself; the second test keeps that true whatever
			-- the loader does.
			is_active = function ()
				return is_running() and mod_enabled
			end,
			guard = capture.call,
			on_error = function (key, err)
				counters.handler_errors = counters.handler_errors + 1

				fail("hook " .. key .. ": " .. tostring(err))
			end,
		})
	end

	local function start()
		if not modules.hid then
			return unavailable(services.hid_reason, services.hid_error)
		elseif native_present() then
			return unavailable("native")
		end

		local loaded, missing = load_game_modules()

		if not loaded then
			return unavailable("game", missing)
		end

		game.layouts = services.game_require(LAYOUTS_MODULE)
		output = build_output()

		if not build_capture() then
			return unavailable("capture", capture.detail)
		end

		build_parts()

		Feature.state = "running"

		new_effects()
		Feature.scan("start")
	end

	-- Does its work once. update() calls it, so the feature starts with the first frame on which
	-- the mod is enabled; by then the game's managers exist.
	Feature.start = function ()
		if Feature.state ~= "init" then
			return
		end

		local ok, err = pcall(start)

		if not ok then
			enter_failed("start: " .. tostring(err))
		end
	end

	local function update(dt)
		if not native_checked and native_present() then
			return unavailable("native")
		end

		poll_in = poll_in - dt

		if poll_in <= 0 then
			poll_in = SETTINGS_POLL_S

			apply_settings(false)

			if not is_running() then
				return
			end
		end

		seconds = seconds + dt

		-- The game's update calls Managers.ui:has_active_view() to see whether a menu is open, so it
		-- can only run once that manager exists.
		if field(field(services.managers(), "ui"), "has_active_view") then
			guarded("effects update", effects_instance.update, effects_instance, dt, seconds)
		end

		if is_running() then
			link.update()
		end
	end

	-- Call once per frame.
	Feature.update = function (dt)
		if not mod_enabled then
			return
		end

		Feature.start()

		if is_running() then
			protected("update", update, dt)
		end
	end

	local function state_entered(state_name)
		hooks.reset()
		Feature.scan("state " .. tostring(state_name))

		if state_name == CLASSES_COMPLETE_STATE and is_running() and mod_enabled and missing_bases ~= NOTHING_MISSING then
			log("HOOKS", "still missing in %s: %s", state_name, tostring(missing_bases))
			notices.once("msg_hooks_missing")
		end
	end

	Feature.on_game_state_changed = function (status, state_name)
		if status == "enter" and is_running() then
			protected("state change", state_entered, state_name)
		end
	end

	Feature.on_setting_changed = function ()
		if is_running() then
			protected("setting change", apply_settings, false)
		end
	end

	-- While the mod is disabled DMF keeps the hooks silent, so the game's events are missed and the
	-- effects instance starts fresh when the mod comes back.
	local function enabled_changed()
		if mod_enabled then
			new_effects()
		end

		if is_running() then
			apply_wanted()
		end
	end

	-- DMF's enable switch, including its first call right after the mod is loaded.
	Feature.set_mod_enabled = function (enabled)
		enabled = enabled and true or false

		if enabled == mod_enabled then
			return
		end

		mod_enabled = enabled

		log("FEATURE", "mod enabled=%s state=%s", tostring(enabled), Feature.state)

		if is_running() then
			protected("enable switch", enabled_changed)
		end
	end

	-- Mod unload or game exit: both triggers Off, handle closed, hooks pass through.
	Feature.stop = function (reason)
		Feature.state = "stopped"

		shutdown(reason)
	end

	Feature.status = function ()
		local lines = { string.format("state=%s%s", Feature.state, Feature.reason and (" (" .. Feature.reason .. ")") or "") }

		local function add(fmt, ...)
			lines[#lines + 1] = string.format(fmt, ...)
		end

		if capture then
			add("capture=%s %s", capture.method, capture.detail)
		end

		if hooks then
			add("hooks=%d scans=%d missing_bases=%s sound_guard=%s effects_calls=%d handler_errors=%d rumble_sounds_dropped=%d",
				hooks.installed, scan.scans, tostring(missing_bases), tostring(sound_guard.installed), counters.effects_calls,
				counters.handler_errors, sound_guard.dropped)
		end

		if snapshot then
			add("settings %s", settings_text(snapshot))
		end

		if output then
			local wanted = output.status()

			add("wanted R2=[%s] L2=[%s] submits=%d invalid=%d", wanted.right, wanted.left, wanted.submits, wanted.invalid)
		end

		if link then
			local pad = link.status()

			add("pad=%s found_by=%s missing=%s caps=%s attempts=%d connects=%d writes=%d losses=%d leaked=%d", pad.state,
				tostring(pad.found_by), tostring(pad.missing), tostring(pad.caps_source), pad.attempts, pad.connects, pad.writes,
				pad.losses, pad.leaked)

			if pad.pad_status then
				add("pad reports: %s", modules.hid.status_text(pad.pad_status))
			end
		end

		return lines
	end

	return Feature
end
