-- Keeps the PS5 rumble sound events out of the PC game's sound system.
--
-- Two of the game's trigger templates (the dual stub pistols) play a sound event made for the
-- PS5 pad's rumble, through UIManager.play_2d_sound. A mod that runs the game's trigger code on
-- PC would post that event too. It is dropped, but only while should_drop() says the call comes
-- from the mod's own run of that code; every other sound reaches the game unchanged.
--
-- deps: hook(class_table, method, handler)   DMF's mod:hook
--       should_drop() -> boolean
--       on_drop(event_name), optional

local EVENT_MARKER = "play_ps5_rumble_"
local CLASS_NAME, METHOD = "UIManager", "play_2d_sound"

return function (deps)
	local should_drop, on_drop = deps.should_drop, deps.on_drop

	local Guard = {
		installed = false,
		dropped = 0,
	}

	local function handler(func, self, event_name, ...)
		if should_drop() and type(event_name) == "string" and event_name:find(EVENT_MARKER, 1, true) then
			Guard.dropped = Guard.dropped + 1

			if on_drop then
				on_drop(event_name)
			end

			return
		end

		return func(self, event_name, ...)
	end

	-- Hooks the game's UIManager class once it is in the class registry (the game defines it some
	-- time after the mods load). Returns whether the hook is in place.
	Guard.install = function (classes)
		if Guard.installed then
			return true
		end

		local ui_class = type(classes) == "table" and rawget(classes, CLASS_NAME) or nil

		if type(ui_class) ~= "table" or type(rawget(ui_class, METHOD)) ~= "function" then
			return false
		end

		deps.hook(ui_class, METHOD, handler)

		Guard.installed = true

		return true
	end

	return Guard
end
