-- Stage 0 probe, G0-15: the haptics stream as a WASAPI raw stream, reached with LuaJIT FFI. Only
-- system DLLs are called.
--
-- On the test PC Windows' audio enhancements on the pad's output run an automatic level control
-- on every ordinary stream, winmm's included. Measured with the pad's accelerometer outside the
-- game (2026-12-10): a 4% tone at 150 Hz came out about 14 times stronger than without it,
-- every step from 16% up came out about equally strong, and after a full-scale tone the next
-- ones stayed weaker for seconds. A raw stream (AUDCLNT_STREAMOPTIONS_RAW) skips the
-- enhancements while the device stays shared, so the game, voice chat and Windows keep using it.
-- Windows' volumes still apply. Raw needs the endpoint to offer it; open fails when it does not.
--
-- Used like wave_out: open, play (queues an item), poll once per frame (writes queued frames as
-- room frees up and returns the items that finished), position, close. The audio engine copies
-- frames when they are written, so no buffer has to outlive close.
--
-- Returns a factory: function (ffi, now_ms) -> Wasapi. Errors if ole32.dll cannot load.

local CDEF = [[
typedef struct { uint32_t Data1; uint16_t Data2; uint16_t Data3; uint8_t Data4[8]; } DTDS_WASAPI_GUID;
#pragma pack(push, 1)
typedef struct {
	uint16_t wFormatTag;
	uint16_t nChannels;
	uint32_t nSamplesPerSec;
	uint32_t nAvgBytesPerSec;
	uint16_t nBlockAlign;
	uint16_t wBitsPerSample;
	uint16_t cbSize;
	uint16_t wValidBitsPerSample;
	uint32_t dwChannelMask;
	DTDS_WASAPI_GUID SubFormat;
} DTDS_WASAPI_FORMAT;
#pragma pack(pop)
typedef struct { uint32_t cbSize; int32_t bIsOffload; int32_t eCategory; int32_t Options; } DTDS_WASAPI_PROPERTIES;
int32_t DTDS_WASAPI_CoInitializeEx(void *reserved, uint32_t model) __asm__("CoInitializeEx");
void DTDS_WASAPI_CoUninitialize(void) __asm__("CoUninitialize");
int32_t DTDS_WASAPI_CoCreateInstance(const DTDS_WASAPI_GUID *clsid, void *outer, uint32_t context, const DTDS_WASAPI_GUID *iid, void **object) __asm__("CoCreateInstance");
typedef uint32_t (*DTDS_WASAPI_RELEASE)(void *self);
typedef int32_t (*DTDS_WASAPI_GET_DEVICE)(void *self, const uint16_t *id, void **device);
typedef int32_t (*DTDS_WASAPI_ACTIVATE)(void *self, const DTDS_WASAPI_GUID *iid, uint32_t context, void *params, void **object);
typedef int32_t (*DTDS_WASAPI_SET_PROPERTIES)(void *self, const DTDS_WASAPI_PROPERTIES *properties);
typedef int32_t (*DTDS_WASAPI_INITIALIZE)(void *self, int32_t share_mode, uint32_t flags, int64_t duration, int64_t period, const DTDS_WASAPI_FORMAT *format, const DTDS_WASAPI_GUID *session);
typedef int32_t (*DTDS_WASAPI_GET_UINT)(void *self, uint32_t *value);
typedef int32_t (*DTDS_WASAPI_GET_SERVICE)(void *self, const DTDS_WASAPI_GUID *iid, void **object);
typedef int32_t (*DTDS_WASAPI_CALL)(void *self);
typedef int32_t (*DTDS_WASAPI_GET_BUFFER)(void *self, uint32_t frames, uint8_t **data);
typedef int32_t (*DTDS_WASAPI_RELEASE_BUFFER)(void *self, uint32_t frames, uint32_t flags);
]]

local CHANNELS = 4
local RATE = 48000
local BITS = 16
local BLOCK_ALIGN = CHANNELS * BITS / 8
local WAVEFORMATEX_SIZE = 18 -- the part of the format before cbSize's extra bytes
local WAVE_FORMAT_EXTENSIBLE = 0xFFFE
local SPEAKER_QUAD = 0x33 -- front left, front right, back left, back right
local PCM_SUBFORMAT = "00000001-0000-0010-8000-00AA00389B71"

