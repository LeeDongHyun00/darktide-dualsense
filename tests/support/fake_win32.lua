-- A stand-in for the Win32 calls of shared/hid.lua, behind the real LuaJIT FFI: types, buffers
-- and casts are real, the DLL functions are Lua. The HID module runs on it without a pad, with
-- every failure a test asks for.
--
-- Returns a factory: win, ffi = make(real_ffi). Pass that ffi to shared/hid.lua.
--
-- Test controls:
--   win.devices              { path, ... }, SetupAPI's list; win.cfgmgr_devices, cfgmgr32's
--                            (default: the same list)
--   win.fail[name] = code    makes that function fail with that error (name without "DTDS_")
--   win.skip_detail[i]       the detail call for the i-th SetupAPI entry fails
--   win.no_cfgmgr            cfgmgr32 cannot be loaded
--   win.cfgmgr_grow          how many list calls answer "buffer too small"
--   win.caps                 what HidP_GetCaps fills in; win.caps_status, what it returns
--   win.write_mode, win.read_mode   "done" | "pending" | "failed" (win.error is the code)
--   win.complete(kind, ok, code)    ends every pending "write" or "read"
--   win.complete_after       pending I/O ends by itself at that many result checks (nil: never)
--   win.cancel_mode          "abort" (pending I/O ends with 995) | "stuck" (it never ends)
--   win.input                { [offset] = byte } of the input report reads return
--   win.modules              { [module name] = true } for GetModuleHandleW
-- Records: win.writes ({ bytes }), win.reads, win.closed, win.flushes, win.input_buffers,
-- win.opened ({ path, overlapped }), win.cancels.

local ERROR_IO_INCOMPLETE = 996
local ERROR_IO_PENDING = 997
local ERROR_OPERATION_ABORTED = 995
local ERROR_NO_MORE_ITEMS = 259
local ERROR_INSUFFICIENT_BUFFER = 122
local ERROR_INVALID_USER_BUFFER = 1784
local ERROR_FILE_NOT_FOUND = 2
local HIDP_STATUS_SUCCESS = 0x00110000
local CR_SUCCESS, CR_BUFFER_SMALL = 0, 0x1A
local DETAIL_HEADER_SIZE, DETAIL_PATH_OFFSET = 8, 4
local FILE_FLAG_OVERLAPPED = 0x40000000

