--!strict
--!native

local BufferModule = {}

export type BitReader = {
	readBit: (self: BitReader) -> number,
	readBits: (self: BitReader, count: number) -> number,
	readSignedBits: (self: BitReader, count: number) -> number,
	readBool: (self: BitReader) -> boolean,
	alignToByte: (self: BitReader) -> (),
	getBitOffset: (self: BitReader) -> number,
	setBitOffset: (self: BitReader, bitOffset: number) -> (),
	remainingBits: (self: BitReader) -> number,
}

export type BitWriter = {
	writeBit: (self: BitWriter, bit: number) -> (),
	writeBits: (self: BitWriter, value: number, count: number) -> (),
	writeSignedBits: (self: BitWriter, value: number, count: number) -> (),
	writeBool: (self: BitWriter, flag: boolean) -> (),
	alignToByte: (self: BitWriter) -> (),
	getBitOffset: (self: BitWriter) -> number,
	getByteLength: (self: BitWriter) -> number,
	toBuffer: (self: BitWriter) -> buffer,
}

local HEX_CHARS = "0123456789ABCDEF"
local MASK32 = 0xFFFFFFFF
local TWO_POW_32 = 4294967296

-- Truncates to an unsigned 32-bit integer (two's complement for negatives).
local function u32(x: number): number
	if x ~= x or x == math.huge or x == -math.huge then
		return 0
	end
	local t = if x >= 0 then math.floor(x) else math.ceil(x)
	return t % TWO_POW_32
end

-- Reinterprets the low `bits` bits of an unsigned value as a signed integer.
local function toSigned(raw: number, bits: number): number
	if raw >= 2 ^ (bits - 1) then
		return raw - 2 ^ bits
	end
	return raw
end

--------------------------------------------------------------------------------
-- Slicing, Concatenation & Search
--------------------------------------------------------------------------------

function BufferModule.clone(b: buffer): buffer
	local len = buffer.len(b)
	local out = buffer.create(len)
	if len > 0 then
		buffer.copy(out, 0, b, 0, len)
	end
	return out
end

function BufferModule.slice(b: buffer, startOffset: number, length: number?): buffer
	local totalLen = buffer.len(b)
	assert(startOffset >= 0 and startOffset <= totalLen, "startOffset out of bounds")
	local start = math.floor(startOffset)
	local maxAvail = totalLen - start
	local copyLen = if length ~= nil then math.clamp(math.floor(length), 0, maxAvail) else maxAvail
	local out = buffer.create(copyLen)
	if copyLen > 0 then
		buffer.copy(out, 0, b, start, copyLen)
	end
	return out
end

function BufferModule.concat(buffers: { buffer }): buffer
	local totalSize = 0
	for i = 1, #buffers do
		totalSize += buffer.len(buffers[i])
	end

	local out = buffer.create(totalSize)
	local cursor = 0
	for i = 1, #buffers do
		local src = buffers[i]
		local len = buffer.len(src)
		if len > 0 then
			buffer.copy(out, cursor, src, 0, len)
			cursor += len
		end
	end
	return out
end

function BufferModule.equals(a: buffer, b: buffer): boolean
	local lenA = buffer.len(a)
	if lenA ~= buffer.len(b) then
		return false
	end
	-- Compare 4 bytes at a time, then the remaining tail bytes.
	local i = 0
	while i + 4 <= lenA do
		if buffer.readu32(a, i) ~= buffer.readu32(b, i) then
			return false
		end
		i += 4
	end
	while i < lenA do
		if buffer.readu8(a, i) ~= buffer.readu8(b, i) then
			return false
		end
		i += 1
	end
	return true
end

function BufferModule.indexOfByte(b: buffer, byteVal: number, startOffset: number?): number?
	local target = bit32.band(u32(byteVal), 0xFF)
	local len = buffer.len(b)
	local start = if startOffset ~= nil then math.max(0, math.floor(startOffset)) else 0
	for i = start, len - 1 do
		if buffer.readu8(b, i) == target then
			return i
		end
	end
	return nil
end

function BufferModule.indexOf(haystack: buffer, needle: buffer, startOffset: number?): number?
	local hLen = buffer.len(haystack)
	local nLen = buffer.len(needle)
	if nLen == 0 then
		local start = if startOffset ~= nil then math.clamp(math.floor(startOffset), 0, hLen) else 0
		return start
	end
	if nLen > hLen then
		return nil
	end

	local start = if startOffset ~= nil then math.max(0, math.floor(startOffset)) else 0
	local lastPossible = hLen - nLen
	local firstByte = buffer.readu8(needle, 0)

	for i = start, lastPossible do
		if buffer.readu8(haystack, i) == firstByte then
			local matched = true
			for j = 1, nLen - 1 do
				if buffer.readu8(haystack, i + j) ~= buffer.readu8(needle, j) then
					matched = false
					break
				end
			end
			if matched then
				return i
			end
		end
	end

	return nil
end

--------------------------------------------------------------------------------
-- VarInt & ZigZag Encoding (Offsets Return Next Byte Offset)
--------------------------------------------------------------------------------

-- Maps a signed int32 to an unsigned value: 0,-1,1,-2,2 -> 0,1,2,3,4
function BufferModule.zigZagEncode32(n: number): number
	local v = u32(n)
	return bit32.bxor(bit32.lshift(v, 1), bit32.arshift(v, 31))
end

-- Fixed: now returns a real signed integer (e.g. 1 -> -1). It used to return
-- the unsigned bit pattern (4294967295), which also broke readVarInt32.
function BufferModule.zigZagDecode32(u: number): number
	local v = u32(u)
	local decoded = bit32.bxor(bit32.rshift(v, 1), if bit32.band(v, 1) == 1 then MASK32 else 0)
	return toSigned(decoded, 32)
end

function BufferModule.writeVarUint32(b: buffer, offset: number, value: number): number
	local v = u32(value)
	local pos = offset
	while true do
		local byteOut = bit32.band(v, 0x7F)
		v = bit32.rshift(v, 7)
		if v ~= 0 then
			buffer.writeu8(b, pos, bit32.bor(byteOut, 0x80))
			pos += 1
		else
			buffer.writeu8(b, pos, byteOut)
			pos += 1
			break
		end
	end
	return pos
end

function BufferModule.readVarUint32(b: buffer, offset: number): (number, number)
	local result = 0
	local shift = 0
	local pos = offset
	local len = buffer.len(b)

	while pos < len do
		local byteVal = buffer.readu8(b, pos)
		pos += 1
		local lowBits = bit32.band(byteVal, 0x7F)
		-- The 5th byte only has room for 4 more bits (28 + 4 = 32).
		assert(shift < 28 or lowBits <= 0x0F, "VarUint32 overflow")
		result = bit32.bor(result, bit32.lshift(lowBits, shift))
		if bit32.band(byteVal, 0x80) == 0 then
			return result, pos
		end
		shift += 7
		assert(shift <= 28, "VarUint32 too long")
	end

	error("Unexpected end of buffer while reading VarUint32")
end

function BufferModule.writeVarInt32(b: buffer, offset: number, value: number): number
	return BufferModule.writeVarUint32(b, offset, BufferModule.zigZagEncode32(value))
end

function BufferModule.readVarInt32(b: buffer, offset: number): (number, number)
	local uVal, nextPos = BufferModule.readVarUint32(b, offset)
	return BufferModule.zigZagDecode32(uVal), nextPos
end

--------------------------------------------------------------------------------
-- Length-Prefixed Strings & Buffers
--------------------------------------------------------------------------------

function BufferModule.writeString16(b: buffer, offset: number, str: string): number
	local len = #str
	assert(len <= 0xFFFF, "String exceeds u16 length limit")
	buffer.writeu16(b, offset, len)
	if len > 0 then
		buffer.writestring(b, offset + 2, str, len)
	end
	return offset + 2 + len
end

function BufferModule.readString16(b: buffer, offset: number): (string, number)
	local len = buffer.readu16(b, offset)
	local str = if len > 0 then buffer.readstring(b, offset + 2, len) else ""
	return str, offset + 2 + len
end

function BufferModule.writeBuffer32(dst: buffer, offset: number, src: buffer): number
	local len = buffer.len(src)
	buffer.writeu32(dst, offset, len)
	if len > 0 then
		buffer.copy(dst, offset + 4, src, 0, len)
	end
	return offset + 4 + len
end

function BufferModule.readBuffer32(src: buffer, offset: number): (buffer, number)
	local len = buffer.readu32(src, offset)
	-- Validate before allocating: a corrupt length must not allocate gigabytes.
	assert(offset + 4 + len <= buffer.len(src), "Length prefix exceeds buffer size")
	local out = buffer.create(len)
	if len > 0 then
		buffer.copy(out, 0, src, offset + 4, len)
	end
	return out, offset + 4 + len
end

--------------------------------------------------------------------------------
-- BitReader & BitWriter (Sub-Byte Bitstreams, LSB-first)
--------------------------------------------------------------------------------

function BufferModule.createBitReader(b: buffer, startBitOffset: number?): BitReader
	local totalBits = buffer.len(b) * 8
	local bitPos = if startBitOffset ~= nil then math.floor(startBitOffset) else 0
	assert(bitPos >= 0 and bitPos <= totalBits, "startBitOffset out of bounds")

	local function readOneBit(): number
		assert(bitPos < totalBits, "BitReader past end of buffer")
		local byteIdx = bitPos // 8
		local bitInByte = bitPos % 8
		bitPos += 1
		return bit32.band(bit32.rshift(buffer.readu8(b, byteIdx), bitInByte), 1)
	end

	local function readUnsigned(count: number): number
		assert(count >= 0 and count <= 32 and count % 1 == 0, "count must be an integer in 0..32")
		if count == 0 then
			return 0
		end
		assert(bitPos + count <= totalBits, "BitReader past end of buffer")
		local value = 0
		for i = 0, count - 1 do
			if readOneBit() == 1 then
				value = bit32.bor(value, bit32.lshift(1, i))
			end
		end
		return value
	end

	local reader: BitReader
	reader = {
		readBit = function(_: BitReader): number
			return readOneBit()
		end,

		readBits = function(_: BitReader, count: number): number
			return readUnsigned(count)
		end,

		-- Fixed: returns a real signed integer (e.g. 4 bits 0b1111 -> -1) rather
		-- than an unsigned 32-bit pattern.
		readSignedBits = function(_: BitReader, count: number): number
			assert(count >= 1 and count <= 32 and count % 1 == 0, "count must be an integer in 1..32")
			return toSigned(readUnsigned(count), count)
		end,

		readBool = function(_: BitReader): boolean
			return readOneBit() == 1
		end,

		alignToByte = function(_: BitReader): ()
			local rem = bitPos % 8
			if rem ~= 0 then
				bitPos = math.min(totalBits, bitPos + (8 - rem))
			end
		end,

		getBitOffset = function(_: BitReader): number
			return bitPos
		end,

		setBitOffset = function(_: BitReader, newOffset: number): ()
			assert(newOffset >= 0 and newOffset <= totalBits and newOffset % 1 == 0, "bitOffset out of bounds")
			bitPos = newOffset
		end,

		remainingBits = function(_: BitReader): number
			return math.max(0, totalBits - bitPos)
		end,
	}

	return reader
end

function BufferModule.createBitWriter(initialCapacityBytes: number?): BitWriter
	local capacity = if initialCapacityBytes ~= nil and initialCapacityBytes >= 1
		then math.floor(initialCapacityBytes)
		else 32
	local storage = buffer.create(capacity)
	local bitPos = 0

	local function ensureBits(neededBits: number)
		local targetBits = bitPos + neededBits
		local neededBytes = (targetBits + 7) // 8
		if neededBytes > buffer.len(storage) then
			local newCap = buffer.len(storage)
			while newCap < neededBytes do
				newCap *= 2
			end
			local grown = buffer.create(newCap)
			buffer.copy(grown, 0, storage, 0, buffer.len(storage))
			storage = grown
		end
	end

	local function writeOneBit(bitVal: number)
		ensureBits(1)
		local byteIdx = bitPos // 8
		local bitInByte = bitPos % 8
		local currentByte = buffer.readu8(storage, byteIdx)
		local mask = bit32.lshift(1, bitInByte)
		local updated = if bit32.band(u32(bitVal), 1) ~= 0
			then bit32.bor(currentByte, mask)
			else bit32.band(currentByte, bit32.bnot(mask))
		buffer.writeu8(storage, byteIdx, updated)
		bitPos += 1
	end

	local function writeUnsigned(value: number, count: number)
		assert(count >= 0 and count <= 32 and count % 1 == 0, "count must be an integer in 0..32")
		if count == 0 then
			return
		end
		ensureBits(count)
		local v = u32(value)
		for i = 0, count - 1 do
			writeOneBit(bit32.rshift(v, i))
		end
	end

	local writer: BitWriter
	writer = {
		writeBit = function(_: BitWriter, bit: number): ()
			writeOneBit(bit)
		end,

		writeBits = function(_: BitWriter, value: number, count: number): ()
			writeUnsigned(value, count)
		end,

		-- Fixed: rejects values that do not fit instead of silently truncating.
		writeSignedBits = function(_: BitWriter, value: number, count: number): ()
			assert(count >= 1 and count <= 32 and count % 1 == 0, "count must be an integer in 1..32")
			assert(value % 1 == 0, "value must be an integer")
			assert(value >= -(2 ^ (count - 1)) and value < 2 ^ (count - 1), "value does not fit in the given bit count")
			writeUnsigned(value, count)
		end,

		writeBool = function(_: BitWriter, flag: boolean): ()
			writeOneBit(if flag then 1 else 0)
		end,

		alignToByte = function(_: BitWriter): ()
			local rem = bitPos % 8
			if rem ~= 0 then
				local padBits = 8 - rem
				ensureBits(padBits)
				for _ = 1, padBits do
					writeOneBit(0)
				end
			end
		end,

		getBitOffset = function(_: BitWriter): number
			return bitPos
		end,

		getByteLength = function(_: BitWriter): number
			return (bitPos + 7) // 8
		end,

		toBuffer = function(_: BitWriter): buffer
			local byteLen = (bitPos + 7) // 8
			local out = buffer.create(byteLen)
			if byteLen > 0 then
				buffer.copy(out, 0, storage, 0, byteLen)
			end
			return out
		end,
	}

	return writer
end

--------------------------------------------------------------------------------
-- Hex Conversion & Inspection
--------------------------------------------------------------------------------

function BufferModule.toHex(b: buffer, uppercase: boolean?): string
	local len = buffer.len(b)
	if len == 0 then
		return ""
	end
	local out = buffer.create(len * 2)
	local isUpper = if uppercase ~= nil then uppercase else true

	for i = 0, len - 1 do
		local byteVal = buffer.readu8(b, i)
		local hi = bit32.rshift(byteVal, 4) + 1
		local lo = bit32.band(byteVal, 0x0F) + 1
		local c1 = string.byte(HEX_CHARS, hi) :: number
		local c2 = string.byte(HEX_CHARS, lo) :: number
		if not isUpper then
			if c1 >= 65 and c1 <= 70 then
				c1 += 32
			end
			if c2 >= 65 and c2 <= 70 then
				c2 += 32
			end
		end
		buffer.writeu8(out, i * 2, c1)
		buffer.writeu8(out, i * 2 + 1, c2)
	end

	return buffer.readstring(out, 0, len * 2)
end

function BufferModule.fromHex(hex: string): buffer
	local cleaned = string.gsub(hex, "%s+", "")
	cleaned = string.gsub(cleaned, "^0[xX]", "")
	assert(#cleaned % 2 == 0, "Hex string must have an even number of characters")
	assert(string.match(cleaned, "^%x*$") ~= nil, "Invalid hex digit in string")
	local byteLen = #cleaned // 2
	local out = buffer.create(byteLen)

	for i = 0, byteLen - 1 do
		local value = tonumber(string.sub(cleaned, i * 2 + 1, i * 2 + 2), 16)
		assert(value ~= nil, "Invalid hex digit in string")
		buffer.writeu8(out, i, value)
	end

	return out
end

function BufferModule.toHexDump(b: buffer, bytesPerRow: number?): string
	local rowWidth = if bytesPerRow ~= nil and bytesPerRow >= 1 then math.floor(bytesPerRow) else 16
	local totalBytes = buffer.len(b)
	if totalBytes == 0 then
		return ""
	end

	local lines: { string } = {}
	for offset = 0, totalBytes - 1, rowWidth do
		local hexParts: { string } = {}
		local asciiChars: { string } = {}

		for col = 0, rowWidth - 1 do
			local idx = offset + col
			if idx < totalBytes then
				local byteVal = buffer.readu8(b, idx)
				local hi = bit32.rshift(byteVal, 4) + 1
				local lo = bit32.band(byteVal, 0x0F) + 1
				hexParts[col + 1] = string.sub(HEX_CHARS, hi, hi) .. string.sub(HEX_CHARS, lo, lo)
				asciiChars[col + 1] = if byteVal >= 32 and byteVal <= 126 then string.char(byteVal) else "."
			else
				hexParts[col + 1] = "  "
				asciiChars[col + 1] = " "
			end
		end

		table.insert(
			lines,
			string.format("%04X: %s | %s", offset, table.concat(hexParts, " "), table.concat(asciiChars))
		)
	end

	return table.concat(lines, "\n")
end

return BufferModule
