-- Finds the classes that carry the game's PS5 trigger call sites.
--
-- The game's class() copies the parent's functions into each subclass when the subclass is
-- defined, so a hook on the base class alone misses every subclass that already exists. This
-- scan walks the class registry and hands over every function a target class or one of its
-- descendants holds in a target method slot, once. Classes are defined as the game loads its
-- parts (the weapon classes appear during the first mission load), so the scan is repeated and
-- only reports what is new.
--
-- TARGETS is the single list of those call sites: the six classes whose methods are gated by
-- IS_PLAYSTATION in the game's Lua (game 1.14.1).

local MAX_SUPER_DEPTH = 64

local TARGETS = {
	{ base = "ActionWeaponBase", methods = { "_set_haptic_trigger_template" } },
	{ base = "ActionShoot", methods = { "_shoot", "_set_fire_state", "server_correction_occurred", "finish" } },
	{ base = "ActionUnwield", methods = { "start" } },
	{ base = "ChainWeaponEffects", methods = { "_update_intensity" } },
	{ base = "AmmoCountEffects", methods = { "update" } },
	{ base = "PlayerCharacterStateBase", methods = { "on_enter", "on_exit" } },
}

local ClassScan = {
	TARGETS = TARGETS,
}

ClassScan.key = function (base, method)
	return base .. "." .. method
end

-- "Base.method" for every method of every target.
ClassScan.keys = function (targets)
	local keys = {}

	for _, target in ipairs(targets) do
		for _, method in ipairs(target.methods) do
			keys[#keys + 1] = ClassScan.key(target.base, method)
		end
	end

	return keys
end

-- targets defaults to TARGETS.
ClassScan.new = function (targets)
	targets = targets or TARGETS

	local Scan = {
		scans = 0,
	}

	local done = {} -- [class_table] = { [method] = true }
	local first_scan = {} -- [class_name] = scan number
	local descendants = {} -- [base name] = { [class_name] = true }

	local function visit_slots(class_name, class_table, target, visit, summary)
		local class_done = done[class_table]

		if not class_done then
			class_done = {}
			done[class_table] = class_done
		end

		for _, method in ipairs(target.methods) do
			if not class_done[method] and type(rawget(class_table, method)) == "function" then
				class_done[method] = true
				summary.visited = summary.visited + 1

				visit(class_name, class_table, method, target)
			end
		end
	end

	local function note_class(class_name, target, summary)
		descendants[target.base][class_name] = true

		if not first_scan[class_name] then
			first_scan[class_name] = Scan.scans

			if Scan.scans > 1 then
				summary.new_classes[#summary.new_classes + 1] = class_name
			end
		end
	end

	-- Calls visit(class_name, class_table, method, target) for every function that a target
	-- class or a descendant holds in a target method slot and that no earlier scan handed over.
	-- Returns { visited = n, missing_bases = { names }, new_classes = { names } }.
	Scan.scan = function (classes, visit)
		Scan.scans = Scan.scans + 1

		local summary = { visited = 0, missing_bases = {}, new_classes = {} }
		local target_of_base = {}

		for _, target in ipairs(targets) do
			local base = classes[target.base]

			if type(base) == "table" then
				target_of_base[base] = target
				descendants[target.base] = descendants[target.base] or {}
			else
				summary.missing_bases[#summary.missing_bases + 1] = target.base
			end
		end

		if next(target_of_base) == nil then
			return summary
		end

		for class_name, class_table in pairs(classes) do
			-- One walk up the super chain finds every target the class belongs to.
			local ancestor = class_table

			for _ = 1, MAX_SUPER_DEPTH do
				if type(ancestor) ~= "table" then
					break
				end

				local target = target_of_base[ancestor]

				if target then
					note_class(class_name, target, summary)
					visit_slots(class_name, class_table, target, visit, summary)
				end

				ancestor = rawget(ancestor, "super")
			end
		end

		return summary
	end

	-- Names of the classes seen so far that descend from the base (the base included).
	Scan.descendants = function (base_name)
		local names = {}

		for class_name in pairs(descendants[base_name] or {}) do
			names[#names + 1] = class_name
		end

		return names
	end

	return Scan
end

return ClassScan
