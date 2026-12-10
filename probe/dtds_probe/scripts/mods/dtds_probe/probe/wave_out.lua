-- Stage 0 probe, G0-15: the DualSense's haptic actuators through the pad's USB audio device,
-- reached from inside the game with LuaJIT FFI and the Windows waveOut API. Only system DLLs are
-- called. The device is opened with CALLBACK_NULL and buffers are polled once per frame, because
-- LuaJIT cannot take callbacks from the audio thread.
--
-- The pad is found by the USB vendor and product IDs that Windows encodes in the device's
-- manufacturer and product GUIDs, with its name as the fallback. The endpoint's channel count and
-- speaker setup are read from the registry: Windows converts whatever format a caller opens with,
-- so a 2-channel endpoint would accept a 4-channel stream and fold channels 3 and 4 into the
-- speaker instead. Endpoint IDs are not logged.
--
-- Windows' audio enhancements process this stream, and on the test PC they even out vibration
-- strength (see wasapi.lua). Since 2026-12-10 the probe plays through wasapi.lua's raw stream and
-- keeps this module for finding the device, reading its setup and the winmm comparison run.
--
-- Returns a factory: function (ffi, now_ms) -> WaveOut. Errors if winmm.dll or advapi32.dll
-- cannot load.

local CDEF = [[
typedef struct { uint32_t Data1; uint16_t Data2; uint16_t Data3; uint8_t Data4[8]; } DTDS_WAVE_GUID;
#pragma pack(push, 1)
typedef struct {
	uint16_t wFormatTag;
	uint16_t nChannels;
	uint32_t nSamplesPerSec;
	uint32_t nAvgBytesPerSec;
	uint16_t nBlockAlign;
	uint16_t wBitsPerSample;
	uint16_t cbSize;
} DTDS_WAVEFORMATEX;
typedef struct {
	DTDS_WAVEFORMATEX Format;
	uint16_t wValidBitsPerSample;
	uint32_t dwChannelMask;
	DTDS_WAVE_GUID SubFormat;
} DTDS_WAVEFORMATEXTENSIBLE;
#pragma pack(pop)
typedef struct {
	uint16_t wMid;
	uint16_t wPid;
	uint32_t vDriverVersion;
	uint16_t szPname[32];
	uint32_t dwFormats;
	uint16_t wChannels;
	uint16_t wReserved1;
	uint32_t dwSupport;
	DTDS_WAVE_GUID ManufacturerGuid;
	DTDS_WAVE_GUID ProductGuid;
	DTDS_WAVE_GUID NameGuid;
} DTDS_WAVEOUTCAPS2W;
typedef struct {
	char *lpData;
	uint32_t dwBufferLength;
	uint32_t dwBytesRecorded;
	uintptr_t dwUser;
	uint32_t dwFlags;
	uint32_t dwLoops;
	void *lpNext;
	uintptr_t reserved;
} DTDS_WAVEHDR;
typedef struct { uint32_t wType; uint32_t value; uint32_t extra; } DTDS_MMTIME;

uint32_t DTDS_waveOutGetNumDevs(void) __asm__("waveOutGetNumDevs");
uint32_t DTDS_waveOutGetDevCapsW(uintptr_t device, DTDS_WAVEOUTCAPS2W *caps, uint32_t size) __asm__("waveOutGetDevCapsW");
uint32_t DTDS_waveOutMessage(void *device, uint32_t message, uintptr_t param1, uintptr_t param2) __asm__("waveOutMessage");
uint32_t DTDS_waveOutOpen(void **handle, uint32_t device, const DTDS_WAVEFORMATEXTENSIBLE *format, uintptr_t callback, uintptr_t instance, uint32_t flags) __asm__("waveOutOpen");
uint32_t DTDS_waveOutPrepareHeader(void *handle, DTDS_WAVEHDR *header, uint32_t size) __asm__("waveOutPrepareHeader");
uint32_t DTDS_waveOutUnprepareHeader(void *handle, DTDS_WAVEHDR *header, uint32_t size) __asm__("waveOutUnprepareHeader");
uint32_t DTDS_waveOutWrite(void *handle, DTDS_WAVEHDR *header, uint32_t size) __asm__("waveOutWrite");
uint32_t DTDS_waveOutReset(void *handle) __asm__("waveOutReset");
uint32_t DTDS_waveOutClose(void *handle) __asm__("waveOutClose");
uint32_t DTDS_waveOutGetPosition(void *handle, DTDS_MMTIME *time, uint32_t size) __asm__("waveOutGetPosition");
int32_t DTDS_RegGetValueW(void *key, const uint16_t *subkey, const uint16_t *value, uint32_t flags, uint32_t *type, void *data, uint32_t *size) __asm__("RegGetValueW");
int DTDS_WideCharToMultiByte(uint32_t code_page, uint32_t flags, const uint16_t *wide, int wide_length, char *bytes, int bytes_length, const char *default_char, int *used_default) __asm__("WideCharToMultiByte");
]]

