-- Path C: the DualSense over USB through Win32 HID, called with LuaJIT FFI.
-- Only Windows system DLLs are called. Device paths are never logged, because a Bluetooth path
-- carries the pad's MAC address. Bluetooth pads are recognised by their path and never written.
-- Reads and writes are overlapped: during normal frames nothing here waits on the device. Only
-- close() waits, and only for a bounded time (see there).
--
-- A callback that raises does not disturb the I/O bookkeeping: the error text is kept in
-- Hid.last_callback_error for the caller to pick up.
--
-- Returns a factory: function (ffi, now_ms) -> Hid. Errors if hid.dll or setupapi.dll cannot load.

local CDEF = [[
typedef struct { uint32_t Data1; uint16_t Data2; uint16_t Data3; uint8_t Data4[8]; } DTDS_GUID;
typedef struct { uint32_t cbSize; DTDS_GUID InterfaceClassGuid; uint32_t Flags; uintptr_t Reserved; } DTDS_SP_DEVICE_INTERFACE_DATA;
typedef struct {
	uint16_t Usage;
	uint16_t UsagePage;
	uint16_t InputReportByteLength;
	uint16_t OutputReportByteLength;
	uint16_t FeatureReportByteLength;
	uint16_t Reserved[17];
	uint16_t NumberLinkCollectionNodes;
	uint16_t NumberInputButtonCaps;
	uint16_t NumberInputValueCaps;
	uint16_t NumberInputDataIndices;
	uint16_t NumberOutputButtonCaps;
	uint16_t NumberOutputValueCaps;
	uint16_t NumberOutputDataIndices;
	uint16_t NumberFeatureButtonCaps;
	uint16_t NumberFeatureValueCaps;
	uint16_t NumberFeatureDataIndices;
} DTDS_HIDP_CAPS;
typedef struct { uintptr_t Internal; uintptr_t InternalHigh; uint32_t Offset; uint32_t OffsetHigh; void *hEvent; } DTDS_OVERLAPPED;

void DTDS_HidD_GetHidGuid(DTDS_GUID *guid) __asm__("HidD_GetHidGuid");
int DTDS_HidD_GetPreparsedData(void *device, void **preparsed) __asm__("HidD_GetPreparsedData");
int DTDS_HidD_FreePreparsedData(void *preparsed) __asm__("HidD_FreePreparsedData");
int32_t DTDS_HidP_GetCaps(void *preparsed, DTDS_HIDP_CAPS *caps) __asm__("HidP_GetCaps");
int DTDS_HidD_GetFeature(void *device, void *buffer, uint32_t length) __asm__("HidD_GetFeature");
int DTDS_HidD_SetNumInputBuffers(void *device, uint32_t count) __asm__("HidD_SetNumInputBuffers");
int DTDS_HidD_FlushQueue(void *device) __asm__("HidD_FlushQueue");

void *DTDS_SetupDiGetClassDevsW(const DTDS_GUID *guid, const uint16_t *enumerator, void *parent, uint32_t flags) __asm__("SetupDiGetClassDevsW");
int DTDS_SetupDiEnumDeviceInterfaces(void *set, void *info, const DTDS_GUID *guid, uint32_t index, DTDS_SP_DEVICE_INTERFACE_DATA *data) __asm__("SetupDiEnumDeviceInterfaces");
int DTDS_SetupDiGetDeviceInterfaceDetailW(void *set, DTDS_SP_DEVICE_INTERFACE_DATA *data, void *detail, uint32_t size, uint32_t *required, void *info) __asm__("SetupDiGetDeviceInterfaceDetailW");
int DTDS_SetupDiDestroyDeviceInfoList(void *set) __asm__("SetupDiDestroyDeviceInfoList");

uint32_t DTDS_CM_Get_Device_Interface_List_SizeW(uint32_t *length, const DTDS_GUID *guid, const uint16_t *device_id, uint32_t flags) __asm__("CM_Get_Device_Interface_List_SizeW");
uint32_t DTDS_CM_Get_Device_Interface_ListW(const DTDS_GUID *guid, const uint16_t *device_id, uint16_t *buffer, uint32_t length, uint32_t flags) __asm__("CM_Get_Device_Interface_ListW");

void *DTDS_CreateFileW(const uint16_t *path, uint32_t access, uint32_t share, void *security, uint32_t disposition, uint32_t flags, void *template_file) __asm__("CreateFileW");
int DTDS_WriteFile(void *file, const void *buffer, uint32_t length, uint32_t *written, DTDS_OVERLAPPED *overlapped) __asm__("WriteFile");
int DTDS_ReadFile(void *file, void *buffer, uint32_t length, uint32_t *read, DTDS_OVERLAPPED *overlapped) __asm__("ReadFile");
int DTDS_GetOverlappedResult(void *file, DTDS_OVERLAPPED *overlapped, uint32_t *transferred, int wait) __asm__("GetOverlappedResult");
int DTDS_CancelIoEx(void *file, DTDS_OVERLAPPED *overlapped) __asm__("CancelIoEx");
int DTDS_CloseHandle(void *handle) __asm__("CloseHandle");
uint32_t DTDS_GetLastError(void) __asm__("GetLastError");
void *DTDS_GetModuleHandleW(const uint16_t *name) __asm__("GetModuleHandleW");
]]

