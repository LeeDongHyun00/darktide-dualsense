-- Tests for the hook installer (core/class_hooks.lua): one handler call per game call, whatever
-- mix of copied and overridden methods the class family has.
-- Run: luajit tests/class_hooks_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("class_hooks")
local ClassScan = dofile(t.root .. "/shared/class_scan.lua")
local make_classes = dofile(t.root .. "/tests/support/fake_class.lua")
local make_dmf = dofile(t.root .. "/tests/support/fake_dmf.lua")
local make_hooks = dofile(t.root .. "/mod/darktide_dualsense/scripts/mods/darktide_dualsense/core/class_hooks.lua")

local TARGETS = {
	{ base = "Base", methods = { "run", "stop" } },
}

-- A world with a fake DMF mod, a class registry and a hook installer whose events write to a log.
local function make_world(options)
	options = options or {}

	local world = { log = {}, errors = {}, active = true }
	local dmf = make_dmf({ resolve = function (path) return path end })
	local mod = dmf.bare_mod("test")

	world.dmf, world.mod = dmf, mod
	world.registry, world.class = make_classes()

	local function note(text)
		world.log[#world.log + 1] = text
	end

	world.note = note

	local events = options.events or {
		["Base.run"] = {
			after = function (self, token, a1, a2)
				note(string.format("after run %s %s %s %s", self.name, tostring(token), tostring(a1), tostring(a2)))
			end,
		},
		["Base.stop"] = {
			before = function (self)
				return "was " .. tostring(self.state)
			end,
			after = function (self, token)
				note(string.format("after stop %s %s", self.name, tostring(token)))
			end,
		},
	}

	world.hooks = make_hooks({
		scan = ClassScan.new(TARGETS),
		targets = TARGETS,
		events = events,
		hook = options.hook or function (class_table, method, handler)
			mod:hook(class_table, method, handler)
		end,
		is_active = function ()
			return world.active
		end,
		guard = function (fn, ...)
			local ok, err = pcall(fn, ...)

			if ok then
				return true
			end

			return false, err
		end,
		on_error = function (key, err)
			world.errors[#world.errors + 1] = key .. ": " .. tostring(err)
		end,
	})

	return world
end

local function define_base(world)
	local Base = world.class("Base")

	Base.init = function (self, name)
		self.name = name
	end

	Base.run = function (self, a1, a2)
		world.note("base run " .. self.name)

		return "result", nil, a2
	end

	Base.stop = function (self)
		self.state = "stopped"

		world.note("base stop " .. self.name)
	end

	return Base
end

local function count(world, prefix)
	local n = 0

	for _, line in ipairs(world.log) do
		if line:sub(1, #prefix) == prefix then
			n = n + 1
		end
	end

	return n
end

-- A subclass that only holds copies: its calls are handled once, with the arguments.
do
	local world = make_world()

	define_base(world)

	local Child = world.class("Child", "Base")
	local summary = world.hooks.scan(world.registry)

	t.eq(summary.visited, 4, "copies: base and child slots hooked")
	t.eq(world.hooks.installed, 4, "copies: installed count")

	local child = Child:new("child")
	local r1, r2, r3 = child:run("x", "y")

	t.eq(table.concat(world.log, " | "), "base run child | after run child nil x y", "copies: original then handler, once")
	t.check(r1 == "result" and r2 == nil and r3 == "y", "copies: results pass through, nil holes kept")
	t.eq(select("#", child:run("x", "y")), 3, "copies: result count kept")
end

-- An override that calls super: one handler call, right after the base method returns.
do
	local world = make_world()

	define_base(world)

	local Leaf = world.class("Leaf", "Base")

	Leaf.run = function (self, ...)
		world.note("leaf pre")

		local result = Leaf.super.run(self, ...)

		world.note("leaf post")

		return result
	end

	world.hooks.scan(world.registry)

	local result = Leaf:new("leaf"):run(1, 2)

	t.eq(table.concat(world.log, " | "), "leaf pre | base run leaf | after run leaf nil 1 2 | leaf post",
		"super call: handled once, at the base method's end")
	t.eq(result, "result", "super call: result passes through")
end

-- Three levels, each calling super: still once.
do
	local world = make_world()

	define_base(world)

	local Mid = world.class("Mid", "Base")

	Mid.run = function (self, ...)
		return Mid.super.run(self, ...)
	end

	local Leaf = world.class("Leaf", "Mid")

	Leaf.run = function (self, ...)
		return Leaf.super.run(self, ...)
	end

	world.hooks.scan(world.registry)
	Leaf:new("leaf"):run()

	t.eq(count(world, "after run"), 1, "three levels: handled once")

	Mid:new("mid"):run()

	t.eq(count(world, "after run"), 2, "three levels: the middle class alone is handled once")
end

-- An override that does not call super is still handled (the only wrapper that runs).
do
	local world = make_world()

	define_base(world)

	local Own = world.class("Own", "Base")

	Own.run = function (self)
		world.note("own run")
	end

	world.hooks.scan(world.registry)
	Own:new("own"):run()

	t.eq(table.concat(world.log, " | "), "own run | after run own nil nil nil", "no super call: handled once")
end

-- Two objects, one call inside the other: each is handled.
do
	local world = make_world()
	local Base = define_base(world)
	local inner = nil
	local Outer = world.class("Outer", "Base")

	Outer.run = function (self, ...)
		inner:run("inner")

		return Outer.super.run(self, ...)
	end

	world.hooks.scan(world.registry)

	inner = Base:new("inner")

	Outer:new("outer"):run("outer")

	t.eq(count(world, "after run inner"), 1, "nested objects: inner handled")
	t.eq(count(world, "after run outer"), 1, "nested objects: outer handled")
end

-- The before step's value reaches the after step.
do
	local world = make_world()
	local Base = define_base(world)

	world.hooks.scan(world.registry)

	local object = Base:new("object")

	object.state = "running"
	object:stop()

	t.eq(table.concat(world.log, " | "), "base stop object | after stop object was running", "before value is passed on")
end

-- While the feature is not active the hooks are transparent.
do
	local world = make_world()
	local Base = define_base(world)

	world.hooks.scan(world.registry)
	world.active = false

	local r1, r2, r3 = Base:new("object"):run("x", "y")

	t.eq(table.concat(world.log, " | "), "base run object", "inactive: only the original runs")
	t.check(r1 == "result" and r2 == nil and r3 == "y", "inactive: results pass through")
end

-- A feature that stops during the original call does not run its handler afterwards.
do
	local world = make_world()
	local Base = define_base(world)
	local original = Base.run

	Base.run = function (self, ...)
		world.active = false

		return original(self, ...)
	end

	world.hooks.scan(world.registry)
	Base:new("object"):run()

	t.eq(count(world, "after run"), 0, "stopped mid-call: no handler")
end

-- A failing handler is reported and does not disturb the game call.
do
	local world = make_world({
		events = {
			["Base.run"] = {
				after = function ()
					error("handler broke", 0)
				end,
			},
			["Base.stop"] = {
				before = function ()
					error("before broke", 0)
				end,
				after = function (_, token)
					error("token " .. tostring(token), 0)
				end,
			},
		},
	})
	local Base = define_base(world)

	world.hooks.scan(world.registry)

	local object = Base:new("object")
	local result = object:run()

	t.eq(result, "result", "failing handler: the original's result is returned")
	t.eq(world.errors[1], "Base.run: handler broke", "failing handler: reported with its key")

	object:stop()

	t.eq(world.errors[2], "Base.stop: before broke", "failing before step: reported")
	t.eq(world.errors[3], "Base.stop: token nil", "failing before step: the after step still runs, without a value")
end

-- An error in the game's own method passes through, and later calls are handled as usual.
do
	local world = make_world()
	local Base = define_base(world)
	local fail = true
	local original = Base.run

	Base.run = function (self, ...)
		if fail then
			error("game error", 0)
		end

		return original(self, ...)
	end

	world.hooks.scan(world.registry)

	local object = Base:new("object")
	local ok, err = pcall(object.run, object)

	t.check(not ok and err == "game error", "game error: raised to the caller unchanged", tostring(err))
	t.eq(count(world, "after run"), 0, "game error: no handler for the failed call")

	fail = false
	object:run()

	t.eq(count(world, "after run"), 1, "game error: the next call is handled")

	world.hooks.reset()
	object:run()

	t.eq(count(world, "after run"), 2, "reset: calls are handled afterwards")
end

-- A class defined after its parent was hooked holds the parent's wrapper. Before the next scan
-- its calls are handled through that wrapper; after it, through its own hook. Once either way.
do
	local world = make_world()

	define_base(world)
	world.hooks.scan(world.registry)

	local Late = world.class("Late", "Base")
	local late = Late:new("late")

	late:run()

	t.eq(count(world, "after run late"), 1, "late class, before rescan: handled once")

	local summary = world.hooks.scan(world.registry)

	t.eq(summary.visited, 2, "late class: rescan hooks its slots")

	late:run()

	t.eq(count(world, "after run late"), 2, "late class, after rescan: handled once per call")
	t.eq(#world.dmf.warnings, 0, "late class: no rehook warnings")

	world.hooks.scan(world.registry)

	t.eq(world.hooks.installed, 4, "a scan with nothing new installs nothing")
	t.eq(#world.dmf.warnings, 0, "repeated scans: no rehook warnings")
end

-- The cost of a hooked call: at most one small record per wrapper that runs. Hooked directly,
-- because DMF's wrapper (and the stand-in's) makes a table of its own per call. Not while
-- coverage is being measured: the line hook makes garbage too.
if not rawget(_G, "DTDS_COVERAGE_OUT") then
	local RECORD_BYTES = 200
	local world = make_world({
		hook = function (class_table, method, handler)
			local original = class_table[method]

			class_table[method] = function (...)
				return handler(original, ...)
			end
		end,
		events = {
			["Base.run"] = {
				after = function ()
				end,
			},
			["Base.stop"] = {
				after = function ()
				end,
			},
		},
	})

	-- A base method that makes no garbage of its own.
	define_base(world).run = function (_, a1)
		return a1
	end

	local Sub = world.class("Sub", "Base")

	Sub.run = function (self, ...)
		return Sub.super.run(self, ...)
	end

	world.hooks.scan(world.registry)

	local object, count = Sub:new("measured"), 20000

	jit.off()

	for _ = 1, 100 do
		object:run(1, 2)
	end

	collectgarbage("collect")
	collectgarbage("stop")

	local before = collectgarbage("count")

	for _ = 1, count do
		object:run(1, 2)
	end

	local bytes = (collectgarbage("count") - before) * 1024 / count

	collectgarbage("restart")
	jit.on()

	t.check(bytes > 0 and bytes <= 2 * RECORD_BYTES, "a call through two wrappers makes two small records and nothing else",
		string.format("%.0f bytes", bytes))
end

-- Every target needs an event and every event a target.
do
	t.raises(function ()
		make_world({ events = { ["Base.run"] = { after = function () end } } })
	end, "Base.stop", "a target without an event is refused")

	t.raises(function ()
		make_world({
			events = {
				["Base.run"] = { after = function () end },
				["Base.stop"] = { after = function () end },
				["Base.typo"] = { after = function () end },
			},
		})
	end, "Base.typo", "an event without a target is refused")
end

t.finish()
