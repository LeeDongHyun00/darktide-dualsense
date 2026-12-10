-- Reads the game's Lua as text and compares its PS5-only trigger calls with what the mod stands in
-- for (core/derived.lua, shared/class_scan.lua). Nothing of the game runs. A game update that
-- adds, removes, ungates or changes one of these calls, or a subclass that overrides a hooked
-- method without calling it, shows up as a problem.
--
-- The game's files are decompiled Lua in one fixed shape: "Class.method = function (...)" at the
-- start of a line, closed by "end" alone on a line. Only that shape is read.
--
-- Each use of the effects instance must itself run only on PS5: inside an if or elseif whose
-- condition requires IS_PLAYSTATION, or after "if not IS_PLAYSTATION then return end" at the top
-- of its function. Anything else is reported, for a person to look at: an else branch, a negated
-- condition, one with "or", a comparison (IS_PLAYSTATION == false), a condition over several
-- lines, a one-line if, a check that comes after the use.
--
-- Returns a function: report = audit(files, mod)
--   files   { { path = "scripts/...", text = "..." } }
--   mod     targets         the hook targets ({ { base = name, methods = { names } } })
--           events          what core/derived.lua returns
--           derived_source  the text of core/derived.lua
--           owner_class     the game class that owns the effects instance ("InputManager")
--           owner_calls     { method names }: what the mod itself calls on its instance
--   report  problems    { text }, empty when the game and the mod agree
--           call_sites  { "Class.method" }, sorted: the game functions that make a PS5 call
--           classes     how many classes the files declare

local CALL = "haptic_trigger_effects:([%w_]+)%("
local FIELD = "%.haptic_trigger_effects%f[^%w_]"
local GATE = "IS_PLAYSTATION"
local DEFINITION = "^([%w_]+)%.([%w_]+) = function%s*%("

