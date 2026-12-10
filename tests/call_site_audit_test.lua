-- Tests for the call-site audit (tests/support/call_site_audit.lua), then the audit itself: the
-- game's PS5 trigger calls in a source mirror against the mod's handlers. Run it with the mirror
-- of a new game version to see what the version changed.
--
-- The mirror needs the call-site files (scripts/extension_systems/...), as a full checkout of the
-- decompiled source has them; without them the second part is skipped.
--
-- Run: luajit tests/call_site_audit_test.lua [<mirror_root>] [--verbose]

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("call_site_audit")
local MOD_DIR = t.root .. "/mod/darktide_dualsense/scripts/mods/darktide_dualsense/"
local audit = dofile(t.root .. "/tests/support/call_site_audit.lua")
local list_files = dofile(t.root .. "/tests/support/list_files.lua")

local function read(path)
	local file = assert(io.open(path, "rb"))
	local text = file:read("*a")

	file:close()

	return text
end

-- A small game and a small mod in the same shapes as the real ones --------------------------

local GUN = [[
local Gun = class("Gun", "Weapon")

Gun.update = function (self)
	self:_pull()

	if IS_PLAYSTATION then
		Managers.input.haptic_trigger_effects:trigger_vibration(1)
	end
end

Gun.fire = function (self)
	if IS_PLAYSTATION then
		Managers.input.haptic_trigger_effects:stop_vibration()
	end
end

Gun._pull = function (self)
	return
end

return Gun
]]

local RIFLE = [[
local Rifle = class("Rifle", "Gun")

Rifle.fire = function (self, ...)
	Rifle.super.fire(self, ...)
end

Rifle._pull = function (self)
	return
end

Rifle.settings = function (self)
	return self.input_settings.haptic_trigger_effects_enabled
end

return Rifle
]]

local INPUT = [[
local InputManager = class("InputManager")

InputManager.update = function (self, dt, t)
	if IS_PLAYSTATION then
		self.haptic_trigger_effects:update(dt, t)
	end
end
]]

local MOD = {
	targets = { { base = "Gun", methods = { "fire", "_pull" } } },
	events = {
		["Gun.fire"] = { after = function () end },
		["Gun._pull"] = { source = "Gun.update", after = function () end },
	},
	derived_source = [[
	Derived["Gun.fire"] = {
		after = function ()
			effects_call("stop_vibration")
		end,
	}

	Derived["Gun._pull"] = {
		source = "Gun.update",
		after = function ()
			effects_call("trigger_vibration", 1)
		end,
	}

	return Derived
]],
	owner_class = "InputManager",
	owner_calls = { "update" },
}

-- The game files with `old` replaced by `new` in one of them.
local function game(changes)
	local texts = { gun = GUN, rifle = RIFLE, input = INPUT }

	for _, change in ipairs(changes or {}) do
		local name, old, new = change[1], change[2], change[3]
		local first, last = texts[name]:find(old, 1, true)

		assert(first, "the test's change does not apply: " .. old)

		texts[name] = texts[name]:sub(1, first - 1) .. new .. texts[name]:sub(last + 1)
	end

	return {
		{ path = "scripts/gun.lua", text = texts.gun },
		{ path = "scripts/rifle.lua", text = "\239\187\191" .. texts.rifle:gsub("\n", "\r\n") },
		{ path = "scripts/input_manager.lua", text = texts.input },
	}
end

local function problems_of(changes, mod)
	return table.concat(audit(game(changes), mod or MOD).problems, "\n")
end

do
	local report = audit(game(), MOD)

	t.eq(table.concat(report.problems, "\n"), "", "agreeing game and mod: no problems")
	t.eq(table.concat(report.call_sites, ","), "Gun.fire,Gun.update", "agreeing: the call sites")
	t.eq(report.classes, 3, "agreeing: the classes, from a file with a byte order mark and CRLF too")
end

