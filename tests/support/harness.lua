-- Minimal test harness shared by the test files. Each test file is a standalone LuaJIT script:
--
--   local t = dofile(root .. "/tests/support/harness.lua")("name")
--   t.check(condition, "what")
--   t.eq(got, want, "what")
--   t.finish()          -- prints the totals and exits with 0 or 1
--   t.root, t.mirror    -- the repository, and the source mirror named on the command line
--   t.verbose, t.has_flag("--flag")
--
-- Failures are printed as they happen; passes are printed only with --verbose.

local function repo_root()
	local script = arg and arg[0] or ""

	return (script:gsub("\\", "/"):match("^(.*)/tests/[^/]+$")) or "."
end

local function has_flag(flag)
	for _, value in ipairs(arg or {}) do
		if value == flag then
			return true
		end
	end

	return false
end

-- The first argument that is not a --flag, or the DTDS_MIRROR environment variable: the root of a
-- Darktide source mirror. Tests that run real game files skip when there is none.
local function mirror_root()
	for _, value in ipairs(arg or {}) do
		if value:sub(1, 2) ~= "--" then
			return value
		end
	end

	return os.getenv("DTDS_MIRROR")
end

local function show(value)
	if type(value) == "string" then
		return string.format("%q", value)
	end

	return tostring(value)
end

return function (name)
	local verbose = has_flag("--verbose")
	local passed, failed, skipped = 0, 0, 0
	local t = {
		root = repo_root(),
		mirror = mirror_root(),
		verbose = verbose,
		has_flag = has_flag,
	}

	t.check = function (condition, what, detail)
		if condition then
			passed = passed + 1

			if verbose then
				print("ok   " .. what)
			end
		else
			failed = failed + 1

			print("FAIL " .. what .. (detail and (": " .. tostring(detail)) or ""))
		end

		return condition
	end

	t.eq = function (got, want, what)
		return t.check(got == want, what, string.format("got %s, want %s", show(got), show(want)))
	end

	-- True when fn raises an error whose text contains `fragment` (plain match), if one is given.
	t.raises = function (fn, fragment, what)
		local ok, err = pcall(fn)
		local matches = not ok and (fragment == nil or tostring(err):find(fragment, 1, true) ~= nil)

		return t.check(matches, what, ok and "no error" or tostring(err))
	end

	t.skip = function (what)
		skipped = skipped + 1

		print("skip " .. what)
	end

	t.finish = function ()
		print(string.format("%s: %d passed, %d failed%s", name, passed, failed,
			skipped > 0 and string.format(", %d skipped", skipped) or ""))
		os.exit(failed == 0 and 0 or 1)
	end

	return t
end
