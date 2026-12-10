-- Tests for the scan that finds the classes carrying the game's PS5 trigger call sites
-- (shared/class_scan.lua).
-- Run: luajit tests/class_scan_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("class_scan")
local ClassScan = dofile(t.root .. "/shared/class_scan.lua")
local make_classes = dofile(t.root .. "/tests/support/fake_class.lua")

local function noop()
end

local TARGETS = {
	{ base = "Weapon", methods = { "start", "finish" } },
	{ base = "Shoot", methods = { "fire" } },
	{ base = "Missing", methods = { "anything" } },
}

-- Weapon <- Shoot <- Beam, Weapon <- Sweep, and an unrelated class.
local function make_family()
	local registry, class = make_classes()
	local Weapon = class("Weapon")

	Weapon.start = noop
	Weapon.finish = noop

	local Shoot = class("Shoot", "Weapon")

	Shoot.fire = noop
	Shoot.finish = function ()
	end

	class("Beam", "Shoot")
	class("Sweep", "Weapon")

	local Other = class("Other")

	Other.start = noop
	Other.fire = noop
	registry.not_a_class = 5

	return registry, class
end

local function collect(scan, registry)
	local seen = {}
	local summary = scan.scan(registry, function (class_name, class_table, method, target)
		local key = class_name .. "." .. method

		seen[key] = (seen[key] or 0) + 1
		seen[#seen + 1] = key

		t.check(class_table == registry[class_name], "visit passes the class table: " .. key)
		t.check(type(target) == "table" and type(target.base) == "string", "visit passes the target: " .. key)
	end)

	return seen, summary
end

-- Every own function of every descendant is visited once.
do
	local registry = make_family()
	local scan = ClassScan.new(TARGETS)
	local seen, summary = collect(scan, registry)

	for _, key in ipairs({
		"Weapon.start", "Weapon.finish",
		"Shoot.start", "Shoot.finish", "Shoot.fire",
		"Beam.start", "Beam.finish", "Beam.fire",
		"Sweep.start", "Sweep.finish",
	}) do
		t.eq(seen[key], 1, "first scan visits " .. key)
	end

	t.eq(#seen, 10, "first scan: nothing else is visited")
	t.eq(summary.visited, 10, "first scan: summary counts the visits")
	t.check(seen["Other.start"] == nil and seen["Other.fire"] == nil, "an unrelated class is left alone")
	t.eq(#summary.missing_bases, 1, "a missing base class is reported")
	t.eq(summary.missing_bases[1], "Missing", "the missing base is named")
	t.eq(#summary.new_classes, 0, "first scan lists no new classes")
	t.eq(scan.scans, 1, "scan counter")
end

-- A second scan visits only what appeared since.
do
	local registry, class = make_family()
	local scan = ClassScan.new(TARGETS)

	collect(scan, registry)

	local again, summary = collect(scan, registry)

	t.eq(#again, 0, "second scan: nothing to visit")
	t.eq(summary.visited, 0, "second scan: summary says so")

	local Plasma = class("Plasma", "Shoot")

	Plasma.extra = noop

	local Missing = class("Missing")

	Missing.anything = noop

	local third, third_summary = collect(scan, registry)

	t.eq(third["Plasma.start"], 1, "new class: inherited copy visited")
	t.eq(third["Plasma.fire"], 1, "new class: second target visited")
	t.eq(third["Missing.anything"], 1, "a base that appears later is picked up")
	t.eq(#third, 4, "new class: only the new slots are visited")
	t.eq(#third_summary.missing_bases, 0, "no base is missing any more")

	table.sort(third_summary.new_classes)

	t.eq(table.concat(third_summary.new_classes, ","), "Missing,Plasma", "new classes are listed")
end

-- A slot that holds no function is skipped and picked up once it has one.
do
	local registry, class = make_classes()
	local Weapon = class("Weapon")

	Weapon.start = noop

	local scan = ClassScan.new(TARGETS)
	local seen = collect(scan, registry)

	t.eq(seen["Weapon.start"], 1, "partial class: existing method visited")
	t.check(seen["Weapon.finish"] == nil, "partial class: missing method skipped")

	Weapon.finish = noop
	seen = collect(scan, registry)

	t.eq(seen["Weapon.finish"], 1, "partial class: method defined later is visited")
	t.eq(#seen, 1, "partial class: nothing is visited twice")
end

-- Descendant names per base, for reports.
do
	local registry = make_family()
	local scan = ClassScan.new(TARGETS)

	collect(scan, registry)

	local names = scan.descendants("Shoot")

	table.sort(names)

	t.eq(table.concat(names, ","), "Beam,Shoot", "descendants of Shoot")
	t.eq(#scan.descendants("Weapon"), 4, "descendants of Weapon")
	t.eq(#scan.descendants("Missing"), 0, "descendants of a missing base")
end

-- A class whose super chain loops does not hang the scan.
do
	local registry, class = make_family()
	local Loop = class("Loop")

	Loop.super = Loop

	local scan = ClassScan.new(TARGETS)
	local seen = collect(scan, registry)

	t.eq(#seen, 10, "a looping super chain is survived")
end

-- The real target list: the six classes that carry the game's PS5 trigger call sites.
do
	local keys = ClassScan.keys(ClassScan.TARGETS)

	t.eq(#keys, 10, "ten call-site methods")

	local expected = {
		"ActionWeaponBase._set_haptic_trigger_template",
		"ActionShoot._shoot",
		"ActionShoot._set_fire_state",
		"ActionShoot.server_correction_occurred",
		"ActionShoot.finish",
		"ActionUnwield.start",
		"ChainWeaponEffects._update_intensity",
		"AmmoCountEffects.update",
		"PlayerCharacterStateBase.on_enter",
		"PlayerCharacterStateBase.on_exit",
	}
	local have = {}

	for _, key in ipairs(keys) do
		have[key] = true
	end

	for _, key in ipairs(expected) do
		t.check(have[key], "target " .. key)
	end

	t.eq(ClassScan.key("A", "b"), "A.b", "key format")
end

t.finish()
