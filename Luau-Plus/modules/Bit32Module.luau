--!strict
--!native

local Bit32Module = {}

local MASK32 = 0xFFFFFFFF
local TWO_POW_32 = 4294967296

-- Truncates a number to an unsigned 32-bit integer (two's complement for negatives).
local function u32(x: number): number
	if x ~= x or x == math.huge or x == -math.huge then
		return 0
	end
	local t = if x >= 0 then math.floor(x) else math.ceil(x)
	return t % TWO_POW_32
end

--------------------------------------------------------------------------------
-- Rotations & Byte Swaps (Endianness)
--------------------------------------------------------------------------------

function Bit32Module.rotl(x: number, disp: number): number
	local v = u32(x)
	local s = math.floor(disp) % 32
	if s == 0 then
		return v
	end
	return bit32.bor(bit32.lshift(v, s), bit32.rshift(v, 32 - s))
end

function Bit32Module.rotr(x: number, disp: number): number
	local v = u32(x)
	local s = math.floor(disp) % 32
	if s == 0 then
		return v
	end
	return bit32.bor(bit32.rshift(v, s), bit32.lshift(v, 32 - s))
end

function Bit32Module.swap16(x: number): number
	local v = bit32.band(u32(x), 0xFFFF)
	return bit32.bor(bit32.lshift(bit32.band(v, 0x00FF), 8), bit32.rshift(bit32.band(v, 0xFF00), 8))
end

function Bit32Module.swap32(x: number): number
	local v = u32(x)
	local b0 = bit32.band(v, 0x000000FF)
	local b1 = bit32.band(bit32.rshift(v, 8), 0x000000FF)
	local b2 = bit32.band(bit32.rshift(v, 16), 0x000000FF)
	local b3 = bit32.band(bit32.rshift(v, 24), 0x000000FF)
	return bit32.bor(bit32.lshift(b0, 24), bit32.lshift(b1, 16), bit32.lshift(b2, 8), b3)
end

--------------------------------------------------------------------------------
-- Bit Counting, Scanning & Parity
--------------------------------------------------------------------------------

function Bit32Module.popcount(x: number): number
	local v = u32(x)
	v = v - bit32.band(bit32.rshift(v, 1), 0x55555555)
	v = bit32.band(v, 0x33333333) + bit32.band(bit32.rshift(v, 2), 0x33333333)
	v = bit32.band(v + bit32.rshift(v, 4), 0x0F0F0F0F)
	-- v <= 0x08080808 here, so v * 0x01010101 stays below 2^53 and is exact.
	return bit32.band(v * 0x01010101, MASK32) // 16777216
end

function Bit32Module.bitWidth(x: number): number
	local v = u32(x)
	if v == 0 then
		return 0
	end
	local msb = 0
	if bit32.band(v, 0xFFFF0000) ~= 0 then
		msb += 16
		v = bit32.rshift(v, 16)
	end
	if bit32.band(v, 0x0000FF00) ~= 0 then
		msb += 8
		v = bit32.rshift(v, 8)
	end
	if bit32.band(v, 0x000000F0) ~= 0 then
		msb += 4
		v = bit32.rshift(v, 4)
	end
	if bit32.band(v, 0x0000000C) ~= 0 then
		msb += 2
		v = bit32.rshift(v, 2)
	end
	if bit32.band(v, 0x00000002) ~= 0 then
		msb += 1
	end
	return msb + 1
end

-- Number of leading zero bits (32 for zero). Fixed: the old formula was wrong
-- for every input (e.g. clz(1) returned 62 instead of 31).
function Bit32Module.clz(x: number): number
	local v = u32(x)
	if v == 0 then
		return 32
	end
	return 32 - Bit32Module.bitWidth(v)
end

function Bit32Module.ctz(x: number): number
	local v = u32(x)
	if v == 0 then
		return 32
	end
	return bit32.countrz(v)
end

function Bit32Module.parity(x: number): number
	return Bit32Module.popcount(x) % 2
end

function Bit32Module.reverseBits(x: number): number
	local v = u32(x)
	v = bit32.bor(bit32.lshift(bit32.band(v, 0x55555555), 1), bit32.rshift(bit32.band(v, 0xAAAAAAAA), 1))
	v = bit32.bor(bit32.lshift(bit32.band(v, 0x33333333), 2), bit32.rshift(bit32.band(v, 0xCCCCCCCC), 2))
	v = bit32.bor(bit32.lshift(bit32.band(v, 0x0F0F0F0F), 4), bit32.rshift(bit32.band(v, 0xF0F0F0F0), 4))
	return Bit32Module.swap32(v)
end

--------------------------------------------------------------------------------
-- Single-Bit, Mask & Bit-Field Helpers
--------------------------------------------------------------------------------

local function checkBitIndex(bitIndex: number)
	assert(bitIndex >= 0 and bitIndex < 32 and bitIndex % 1 == 0, "bitIndex must be an integer in 0..31")
end

function Bit32Module.getBit(x: number, bitIndex: number): boolean
	checkBitIndex(bitIndex)
	return bit32.band(u32(x), bit32.lshift(1, bitIndex)) ~= 0
end

function Bit32Module.setBit(x: number, bitIndex: number, enabled: boolean?): number
	checkBitIndex(bitIndex)
	local state = if enabled ~= nil then enabled else true
	local mask = bit32.lshift(1, bitIndex)
	if state then
		return bit32.bor(u32(x), mask)
	end
	return bit32.band(u32(x), bit32.bnot(mask))
end

function Bit32Module.toggleBit(x: number, bitIndex: number): number
	checkBitIndex(bitIndex)
	return bit32.bxor(u32(x), bit32.lshift(1, bitIndex))
end

function Bit32Module.packFields(fields: { { value: number, width: number } }): number
	local acc = 0
	local bitOffset = 0

	for i = 1, #fields do
		local entry = fields[i]
		local width = entry.width
		assert(width >= 0 and width <= 32 and width % 1 == 0, "field width must be an integer in 0..32")
		assert(bitOffset + width <= 32, "packed fields exceed 32 bits")

		if width > 0 then
			local fieldMask = if width == 32 then MASK32 else (bit32.lshift(1, width) - 1)
			local clamped = bit32.band(u32(entry.value), fieldMask)
			acc = bit32.bor(acc, bit32.lshift(clamped, bitOffset))
			bitOffset += width
		end
	end

	return acc
end

function Bit32Module.unpackFields(packed: number, widths: { number }): { number }
	local out: { number } = table.create(#widths) :: { number }
	local value = u32(packed)
	local bitOffset = 0

	for i = 1, #widths do
		local width = widths[i]
		assert(width >= 0 and width <= 32 and width % 1 == 0, "field width must be an integer in 0..32")
		assert(bitOffset + width <= 32, "unpacked fields exceed 32 bits")

		if width == 0 then
			out[i] = 0
		else
			out[i] = bit32.extract(value, bitOffset, width)
			bitOffset += width
		end
	end

	return out
end

-- Interprets the low `bitWidth` bits of `value` as a two's-complement signed
-- integer and returns it as an ordinary (possibly negative) number.
-- Fixed: the old version returned unsigned 32-bit patterns (e.g. 0xFFFFFF80)
-- and was inconsistent between widths.
function Bit32Module.signExtend(value: number, bitWidth: number): number
	assert(bitWidth >= 1 and bitWidth <= 32 and bitWidth % 1 == 0, "bitWidth must be an integer in 1..32")
	local v = u32(value)
	if bitWidth < 32 then
		v = v % (2 ^ bitWidth)
	end
	local signLimit = 2 ^ (bitWidth - 1)
	if v >= signLimit then
		return v - 2 ^ bitWidth
	end
	return v
end

function Bit32Module.isPowerOfTwo(x: number): boolean
	if x ~= x or x < 1 or x >= TWO_POW_32 or x % 1 ~= 0 then
		return false
	end
	return bit32.band(x, x - 1) == 0
end

-- Smallest power of two >= x. Saturates at 2^31 (the largest 32-bit power of
-- two). Fixed: values above 2^32 used to wrap and fractional values rounded down.
function Bit32Module.nextPowerOfTwo(x: number): number
	if x ~= x or x <= 1 then
		return 1
	end
	if x >= 0x80000000 then
		return 0x80000000
	end
	local v = math.ceil(x) - 1
	v = bit32.bor(v, bit32.rshift(v, 1))
	v = bit32.bor(v, bit32.rshift(v, 2))
	v = bit32.bor(v, bit32.rshift(v, 4))
	v = bit32.bor(v, bit32.rshift(v, 8))
	v = bit32.bor(v, bit32.rshift(v, 16))
	return v + 1
end

return Bit32Module
