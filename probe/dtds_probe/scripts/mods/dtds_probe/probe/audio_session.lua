-- Stage 0 probe, G0-15: the volumes Windows applies to the haptics stream. Haptics leave through
-- the pad's USB audio device, so the device's endpoint volume and the volume of this process's
-- audio session on it scale the vibration (the Volume Mixer keeps one per app and device), and
-- communications ducking may lower it further. Read through Core Audio COM with LuaJIT FFI. Only
-- system DLLs are called and no setting is written, but reading the process's default session
-- creates it if the process has none on the device yet, so the probe reads while its stream is
-- open. Other processes' sessions are counted, never named.
--
-- Returns a factory: function (ffi, now_ms) -> AudioSession. Errors if ole32.dll or advapi32.dll
-- cannot load.

local CDEF = [[
typedef struct { uint32_t Data1; uint16_t Data2; uint16_t Data3; uint8_t Data4[8]; } DTDS_COM_GUID;
int32_t DTDS_CoInitializeEx(void *reserved, uint32_t model) __asm__("CoInitializeEx");
void DTDS_CoUninitialize(void) __asm__("CoUninitialize");
int32_t DTDS_CoCreateInstance(const DTDS_COM_GUID *clsid, void *outer, uint32_t context, const DTDS_COM_GUID *iid, void **object) __asm__("CoCreateInstance");
uint32_t DTDS_COM_GetCurrentProcessId(void) __asm__("GetCurrentProcessId");
int32_t DTDS_COM_RegGetValueW(void *key, const uint16_t *subkey, const uint16_t *value, uint32_t flags, uint32_t *type, void *data, uint32_t *size) __asm__("RegGetValueW");
typedef uint32_t (*DTDS_COM_RELEASE)(void *self);
typedef int32_t (*DTDS_COM_QUERY)(void *self, const DTDS_COM_GUID *iid, void **object);
typedef int32_t (*DTDS_COM_GET_DEVICE)(void *self, const uint16_t *id, void **device);
typedef int32_t (*DTDS_COM_ACTIVATE)(void *self, const DTDS_COM_GUID *iid, uint32_t context, void *params, void **object);
typedef int32_t (*DTDS_COM_GET_SIMPLE_VOLUME)(void *self, const DTDS_COM_GUID *session, uint32_t flags, void **volume);
typedef int32_t (*DTDS_COM_GET_OBJECT)(void *self, void **object);
typedef int32_t (*DTDS_COM_GET_AT)(void *self, int32_t index, void **object);
typedef int32_t (*DTDS_COM_GET_FLOAT)(void *self, float *value);
typedef int32_t (*DTDS_COM_GET_INT)(void *self, int32_t *value);
typedef int32_t (*DTDS_COM_GET_UINT)(void *self, uint32_t *value);
]]

local COINIT_APARTMENTTHREADED = 0x2
local RPC_E_CHANGED_MODE = -2147417850 -- 0x80010106: COM already runs in the other model here
local CLSCTX_ALL = 0x17
local SESSION_ACTIVE = 1
local STATE_NAMES = { [0] = "inactive", [1] = "active", [2] = "expired" }

local CLSID_DEVICE_ENUMERATOR = "BCDE0395-E52F-467C-8E3D-C4579291692E"
local IID_DEVICE_ENUMERATOR = "A95664D2-9614-4F35-A746-DE8DB63617E6"
local IID_ENDPOINT_VOLUME = "5CDF2C82-841E-4546-9722-0CF74078229A"
local IID_SESSION_MANAGER2 = "77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"
local IID_SESSION_CONTROL2 = "BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D"
local IID_SIMPLE_VOLUME = "87CE5498-68D6-44E5-9215-6DA47EF883D8"

-- Vtable slots. IUnknown: QueryInterface 0, Release 2.
local SLOT = {
	query = 0,
	release = 2,
	get_device = 5, -- IMMDeviceEnumerator::GetDevice
	activate = 3, -- IMMDevice::Activate
	endpoint_level = 9, -- IAudioEndpointVolume::GetMasterVolumeLevelScalar
	endpoint_mute = 15, -- IAudioEndpointVolume::GetMute
	simple_volume = 4, -- IAudioSessionManager::GetSimpleAudioVolume
	session_list = 5, -- IAudioSessionManager2::GetSessionEnumerator
	list_count = 3, -- IAudioSessionEnumerator::GetCount
	list_item = 4, -- IAudioSessionEnumerator::GetSession
	session_state = 3, -- IAudioSessionControl::GetState
	process_id = 14, -- IAudioSessionControl2::GetProcessId
	volume = 4, -- ISimpleAudioVolume::GetMasterVolume
	mute = 6, -- ISimpleAudioVolume::GetMute
}

