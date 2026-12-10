-- Runs every test in tests/ and, with --coverage, reports line coverage of the source folders.
--
--   luajit tools/run_tests.lua [<mirror_root>] [--real-pad] [--dist] [--coverage] [--verbose]
--
-- <mirror_root>  a Darktide source mirror; tests that run real game files are skipped without
--                one (the DTDS_MIRROR environment variable works too)
-- --real-pad     also run the tests that drive the DualSense on this PC's USB. Never while the
--                game runs. The probe test buzzes the left grip briefly.
-- --dist         also load the mod from dist/mods, as built by tools/build.ps1 (run that first)
-- --coverage     measure line coverage, and hold mod/ and shared/ to the 80 % threshold. No pad
--                is needed: the HID layer also runs on a fake Win32 (tests/hid_test.lua)
-- --verbose      show each test's full output, and the lines coverage missed
--
-- Exit code 0 when every test passed (and, with --coverage, coverage met the threshold).

local jutil = require("jit.util")

local COVERAGE_THRESHOLD = 80
local SOURCE_FOLDERS = { "mod", "shared", "probe" }
-- The stage 0 probe is a throwaway diagnostics tool; it is listed but not held to the threshold.
local JUDGED_FOLDERS = { mod = true, shared = true }
local IS_WINDOWS = package.config:sub(1, 1) == "\\"

-- Tests that are not started as "luajit tests/<name>.lua [<mirror_root>]".
-- mirror: needs a source mirror. real_pad: drives the real pad. runs: one argument list per run.
local SPECIAL = {
	motion_curve_test = { runs = { { "{root}" } } },
	probe_smoke_test = { mirror = true, real_pad = true },
	mod_smoke_test = {
		mirror = true,
		runs = { { "{mirror}" }, { "{mirror}", "--dist", needs = "dist" }, { "{mirror}", "--real-pad", needs = "real_pad" } },
	},
}

local function slashes(path)
	return (path:gsub("\\", "/"))
end

local function current_directory()
	local pipe = assert(io.popen(IS_WINDOWS and "cd" or "pwd"))
	local directory = pipe:read("*l")

	pipe:close()

	return slashes(directory)
end

local working_directory = current_directory()