local CASES = {
	{
		"a new call site",
		{ { "rifle", "return Rifle", "Rifle.reload = function (self)\n\tif IS_PLAYSTATION then\n\t\tManagers.input.haptic_trigger_effects:unwield()\n\tend\nend\n\nreturn Rifle" } },
		"Rifle.reload calls unwield: a PS5 trigger call the mod does not stand in for",
	},
	{
		"a call through a local of another name",
		{ { "rifle", "return Rifle", "Rifle.reload = function (self)\n\tlocal effects = Managers.input.haptic_trigger_effects\n\n\teffects:unwield()\nend\n\nreturn Rifle" } },
		"Rifle.reload calls nothing: a PS5 trigger call the mod does not stand in for",
	},
	{
		"a call the game makes on PC too",
		{ { "gun", "\tif IS_PLAYSTATION then\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()\n\tend", "\tManagers.input.haptic_trigger_effects:stop_vibration()" } },
		"Gun.fire uses the trigger effects outside an IS_PLAYSTATION check: Managers.input.haptic_trigger_effects:stop_vibration()",
	},
	{
		"a call next to a gated one, outside its check",
		{ { "gun", "\t\tManagers.input.haptic_trigger_effects:stop_vibration()\n\tend", "\t\tManagers.input.haptic_trigger_effects:stop_vibration()\n\tend\n\n\tManagers.input.haptic_trigger_effects:stop_vibration()" } },
		"Gun.fire uses the trigger effects outside an IS_PLAYSTATION check",
	},
	{
		"a call in the else branch of the check",
		{ { "gun", "\t\tManagers.input.haptic_trigger_effects:stop_vibration()\n\tend", "\t\treturn\n\telse\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()\n\tend" } },
		"Gun.fire uses the trigger effects outside an IS_PLAYSTATION check",
	},
	{
		"a call under a negated check",
		{ { "gun", "\tif IS_PLAYSTATION then\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()", "\tif not IS_PLAYSTATION then\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()" } },
		"Gun.fire uses the trigger effects outside an IS_PLAYSTATION check",
	},
	{
		"a check that something else can pass",
		{ { "gun", "\tif IS_PLAYSTATION then\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()", "\tif IS_PLAYSTATION or self.forced then\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()" } },
		"Gun.fire uses the trigger effects outside an IS_PLAYSTATION check",
	},
	{
		"a call nested deeper under the check",
		{ { "gun", "\t\tManagers.input.haptic_trigger_effects:stop_vibration()\n\tend", "\t\tif self.local_unit then\n\t\t\tManagers.input.haptic_trigger_effects:stop_vibration()\n\t\tend\n\tend" } },
		"",
	},
	{
		"a call after an early return",
		{ { "gun", "\tif IS_PLAYSTATION then\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()\n\tend", "\tif not IS_PLAYSTATION then\n\t\treturn\n\tend\n\n\tlocal haptic_trigger_effects = Managers.input.haptic_trigger_effects\n\n\thaptic_trigger_effects:stop_vibration()" } },
		"",
	},
	{
		"a comparison in place of the check",
		{ { "gun", "\tif IS_PLAYSTATION then\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()", "\tif IS_PLAYSTATION == false then\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()" } },
		"Gun.fire uses the trigger effects outside an IS_PLAYSTATION check",
	},
	{
		"a use before the early return",
		{ { "gun", "\tif IS_PLAYSTATION then\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()\n\tend", "\tlocal haptic_trigger_effects = Managers.input.haptic_trigger_effects\n\n\tif not IS_PLAYSTATION then\n\t\treturn\n\tend\n\n\thaptic_trigger_effects:stop_vibration()" } },
		"Gun.fire uses the trigger effects outside an IS_PLAYSTATION check: local haptic_trigger_effects = Managers.input.haptic_trigger_effects",
	},
	{
		"a call under an elseif check",
		{ { "gun", "\tif IS_PLAYSTATION then\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()", "\tif self.broken then\n\t\treturn\n\telseif IS_PLAYSTATION then\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()" } },
		"",
	},
	{
		"a call site that calls more",
		{ { "gun", ":stop_vibration()", ":stop_vibration()\n\t\tManagers.input.haptic_trigger_effects:unwield()" } },
		"Gun.fire calls stop_vibration,unwield, the mod's handler Gun.fire calls stop_vibration",
	},
	{
		"a call site that is gone",
		{ { "gun", "\tif IS_PLAYSTATION then\n\t\tManagers.input.haptic_trigger_effects:stop_vibration()\n\tend", "\treturn" } },
		"Gun.fire (handler Gun.fire) no longer uses the trigger effects",
	},
	{
		"an override that does not call its parent's",
		{ { "rifle", "\tRifle.super.fire(self, ...)", "\treturn" } },
		"Rifle.fire overrides Gun.fire without calling it",
	},
	{
		"an override that calls its parent by name",
		{ { "rifle", "\tRifle.super.fire(self, ...)", "\tGun.fire(self, ...)" } },
		"",
	},
	{
		"another caller of the hooked method",
		{ { "rifle", "return Rifle", "Rifle.special = function (self)\n\tself:_pull()\nend\n\nreturn Rifle" } },
		"Rifle.special calls _pull: the mod would make the PS5 call of Gun.update there too",
	},
	{
		"the call the handler follows is gone",
		{ { "gun", "\tself:_pull()\n", "" } },
		"Gun.update no longer calls _pull",
	},
	{
		"a new call on the owner's instance",
		{ { "input", ":update(dt, t)", ":update(dt, t)\n\t\tself.haptic_trigger_effects:set_new_strength(1)" } },
		"InputManager.update calls haptic_trigger_effects:set_new_strength, which the mod never calls on its own instance",
	},
	{
		"a renamed class",
		{ { "gun", 'class("Gun", "Weapon")', 'class("Firearm", "Weapon")' } },
		"class Gun is not in the game files",
	},
}

