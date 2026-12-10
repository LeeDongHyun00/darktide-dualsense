-- Makes this Lua state look enough like the game's for modules from a Darktide source mirror to
-- load and run: the game's own class(), math and table extensions (read from the mirror), the
-- settings() helper, the platform flags, and a require() that serves "scripts/..." paths from the
-- mirror, or from the stand-ins a test passes in for modules that need the engine.
--
-- The mirror is game code and stays outside the repository; tests that need it are skipped
-- without one.
--
-- Returns a function: env = install(mirror_root, stand_ins)
--   stand_ins: { [path] = module value }, optional
--   env.loaded[path]: the modules loaded so far; env.require: the installed require

local FOUNDATION = {
	"scripts/foundation/utilities/class",
	"scripts/foundation/utilities/table",
	"scripts/foundation/utilities/math",
}

return function (mirror_root, stand_ins)
	local original_require = require
	local env = {
		loaded = {
			-- class.lua asks for the game's error helpers and uses none of them at load.
			["scripts/foundation/utilities/error"] = true,
		},
	}

	for path, value in pairs(stand_ins or {}) do
		env.loaded[path] = value
	end

	env.require = function (path)
		if type(path) ~= "string" or path:sub(1, 8) ~= "scripts/" then
			return original_require(path)
		end

		if env.loaded[path] == nil then
			local chunk, load_error = loadfile(mirror_root .. "/" .. path .. ".lua")

			if not chunk then
				error("the mirror has no " .. path .. ": " .. tostring(load_error), 2)
			end

			local value = chunk()

			env.loaded[path] = value == nil and true or value
		end

		return env.loaded[path]
	end

	require = env.require
	settings = function (_, data)
		return data
	end
	IS_WINDOWS, IS_PLAYSTATION, IS_XBS, IS_GDK = true, false, false, false
	PLATFORM, BUILD = "win32", "test"

	-- math.lua copies a few functions out of the engine while it loads. Nothing a test runs
	-- calls them, so any name asked for gets a function that does nothing.
	EngineOptimized = setmetatable({}, {
		__index = function ()
			return function ()
			end
		end,
	})

	for _, path in ipairs(FOUNDATION) do
		env.require(path)
	end

	return env
end
