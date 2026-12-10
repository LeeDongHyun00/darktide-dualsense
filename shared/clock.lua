-- Wall-clock milliseconds from QueryPerformanceCounter. os.clock measures CPU time and cannot
-- time waits. Returns a factory that takes the LuaJIT ffi module and returns now_ms().

local CDEF = [[
typedef struct { int64_t QuadPart; } DTDS_LARGE_INTEGER;
int DTDS_QueryPerformanceCounter(DTDS_LARGE_INTEGER *value) __asm__("QueryPerformanceCounter");
int DTDS_QueryPerformanceFrequency(DTDS_LARGE_INTEGER *value) __asm__("QueryPerformanceFrequency");
]]

local MS_PER_SECOND = 1000

return function (ffi)
	if not pcall(ffi.typeof, "DTDS_LARGE_INTEGER") then
		ffi.cdef(CDEF)
	end

	local C = ffi.C
	local value = ffi.new("DTDS_LARGE_INTEGER")

	C.DTDS_QueryPerformanceFrequency(value)

	local ticks_per_ms = tonumber(value.QuadPart) / MS_PER_SECOND

	return function ()
		C.DTDS_QueryPerformanceCounter(value)

		return tonumber(value.QuadPart) / ticks_per_ms
	end
end
