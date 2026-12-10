-- Records which lines run during one test, for tools/run_tests.lua --coverage. The runner starts
-- the test as
--   luajit -e "DTDS_COVERAGE_OUT=[[file]] dofile([[.../coverage_hook.lua]])" tests/x_test.lua ...
-- and reads the file afterwards: one line per chunk, "<chunk name>\t<line>,<line>,...".
-- Tests can tell they are being measured by the DTDS_COVERAGE_OUT global (timing checks skip).

local out_path = rawget(_G, "DTDS_COVERAGE_OUT")
local hits = {} -- [chunk name] = { [line] = true }
local getinfo = debug.getinfo

-- Compiled traces do not call line hooks.
require("jit").off()

debug.sethook(function (_, line)
	local source = getinfo(2, "S").source
	local lines = hits[source]

	if not lines then
		lines = {}
		hits[source] = lines
	end

	lines[line] = true
end, "l")

local written = false

local function write()
	if written then
		return
	end

	written = true

	debug.sethook()

	local file = assert(io.open(out_path, "w"))

	for source, lines in pairs(hits) do
		local list = {}

		for line in pairs(lines) do
			list[#list + 1] = line
		end

		table.sort(list)
		file:write(source, "\t", table.concat(list, ","), "\n")
	end

	file:close()
end

-- Tests end with os.exit, which skips finalizers; the proxy covers a test that just returns.
local real_exit = os.exit

os.exit = function (...)
	write()
	real_exit(...)
end

DTDS_COVERAGE_KEEPALIVE = newproxy(true)
getmetatable(DTDS_COVERAGE_KEEPALIVE).__gc = write