local SONY_VENDOR = 0x054C
local SONY_PRODUCTS = {
	[0x0CE6] = "DualSense",
	[0x0DF2] = "DualSense Edge",
}
-- ksmedia.h INIT_USBAUDIO_MID / INIT_USBAUDIO_PID: a USB audio device's vendor and product IDs
-- are added to Data1 of these GUIDs.
local USB_MID_BASE, USB_MID_DATA2, USB_MID_DATA3 = 0x4E1CECD2, 0x1679, 0x463B
local USB_PID_BASE, USB_PID_DATA2, USB_PID_DATA3 = 0xABCC5A5E, 0xC263, 0x463B
local NAME_MARKERS = { "DualSense", "Wireless Controller" }
local NAME_CHARS = 32

local CHANNELS = 4
local RATE = 48000
local BITS = 16
local BLOCK_ALIGN = CHANNELS * BITS / 8
local WAVE_FORMAT_PCM, WAVE_FORMAT_IEEE_FLOAT, WAVE_FORMAT_EXTENSIBLE = 0x0001, 0x0003, 0xFFFE
local SPEAKER_QUAD = 0x33 -- front left, front right, back left, back right
local PCM_SUBFORMAT_DATA1, PCM_SUBFORMAT_DATA3 = 0x00000001, 0x0010
local PCM_SUBFORMAT_DATA4 = { 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71 }
local CALLBACK_NULL = 0
local WHDR_DONE = 0x1
local TIME_SAMPLES, TIME_BYTES = 2, 4

local DRV_QUERYFUNCTIONINSTANCEID = 0x0800 + 17
local DRV_QUERYFUNCTIONINSTANCEIDSIZE = 0x0800 + 18
local DRVM_MAPPER_PREFERRED_GET = 0x2000 + 21
local WAVE_MAPPER = 0xFFFFFFFF
local NO_DEVICE = 0xFFFFFFFF
local HKEY_LOCAL_MACHINE = -2147483646 -- (LONG)0x80000002, sign-extended as Windows expects
local RRF_RT_REG_SZ, RRF_RT_REG_BINARY, RRF_RT_REG_DWORD = 0x02, 0x08, 0x10
local RENDER_KEY = "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\MMDevices\\Audio\\Render\\"
local DEVICE_FORMAT_VALUE = "{f19f064d-082c-4e27-bc73-6882a1bb8e4c},0" -- PKEY_AudioEngine_DeviceFormat
local SPEAKERS_VALUE = "{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},3" -- PKEY_AudioEndpoint_PhysicalSpeakers
local FORMAT_OFFSET = 8 -- the stored property has an 8-byte header before its WAVEFORMATEX
local FORMAT_MAX = 256
local SPEAKER_BACK_PAIR = 0x30 -- back left and back right, where channels 3 and 4 go
-- Windows' audio enhancements (APOs) on the endpoint, in its FxProperties store: the effects
-- installed (PKEY_FX_PreMix, PostMix, Stream, Mode and EndpointEffectClsid) and the switch in
-- Windows' sound settings (PKEY_AudioEndpoint_Disable_SysFx, 1 when turned off).
local EFFECT_VALUES = {
	"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},1",
	"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},2",
	"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},5",
	"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},6",
	"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},7",
}
local EFFECTS_OFF_VALUE = "{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5"
local ERROR_FILE_NOT_FOUND = 2
local CP_UTF8 = 65001