local function set_text(set)
	local names = {}

	for name in pairs(set or {}) do
		names[#names + 1] = name
	end

	table.sort(names)

	return #names > 0 and table.concat(names, ",") or "nothing"
end

local function same_set(a, b)
	return set_text(a) == set_text(b)
end

-- { ["Class.method"] = { class, method, name, body } } of every function in the fixed shape.
local function parse_functions(text, into)
	local current, lines

	for line in text:gmatch("([^\n]*)\n?") do
		line = line:gsub("\r$", "")

		if current then
			if line == "end" then
				current.body, current.lines = table.concat(lines, "\n"), lines
				into[current.name] = current
				current = nil
			else
				lines[#lines + 1] = line
			end
		else
			local class_name, method = line:match(DEFINITION)

			if class_name then
				local fn = { class = class_name, method = method, name = class_name .. "." .. method }

				-- A function on one line ends on it.
				if line:find("%f[%w_]end%s*$") then
					fn.body, fn.lines = line, { line }
					into[fn.name] = fn
				else
					current, lines = fn, {}
				end
			end
		end
	end
end

local function indent_of(line)
	return #line:match("^%s*")
end

-- The condition of an if or elseif line; nil for any other line.
local function condition_of(line)
	return line:match("^%s*if%s+(.-)%s+then%f[^%w_]") or line:match("^%s*elseif%s+(.-)%s+then%f[^%w_]")
end

-- Whether a condition can hold only on PS5: it requires IS_PLAYSTATION as it is (not negated, not
-- compared), and nothing else can make it true ("or", "not (...)").
local function only_on_ps5(condition)
	if not condition or condition:find("%f[%w_]or%f[^%w_]") or condition:find("%f[%w_]not%s*%(") then
		return false
	end

	for first, after in condition:gmatch("()%f[%w_]" .. GATE .. "%f[^%w_]()") do
		if not condition:sub(1, first - 1):find("%f[%w_]not%s+$") and not condition:find("^%s*[~=]=", after) then
			return true
		end
	end

	return false
end

-- "if not IS_PLAYSTATION then", a return, "end", at the top level of the function before line i.
local function returns_early(lines, i)
	local top

	for j = 1, i - 1 do
		local line = lines[j]

		if line:find("%S") then
			top = top or indent_of(line)

			if indent_of(line) == top and line:find("^%s*if%s+not%s+" .. GATE .. "%s+then%s*$")
				and (lines[j + 1] or ""):find("^%s*return%f[^%w_]") and (lines[j + 2] or ""):find("^%s*end%s*$") then
				return true
			end
		end
	end

	return false
end

-- Whether line i of a function body runs only on PS5. Walking up, each line indented less than
-- everything seen so far opens a block around line i; an else line does too, which is why the if
-- of an else branch is never taken for the branch's check.
local function gated(lines, i)
	local level = indent_of(lines[i])

	for j = i - 1, 1, -1 do
		local line = lines[j]

		if line:find("%S") and indent_of(line) < level then
			level = indent_of(line)

			if only_on_ps5(condition_of(line)) then
				return true
			end
		end
	end

	return returns_early(lines, i)
end

-- [class name] = parent name or false, from every class("Name"[, "Parent"]) in the text.
local function read_classes(text, into)
	for name, parent in text:gmatch('%f[%w_]class%(%s*"([%w_]+)"%s*,%s*"([%w_]+)"%s*%)') do
		into[name] = parent
	end

	for name in text:gmatch('%f[%w_]class%(%s*"([%w_]+)"%s*%)') do
		if into[name] == nil then
			into[name] = false
		end
	end
end

-- [handler key] = { [effects method] = true }, read from the text of core/derived.lua.
local function handler_calls(source)
	local calls, key = {}, nil

	for line in source:gmatch("[^\n]+") do
		key = line:match('^%s*Derived%["([%w_%.]+)"%]%s*=') or key

		if key then
			calls[key] = calls[key] or {}

			for method in line:gmatch('effects_call%("([%w_]+)"') do
				calls[key][method] = true
			end
		end
	end

	return calls
end

-- The class and every class that descends from it.
local function family(classes, base)
	local children = {}

	for name, parent in pairs(classes) do
		if parent then
			children[parent] = children[parent] or {}
			children[parent][#children[parent] + 1] = name
		end
	end

	local members, i = { base }, 1

	while members[i] do
		for _, child in ipairs(children[members[i]] or {}) do
			members[#members + 1] = child
		end

		i = i + 1
	end

	return members
end

-- Whether an override calls the method it overrides: through super, or by naming an ancestor.
local function calls_parent(fn, classes)
	if fn.body:find(".super." .. fn.method .. "(", 1, true) then
		return true
	end

	local ancestor = classes[fn.class]

	while ancestor do
		if fn.body:find(ancestor .. "." .. fn.method .. "(", 1, true) then
			return true
		end

		ancestor = classes[ancestor]
	end

	return false
end

return function (files, mod)
	local problems, call_sites = {}, {}
	local classes, functions = {}, {}

	local function problem(fmt, ...)
		problems[#problems + 1] = string.format(fmt, ...)
	end

	for _, file in ipairs(files) do
		local text = file.text:gsub("^\239\187\191", "")

		read_classes(text, classes)
		parse_functions(text, functions)
	end

	-- The mod's two lists agree with each other.
	local target_keys, by_source = {}, {}

	for _, target in ipairs(mod.targets) do
		if classes[target.base] == nil then
			problem("class %s is not in the game files: renamed, moved or removed", target.base)
		end

		for _, method in ipairs(target.methods) do
			target_keys[target.base .. "." .. method] = true
		end
	end

	for key, event in pairs(mod.events) do
		by_source[event.source or key] = key

		if not target_keys[key] then
			problem("handler %s has no hook target", key)
		end
	end

	for key in pairs(target_keys) do
		if not mod.events[key] then
			problem("hook target %s has no handler", key)
		end
	end

	-- Every game function that uses the effects instance is one the mod stands in for, and makes
	-- the calls the mod makes.
	local mod_calls, owner_calls, found = handler_calls(mod.derived_source), {}, {}

	for _, name in ipairs(mod.owner_calls) do
		owner_calls[name] = true
	end

	for name, fn in pairs(functions) do
		local methods = {}

		for method in fn.body:gmatch(CALL) do
			methods[method] = true
		end

		if next(methods) or fn.body:find(FIELD) then
			if fn.class == mod.owner_class then
				for method in pairs(methods) do
					if not owner_calls[method] then
						problem("%s calls haptic_trigger_effects:%s, which the mod never calls on its own instance", name, method)
					end
				end
			else
				local key = by_source[name]

				found[name] = true
				call_sites[#call_sites + 1] = name

				for index, line in ipairs(fn.lines) do
					if (line:find(CALL) or line:find(FIELD)) and not gated(fn.lines, index) then
						problem("%s uses the trigger effects outside an %s check: %s", name, GATE, line:match("^%s*(.-)%s*$"))
					end
				end

				if not key then
					problem("%s calls %s: a PS5 trigger call the mod does not stand in for", name, set_text(methods))
				elseif not same_set(methods, mod_calls[key]) then
					problem("%s calls %s, the mod's handler %s calls %s", name, set_text(methods), key, set_text(mod_calls[key]))
				end
			end
		end
	end

	for source, key in pairs(by_source) do
		if not found[source] then
			problem("%s (handler %s) no longer uses the trigger effects", source, key)
		end
	end

	-- A hooked method holds the game's PS5 call, so an override that does not call it skips the call
	-- in the game but not in the mod. A handler with a source of its own stands in for a call that
	-- follows a call of the hooked method there; nothing else may call that method.
	for _, target in ipairs(mod.targets) do
		local members = family(classes, target.base)

		for _, method in ipairs(target.methods) do
			local key = target.base .. "." .. method
			local source = mod.events[key] and mod.events[key].source

			if source and source ~= key then
				for name, fn in pairs(functions) do
					if name ~= source and fn.body:find(":" .. method .. "(", 1, true) then
						problem("%s calls %s: the mod would make the PS5 call of %s there too", name, method, source)
					end
				end

				if functions[source] and not functions[source].body:find(":" .. method .. "(", 1, true) then
					problem("%s no longer calls %s, which the mod hooks to stand in for its PS5 call", source, method)
				end
			else
				for i = 2, #members do
					local fn = functions[members[i] .. "." .. method]

					if fn and not calls_parent(fn, classes) then
						problem("%s overrides %s without calling it: the game skips the PS5 call there, the mod would not", fn.name, key)
					end
				end
			end
		end
	end

	table.sort(problems)
	table.sort(call_sites)

	local class_count = 0

	for _ in pairs(classes) do
		class_count = class_count + 1
	end

	return { problems = problems, call_sites = call_sites, classes = class_count }
end