local GENERIC_READ_WRITE = 0x80000000 + 0x40000000
local SHARE_READ_WRITE = 0x1 + 0x2
local OPEN_EXISTING = 3
local FILE_FLAG_OVERLAPPED = 0x40000000
local DIGCF_PRESENT_INTERFACES = 0x02 + 0x10
local HIDP_STATUS_SUCCESS = 0x00110000
local ERROR_IO_INCOMPLETE = 996
local ERROR_IO_PENDING = 997
local CR_SUCCESS = 0
local CR_BUFFER_SMALL = 0x1A
local CM_LIST_PRESENT = 0
local CM_LIST_ATTEMPTS = 3 -- the list can grow between the size and list calls

local DETAIL_HEADER_SIZE = 8 -- sizeof(SP_DEVICE_INTERFACE_DETAIL_DATA_W) on x64
local DETAIL_PATH_OFFSET = 4
local FIRMWARE_REPORT_ID = 0x20
local FIRMWARE_REPORT_LENGTH = 64
local INPUT_REPORT_ID = 0x01
local INPUT_BUFFERS = 2
local CLOSE_TIMEOUT_MS = 100
local CANCEL_TIMEOUT_MS = 20

local SONY_PRODUCTS = {
	[0x0CE6] = "DualSense",
	[0x0DF2] = "DualSense Edge",
}
-- Report lengths and top-level usage of a USB DualSense (input 0x01, output 0x02, feature reports),
-- as its caps give them. Used when the caps cannot be read: inside the game Steam Input lets a
-- hidden pad open and answer feature reports, yet the caps step fails (stage 0, 2026-12-10).
-- Measured on the DualSense only, so a DualSense Edge without caps is not opened.
local CAPS_FALLBACK = {
	[0x0CE6] = { input = 64, output = 48, feature = 64, usage_page = 0x01, usage = 0x05 },
}
local BLUETOOTH_MARKERS = { "{00001124-0000-1000-8000-00805f9b34fb}", "bthenum", "bthledevice" }

-- USB input report 0x01, 0-based offsets. Bytes 42 and 43 hold the right and left trigger
-- stop position (low nibble) and state (high nibble); byte 48 holds the active effect type,
-- right in the low nibble and left in the high nibble (stage 0, G0-10).
local ANALOG_LEFT, ANALOG_RIGHT = 5, 6
local STATUS_RIGHT, STATUS_LEFT, STATUS_EFFECT = 42, 43, 48
local EFFECT_NAMES = { [0] = "none", [1] = "feedback", [2] = "weapon", [3] = "vibration" }

