-- Installs the hooks that stand in for the game's PS5-only trigger calls, and makes sure each
-- game call is handled once.
--
-- Every class of a target family gets a hook on its own copy of a target method (see
-- shared/class_scan.lua for why the base class alone is not enough). When a subclass overrides a
-- method and calls its parent's, the hooks of both run for the one game call. The innermost one
-- handles it, at the point where the base method returns, which is where the game's own PS5 call
-- sits; the hooks around it see that it was handled and do nothing. "Same call" means the same
-- event with the same object, one inside the other. Two calls that merely fall in the same frame
-- are both handled.
--
-- The hooks never change what the game's method gets or returns. A handler that fails is
-- reported through on_error and the game call goes on as if nothing happened.
--
-- Each wrapper that runs makes one small record (160 bytes, measured with the JIT compiler
-- off), next to the table DMF's own wrapper makes for every hooked call. The busiest call sites
-- run once per frame, so this stays in the tens of kilobytes per second, and a record of its
-- own per call is what keeps a call inside a call, and a call cut short by an error, from
-- disturbing each other.
--
-- deps: scan          a ClassScan instance (shared/class_scan.lua)
--       targets       the target list the scan was made with
--       events        { ["Base.method"] = { before = function (self, a1, a2) -> value, optional,
--                                           after = function (self, value, a1, a2) } }
--       hook          function (class_table, method, handler), DMF's mod:hook
--       is_active     function () -> boolean; while false the hooks pass straight through
--       guard         function (fn, ...) -> ok, err; runs an after step
--       on_error      function (key, err)

return function (deps)
	local scan, events = deps.scan, deps.events
	local is_active, guard, on_error = deps.is_active, deps.guard, deps.on_error

	local Hooks = {
		installed = 0,
	}

	-- [key] = the innermost call of that event still in progress: { self, value, a1, a2, handled }
	local open = {}
	local handlers = {}

	local function complete(key, event, call, outer, ...)
		open[key] = outer

		if outer and outer.self == call.self then
			outer.handled = true
		end

		if not call.handled and is_active() then
			local ok, err = guard(event.after, call.self, call.value, call.a1, call.a2)

			if not ok then
				on_error(key, err)
			end
		end

		return ...
	end

	local function make_handler(key, event)
		return function (func, self, ...)
			if not is_active() then
				return func(self, ...)
			end

			local a1, a2 = ...
			local call = { self = self, a1 = a1, a2 = a2 }

			if event.before then
				local ok, value = pcall(event.before, self, a1, a2)

				if ok then
					call.value = value
				else
					on_error(key, value)
				end
			end

			local outer = open[key]

			open[key] = call

			return complete(key, event, call, outer, func(self, ...))
		end
	end

	local known = {}

	for _, target in ipairs(deps.targets) do
		for _, method in ipairs(target.methods) do
			local key = target.base .. "." .. method
			local event = events[key]

			if not (event and type(event.after) == "function") then
				error("class_hooks: no event for target " .. key)
			end

			known[key] = true
			handlers[key] = make_handler(key, event)
		end
	end

	for key in pairs(events) do
		if not known[key] then
			error("class_hooks: event " .. tostring(key) .. " has no target")
		end
	end

	-- Hooks what appeared in the class registry since the last scan. Returns the scan's summary.
	Hooks.scan = function (classes)
		return scan.scan(classes, function (_, class_table, method, target)
			deps.hook(class_table, method, handlers[target.base .. "." .. method])

			Hooks.installed = Hooks.installed + 1
		end)
	end

	-- Forgets calls in progress. A game method that raised an error leaves its record behind;
	-- call this where no hooked call can be running (a game state change).
	Hooks.reset = function ()
		open = {}
	end

	return Hooks
end
