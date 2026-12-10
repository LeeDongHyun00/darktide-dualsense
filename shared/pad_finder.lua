-- Finds the USB DualSense among the HID interfaces of this process, and opens it.
--
-- SetupAPI is asked first. Inside the game Steam Input (or a remapper) can hide the pad from
-- SetupAPI while cfgmgr32, one layer below, still lists it and the pad still opens (stage 0,
-- 2026-12-10), so that list is the second try, also when the first one cannot be read at all.
-- Both lists together cost under 2 ms.
--
-- Returns a factory that takes the hid module (shared/hid.lua).
--
-- info, the second result of find() and open():
--   found_by     "setupapi" or "cfgmgr", when a USB pad was found
--   reason       when none was found or it did not open:
--                "enumerate" (neither list could be read, see error), "absent", "bluetooth"
--                (only a Bluetooth pad is listed) or "open" (see open_error, as hid.open
--                returns it)
--   setupapi, cfgmgr                { interfaces = n, pads = n, ms = n } for each list read
--   setupapi_error, cfgmgr_error    text, for each list that could not be read
--   devices                         everything SetupAPI listed (for hid.missing_reason)

return function (hid)
	local Finder = {}

	Finder.first_usb = function (devices)
		for _, device in ipairs(devices) do
			if not device.bluetooth then
				return device
			end
		end

		return nil
	end

	local function has_bluetooth(devices)
		for _, device in ipairs(devices or {}) do
			if device.bluetooth then
				return true
			end
		end

		return false
	end

	-- Returns device, info or nil, info. Opens nothing.
	Finder.find = function ()
		local info = { devices = {} }
		local devices, total, elapsed = hid.enumerate()

		if devices then
			info.devices = devices
			info.setupapi = { interfaces = total, pads = #devices, ms = elapsed }

			local usb = Finder.first_usb(devices)

			if usb then
				info.found_by = "setupapi"

				return usb, info
			end
		else
			info.setupapi_error = tostring(total)
		end

		local ok, listed, listed_total, listed_elapsed = pcall(hid.enumerate_cfgmgr)

		if ok and listed then
			info.cfgmgr = { interfaces = listed_total, pads = #listed, ms = listed_elapsed }

			local usb = Finder.first_usb(listed)

			if usb then
				info.found_by = "cfgmgr"

				return usb, info
			end
		else
			info.cfgmgr_error = tostring(ok and listed_total or listed)
		end

		if info.setupapi_error and info.cfgmgr_error then
			info.reason, info.error = "enumerate", info.setupapi_error
		else
			info.reason = (has_bluetooth(info.devices) or has_bluetooth(ok and listed or nil)) and "bluetooth" or "absent"
		end

		return nil, info
	end

	-- Returns pad, info or nil, info.
	Finder.open = function ()
		local device, info = Finder.find()

		if not device then
			return nil, info
		end

		local pad, open_error = hid.open(device)

		if not pad then
			info.reason, info.open_error = "open", open_error or {}

			return nil, info
		end

		return pad, info
	end

	local function list_summary(info, name)
		local list, list_error = info[name], info[name .. "_error"]

		if list then
			return string.format("%s=%d/%d", name, list.pads, list.interfaces)
		end

		return name .. "=" .. (list_error and ("error(" .. list_error .. ")") or "not read")
	end

	-- What each list held, as "pads/interfaces", for a log line. It carries no timings, so two
	-- searches with the same outcome give the same text.
	Finder.summary = function (info)
		return list_summary(info, "setupapi") .. " " .. list_summary(info, "cfgmgr")
	end

	return Finder
end