-- Windows' "when communications activity is detected" choice, Sound control panel.
local HKEY_CURRENT_USER = -2147483647 -- (LONG)0x80000001, sign-extended as Windows expects
local RRF_RT_REG_DWORD = 0x10
local ERROR_FILE_NOT_FOUND = 2
local DUCKING_KEY = "Software\\Microsoft\\Multimedia\\Audio"
local DUCKING_VALUE = "UserDuckingPreference"
local DUCKING_NAMES = { [0] = "mute_others", [1] = "reduce_80", [2] = "reduce_50", [3] = "none" }

return function (ffi, now_ms)
	local bit = rawget(_G, "bit") or require("bit")

	if not pcall(ffi.typeof, "DTDS_COM_GUID") then
		ffi.cdef(CDEF)
	end

	local C = ffi.C
	local ole32 = ffi.load("ole32")
	local advapi32 = ffi.load("advapi32")

	local AudioSession = {}

	local function wide(text)
		local buffer = ffi.new("uint16_t[?]", #text + 1)

		for i = 1, #text do
			buffer[i - 1] = text:byte(i)
		end

		return buffer
	end

	local function guid(text)
		local hex = text:gsub("-", "")
		local value = ffi.new("DTDS_COM_GUID")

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
		endpoint_volume = guid(IID_ENDPOINT_VOLUME),
		session_manager2 = guid(IID_SESSION_MANAGER2),
		session_control2 = guid(IID_SESSION_CONTROL2),
		simple_volume = guid(IID_SIMPLE_VOLUME),
	}

	local function method(object, slot, ctype)
		return ffi.cast(ctype, ffi.cast("void ***", object)[0][slot])
	end

	local function check(result, what)
		if result < 0 then
			error(string.format("%s 0x%s", what, bit.tohex(result)), 0)
		end
	end

	-- Every interface taken goes into `held`, released in reverse order when the read ends.
	local function take(held, out)
		local object = out[0]

		held[#held + 1] = object

		return object
	end

	local function release_all(held)
		for i = #held, 1, -1 do
			if held[i] ~= nil then
				method(held[i], SLOT.release, "DTDS_COM_RELEASE")(held[i])
			end
		end
	end

	local function query(object, iid, held, out)
		if method(object, SLOT.query, "DTDS_COM_QUERY")(object, iid, out) < 0 then
			return nil
		end

		return take(held, out)
	end

	local function simple_levels(simple)
		local volume = ffi.new("float[1]")
		local mute = ffi.new("int32_t[1]")

		check(method(simple, SLOT.volume, "DTDS_COM_GET_FLOAT")(simple, volume), "session volume")
		check(method(simple, SLOT.mute, "DTDS_COM_GET_INT")(simple, mute), "session mute")

		return volume[0], mute[0] ~= 0
	end

	-- Adds one session to the result: this process's sessions with their levels, others counted.
	local function add_session(control, own_pid, result, held)
		local out = ffi.new("void *[1]")
		local state = ffi.new("int32_t[1]")
		local pid = ffi.new("uint32_t[1]")
		local state_ok = method(control, SLOT.session_state, "DTDS_COM_GET_INT")(control, state) >= 0
		local state_name = state_ok and (STATE_NAMES[state[0]] or tostring(state[0])) or "unknown"

		local control2 = query(control, GUIDS.session_control2, held, out)
		local own = control2 ~= nil and method(control2, SLOT.process_id, "DTDS_COM_GET_UINT")(control2, pid) >= 0
			and pid[0] == own_pid

		if not own then
			result.others = result.others + 1
			result.others_active = result.others_active + (state_ok and state[0] == SESSION_ACTIVE and 1 or 0)

			return
		end

		local simple = query(control, GUIDS.simple_volume, held, out)

		if simple then
			local volume, mute = simple_levels(simple)

			result.sessions[#result.sessions + 1] = { volume = volume, mute = mute, state = state_name }
		end
	end

	local function add_sessions(manager, result, held)
		local out = ffi.new("void *[1]")
		local count = ffi.new("int32_t[1]")
		local own_pid = C.DTDS_COM_GetCurrentProcessId()

		check(method(manager, SLOT.session_list, "DTDS_COM_GET_OBJECT")(manager, out), "session list")

		local list = take(held, out)

		check(method(list, SLOT.list_count, "DTDS_COM_GET_INT")(list, count), "session count")

		for index = 0, count[0] - 1 do
			if method(list, SLOT.list_item, "DTDS_COM_GET_AT")(list, index, out) >= 0 then
				add_session(take(held, out), own_pid, result, held)
			end
		end
	end

	local function read_levels(endpoint_id, held)
		local out = ffi.new("void *[1]")
		local level = ffi.new("float[1]")
		local mute = ffi.new("int32_t[1]")
		local result = { sessions = {}, others = 0, others_active = 0 }

		check(ole32.DTDS_CoCreateInstance(GUIDS.enumerator_class, nil, CLSCTX_ALL, GUIDS.enumerator, out), "device enumerator")

		local enumerator = take(held, out)

		check(method(enumerator, SLOT.get_device, "DTDS_COM_GET_DEVICE")(enumerator, endpoint_id, out), "device")

		local device = take(held, out)

		check(method(device, SLOT.activate, "DTDS_COM_ACTIVATE")(device, GUIDS.endpoint_volume, CLSCTX_ALL, nil, out), "endpoint volume")

		local endpoint = take(held, out)

		check(method(endpoint, SLOT.endpoint_level, "DTDS_COM_GET_FLOAT")(endpoint, level), "endpoint level")
		check(method(endpoint, SLOT.endpoint_mute, "DTDS_COM_GET_INT")(endpoint, mute), "endpoint mute")
		result.endpoint, result.endpoint_mute = level[0], mute[0] ~= 0

		check(method(device, SLOT.activate, "DTDS_COM_ACTIVATE")(device, GUIDS.session_manager2, CLSCTX_ALL, nil, out), "session manager")

		local manager = take(held, out)

		-- The process's default session on this device, which waveOut streams join.
		check(method(manager, SLOT.simple_volume, "DTDS_COM_GET_SIMPLE_VOLUME")(manager, nil, 0, out), "default session")
		result.own, result.own_mute = simple_levels(take(held, out))

		add_sessions(manager, result, held)

		return result
	end

	-- Levels on the device with this endpoint ID (wide string): { endpoint, endpoint_mute, own,
	-- own_mute, sessions = { { volume, mute, state } } (this process), others, others_active, ms },
	-- or nil and why. own is the default session, the one this probe's waveOut stream plays in.
	AudioSession.levels = function (endpoint_id)
		local started = now_ms()
		local init = ole32.DTDS_CoInitializeEx(nil, COINIT_APARTMENTTHREADED)

		if init < 0 and init ~= RPC_E_CHANGED_MODE then
			return nil, "CoInitializeEx 0x" .. bit.tohex(init)
		end

		local held = {}
		local ok, result = pcall(read_levels, endpoint_id, held)

		release_all(held)

		if init >= 0 then
			ole32.DTDS_CoUninitialize()
		end

		if not ok then
			return nil, tostring(result)
		end

		result.ms = now_ms() - started

		return result
	end

	-- Windows' communications ducking choice: "mute_others", "reduce_80", "reduce_50", "none", or
	-- "default" (never chosen, which Windows treats as reduce_80). nil and why if unreadable.
	AudioSession.ducking = function ()
		local data = ffi.new("uint32_t[1]")
		local size = ffi.new("uint32_t[1]", 4)
		local root = ffi.cast("void *", ffi.cast("intptr_t", HKEY_CURRENT_USER))
		local result = advapi32.DTDS_COM_RegGetValueW(root, wide(DUCKING_KEY), wide(DUCKING_VALUE), RRF_RT_REG_DWORD, nil, data, size)

		if result == ERROR_FILE_NOT_FOUND then
			return "default"
		elseif result ~= 0 then
			return nil, "registry error " .. result
		end

		return DUCKING_NAMES[data[0]] or ("value " .. data[0])
	end

	return AudioSession
end
