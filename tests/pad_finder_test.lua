-- Tests for finding and opening the USB pad (shared/pad_finder.lua), against a scripted HID module.
-- Run: luajit tests/pad_finder_test.lua

local t = dofile((arg[0]:gsub("\\", "/"):match("^(.*)/[^/]+$") or ".") .. "/support/harness.lua")("pad_finder")
local make_finder = dofile(t.root .. "/shared/pad_finder.lua")
local make_fake_hid = dofile(t.root .. "/tests/support/fake_hid.lua")

local USB = { bluetooth = false, model = "DualSense" }
local BLUETOOTH = { bluetooth = true, model = "DualSense" }

local function setup(setupapi, cfgmgr)
	local fake = make_fake_hid()

	fake.setupapi, fake.cfgmgr = setupapi, cfgmgr

	return fake, make_finder(fake.hid)
end

-- The usual case: SetupAPI lists the pad, cfgmgr32 is never asked.
do
	local fake, finder = setup({ BLUETOOTH, USB }, {})
	local pad, info = finder.open()

	t.check(pad ~= nil and pad.device == USB, "setupapi: the USB pad is opened, not the Bluetooth one")
	t.eq(info.found_by, "setupapi", "setupapi: found_by")
	t.eq(info.setupapi.pads, 2, "setupapi: list size is reported")
	t.eq(info.setupapi.interfaces, 20, "setupapi: interface count is reported")
	t.eq(fake.cfgmgr_enumerations, 0, "setupapi: the second list is not read")
	t.check(info.reason == nil, "setupapi: no failure reason")
end

-- Steam Input hides the pad from SetupAPI: the second list finds it.
do
	local fake, finder = setup({}, { USB })
	local pad, info = finder.open()

	t.check(pad ~= nil and pad.device == USB, "hidden: opened through the second list")
	t.eq(info.found_by, "cfgmgr", "hidden: found_by")
	t.eq(info.cfgmgr.pads, 1, "hidden: second list size is reported")
	t.eq(fake.cfgmgr_enumerations, 1, "hidden: the second list is read once")
end

-- No pad anywhere.
do
	local fake, finder = setup({}, {})
	local pad, info = finder.open()

	t.check(pad == nil, "absent: nothing opened")
	t.eq(info.reason, "absent", "absent: reason")
	t.eq(fake.opens, 0, "absent: no open attempt")
	t.check(info.devices ~= nil, "absent: the SetupAPI list is handed back")
end

-- Bluetooth only, in either list.
do
	local _, finder = setup({ BLUETOOTH }, {})
	local pad, info = finder.open()

	t.check(pad == nil, "bluetooth: nothing opened")
	t.eq(info.reason, "bluetooth", "bluetooth: reason")

	_, finder = setup({}, { BLUETOOTH })
	pad, info = finder.open()

	t.eq(info.reason, "bluetooth", "bluetooth in the second list only: reason")
end

-- The first list fails: the second one is still asked.
do
	local fake, finder = setup(false, { USB })
	local pad, info = finder.open()

	t.check(pad ~= nil and pad.device == USB, "first list fails: the pad is opened through the second list")
	t.eq(info.found_by, "cfgmgr", "first list fails: found_by")
	t.check(info.setupapi == nil, "first list fails: no SetupAPI counts")
	t.check(info.setupapi_error:find("SetupDiGetClassDevsW", 1, true) ~= nil, "first list fails: its error text is kept", info.setupapi_error)
	t.eq(fake.cfgmgr_enumerations, 1, "first list fails: the second list is read")
	t.eq(#info.devices, 0, "first list fails: the device list is empty, not missing")

	_, finder = setup(false, {})
	pad, info = finder.open()

	t.check(pad == nil, "first list fails, second is empty: nothing opened")
	t.eq(info.reason, "absent", "first list fails, second is empty: absent")
	t.check(info.setupapi_error ~= nil, "first list fails, second is empty: the error text is kept")

	_, finder = setup(false, { BLUETOOTH })
	pad, info = finder.open()

	t.eq(info.reason, "bluetooth", "first list fails, second has a Bluetooth pad: bluetooth")
end

-- Neither list can be read.
do
	local _, finder = setup(false, false)
	local pad, info = finder.open()

	t.check(pad == nil, "no list readable: nothing opened")
	t.eq(info.reason, "enumerate", "no list readable: reason")
	t.check(info.error:find("SetupDiGetClassDevsW", 1, true) ~= nil, "no list readable: the first error is the error", info.error)
	t.check(info.cfgmgr_error:find("cfgmgr32", 1, true) ~= nil, "no list readable: the second error is kept too", info.cfgmgr_error)
end

-- The second list fails or raises: treated as "not found there".
do
	local _, finder = setup({}, false)
	local pad, info = finder.open()

	t.check(pad == nil and info.reason == "absent", "second list unavailable: absent")
	t.check(info.cfgmgr_error:find("cfgmgr32", 1, true) ~= nil, "second list unavailable: error text is kept", info.cfgmgr_error)

	_, finder = setup({ BLUETOOTH }, "raise")
	pad, info = finder.open()

	t.check(pad == nil and info.reason == "bluetooth", "second list raises: the first list still decides")
	t.check(info.cfgmgr_error:find("exploded", 1, true) ~= nil, "second list raises: error text is kept", info.cfgmgr_error)
end

-- Found, but it does not open.
do
	local fake, finder = setup({ USB }, {})

	fake.open_error = { reason = "open", error = 5 }

	local pad, info = finder.open()

	t.check(pad == nil, "open failure: no pad")
	t.eq(info.reason, "open", "open failure: reason")
	t.eq(info.open_error.error, 5, "open failure: the error is handed back")
	t.eq(info.found_by, "setupapi", "open failure: where it was found is kept")
end

-- find() opens nothing.
do
	local fake, finder = setup({ USB }, {})
	local device, info = finder.find()

	t.check(device == USB and info.found_by == "setupapi", "find: returns the device")
	t.eq(fake.opens, 0, "find: opens nothing")
end

-- summary(): what each list held, in one line without timings, so equal outcomes give equal text.
do
	local _, finder = setup({ BLUETOOTH, USB }, {})
	local _, info = finder.find()

	t.eq(finder.summary(info), "setupapi=2/20 cfgmgr=not read", "summary: found in the first list")

	_, finder = setup({}, { USB })
	_, info = finder.find()

	t.eq(finder.summary(info), "setupapi=0/20 cfgmgr=1/20", "summary: found in the second list")

	_, finder = setup(false, "raise")
	_, info = finder.find()

	t.eq(finder.summary(info), "setupapi=error(SetupDiGetClassDevsW error 5) cfgmgr=error(cfgmgr32 exploded)", "summary: errors")

	local first = finder.summary(info)

	_, info = finder.find()

	t.eq(finder.summary(info), first, "summary: the same outcome gives the same text")
end

t.finish()