local RESULT_NAMES = {
	[1] = "MMSYSERR_ERROR",
	[2] = "MMSYSERR_BADDEVICEID",
	[4] = "MMSYSERR_ALLOCATED",
	[5] = "MMSYSERR_INVALHANDLE",
	[6] = "MMSYSERR_NODRIVER",
	[7] = "MMSYSERR_NOMEM",
	[8] = "MMSYSERR_NOTSUPPORTED",
	[11] = "MMSYSERR_INVALPARAM",
	[32] = "WAVERR_BADFORMAT",
	[33] = "WAVERR_STILLPLAYING",
	[34] = "WAVERR_UNPREPARED",
}

return function (ffi, now_ms)
	local bit = rawget(_G, "bit") or require("bit")

	if not pcall(ffi.typeof, "DTDS_WAVEHDR") then
		ffi.cdef(CDEF)
	end

	local C = ffi.C
	local winmm = ffi.load("winmm")
	local advapi32 = ffi.load("advapi32")
	local HEADER_SIZE = ffi.sizeof("DTDS_WAVEHDR")

	local WaveOut = {
		CHANNELS = CHANNELS,
		RATE = RATE,
	}

	local function result_text(code)
		code = tonumber(code)

		return code == 0 and "ok" or string.format("%s(%d)", RESULT_NAMES[code] or "error", code)
	end

	WaveOut.result_text = result_text

	-- UTF-16 to UTF-8, stopping at the first NUL or after max_chars characters.
	local function utf8(wide_text, max_chars)
		local length = 0

		while length < max_chars and wide_text[length] ~= 0 do
			length = length + 1
		end

		if length == 0 then
			return ""
		end

		local size = length * 3
		local bytes = ffi.new("char[?]", size)
		local written = C.DTDS_WideCharToMultiByte(CP_UTF8, 0, wide_text, length, bytes, size, nil, nil)

		return written > 0 and ffi.string(bytes, written) or "?"
	end

	-- ASCII only: registry paths and value names.
	local function wide(text)
		local buffer = ffi.new("uint16_t[?]", #text + 1)

		for i = 1, #text do
			buffer[i - 1] = text:byte(i)
		end

		return buffer
	end

	local function usb_ids(caps)
		local mid, pid = caps.ManufacturerGuid, caps.ProductGuid

		if mid.Data2 ~= USB_MID_DATA2 or mid.Data3 ~= USB_MID_DATA3 or pid.Data2 ~= USB_PID_DATA2 or pid.Data3 ~= USB_PID_DATA3 then
			return nil
		end

		local vendor, product = mid.Data1 - USB_MID_BASE, pid.Data1 - USB_PID_BASE

		if vendor < 0 or vendor > 0xFFFF or product < 0 or product > 0xFFFF then
			return nil
		end

		return vendor, product
	end

	local function named_like_pad(name)
		for _, marker in ipairs(NAME_MARKERS) do
			if name:find(marker, 1, true) then
				return true
			end
		end

		return false
	end

	-- How a device's caps match the pad: "usb_id", "name" or nil, then its USB IDs if it has them.
	-- A device with USB IDs is matched by them alone, so a DualShock 4 ("Wireless Controller")
	-- is not taken for the pad. The name decides only for devices without USB IDs.
	WaveOut.match = function (caps)
		local vendor, product = usb_ids(caps)

		if vendor then
			return vendor == SONY_VENDOR and SONY_PRODUCTS[product] and "usb_id" or nil, vendor, product
		end

		return named_like_pad(utf8(caps.szPname, NAME_CHARS)) and "name" or nil
	end

	-- Returns the pad's output device { index, name, by, vendor, product, model, count }, or nil
	-- and the device count. Other devices' names are never returned: they can carry a person's name.
	WaveOut.find = function ()
		local count = tonumber(winmm.DTDS_waveOutGetNumDevs())
		local caps = ffi.new("DTDS_WAVEOUTCAPS2W")
		local by_name

		for index = 0, count - 1 do
			if winmm.DTDS_waveOutGetDevCapsW(index, caps, ffi.sizeof(caps)) == 0 then
				local by, vendor, product = WaveOut.match(caps)
				local device = by and {
					index = index,
					name = utf8(caps.szPname, NAME_CHARS),
					by = by,
					vendor = vendor,
					product = product,
					model = product and SONY_PRODUCTS[product],
					count = count,
				}

				if by == "usb_id" then
					return device
				elseif by == "name" and not by_name then
					by_name = device
				end
			end
		end

		if by_name then
			return by_name
		end

		return nil, count
	end

	-- The index of the default output device, or nil.
	WaveOut.default_index = function ()
		local index = ffi.new("uint32_t[1]", NO_DEVICE)
		local flags = ffi.new("uint32_t[1]")
		local mapper = ffi.cast("void *", ffi.cast("uintptr_t", WAVE_MAPPER))
		local result = winmm.DTDS_waveOutMessage(mapper, DRVM_MAPPER_PREFERRED_GET, ffi.cast("uintptr_t", index),
			ffi.cast("uintptr_t", flags))

		if result ~= 0 or index[0] == NO_DEVICE then
			return nil
		end

		return tonumber(index[0])
	end

	-- The device's endpoint ID as a NUL-terminated wide string and as UTF-8, or nil and why.
	-- Never logged.
	local function instance_id(index)
		local device = ffi.cast("void *", index)
		local size = ffi.new("uint32_t[1]")
		local result = winmm.DTDS_waveOutMessage(device, DRV_QUERYFUNCTIONINSTANCEIDSIZE, ffi.cast("uintptr_t", size), 0)

		if result ~= 0 or size[0] < 4 then
			return nil, "instance id size " .. result_text(result)
		end

		local chars = math.floor(size[0] / 2)
		local id_buffer = ffi.new("uint16_t[?]", chars + 1)

		result = winmm.DTDS_waveOutMessage(device, DRV_QUERYFUNCTIONINSTANCEID, ffi.cast("uintptr_t", id_buffer), size[0])

		if result ~= 0 then
			return nil, "instance id " .. result_text(result)
		end

		return id_buffer, utf8(id_buffer, chars)
	end

	-- The registry key holding one of the endpoint's property stores ("Properties" or
	-- "FxProperties"), or nil and why. Never logged.
	local function endpoint_key(index, store)
		local id_buffer, text = instance_id(index)

		if not id_buffer then
			return nil, text
		end

		local endpoint = text:match("%.(%b{})$")

		if not endpoint then
			return nil, "endpoint id format"
		end

		return wide(RENDER_KEY .. endpoint .. "\\" .. store)
	end

	-- The endpoint ID of the output device at this index, NUL-terminated wide, the form
	-- IMMDeviceEnumerator::GetDevice takes; or nil and why. Never logged.
	WaveOut.endpoint_id = function (index)
		local id_buffer, text = instance_id(index)

		if not id_buffer then
			return nil, text
		end

		return id_buffer
	end

	local function read_value(key, name, flags, data, length)
		local root = ffi.cast("void *", ffi.cast("intptr_t", HKEY_LOCAL_MACHINE))

		return advapi32.DTDS_RegGetValueW(root, key, wide(name), flags, nil, data, length)
	end

	-- Reads the format Windows runs the endpoint at and its speaker setup:
	-- { channels, rate, bits, speakers }, or nil and why. speakers is the channel mask set in
	-- Windows' speaker setup, nil if it was never stored.
	WaveOut.endpoint_format = function (index)
		local key, why = endpoint_key(index, "Properties")

		if not key then
			return nil, why
		end

		local data = ffi.new("uint8_t[?]", FORMAT_MAX)
		local length = ffi.new("uint32_t[1]", FORMAT_MAX)
		local status = read_value(key, DEVICE_FORMAT_VALUE, RRF_RT_REG_BINARY, data, length)

		if status ~= 0 then
			return nil, "registry " .. tostring(status)
		elseif length[0] < FORMAT_OFFSET + ffi.sizeof("DTDS_WAVEFORMATEX") then
			return nil, "format too short"
		end

		local format = ffi.cast("DTDS_WAVEFORMATEX *", data + FORMAT_OFFSET)
		local tag = format.wFormatTag

		if tag ~= WAVE_FORMAT_PCM and tag ~= WAVE_FORMAT_IEEE_FLOAT and tag ~= WAVE_FORMAT_EXTENSIBLE then
			return nil, string.format("format tag 0x%04X", tag)
		end

		local speakers = ffi.new("uint32_t[1]")
		local speakers_length = ffi.new("uint32_t[1]", 4)
		local speakers_status = read_value(key, SPEAKERS_VALUE, RRF_RT_REG_DWORD, speakers, speakers_length)

		-- Only a speaker setup that was never stored counts as unset. Any other failure leaves the
		-- setup unknown, and an unknown setup could fold channels 3 and 4 into the speaker.
		if speakers_status ~= 0 and speakers_status ~= ERROR_FILE_NOT_FOUND then
			return nil, "speakers registry " .. tostring(speakers_status)
		end

		return {
			channels = format.nChannels,
			rate = format.nSamplesPerSec,
			bits = format.wBitsPerSample,
			speakers = speakers_status == 0 and tonumber(speakers[0]) or nil,
		}
	end

	-- Whether Windows' audio enhancements process ordinary streams to the endpoint (winmm's, not a
	-- raw stream's): "on", "off" (turned off in Windows' sound settings) or "none" (no effect
	-- installed), or nil and why.
	WaveOut.effects = function (index)
		local key, why = endpoint_key(index, "FxProperties")

		if not key then
			return nil, why
		end

		local installed = false
		local length = ffi.new("uint32_t[1]")

		for _, name in ipairs(EFFECT_VALUES) do
			length[0] = 0

			local status = read_value(key, name, RRF_RT_REG_SZ, nil, length)

			if status == 0 then
				installed = true

				break
			elseif status ~= ERROR_FILE_NOT_FOUND then
				return nil, "effects registry " .. tostring(status)
			end
		end

		if not installed then
			return "none"
		end

		local off = ffi.new("uint32_t[1]")
		local off_length = ffi.new("uint32_t[1]", 4)
		local status = read_value(key, EFFECTS_OFF_VALUE, RRF_RT_REG_DWORD, off, off_length)

		if status == ERROR_FILE_NOT_FOUND then
			return "on"
		elseif status ~= 0 then
			return nil, "effects switch registry " .. tostring(status)
		end

		return off[0] ~= 0 and "off" or "on"
	end

	-- Why the endpoint cannot carry channels 3 and 4 to the actuators, or nil if it can. Windows
	-- folds channels a setup lacks into the ones it has, here the pad's speaker.
	WaveOut.format_problem = function (format)
		if format.channels < CHANNELS then
			return string.format("channels=%d", format.channels)
		elseif format.speakers and bit.band(format.speakers, SPEAKER_BACK_PAIR) ~= SPEAKER_BACK_PAIR then
			return string.format("speakers=0x%X", format.speakers)
		end

		return nil
	end

	local function quad_format()
		local format = ffi.new("DTDS_WAVEFORMATEXTENSIBLE")
		local base = format.Format

		base.wFormatTag = WAVE_FORMAT_EXTENSIBLE
		base.nChannels = CHANNELS
		base.nSamplesPerSec = RATE
		base.nAvgBytesPerSec = RATE * BLOCK_ALIGN
		base.nBlockAlign = BLOCK_ALIGN
		base.wBitsPerSample = BITS
		base.cbSize = ffi.sizeof("DTDS_WAVEFORMATEXTENSIBLE") - ffi.sizeof("DTDS_WAVEFORMATEX")
		format.wValidBitsPerSample = BITS
		format.dwChannelMask = SPEAKER_QUAD
		format.SubFormat.Data1 = PCM_SUBFORMAT_DATA1
		format.SubFormat.Data2 = 0
		format.SubFormat.Data3 = PCM_SUBFORMAT_DATA3

		for i, value in ipairs(PCM_SUBFORMAT_DATA4) do
			format.SubFormat.Data4[i - 1] = value
		end

		return format
	end

	-- Opens the device as a 4-channel 48 kHz 16-bit stream. Returns the stream, nil, open_ms, or
	-- nil, the error text, open_ms.
	WaveOut.open = function (index)
		local handle = ffi.new("void *[1]")
		local started = now_ms()
		local result = winmm.DTDS_waveOutOpen(handle, index, quad_format(), 0, 0, CALLBACK_NULL)
		local open_ms = now_ms() - started

		if result ~= 0 then
			return nil, result_text(result), open_ms
		end

		return { handle = handle[0], queue = {}, time = ffi.new("DTDS_MMTIME") }, nil, open_ms
	end

	WaveOut.buffer = function (frames)
		return ffi.new("int16_t[?]", frames * CHANNELS)
	end

	-- Samples played since the device opened, or nil if the driver cannot say.
	WaveOut.position = function (stream)
		if not stream.handle then
			return nil
		end

		local time = stream.time

		time.wType = TIME_SAMPLES

		if winmm.DTDS_waveOutGetPosition(stream.handle, time, ffi.sizeof(time)) ~= 0 then
			return nil
		elseif time.wType == TIME_SAMPLES then
			return time.value
		elseif time.wType == TIME_BYTES then
			return math.floor(time.value / BLOCK_ALIGN)
		end

		return nil
	end

	-- Queues frames of interleaved samples; tag is the caller's label for the item. The item keeps
	-- the samples and the header alive until poll or close unprepares them. Returns the item, or
	-- nil and the error text.
	WaveOut.play = function (stream, samples, frames, tag)
		if not stream.handle then
			return nil, "closed"
		end

		local header = ffi.new("DTDS_WAVEHDR")

		header.lpData = ffi.cast("char *", samples)
		header.dwBufferLength = frames * BLOCK_ALIGN

		local result = winmm.DTDS_waveOutPrepareHeader(stream.handle, header, HEADER_SIZE)

		if result ~= 0 then
			return nil, "prepare " .. result_text(result)
		end

		local item = { tag = tag, samples = samples, header = header, frames = frames }

		item.position_before = WaveOut.position(stream)
		item.written_at = now_ms()
		result = winmm.DTDS_waveOutWrite(stream.handle, header, HEADER_SIZE)
		item.write_ms = now_ms() - item.written_at

		if result ~= 0 then
			local unprepared = winmm.DTDS_waveOutUnprepareHeader(stream.handle, header, HEADER_SIZE)

			-- A header still prepared stays in the queue, so close unprepares it before the GC
			-- can free it. It is never marked done, so poll keeps it.
			if unprepared ~= 0 then
				stream.queue[#stream.queue + 1] = item
			end

			return nil, "write " .. result_text(result)
		end

		stream.queue[#stream.queue + 1] = item

		return item
	end

	local NOTHING_FINISHED = {}

	-- Call once per frame. Notes when each item starts playing (start_ms, meaningful while it is
	-- the only item in flight) and when the driver hands it back (done_ms), unprepares the items
	-- handed back and returns them in a list. The returned list must not be changed.
	WaveOut.poll = function (stream)
		if not stream.handle or #stream.queue == 0 then
			return NOTHING_FINISHED
		end

		local position = WaveOut.position(stream)
		local now = now_ms()
		local kept, finished = {}, {}

		for _, item in ipairs(stream.queue) do
			if not item.start_ms and position and item.position_before and position > item.position_before then
				item.start_ms = now - item.written_at
			end

			local done = bit.band(item.header.dwFlags, WHDR_DONE) ~= 0

			if done and not item.done_ms then
				item.done_ms = now - item.written_at
			end

			if done and winmm.DTDS_waveOutUnprepareHeader(stream.handle, item.header, HEADER_SIZE) == 0 then
				finished[#finished + 1] = item
			else
				kept[#kept + 1] = item
			end
		end

		stream.queue = kept

		return finished
	end

	-- Stops playback at once, unprepares every item and closes the device. The stream can never be
	-- used again afterwards, whatever the result. If an item stays prepared or the device stays
	-- open, one entry goes into leak_table with the handle, those items and winmm itself: leak_table
	-- must outlive this module (a persistent table), so neither the GC nor a mod reload can free
	-- memory the driver may still read, or unload winmm under an open device.
	-- Returns the number of items left prepared and the close result text.
	WaveOut.close = function (stream, leak_table)
		local handle = stream.handle

		if not handle then
			return 0, "none"
		end

		stream.handle = nil

		local reset = winmm.DTDS_waveOutReset(handle)
		local stuck = {}

		for _, item in ipairs(stream.queue) do
			if winmm.DTDS_waveOutUnprepareHeader(handle, item.header, HEADER_SIZE) ~= 0 then
				stuck[#stuck + 1] = item
			end
		end

		stream.queue = {}

		local result = winmm.DTDS_waveOutClose(handle)

		if #stuck > 0 or result ~= 0 then
			leak_table[#leak_table + 1] = {
				handle = handle,
				items = stuck,
				winmm = winmm,
				reset = result_text(reset),
				close = result_text(result),
			}
		end

		return #stuck, result_text(result)
	end

	return WaveOut
end