local COINIT_APARTMENTTHREADED = 0x2
local RPC_E_CHANGED_MODE = -2147417850 -- 0x80010106: COM already runs in the other model here
local CLSCTX_ALL = 0x17
local SHARE_MODE_SHARED = 0
-- AUTOCONVERTPCM | SRC_DEFAULT_QUALITY: the engine converts the 16-bit frames to its own format.
local STREAM_FLAGS = 0x88000000
local STREAM_OPTION_RAW = 0x1
local CATEGORY_OTHER = 0
-- 1 s of room: a pattern is written whole when it fits, and a game frame that stalls for less
-- than the rest of the buffer does not starve the device.
local BUFFER_DURATION = 10000000 -- 100 ns units

local CLSID_DEVICE_ENUMERATOR = "BCDE0395-E52F-467C-8E3D-C4579291692E"
local IID_DEVICE_ENUMERATOR = "A95664D2-9614-4F35-A746-DE8DB63617E6"
local IID_AUDIO_CLIENT2 = "726778CD-F60A-4EDA-82DE-E47610CD78AA"
local IID_RENDER_CLIENT = "F294ACFC-3146-4483-A7BF-ADDCA7C260E2"

-- Vtable slots. IUnknown: Release 2.
local SLOT = {
	release = 2,
	get_device = 5, -- IMMDeviceEnumerator::GetDevice
	activate = 3, -- IMMDevice::Activate
	initialize = 3, -- IAudioClient::Initialize
	buffer_size = 4, -- IAudioClient::GetBufferSize
	padding = 6, -- IAudioClient::GetCurrentPadding
	start = 10, -- IAudioClient::Start
	stop = 11, -- IAudioClient::Stop
	get_service = 14, -- IAudioClient::GetService
	set_properties = 16, -- IAudioClient2::SetClientProperties
	get_buffer = 3, -- IAudioRenderClient::GetBuffer
	release_buffer = 4, -- IAudioRenderClient::ReleaseBuffer
}

local RESULT_NAMES = {
	["80070490"] = "E_NOTFOUND",
	["88890004"] = "AUDCLNT_E_DEVICE_INVALIDATED",
	["88890008"] = "AUDCLNT_E_UNSUPPORTED_FORMAT",
	["8889000a"] = "AUDCLNT_E_DEVICE_IN_USE",
	["88890027"] = "AUDCLNT_E_RAW_MODE_UNSUPPORTED",
}