return function (ffi, now_ms)
	local bit = rawget(_G, "bit") or require("bit")

	if not pcall(ffi.typeof, "DTDS_OVERLAPPED") then
		ffi.cdef(CDEF)
	end

	local C = ffi.C
	local hid = ffi.load("hid")
	local setupapi = ffi.load("setupapi")

	local Hid = {
		EFFECT_NAMES = EFFECT_NAMES,
	}

	-- Where close() keeps the buffers of I/O that did not end when the caller gives no table.
	local orphaned_io = {}

	local function last_error()
		return tonumber(C.DTDS_GetLastError())
	end

	local function is_invalid(handle)
		return handle == nil or ffi.cast("intptr_t", handle) == -1
	end

	local function wide(text)
		local buffer = ffi.new("uint16_t[?]", #text + 1)

		for i = 1, #text do
			buffer[i - 1] = text:byte(i)
		end

		return buffer
	end

	local function narrow(pointer)
		local chars, length = {}, 0

		while pointer[length] ~= 0 do
			local code = pointer[length]

			chars[#chars + 1] = code < 128 and string.char(code) or "?"
			length = length + 1
		end

		return table.concat(chars), length
	end

	local function classify(path)
		if not path:find("vid[_&]%x*054c") then
			return nil
		end

		local product = tonumber(path:match("pid[_&](%x%x%x%x)") or "", 16)
		local model = product and SONY_PRODUCTS[product]

		if not model then
			return nil
		end

		local bluetooth = false

		for _, marker in ipairs(BLUETOOTH_MARKERS) do
			if path:find(marker, 1, true) then
				bluetooth = true
			end
		end

		return { product = product, model = model, bluetooth = bluetooth }
	end

	-- The DualSense at a NUL-terminated wide path, or nil, and the path length in characters.
	local function device_at(pointer)
		local path, length = narrow(pointer)
		local device = classify(path:lower())

		if device then
			device.wpath = ffi.new("uint16_t[?]", length + 1)

			ffi.copy(device.wpath, pointer, length * 2)
		end

		return device, length
	end

	Hid.module_loaded = function (name)
		return C.DTDS_GetModuleHandleW(wide(name)) ~= nil
	end

	-- Lists DualSense HID interfaces. Returns devices, interface_count, elapsed_ms.
	Hid.enumerate = function ()
		local started = now_ms()
		local guid = ffi.new("DTDS_GUID")

		hid.DTDS_HidD_GetHidGuid(guid)

		local set = setupapi.DTDS_SetupDiGetClassDevsW(guid, nil, nil, DIGCF_PRESENT_INTERFACES)

		if is_invalid(set) then
			return nil, "SetupDiGetClassDevsW error " .. last_error()
		end

		local devices, total = {}, 0
		local data = ffi.new("DTDS_SP_DEVICE_INTERFACE_DATA")
		local required = ffi.new("uint32_t[1]")

		data.cbSize = ffi.sizeof("DTDS_SP_DEVICE_INTERFACE_DATA")

		while setupapi.DTDS_SetupDiEnumDeviceInterfaces(set, nil, guid, total, data) ~= 0 do
			total = total + 1
			required[0] = 0

			setupapi.DTDS_SetupDiGetDeviceInterfaceDetailW(set, data, nil, 0, required, nil)

			local size = required[0]

			if size > DETAIL_HEADER_SIZE then
				local detail = ffi.new("uint8_t[?]", size + 2)

				ffi.cast("uint32_t *", detail)[0] = DETAIL_HEADER_SIZE

				if setupapi.DTDS_SetupDiGetDeviceInterfaceDetailW(set, data, detail, size, nil, nil) ~= 0 then
					local device = device_at(ffi.cast("uint16_t *", detail + DETAIL_PATH_OFFSET))

					if device then
						devices[#devices + 1] = device
					end
				end
			end
		end

		setupapi.DTDS_SetupDiDestroyDeviceInfoList(set)

		return devices, total, now_ms() - started
	end

	-- Devices in a double-NUL-terminated list of wide paths, and the number of paths.
	local function devices_in(list)
		local devices, total, offset = {}, 0, 0

		while list[offset] ~= 0 do
			local device, length = device_at(list + offset)

			total = total + 1
			offset = offset + length + 1

			if device then
				devices[#devices + 1] = device
			end
		end

		return devices, total
	end

	local cfgmgr

	-- The same list as enumerate(), read through cfgmgr32, the layer below SetupAPI. Inside the
	-- game Steam Input hides the pad from SetupAPI (stage 0, 2026-12-10); this shows whether the
	-- hiding reaches this layer too. cfgmgr32 is loaded on first use, so path C does not depend
	-- on it. Returns devices, interface_count, elapsed_ms, or nil and an error text.
	Hid.enumerate_cfgmgr = function ()
		local started = now_ms()

		if not cfgmgr then
			local ok, library = pcall(ffi.load, "cfgmgr32")

			if not ok then
				return nil, "cfgmgr32 load error " .. tostring(library)
			end

			cfgmgr = library
		end

		local guid = ffi.new("DTDS_GUID")
		local length = ffi.new("uint32_t[1]")

		hid.DTDS_HidD_GetHidGuid(guid)

		for _ = 1, CM_LIST_ATTEMPTS do
			local result = cfgmgr.DTDS_CM_Get_Device_Interface_List_SizeW(length, guid, nil, CM_LIST_PRESENT)

			if result ~= CR_SUCCESS then
				return nil, "list size error " .. tonumber(result)
			end

			-- One spare character, so the list ends in NUL even if it shrank in between.
			local list = ffi.new("uint16_t[?]", length[0] + 1)

			result = cfgmgr.DTDS_CM_Get_Device_Interface_ListW(guid, nil, list, length[0], CM_LIST_PRESENT)

			if result == CR_SUCCESS then
				local devices, total = devices_in(list)

				return devices, total, now_ms() - started
			elseif result ~= CR_BUFFER_SMALL then
				return nil, "list error " .. tonumber(result)
			end
		end

		return nil, "list kept growing"
	end

	-- Why enumerate() found no USB pad, given its devices and whether the pad's USB audio device
	-- is present. "hidden": the pad is on USB, yet its HID interface is not listed in this process.
	-- Steam Input does this inside the game when it takes the pad over (stage 0, 2026-12-10), and
	-- remappers that use HidHide do it system-wide. "bluetooth": only a Bluetooth pad is listed.
	-- "absent": no pad at all.
	Hid.missing_reason = function (devices, usb_audio_present)
		if usb_audio_present then
			return "hidden"
		end

		for _, device in ipairs(devices or {}) do
			if device.bluetooth then
				return "bluetooth"
			end
		end

		return "absent"
	end

	-- Feature report 0x20 (firmware build and versions), read on a short-lived synchronous
	-- handle. Call outside gameplay only.
	Hid.firmware = function (device)
		if device.bluetooth then
			return nil, "bluetooth"
		end

		local started = now_ms()
		local handle = C.DTDS_CreateFileW(device.wpath, GENERIC_READ_WRITE, SHARE_READ_WRITE, nil, OPEN_EXISTING, 0, nil)

		if is_invalid(handle) then
			return nil, "open error " .. last_error()
		end

		local buffer = ffi.new("uint8_t[?]", FIRMWARE_REPORT_LENGTH)

		buffer[0] = FIRMWARE_REPORT_ID

		local ok = hid.DTDS_HidD_GetFeature(handle, buffer, FIRMWARE_REPORT_LENGTH) ~= 0
		local err = ok and 0 or last_error()

		C.DTDS_CloseHandle(handle)

		if not ok then
			return nil, "feature error " .. err
		end

		local function u32(offset)
			return buffer[offset] + buffer[offset + 1] * 0x100 + buffer[offset + 2] * 0x10000 + buffer[offset + 3] * 0x1000000
		end

		local date = ffi.string(buffer + 1, 11):gsub("%z", "")
		local time = ffi.string(buffer + 12, 8):gsub("%z", "")

		return {
			build = date .. " " .. time,
			hardware = u32(24),
			firmware = u32(28),
			update = buffer[44] + buffer[45] * 0x100,
			ms = now_ms() - started,
		}
	end

	-- The report lengths in the device's caps, or nil and why. A field so tests can stand in for
	-- a pad whose caps cannot be read.
	Hid.read_caps = function (handle)
		local preparsed = ffi.new("void *[1]")

		if hid.DTDS_HidD_GetPreparsedData(handle, preparsed) == 0 then
			return nil, "preparsed error " .. last_error()
		end

		local caps = ffi.new("DTDS_HIDP_CAPS")
		local status = hid.DTDS_HidP_GetCaps(preparsed[0], caps)

		hid.DTDS_HidD_FreePreparsedData(preparsed[0])

		if status ~= HIDP_STATUS_SUCCESS then
			return nil, "caps status 0x" .. bit.tohex(status)
		end

		local lengths = {
			input = caps.InputReportByteLength,
			output = caps.OutputReportByteLength,
			feature = caps.FeatureReportByteLength,
			usage_page = caps.UsagePage,
			usage = caps.Usage,
		}

		if lengths.output == 0 or lengths.input <= STATUS_EFFECT then
			return nil, string.format("caps lengths input=%d output=%d", lengths.input, lengths.output)
		end

		return lengths
	end

	-- Opens an overlapped read/write handle. The report lengths come from the caps, or from
	-- CAPS_FALLBACK when the caps cannot be read or make no sense ("assumed", with the reason in
	-- caps_error). Both cases fall back on purpose: which one Steam Input causes is not known yet,
	-- and path C's read-back verify shows whether the assumed lengths work.
	Hid.open = function (device)
		if device.bluetooth then
			return nil, { reason = "bluetooth" }
		end

		local started = now_ms()
		local handle = C.DTDS_CreateFileW(device.wpath, GENERIC_READ_WRITE, SHARE_READ_WRITE, nil, OPEN_EXISTING, FILE_FLAG_OVERLAPPED, nil)
		local open_ms = now_ms() - started

		if is_invalid(handle) then
			return nil, { reason = "open", error = last_error(), open_ms = open_ms }
		end

		started = now_ms()

		local lengths, caps_error = Hid.read_caps(handle)
		local caps_ms = now_ms() - started
		local caps_source = "read"

		if not lengths then
			lengths, caps_source = CAPS_FALLBACK[device.product], "assumed"

			if not lengths then
				C.DTDS_CloseHandle(handle)

				return nil, { reason = "caps", error = caps_error, open_ms = open_ms, caps_ms = caps_ms }
			end
		end

		hid.DTDS_HidD_SetNumInputBuffers(handle, INPUT_BUFFERS)

		return {
			handle = handle,
			device = device,
			input_length = lengths.input,
			output_length = lengths.output,
			feature_length = lengths.feature,
			usage_page = lengths.usage_page,
			usage = lengths.usage,
			caps_source = caps_source,
			caps_error = caps_error,
			open_ms = open_ms,
			caps_ms = caps_ms,
			transferred = ffi.new("uint32_t[1]"),
		}
	end

	local function notify(callback, ...)
		if callback then
			local ok, err = pcall(callback, ...)

			if not ok then
				Hid.last_callback_error = tostring(err)
			end
		end
	end

	local function finish_write(pad, op, ok, err)
		pad.write_pending = nil

		notify(op.on_done, {
			ok = ok,
			error = err,
			submit_ms = op.submit_ms,
			total_ms = now_ms() - op.started,
		})
	end

	local function submit_write(pad, report, on_done)
		local length = pad.output_length
		local buffer = ffi.new("uint8_t[?]", length)

		for i = 1, math.min(#report, length) do
			buffer[i - 1] = report[i]
		end

		local op = {
			buffer = buffer,
			overlapped = ffi.new("DTDS_OVERLAPPED"),
			on_done = on_done,
			started = now_ms(),
		}
		local ok = C.DTDS_WriteFile(pad.handle, buffer, length, nil, op.overlapped) ~= 0
		local err = ok and 0 or last_error()

		op.submit_ms = now_ms() - op.started

		if ok then
			finish_write(pad, op, true, 0)

			return "done"
		elseif err ~= ERROR_IO_PENDING then
			finish_write(pad, op, false, err)

			return "failed", err
		end

		pad.write_pending = op

		return "pending"
	end

	-- Writes one output report. While a write is in flight only the newest report is kept.
	Hid.write = function (pad, report, on_done)
		if pad.write_pending then
			pad.queued = { report = report, on_done = on_done }

			return "queued"
		end

		return submit_write(pad, report, on_done)
	end

	local function parse_status(buffer)
		if buffer[0] ~= INPUT_REPORT_ID then
			return nil
		end

		local right, left, active = buffer[STATUS_RIGHT], buffer[STATUS_LEFT], buffer[STATUS_EFFECT]

		return {
			right_stop = bit.band(right, 0x0F),
			right_state = bit.rshift(right, 4),
			left_stop = bit.band(left, 0x0F),
			left_state = bit.rshift(left, 4),
			right_effect = bit.band(active, 0x0F),
			left_effect = bit.rshift(active, 4),
			right_analog = buffer[ANALOG_RIGHT],
			left_analog = buffer[ANALOG_LEFT],
		}
	end

	Hid.status_text = function (status)
		return string.format("R2 effect=%s stop=%d state=%d analog=%d | L2 effect=%s stop=%d state=%d",
			EFFECT_NAMES[status.right_effect] or tostring(status.right_effect), status.right_stop, status.right_state, status.right_analog,
			EFFECT_NAMES[status.left_effect] or tostring(status.left_effect), status.left_stop, status.left_state)
	end

	local function finish_read(pad, status, err)
		local op = pad.read_pending

		pad.read_pending = nil

		notify(op.on_status, status, { error = err, total_ms = now_ms() - op.started })
	end

	-- Submits reads until one is pending or the requested count is done. A closing pad gets no
	-- new reads.
	local function step_read(pad)
		local op = pad.read_pending

		while op.remaining > 0 do
			if pad.closing then
				return finish_read(pad, nil, "closing")
			end

			op.overlapped = ffi.new("DTDS_OVERLAPPED")

			local ok = C.DTDS_ReadFile(pad.handle, op.buffer, pad.input_length, nil, op.overlapped) ~= 0

			if not ok then
				local err = last_error()

				if err == ERROR_IO_PENDING then
					return
				end

				op.overlapped = nil

				return finish_read(pad, nil, err)
			end

			op.overlapped = nil
			op.remaining = op.remaining - 1
		end

		finish_read(pad, parse_status(op.buffer), nil)
	end

	-- Reads `reads` input reports after flushing the queue and reports the trigger status of the
	-- last one. With two input buffers the third report is at most one interval old.
	Hid.request_status = function (pad, reads, on_status)
		if pad.read_pending then
			return false
		end

		hid.DTDS_HidD_FlushQueue(pad.handle)

		pad.read_pending = {
			buffer = ffi.new("uint8_t[?]", pad.input_length),
			remaining = reads,
			started = now_ms(),
			on_status = on_status,
		}

		step_read(pad)

		return true
	end

	-- Checks in-flight I/O without waiting. Call once per frame.
	Hid.poll = function (pad)
		local write = pad.write_pending

		if write then
			if C.DTDS_GetOverlappedResult(pad.handle, write.overlapped, pad.transferred, 0) ~= 0 then
				finish_write(pad, write, true, 0)
			else
				local err = last_error()

				if err ~= ERROR_IO_INCOMPLETE then
					finish_write(pad, write, false, err)
				end
			end

			if not pad.write_pending and pad.queued then
				local queued = pad.queued

				pad.queued = nil

				submit_write(pad, queued.report, queued.on_done)
			end
		end

		local read = pad.read_pending

		if read and read.overlapped then
			if C.DTDS_GetOverlappedResult(pad.handle, read.overlapped, pad.transferred, 0) ~= 0 then
				read.overlapped = nil
				read.remaining = read.remaining - 1

				step_read(pad)
			else
				local err = last_error()

				if err ~= ERROR_IO_INCOMPLETE then
					read.overlapped = nil

					finish_read(pad, nil, err)
				end
			end
		end
	end

	local function writing(pad)
		return pad.write_pending ~= nil or pad.queued ~= nil
	end

	-- Closes the handle. With a final report: sends it (after a write still in flight) and waits
	-- at most CLOSE_TIMEOUT_MS for it, polling without sleeping. Whatever is in flight after that,
	-- or at once when there is no final report to wait for, is cancelled and given
	-- CANCEL_TIMEOUT_MS to end. Buffers of I/O that still did not end are moved into leak_table
	-- (or a table of the module's own), so the GC cannot free memory the kernel may still write.
	-- Returns the leak count and what became of the final report: "none", "sent",
	-- "failed <error>" or "dropped" (still queued or in flight when the wait ran out).
	Hid.close = function (pad, final_report, leak_table)
		if not pad.handle then
			return 0, "none"
		end

		pad.closing = true

		local final_state, cancelling = "none", false

		if final_report then
			final_state = "dropped"

			-- A final report that ends because it was cancelled stays "dropped".
			Hid.write(pad, final_report, function (done)
				if done.ok then
					final_state = "sent"
				elseif not cancelling then
					final_state = "failed " .. tostring(done.error)
				end
			end)

			local deadline = now_ms() + CLOSE_TIMEOUT_MS

			while writing(pad) and now_ms() < deadline do
				Hid.poll(pad)
			end
		end

		pad.queued = nil

		local leaked = 0

		if pad.write_pending or pad.read_pending then
			cancelling = true
			leak_table = leak_table or orphaned_io

			C.DTDS_CancelIoEx(pad.handle, nil)

			local deadline = now_ms() + CANCEL_TIMEOUT_MS

			while (pad.write_pending or pad.read_pending) and now_ms() < deadline do
				Hid.poll(pad)
			end

			for _, op in pairs({ write = pad.write_pending, read = pad.read_pending }) do
				leak_table[#leak_table + 1] = op
				leaked = leaked + 1
			end

			pad.write_pending = nil
			pad.read_pending = nil
		end

		C.DTDS_CloseHandle(pad.handle)

		pad.handle = nil

		return leaked, final_state
	end

	return Hid
end