for _, case in ipairs(CASES) do
	local text = problems_of(case[2])

	if case[3] == "" then
		t.eq(text, "", case[1] .. ": no problem")
	else
		t.check(text:find(case[3], 1, true) ~= nil, case[1] .. ": found", text)
	end
end

do
	local mod = {}

	for key, value in pairs(MOD) do
		mod[key] = value
	end

	mod.events = { ["Gun.fire"] = MOD.events["Gun.fire"], ["Gun.reload"] = { after = function () end } }

	local text = problems_of(nil, mod)

	t.check(text:find("handler Gun.reload has no hook target", 1, true) ~= nil, "a handler without a target: found", text)
	t.check(text:find("hook target Gun._pull has no handler", 1, true) ~= nil, "a target without a handler: found", text)
end

-- The game in the mirror against the mod -------------------------------------------------------

local CALL_SITE_FILE = "/scripts/extension_systems/weapon/actions/action_shoot.lua"

if not (t.mirror and io.open(t.mirror .. CALL_SITE_FILE, "r")) then
	t.skip("no mirror with the call-site files (" .. CALL_SITE_FILE .. ")")
	t.finish()
end

local files = {}

for _, path in ipairs(list_files(t.mirror .. "/scripts", "%.lua$")) do
	files[#files + 1] = { path = path, text = read(path) }
end

local Options = dofile(MOD_DIR .. "core/options.lua")
local owner_calls = { "update", "set_haptic_trigger_effects_enabled" }

for _, setting in ipairs(Options.STRENGTH_SETTINGS) do
	owner_calls[#owner_calls + 1] = setting.setter
end

local events = dofile(MOD_DIR .. "core/derived.lua")({ effects_call = function () end })
local report = audit(files, {
	targets = dofile(t.root .. "/shared/class_scan.lua").TARGETS,
	events = events,
	derived_source = read(MOD_DIR .. "core/derived.lua"),
	owner_class = "InputManager",
	owner_calls = owner_calls,
})
local handlers = 0

for _ in pairs(events) do
	handlers = handlers + 1
end

if t.verbose then
	print(string.format("files=%d classes=%d call sites: %s", #files, report.classes, table.concat(report.call_sites, ", ")))
end

t.eq(table.concat(report.problems, "\n"), "", "mirror: the game's PS5 trigger calls and the mod's handlers agree")
t.eq(#report.call_sites, handlers, "mirror: one call site per handler")

t.finish()
