-- A stand-in for the game's class() (scripts/foundation/utilities/class.lua), with the behavior
-- the hook code depends on: a registry table, `super` pointing at the parent, and the parent's
-- functions copied into the child at the moment the child is defined. A later change to the
-- parent's slot therefore does not reach a child that already exists.
--
-- Left out, because the hook code does not depend on it: delete() and the metatable that makes a
-- deleted object raise on access, the __interfaces table, and new() also returning what init()
-- returns. The game's own class() runs in tests/mod_smoke_test.lua, so a difference that
-- matters shows there.
--
-- Returns a factory: registry, class = make()

local SPECIAL = {
	__class_name = true,
	__index = true,
	new = true,
	super = true,
}

return function ()
	local registry = {}

	local function class(class_name, super_name)
		local class_table = registry[class_name]
		local super = super_name and registry[super_name] or nil

		if not class_table then
			class_table = { super = super, __class_name = class_name }
			class_table.__index = class_table

			class_table.new = function (_, ...)
				local object = setmetatable({}, class_table)

				if object.init then
					object:init(...)
				end

				return object
			end

			registry[class_name] = class_table
		end

		if super then
			for key, value in pairs(super) do
				if not SPECIAL[key] then
					class_table[key] = value
				end
			end
		end

		return class_table
	end

	return registry, class
end