-- The path made absolute, with forward slashes and without "." and ".." parts.
local function absolute(path)
	local normal = slashes(path)

	if not (normal:find("^%a:/") or normal:sub(1, 1) == "/") then
		normal = working_directory .. "/" .. normal
	end

	local parts = {}

	for part in normal:gmatch("[^/]+") do
		if part == ".." then
			parts[#parts] = nil
		elseif part ~= "." then
			parts[#parts + 1] = part
		end
	end

	return (normal:sub(1, 1) == "/" and "/" or "") .. table.concat(parts, "/")
end

local root = assert(absolute(arg[0]):match("^(.*)/tools/[^/]+$"), "run_tests.lua must be in the repository's tools folder")
local luajit = arg[-1]
local options = { mirror = os.getenv("DTDS_MIRROR") }

for _, value in ipairs(arg) do
	if value:sub(1, 2) == "--" then
		options[value:sub(3):gsub("-", "_")] = true
	else
		options.mirror = value
	end
end

local list_files = dofile(root .. "/tests/support/list_files.lua")

local function read_file(path)
	local file = io.open(path, "r")

	if not file then
		return nil
	end

	local text = file:read("*a")

	file:close()

	return text
end

local function quote(text)
	return '"' .. text .. '"'
end

-- Unique per runner process: the time, and the address of a fresh table (two runs can start in
-- the same second).
local scratch = string.format("%s/dtds_tests_%d_%s", slashes(os.getenv("TEMP") or os.getenv("TMPDIR") or "/tmp"), os.time(),
	tostring({}):match("(%x+)$"))
local run_number = 0

-- Runs one test process. Returns its exit code, its output, and the coverage file if one was made.
local function run(test_path, args)
	run_number = run_number + 1

	local out_path = string.format("%s_%d.out", scratch, run_number)
	local coverage_path = options.coverage and string.format("%s_%d.cov", scratch, run_number) or nil
	local parts = { quote(luajit) }

	if coverage_path then
		parts[#parts + 1] = string.format('-e "DTDS_COVERAGE_OUT=[[%s]] dofile([[%s/tests/support/coverage_hook.lua]])"',
			coverage_path, root)
	end

	parts[#parts + 1] = quote(test_path)

	for _, value in ipairs(args) do
		parts[#parts + 1] = quote(value)
	end

	local command = table.concat(parts, " ") .. " > " .. quote(out_path) .. " 2>&1"
	-- cmd.exe drops the first and the last quote of a command that starts with one.
	local code = os.execute(IS_WINDOWS and quote(command) or command)
	local output = read_file(out_path) or ""

	os.remove(out_path)

	return code, output, coverage_path
end

-- Coverage -----------------------------------------------------------------------------------------

-- Lines of a file that hold code: every line some bytecode of the chunk or of a function inside
-- it belongs to. Nothing is run.
local function code_lines(path)
	local chunk, load_error = loadfile(path)

	if not chunk then
		error("cannot load " .. path .. ": " .. tostring(load_error))
	end

	local lines = {}

	local function walk(func)
		local info = jutil.funcinfo(func)

		for pc = 1, info.bytecodes - 1 do
			lines[jutil.funcinfo(func, pc).currentline] = true
		end

		local index = -1
		local constant = jutil.funck(func, index)

		while constant ~= nil do
			if type(constant) == "proto" then
				walk(constant)
			end

			index = index - 1
			constant = jutil.funck(func, index)
		end
	end

	walk(chunk)

	return lines
end

local hit_lines = {} -- [path relative to the repository, lower case] = { [line] = true }

-- The path relative to the repository, in lower case (Windows tools differ in the case they
-- report), or nil for a file outside it.
local function relative(path)
	local normal = absolute(path)
	local prefix = root .. "/"

	if normal:sub(1, #prefix):lower() ~= prefix:lower() then
		return nil
	end

	return normal:sub(#prefix + 1):lower()
end

local function merge_coverage(coverage_path)
	local text = read_file(coverage_path)

	os.remove(coverage_path)

	if not text then
		return false
	end

	for source, list in text:gmatch("([^\t\n]+)\t([^\n]*)\n") do
		-- Chunks loaded from files are named "@<path>"; anything else is not a source file.
		local key = source:sub(1, 1) == "@" and relative(source:sub(2)) or nil

		if key then
			hit_lines[key] = hit_lines[key] or {}

			for line in list:gmatch("%d+") do
				hit_lines[key][tonumber(line)] = true
			end
		end
	end

	return true
end

local function ranges(lines)
	local parts, first, last = {}, nil, nil

	local function close()
		if first then
			parts[#parts + 1] = first == last and tostring(first) or (first .. "-" .. last)
		end
	end

	for _, line in ipairs(lines) do
		if last and line == last + 1 then
			last = line
		else
			close()

			first, last = line, line
		end
	end

	close()

	return table.concat(parts, ",")
end

-- Prints the table and returns the judged percentage.
local function report_coverage()
	local totals = {}

	print("")
	print(string.format("%-78s %6s %6s %7s", "coverage", "lines", "hit", "%"))

	for _, folder in ipairs(SOURCE_FOLDERS) do
		totals[folder] = { lines = 0, hit = 0 }

		for _, path in ipairs(list_files(root .. "/" .. folder, "%.lua$")) do
			local hits = hit_lines[relative(path)] or {}
			local count, hit, missed = 0, 0, {}

			for line in pairs(code_lines(path)) do
				count = count + 1

				if hits[line] then
					hit = hit + 1
				else
					missed[#missed + 1] = line
				end
			end

			totals[folder].lines = totals[folder].lines + count
			totals[folder].hit = totals[folder].hit + hit

			print(string.format("%-78s %6d %6d %6.1f%%", path:sub(#root + 2), count, hit, count > 0 and hit * 100 / count or 100))

			if options.verbose and #missed > 0 then
				table.sort(missed)
				print("    missed: " .. ranges(missed))
			end
		end
	end

	local lines, hit = 0, 0

	for _, folder in ipairs(SOURCE_FOLDERS) do
		local total = totals[folder]

		print(string.format("%-78s %6d %6d %6.1f%%", folder .. "/ total", total.lines, total.hit,
			total.lines > 0 and total.hit * 100 / total.lines or 100))

		if JUDGED_FOLDERS[folder] then
			lines, hit = lines + total.lines, hit + total.hit
		end
	end

	local percent = lines > 0 and hit * 100 / lines or 100

	print(string.format("%-78s %6d %6d %6.1f%%", "mod/ + shared/ (held to " .. COVERAGE_THRESHOLD .. " %)", lines, hit, percent))

	return percent
end

-- Tests --------------------------------------------------------------------------------------------

local available = {
	dist = options.dist,
	real_pad = options.real_pad,
}
local failed, ran, skipped = {}, 0, {}

local function expand(values)
	local args = {}

	for _, value in ipairs(values) do
		args[#args + 1] = value == "{root}" and root or value == "{mirror}" and options.mirror or value
	end

	return args
end

local function label(name, args)
	local flags = {}

	for _, value in ipairs(args) do
		if value:sub(1, 2) == "--" then
			flags[#flags + 1] = value
		end
	end

	return name .. (#flags > 0 and (" " .. table.concat(flags, " ")) or "")
end

for _, test_path in ipairs(list_files(root .. "/tests", "/tests/[%w_]+_test%.lua$")) do
	local name = test_path:match("([%w_]+)%.lua$")
	local special = SPECIAL[name] or {}

	for _, values in ipairs(special.runs or { { options.mirror } }) do
		local title = label(name, values)

		if special.mirror and not options.mirror then
			skipped[#skipped + 1] = title .. " (needs a source mirror)"
		elseif (values.needs and not available[values.needs]) or (special.real_pad and not options.real_pad) then
			skipped[#skipped + 1] = title .. " (needs --" .. (values.needs or "real_pad"):gsub("_", "-") .. ")"
		else
			local code, output, coverage_path = run(test_path, expand(values))
			local summary = output:match("([^\n]*)\n*$") or ""

			ran = ran + 1

			if coverage_path and not merge_coverage(coverage_path) then
				code, summary = 1, summary .. " [no coverage data: the test did not exit normally]"
			end

			if code ~= 0 then
				failed[#failed + 1] = title
			end

			print(string.format("%s %-34s %s", code == 0 and "ok  " or "FAIL", title, summary))

			if options.verbose or code ~= 0 then
				for line in output:gmatch("[^\n]+") do
					if options.verbose or line:find("^FAIL") or line:find("rror") then
						print("     " .. line)
					end
				end
			end
		end
	end
end

for _, title in ipairs(skipped) do
	print("skip " .. title)
end

local coverage_ok = true

if options.coverage then
	coverage_ok = report_coverage() >= COVERAGE_THRESHOLD
end

print("")
print(string.format("%d test runs, %d failed, %d skipped%s", ran, #failed, #skipped,
	coverage_ok and "" or string.format("; coverage is under %d %%", COVERAGE_THRESHOLD)))
os.exit((#failed == 0 and coverage_ok) and 0 or 1)