return function (ffi, now_ms)
	local bit = rawget(_G, "bit") or require("bit")

	if not pcall(ffi.typeof, "DTDS_WASAPI_GUID") then
		ffi.cdef(CDEF)
	end

	local ole32 = ffi.load("ole32")

	local Wasapi = {
		CHANNELS = CHANNELS,
		RATE = RATE,
	}

	local function guid(text)
		local hex = text:gsub("-", "")
		local value = ffi.new("DTDS_WASAPI_GUID")

		value.Data1 = tonumber(hex:sub(1, 8), 16)
		value.Data2 = tonumber(hex:sub(9, 12), 16)
		value.Data3 = tonumber(hex:sub(13, 16), 16)

		for i = 0, 7 do
			value.Data4[i] = tonumber(hex:sub(17 + i * 2, 18 + i * 2), 16)
		end

		return value
	end

	local GUIDS = {
		enumerator_class = guid(CLSID_DEVICE_ENUMERATOR),
		enumerator = guid(IID_DEVICE_ENUMERATOR),
		client2 = guid(IID_AUDIO_CLIENT2),
		render = guid(IID_RENDER_CLIENT),
	}

	local function result_text(result)
		local hex = bit.tohex(result)

		return "0x" .. hex .. (RESULT_NAMES[hex] and (" " .. RESULT_NAMES[hex]) or "")
	end

	Wasapi.result_text = result_text

	local function method(object, slot, ctype)
		return ffi.cast(ctype, ffi.cast("void ***", object)[0][slot])
	end

	local function check(result, what)
		if result < 0 then
			error(what .. " " .. result_text(result), 0)
		end
	end

	-- Every interface taken goes into stream.held, released in reverse order by release_stream.
	local function take(stream, out)
		local object = out[0]

		stream.held[#stream.held + 1] = object

		return object
	end

	local function release_stream(stream)
		for i = #stream.held, 1, -1 do
			if stream.held[i] ~= nil then
				method(stream.held[i], SLOT.release, "DTDS_WASAPI_RELEASE")(stream.held[i])
			end
		end

		stream.held = {}
		stream.client, stream.render = nil, nil

		if stream.com_init then
			stream.com_init = false
			ole32.DTDS_WASAPI_CoUninitialize()
		end
	end

	local function quad_format()
		local format = ffi.new("DTDS_WASAPI_FORMAT")

		format.wFormatTag = WAVE_FORMAT_EXTENSIBLE
		format.nChannels = CHANNELS
		format.nSamplesPerSec = RATE
		format.nAvgBytesPerSec = RATE * BLOCK_ALIGN
		format.nBlockAlign = BLOCK_ALIGN
		format.wBitsPerSample = BITS
		format.cbSize = ffi.sizeof("DTDS_WASAPI_FORMAT") - WAVEFORMATEX_SIZE
		format.wValidBitsPerSample = BITS
		format.dwChannelMask = SPEAKER_QUAD
		format.SubFormat = guid(PCM_SUBFORMAT)

		return format
	end

	local function setup(stream, endpoint_id, raw)
		local out = ffi.new("void *[1]")

		check(ole32.DTDS_WASAPI_CoCreateInstance(GUIDS.enumerator_class, nil, CLSCTX_ALL, GUIDS.enumerator, out), "device enumerator")

		local enumerator = take(stream, out)

		check(method(enumerator, SLOT.get_device, "DTDS_WASAPI_GET_DEVICE")(enumerator, endpoint_id, out), "device")

		local device = take(stream, out)

		check(method(device, SLOT.activate, "DTDS_WASAPI_ACTIVATE")(device, GUIDS.client2, CLSCTX_ALL, nil, out), "audio client")

		local client = take(stream, out)

		if raw then
			local properties = ffi.new("DTDS_WASAPI_PROPERTIES")

			properties.cbSize = ffi.sizeof(properties)
			properties.eCategory = CATEGORY_OTHER
			properties.Options = STREAM_OPTION_RAW
			check(method(client, SLOT.set_properties, "DTDS_WASAPI_SET_PROPERTIES")(client, properties), "raw")
		end

		check(method(client, SLOT.initialize, "DTDS_WASAPI_INITIALIZE")(client, SHARE_MODE_SHARED, STREAM_FLAGS,
			BUFFER_DURATION, 0, quad_format(), nil), "initialize")

		local size = ffi.new("uint32_t[1]")

		check(method(client, SLOT.buffer_size, "DTDS_WASAPI_GET_UINT")(client, size), "buffer size")
		check(method(client, SLOT.get_service, "DTDS_WASAPI_GET_SERVICE")(client, GUIDS.render, out), "render client")
		stream.render = take(stream, out)
		stream.client, stream.size = client, tonumber(size[0])
	end

	-- Opens the endpoint with this ID (NUL-terminated wide string) as a shared 4-channel 48 kHz
	-- 16-bit stream, raw if asked. COM stays initialized on this thread until close. Returns the
	-- stream, nil, open_ms, or nil, the error text, open_ms.
	Wasapi.open = function (endpoint_id, raw)
		local started = now_ms()
		local init = ole32.DTDS_WASAPI_CoInitializeEx(nil, COINIT_APARTMENTTHREADED)

		if init < 0 and init ~= RPC_E_CHANGED_MODE then
			return nil, "CoInitializeEx " .. result_text(init), now_ms() - started
		end

		local stream = {
			held = {},
			com_init = init >= 0,
			raw = raw == true,
			queue = {},
			written = 0,
			underruns = 0,
			padding = ffi.new("uint32_t[1]"),
			data = ffi.new("uint8_t *[1]"),
		}
		local ok, err = pcall(setup, stream, endpoint_id, raw)

		if not ok then
			release_stream(stream)
			stream.closed = true

			return nil, tostring(err), now_ms() - started
		end

		return stream, nil, now_ms() - started
	end

	Wasapi.buffer = function (frames)
		return ffi.new("int16_t[?]", frames * CHANNELS)
	end

	Wasapi.buffer_ms = function (stream)
		return stream.size and stream.size * 1000 / RATE or 0
	end

	local function current_padding(stream)
		check(method(stream.client, SLOT.padding, "DTDS_WASAPI_GET_UINT")(stream.client, stream.padding), "padding")

		return tonumber(stream.padding[0])
	end

	-- Writes queued frames, oldest item first, into the room the device has freed.
	local function fill(stream)
		local room = stream.size - current_padding(stream)

		for _, item in ipairs(stream.queue) do
			if room <= 0 then
				break
			end

			local count = math.min(room, item.frames - item.offset)

			if count > 0 then
				check(method(stream.render, SLOT.get_buffer, "DTDS_WASAPI_GET_BUFFER")(stream.render, count, stream.data), "get buffer")
				ffi.copy(stream.data[0], ffi.cast("const uint8_t *", item.samples) + item.offset * BLOCK_ALIGN, count * BLOCK_ALIGN)
				check(method(stream.render, SLOT.release_buffer, "DTDS_WASAPI_RELEASE_BUFFER")(stream.render, count, 0), "release buffer")
				item.first_frame = item.first_frame or stream.written
				item.offset = item.offset + count
				stream.written = stream.written + count
				room = room - count

				if item.offset == item.frames then
					item.last_frame = stream.written
				end
			end
		end
	end

	-- Queues frames of interleaved samples; tag is the caller's label for the item. Writes what
	-- fits at once and starts the stream on the first item. Returns the item, or nil and the error
	-- text. After an error the stream refuses everything but close.
	Wasapi.play = function (stream, samples, frames, tag)
		if stream.closed then
			return nil, "closed"
		elseif stream.failed then
			return nil, stream.failed
		elseif frames <= 0 then
			return nil, "no frames"
		end

		local item = { tag = tag, samples = samples, frames = frames, offset = 0, written_at = now_ms() }

		stream.queue[#stream.queue + 1] = item

		local ok, err = pcall(fill, stream)

		if ok and not stream.started then
			local result = method(stream.client, SLOT.start, "DTDS_WASAPI_CALL")(stream.client)

			ok, err = result >= 0, "start " .. result_text(result)
			stream.started = ok
		end

		item.write_ms = now_ms() - item.written_at

		if not ok then
			stream.failed = tostring(err)

			return nil, stream.failed
		end

		return item
	end

	local function step(stream)
		local padding = current_padding(stream)
		local position = stream.written - padding
		local now = now_ms()
		local kept, finished = {}, {}

		for _, item in ipairs(stream.queue) do
			if not item.start_ms and item.first_frame and position > item.first_frame then
				item.start_ms = now - item.written_at
			end

			if item.last_frame and position >= item.last_frame then
				item.done_ms = now - item.written_at
				finished[#finished + 1] = item
			else
				kept[#kept + 1] = item
			end
		end

		stream.queue = kept

		-- The device ran dry in the middle of an item: a frame came too late to top it up.
		if padding == 0 and kept[1] and kept[1].offset > 0 and kept[1].offset < kept[1].frames then
			stream.underruns = stream.underruns + 1
		end

		-- A top-up that fails still reports the items that finished before it.
		local ok, err = pcall(fill, stream)

		if not ok then
			stream.failed = tostring(err)
		end

		return finished
	end

	local NOTHING_FINISHED = {}

	-- Call once per frame. Tops the device up and returns the items it has taken in full, with
	-- start_ms (write to first frame taken) and done_ms (write to last frame taken) set. On an
	-- error (device unplugged, format changed) sets stream.failed; items whose end the device had
	-- already taken are still returned when the error came while topping up.
	Wasapi.poll = function (stream)
		if stream.closed or stream.failed or #stream.queue == 0 then
			return NOTHING_FINISHED
		end

		local ok, result = pcall(step, stream)

		if not ok then
			stream.failed = tostring(result)

			return NOTHING_FINISHED
		end

		return result
	end

	-- Frames the device has taken since the stream opened, or nil once it is closed or failed.
	Wasapi.position = function (stream)
		if stream.closed or stream.failed then
			return nil
		end

		local ok, padding = pcall(current_padding, stream)

		return ok and stream.written - padding or nil
	end

	-- Stops the stream and releases everything. The stream can never be used again afterwards.
	-- Returns 0 (nothing can leak, kept for wave_out's shape) and the stop result text.
	Wasapi.close = function (stream)
		if stream.closed then
			return 0, "none"
		end

		stream.closed = true

		local result = "ok"

		if stream.started and stream.client ~= nil then
			local stopped = method(stream.client, SLOT.stop, "DTDS_WASAPI_CALL")(stream.client)

			if stopped < 0 then
				result = "stop " .. result_text(stopped)
			end
		end

		release_stream(stream)
		stream.queue = {}

		return 0, result
	end

	return Wasapi
end
