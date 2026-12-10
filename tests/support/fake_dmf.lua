-- A stand-in for the Darktide Mod Framework, enough to load a mod and drive its events in tests.
-- The hook model follows what DMF's hooks module does (read 2026-12-10):
--   * one wrapper per (object, method); "hook" handlers chain through it and get the previous
--     function first, "hook_safe" handlers run after it inside a protected call;
--   * a mod can hook one (object, method) once; a second attempt only warns;
--   * hooking a copy of an already hooked function (a class that copied its parent's wrapper)
--     hooks the real original, not the parent's wrapper;
--   * disabling a mod turns its handlers into pass-throughs; unloading restores every original.
--
-- options: resolve(path) -> file path for mod:io_dofile(path)
--          replace(path) -> a value to return from mod:io_dofile(path) instead of loading the
--            file, or nil; optional, for tests that swap one module of a mod for a stand-in
--          on_loaded(path, value) -> the value mod:io_dofile(path) hands to the mod; optional,
--            for tests that wrap or keep what a mod file returned
--          on_print(text), optional, receives everything a mod logs

return function (options)
	local Dmf = {
		mods = {},
		chat = {},
		errors = {},
		warnings = {},
		commands = {},
	}

	local originals = {} -- [object][method] = original function
	local wrapper_original = {} -- [wrapper] = the original it wraps
	local chains = {} -- [wrapper] = { hooks = {...}, safe = {...} }
	local hooked_by = {} -- [mod][wrapper] = hook data
	local persistent = {}

	local function emit(text)
		if options.on_print then
			options.on_print(text)
		end
	end

	local function pack(...)
		return { n = select("#", ...), ... }
	end

	-- One wrapper per (object, method): the newest "hook" handler (each calls the one before it,
	-- down to the original), then every "hook_safe" handler, then the chain's own results.
	local function make_wrapper(original)
		local chain = { hooks = {}, safe = {} }

		local function wrapper(...)
			local newest = chain.hooks[#chain.hooks] or original
			local results = pack(newest(...))

			for i = 1, #chain.safe do
				chain.safe[i](...)
			end

			return unpack(results, 1, results.n)
		end

		return wrapper, chain
	end

	local function add_hook(mod, object, method, handler, kind)
		local current = object[method]

		if type(current) ~= "function" then
			mod:error("(%s): trying to hook function or method that doesn't exist: [%s]", kind, tostring(method))

			return
		end

		local wrapper = current

		if not (originals[object] and originals[object][method]) then
			-- A copied wrapper points back at the original it wraps.
			local original = wrapper_original[current] or current
			local chain

			wrapper, chain = make_wrapper(original)
			originals[object] = originals[object] or {}
			originals[object][method] = original
			wrapper_original[wrapper] = original
			chains[wrapper] = chain
			object[method] = wrapper
		end

		hooked_by[mod] = hooked_by[mod] or {}

		if hooked_by[mod][wrapper] then
			mod:warning("(%s): Attempting to rehook active hook [%s].", kind, tostring(method))

			return
		end

		local data = { active = mod:is_enabled(), handler = handler }
		local chain = chains[wrapper]

		hooked_by[mod][wrapper] = data

		if kind == "hook" then
			local previous = chain.hooks[#chain.hooks] or originals[object][method]

			chain.hooks[#chain.hooks + 1] = function (...)
				if data.active then
					return data.handler(previous, ...)
				end

				return previous(...)
			end
		else
			chain.safe[#chain.safe + 1] = function (...)
				if data.active then
					local ok, err = pcall(data.handler, ...)

					if not ok then
						mod:error("(safe_hook): %s", tostring(err))
					end
				end
			end
		end
	end

	local Mod = {}

	Mod.__index = Mod

	local function formatted(fmt, ...)
		local ok, text = pcall(string.format, fmt, ...)

		return ok and text or tostring(fmt)
	end

	function Mod:get_name()
		return self._name
	end

	function Mod:is_enabled()
		return self._enabled
	end

	function Mod:echo(fmt, ...)
		local text = formatted(fmt, ...)

		Dmf.chat[#Dmf.chat + 1] = text

		emit("[echo] " .. text)
	end

	function Mod:info(fmt, ...)
		emit("[info] " .. formatted(fmt, ...))
	end

	function Mod:warning(fmt, ...)
		local text = formatted(fmt, ...)

		Dmf.warnings[#Dmf.warnings + 1] = text

		emit("[warning] " .. text)
	end

	function Mod:error(fmt, ...)
		local text = formatted(fmt, ...)

		Dmf.errors[#Dmf.errors + 1] = text

		emit("[error] " .. text)
	end

	function Mod:localize(id)
		local entry = self._localization and self._localization[id]

		return entry and entry.en or ("<" .. tostring(id) .. ">")
	end

	function Mod:get(setting_id)
		return self._settings[setting_id]
	end

	function Mod:set(setting_id, value, notify)
		self._settings[setting_id] = value

		if notify then
			Dmf.run_event(self, "on_setting_changed", setting_id)
		end
	end

	function Mod:command(name, _, handler)
		Dmf.commands[name] = handler
	end

	function Mod:persistent_table(name)
		local key = self._name .. "/" .. name

		persistent[key] = persistent[key] or {}

		return persistent[key]
	end

	function Mod:hook(object, method, handler)
		add_hook(self, object, method, handler, "hook")
	end

	function Mod:hook_safe(object, method, handler)
		add_hook(self, object, method, handler, "hook_safe")
	end

	function Mod:io_dofile(path)
		local replacement = options.replace and options.replace(path)

		if replacement ~= nil then
			return replacement
		end

		local full_path = options.resolve(path)
		local chunk, load_error = loadfile(full_path)

		if not chunk then
			self:error("Error opening '%s': %s", tostring(path), tostring(load_error))

			return false
		end

		local ok, result = pcall(chunk)

		if not ok then
			self:error("Error processing '%s': %s", tostring(path), tostring(result))

			return false
		end

		if options.on_loaded then
			return options.on_loaded(path, result)
		end

		return result
	end

	-- Calls a mod event the way DMF does: errors are reported, never raised.
	Dmf.run_event = function (mod, name, ...)
		local event = mod[name]

		if not event then
			return true
		end

		local ok, err = pcall(event, ...)

		if not ok then
			mod:error("(event) %s: %s", name, tostring(err))
		end

		return ok
	end

	local function apply_widget_defaults(mod, widgets)
		for _, widget in ipairs(widgets or {}) do
			if widget.setting_id and widget.default_value ~= nil and mod._settings[widget.setting_id] == nil then
				mod._settings[widget.setting_id] = widget.default_value
			end

			apply_widget_defaults(mod, widget.sub_widgets)
		end
	end

	-- A mod object with no files behind it, for tests that only need the hook and log API.
	Dmf.bare_mod = function (name, enabled)
		local mod = setmetatable({ _name = name, _settings = {}, _enabled = enabled ~= false }, Mod)

		Dmf.mods[name] = mod

		return mod
	end

	-- Loads a mod as DMF's new_mod does: localization, data, script, then the first
	-- on_enabled/on_disabled for a togglable mod. settings overrides the widget defaults.
	Dmf.new_mod = function (name, resources, settings, enabled)
		local mod = Dmf.bare_mod(name, enabled)

		for key, value in pairs(settings or {}) do
			mod._settings[key] = value
		end

		mod._localization = mod:io_dofile(resources.mod_localization) or {}

		local data = mod:io_dofile(resources.mod_data) or {}

		mod._data = data

		apply_widget_defaults(mod, data.options and data.options.widgets)
		mod:io_dofile(resources.mod_script)

		if data.is_togglable then
			Dmf.run_event(mod, mod._enabled and "on_enabled" or "on_disabled", true)
		end

		return mod
	end

	Dmf.get_mod = function (name)
		return Dmf.mods[name]
	end

	-- The options screen's enable switch.
	Dmf.set_enabled = function (mod, enabled)
		mod._enabled = enabled

		for _, data in pairs(hooked_by[mod] or {}) do
			data.active = enabled
		end

		Dmf.run_event(mod, enabled and "on_enabled" or "on_disabled", false)
	end

	-- A mod reload or game exit: every mod hears on_unload, then all hooks are removed.
	Dmf.unload = function (exit_game)
		for _, mod in pairs(Dmf.mods) do
			Dmf.run_event(mod, "on_unload", exit_game)
		end

		for object, methods in pairs(originals) do
			for method, original in pairs(methods) do
				object[method] = original
			end
		end

		originals, wrapper_original, chains, hooked_by = {}, {}, {}, {}
		Dmf.mods, Dmf.commands = {}, {}
	end

	-- Installs the globals a .mod file and a mod script expect.
	Dmf.install_globals = function (globals)
		globals.get_mod = Dmf.get_mod
		globals.new_mod = function (name, resources)
			return Dmf.new_mod(name, resources, Dmf.next_settings, Dmf.next_enabled)
		end
	end

	return Dmf
end
