-- G0-14 probe: counts how often each haptic call site runs. The classes that carry one are
-- found by the scan the darktide_dualsense mod uses (shared/class_scan.lua); every function it
-- hands over is wrapped with a counting hook.
--
-- A class defined after its parent was wrapped copies the parent's hook wrapper. Wrapping that
-- copy again would count each call twice, so such methods are recorded as inherited and their
-- calls are counted under the parent's key.
--
-- deps: class_scan (shared/class_scan.lua), classes() -> CLASSES table,
--       hook_safe(class_table, method, handler)

return function (deps)
	local ClassScan = deps.class_scan
	local TARGETS = ClassScan.TARGETS
	local scan = ClassScan.new(TARGETS)

	local Coverage = {
		scans = 0,
		TARGETS = TARGETS,
	}

	local counts = {} -- [key] = calls
	local hook_owner = {} -- [function installed by hook_safe] = key
	local inherited = {} -- [key] = key of the wrapped parent method that counts its calls

	-- Returns "wrapped" or "inherited".
	local function wrap(class_name, class_table, method)
		local current = rawget(class_table, method)
		local key = ClassScan.key(class_name, method)
		local owner = hook_owner[current]

		if owner then
			inherited[key] = owner

			return "inherited"
		end

		counts[key] = 0

		deps.hook_safe(class_table, method, function ()
			counts[key] = counts[key] + 1
		end)

		local installed = rawget(class_table, method)

		if installed ~= current then
			hook_owner[installed] = key
		end

		return "wrapped"
	end

	-- Wraps methods of classes seen for the first time. Returns a summary of this scan:
	-- { wrapped = n, inherited = { "Class.method -> Parent.method" }, missing_bases, new_classes }.
	Coverage.scan = function ()
		local wrapped, inherited_now = 0, {}

		local summary = scan.scan(deps.classes() or {}, function (class_name, class_table, method)
			if wrap(class_name, class_table, method) == "wrapped" then
				wrapped = wrapped + 1
			else
				local key = ClassScan.key(class_name, method)

				inherited_now[#inherited_now + 1] = key .. " -> " .. inherited[key]
			end
		end)

		Coverage.scans = scan.scans
		summary.wrapped, summary.inherited = wrapped, inherited_now

		return summary
	end

	-- One line per target base.
	Coverage.report = function ()
		local lines = {}

		for _, target in ipairs(TARGETS) do
			local names = scan.descendants(target.base)
			local wrapped_count, inherited_count, calls, zero = 0, 0, 0, 0

			for _, class_name in ipairs(names) do
				for _, method in ipairs(target.methods) do
					local key = ClassScan.key(class_name, method)
					local count = counts[key]

					if count then
						wrapped_count = wrapped_count + 1
						calls = calls + count
						zero = zero + (count == 0 and 1 or 0)
					elseif inherited[key] then
						inherited_count = inherited_count + 1
					end
				end
			end

			lines[#lines + 1] = string.format("%s descendants=%d wrapped=%d inherited=%d calls=%d zero=%d",
				target.base, #names, wrapped_count, inherited_count, calls, zero)
		end

		return lines
	end

	-- Per-method counts, highest first, for the log.
	Coverage.counts = function ()
		local rows = {}

		for key, count in pairs(counts) do
			rows[#rows + 1] = { key = key, count = count }
		end

		table.sort(rows, function (a, b)
			if a.count ~= b.count then
				return a.count > b.count
			end

			return a.key < b.key
		end)

		return rows
	end

	return Coverage
end