return function (real_ffi)
	local ffi = real_ffi
	local win = {
		devices = {},
		fail = {},
		skip_detail = {},
		cfgmgr_grow = 0,
		caps = { input = 64, output = 48, feature = 64, usage_page = 0x01, usage = 0x05 },
		caps_status = HIDP_STATUS_SUCCESS,
		write_mode = "done",
		read_mode = "done",
		error = 31,
		cancel_mode = "abort",
		input = {},
		modules = {},
		last_error = 0,
		writes = {},
		reads = 0,
		closed = 0,
		flushes = 0,
		cancels = 0,
		opened = {},
	}
	local INVALID = ffi.cast("void *", -1)
	local handles, next_handle = {}, 0x100
	local pending = {} -- [overlapped cdata] = { kind, handle, buffer, length, state, error }

	local function failed(name)
		local code = win.fail[name]

		if code then
			win.last_error = code
		end

		return code ~= nil
	end

	local function from_wide(pointer)
		local chars, i = {}, 0

		while pointer[i] ~= 0 do
			chars[#chars + 1] = string.char(pointer[i])
			i = i + 1
		end

		return table.concat(chars)
	end

	local function to_wide(text, pointer)
		for i = 1, #text do
			pointer[i - 1] = text:byte(i)
		end

		pointer[#text] = 0
	end

	local hid = {
		DTDS_HidD_GetHidGuid = function ()
		end,
		DTDS_HidD_GetPreparsedData = function (_, preparsed)
			if failed("HidD_GetPreparsedData") then
				return 0
			end

			preparsed[0] = ffi.cast("void *", 0x5000)

			return 1
		end,
		DTDS_HidP_GetCaps = function (_, caps)
			caps.InputReportByteLength = win.caps.input
			caps.OutputReportByteLength = win.caps.output
			caps.FeatureReportByteLength = win.caps.feature
			caps.UsagePage = win.caps.usage_page
			caps.Usage = win.caps.usage

			return win.caps_status
		end,
		DTDS_HidD_FreePreparsedData = function ()
			return 1
		end,
		-- Feature report 0x20: build date and time, hardware and firmware versions, update number.
		DTDS_HidD_GetFeature = function (_, buffer)
			if failed("HidD_GetFeature") then
				return 0
			end

			ffi.copy(buffer + 1, "Jun 10 2026")
			ffi.copy(buffer + 12, "12:34:56")
			buffer[24], buffer[25], buffer[26], buffer[27] = 0x15, 0x02, 0x01, 0x00
			buffer[28], buffer[29], buffer[30], buffer[31] = 0x40, 0x06, 0x00, 0x01
			buffer[44], buffer[45] = 0x30, 0x06

			return 1
		end,
		DTDS_HidD_SetNumInputBuffers = function (_, count)
			win.input_buffers = count

			return 1
		end,
		DTDS_HidD_FlushQueue = function ()
			win.flushes = win.flushes + 1

			return 1
		end,
	}

	local setupapi = {
		DTDS_SetupDiGetClassDevsW = function ()
			return failed("SetupDiGetClassDevsW") and INVALID or ffi.cast("void *", 0x7000)
		end,
		DTDS_SetupDiEnumDeviceInterfaces = function (_, _, _, index, data)
			if index >= #win.devices then
				win.last_error = ERROR_NO_MORE_ITEMS

				return 0
			end

			data.Reserved = index

			return 1
		end,
		DTDS_SetupDiGetDeviceInterfaceDetailW = function (_, data, detail, size, required)
			local index = tonumber(data.Reserved)
			local path = win.devices[index + 1]
			local needed = DETAIL_PATH_OFFSET + (#path + 1) * 2

			if detail == nil then
				required[0] = needed
				win.last_error = ERROR_INSUFFICIENT_BUFFER

				return 0
			elseif win.skip_detail[index + 1] or size < needed then
				win.last_error = ERROR_INSUFFICIENT_BUFFER

				return 0
			elseif ffi.cast("uint32_t *", detail)[0] ~= DETAIL_HEADER_SIZE then
				win.last_error = ERROR_INVALID_USER_BUFFER

				return 0
			end

			to_wide(path, ffi.cast("uint16_t *", ffi.cast("uint8_t *", detail) + DETAIL_PATH_OFFSET))

			return 1
		end,
		DTDS_SetupDiDestroyDeviceInfoList = function ()
			return 1
		end,
	}

	local function cfgmgr_list()
		return win.cfgmgr_devices or win.devices
	end

	local cfgmgr = {
		DTDS_CM_Get_Device_Interface_List_SizeW = function (length)
			if win.fail.CM_Get_Device_Interface_List_SizeW then
				return win.fail.CM_Get_Device_Interface_List_SizeW
			end

			local chars = 1

			for _, path in ipairs(cfgmgr_list()) do
				chars = chars + #path + 1
			end

			length[0] = chars

			return CR_SUCCESS
		end,
		DTDS_CM_Get_Device_Interface_ListW = function (_, _, buffer)
			if win.cfgmgr_grow > 0 then
				win.cfgmgr_grow = win.cfgmgr_grow - 1

				return CR_BUFFER_SMALL
			elseif win.fail.CM_Get_Device_Interface_ListW then
				return win.fail.CM_Get_Device_Interface_ListW
			end

			local offset = 0

			for _, path in ipairs(cfgmgr_list()) do
				to_wide(path, buffer + offset)
				offset = offset + #path + 1
			end

			buffer[offset] = 0

			return CR_SUCCESS
		end,
	}

	local function start_io(kind, handle, buffer, length, overlapped)
		local mode = kind == "write" and win.write_mode or win.read_mode

		if mode == "failed" then
			win.last_error = win.error

			return 0
		elseif mode == "pending" then
			pending[overlapped] = { kind = kind, handle = handle, buffer = buffer, length = length, state = "pending" }
			win.last_error = ERROR_IO_PENDING

			return 0
		end

		return 1
	end

	local function fill_input(buffer, length)
		ffi.fill(buffer, length)

		buffer[0] = 0x01

		for offset, byte in pairs(win.input) do
			buffer[offset] = byte
		end
	end

	local kernel32 = {
		DTDS_GetLastError = function ()
			return win.last_error
		end,
		DTDS_GetModuleHandleW = function (name)
			return win.modules[from_wide(name)] and ffi.cast("void *", 0x9000) or nil
		end,
		DTDS_CreateFileW = function (path_pointer, _, _, _, _, flags)
			local path = from_wide(path_pointer)
			local known = false

			for _, listed in ipairs(win.devices) do
				known = known or listed == path
			end

			for _, listed in ipairs(win.cfgmgr_devices or {}) do
				known = known or listed == path
			end

			if failed("CreateFileW") then
				return INVALID
			elseif not known then
				win.last_error = ERROR_FILE_NOT_FOUND

				return INVALID
			end

			next_handle = next_handle + 1
			handles[next_handle] = path
			win.opened[#win.opened + 1] = { path = path, overlapped = flags == FILE_FLAG_OVERLAPPED }

			return ffi.cast("void *", next_handle)
		end,
		DTDS_WriteFile = function (handle, buffer, length, _, overlapped)
			local bytes = {}

			for i = 0, length - 1 do
				bytes[#bytes + 1] = buffer[i]
			end

			win.writes[#win.writes + 1] = bytes

			return start_io("write", handle, buffer, length, overlapped)
		end,
		DTDS_ReadFile = function (handle, buffer, length, _, overlapped)
			win.reads = win.reads + 1

			local result = start_io("read", handle, buffer, length, overlapped)

			if result == 1 then
				fill_input(buffer, length)
			end

			return result
		end,
		DTDS_GetOverlappedResult = function (_, overlapped, transferred)
			local op = pending[overlapped]

			if not op then
				win.last_error = 6

				return 0
			end

			op.checks = (op.checks or 0) + 1

			if op.state == "pending" and win.complete_after and op.checks >= win.complete_after then
				op.state = "done"
			end

			if op.state == "pending" then
				win.last_error = ERROR_IO_INCOMPLETE

				return 0
			end

			pending[overlapped] = nil

			if op.state == "failed" then
				win.last_error = op.error

				return 0
			end

			if op.kind == "read" then
				fill_input(op.buffer, op.length)
			end

			transferred[0] = op.length

			return 1
		end,
		DTDS_CancelIoEx = function (handle)
			win.cancels = win.cancels + 1

			if win.cancel_mode == "abort" then
				for _, op in pairs(pending) do
					if op.handle == handle and op.state == "pending" then
						op.state, op.error = "failed", ERROR_OPERATION_ABORTED
					end
				end
			end

			return 1
		end,
		DTDS_CloseHandle = function ()
			win.closed = win.closed + 1

			return 1
		end,
	}

	win.complete = function (kind, ok, code)
		for _, op in pairs(pending) do
			if op.kind == kind and op.state == "pending" then
				op.state, op.error = ok and "done" or "failed", code
			end
		end
	end

	win.pending_count = function ()
		local count = 0

		for _ in pairs(pending) do
			count = count + 1
		end

		return count
	end

	local libraries = { hid = hid, setupapi = setupapi, cfgmgr32 = cfgmgr }
	local fake_ffi = setmetatable({
		C = kernel32,
		load = function (name)
			if name == "cfgmgr32" and win.no_cfgmgr then
				error("cannot load module cfgmgr32", 2)
			end

			return assert(libraries[name], "no such library: " .. tostring(name))
		end,
	}, { __index = real_ffi })

	return win, fake_ffi
end
