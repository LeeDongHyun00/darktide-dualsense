-- The 32-bit id Wwise gives a name (an event, a game parameter, a switch): FNV-1 over the
-- lower-cased name. The game's Lua passes names; the sound banks only hold these ids.
--
-- Returns id(name) -> number in 0 .. 2^32-1.

local bit = rawget(_G, "bit") or require("bit")
local bxor = bit.bxor

local OFFSET_BASIS = 2166136261
local WORD = 2 ^ 32
-- The FNV prime 16777619 is 2^24 + 0x193; multiplying in two parts keeps every step exact in a
-- Lua number.
local PRIME_LOW, PRIME_SHIFT, BYTE = 0x193, 2 ^ 24, 256

return function (name)
	local hash = OFFSET_BASIS
	local lower = name:lower()

	for i = 1, #lower do
		hash = ((hash % BYTE) * PRIME_SHIFT + hash * PRIME_LOW) % WORD
		hash = bxor(hash, lower:byte(i)) % WORD
	end

	return hash
end
