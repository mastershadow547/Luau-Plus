--!strict

local Utf8Module = {}

export type CodepointEntry = {
	index: number, -- 1-based BYTE position of the character in the string
	codepoint: number,
	char: string,
	byteLength: number,
}

local REPLACEMENT = "\u{FFFD}"

local function isCombiningMark(cp: number): boolean
	-- Common Unicode combining diacritical / variation selector blocks
	return (cp >= 0x0300 and cp <= 0x036F)
		or (cp >= 0x1AB0 and cp <= 0x1AFF)
		or (cp >= 0x1DC0 and cp <= 0x1DFF)
		or (cp >= 0x20D0 and cp <= 0x20FF)
		or (cp >= 0xFE00 and cp <= 0xFE0F)
		or (cp >= 0xFE20 and cp <= 0xFE2F)
		or (cp >= 0xE0100 and cp <= 0xE01EF)
end

--------------------------------------------------------------------------------
-- Validation & Sanitization
--------------------------------------------------------------------------------

function Utf8Module.isValid(str: string): boolean
	return utf8.len(str) ~= nil
end

function Utf8Module.invalidOffset(str: string): number?
	local _, badOffset = utf8.len(str)
	return badOffset
end

function Utf8Module.sanitize(str: string, replacement: string?): string
	local repl = if replacement ~= nil then replacement else REPLACEMENT
	if utf8.len(str) ~= nil then
		return str
	end

	local out: { string } = {}
	local i = 1
	local len = #str

	while i <= len do
		local b = string.byte(str, i) :: number
		local charLen = 1
		local valid = false

		if b < 0x80 then
			charLen = 1
			valid = true
		elseif b >= 0xC2 and b <= 0xDF then
			charLen = 2
			if i + 1 <= len then
				local b2 = string.byte(str, i + 1) :: number
				valid = bit32.band(b2, 0xC0) == 0x80
			end
		elseif b >= 0xE0 and b <= 0xEF then
			charLen = 3
			if i + 2 <= len then
				local b2 = string.byte(str, i + 1) :: number
				local b3 = string.byte(str, i + 2) :: number
				if bit32.band(b2, 0xC0) == 0x80 and bit32.band(b3, 0xC0) == 0x80 then
					if b == 0xE0 then
						valid = b2 >= 0xA0
					elseif b == 0xED then
						valid = b2 <= 0x9F
					else
						valid = true
					end
				end
			end
		elseif b >= 0xF0 and b <= 0xF4 then
			charLen = 4
			if i + 3 <= len then
				local b2 = string.byte(str, i + 1) :: number
				local b3 = string.byte(str, i + 2) :: number
				local b4 = string.byte(str, i + 3) :: number
				if bit32.band(b2, 0xC0) == 0x80 and bit32.band(b3, 0xC0) == 0x80 and bit32.band(b4, 0xC0) == 0x80 then
					if b == 0xF0 then
						valid = b2 >= 0x90
					elseif b == 0xF4 then
						valid = b2 <= 0x8F
					else
						valid = true
					end
				end
			end
		end

		if valid then
			table.insert(out, string.sub(str, i, i + charLen - 1))
			i += charLen
		else
			table.insert(out, repl)
			i += 1
		end
	end

	return table.concat(out)
end

-- Fixed: utf8.codes (used by most functions below) THROWS on invalid UTF-8,
-- so every iterating function crashed on bad input. They now run on a
-- sanitized copy (invalid bytes become U+FFFD) instead.
local function ensureValid(str: string): string
	if utf8.len(str) ~= nil then
		return str
	end
	return Utf8Module.sanitize(str)
end

--------------------------------------------------------------------------------
-- Codepoint Inspection & Iteration
--------------------------------------------------------------------------------

function Utf8Module.charCount(str: string): number?
	local count = utf8.len(str)
	return count
end

function Utf8Module.toCodepoints(str: string): { number }
	local out: { number } = {}
	for _, cp in utf8.codes(ensureValid(str)) do
		table.insert(out, cp)
	end
	return out
end

-- Fixed: utf8.char errors on out-of-range values, and surrogates produce
-- invalid UTF-8. Invalid codepoints are now replaced with U+FFFD.
function Utf8Module.fromCodepoints(codepoints: { number }): string
	local out: { string } = table.create(#codepoints) :: { string }
	for i = 1, #codepoints do
		local cp = codepoints[i]
		if cp ~= cp or cp % 1 ~= 0 or cp < 0 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then
			out[i] = REPLACEMENT
		else
			out[i] = utf8.char(cp)
		end
	end
	return table.concat(out)
end

function Utf8Module.entries(str: string): { CodepointEntry }
	local out: { CodepointEntry } = {}
	for bytePos, cp in utf8.codes(ensureValid(str)) do
		local ch = utf8.char(cp)
		table.insert(out, {
			index = bytePos,
			codepoint = cp,
			char = ch,
			byteLength = #ch,
		})
	end
	return out
end

function Utf8Module.forEach(str: string, callback: (codepoint: number, byteIndex: number, char: string) -> ()): ()
	for bytePos, cp in utf8.codes(ensureValid(str)) do
		callback(cp, bytePos, utf8.char(cp))
	end
end

--------------------------------------------------------------------------------
-- Character-Safe Slicing & Manipulation
--------------------------------------------------------------------------------

-- 1-based, inclusive, negative indices count from the end (like string.sub).
-- Fixed: the old end-byte calculation used select(2, utf8.codepoint(...)) on a
-- single return value, which is empty, so every result lost its LAST character
-- (sub("héllo", 1, 2) returned "h").
function Utf8Module.sub(str: string, startChar: number, endChar: number?): string
	local s = ensureValid(str)
	local totalChars = utf8.len(s)
	if totalChars == nil or totalChars == 0 then
		return ""
	end

	local startIdx = math.floor(if startChar < 0 then totalChars + startChar + 1 else startChar)
	local endRaw = if endChar ~= nil then endChar else totalChars
	local endIdx = math.floor(if endRaw < 0 then totalChars + endRaw + 1 else endRaw)

	startIdx = math.max(1, startIdx)
	endIdx = math.min(totalChars, endIdx)

	if startIdx > endIdx then
		return ""
	end

	local startByte = utf8.offset(s, startIdx)
	-- The byte just before the NEXT character (or the end of the string).
	local nextByte = utf8.offset(s, endIdx + 1)
	if startByte == nil or nextByte == nil then
		return ""
	end
	return string.sub(s, startByte, nextByte - 1)
end

-- Reverses by character, keeping combining marks attached to the character
-- they modify. Fixed: marks used to end up in front of the wrong letter.
-- Multi-codepoint emoji sequences (ZWJ families, flags) are still split.
function Utf8Module.reverse(str: string): string
	local clusters: { string } = {}
	for _, cp in utf8.codes(ensureValid(str)) do
		local ch = utf8.char(cp)
		local last = #clusters
		if last > 0 and isCombiningMark(cp) then
			clusters[last] ..= ch
		else
			table.insert(clusters, ch)
		end
	end

	local count = #clusters
	local reversed: { string } = table.create(count) :: { string }
	for i = 1, count do
		reversed[i] = clusters[count - i + 1]
	end

	return table.concat(reversed)
end

function Utf8Module.stripControlChars(str: string, allowNewlinesAndTabs: boolean?): string
	local keepWhitespace = if allowNewlinesAndTabs ~= nil then allowNewlinesAndTabs else false
	local out: { string } = {}

	for _, cp in utf8.codes(ensureValid(str)) do
		local isControl = (cp < 0x20) or (cp >= 0x7F and cp <= 0x9F)
		if isControl then
			if keepWhitespace and (cp == 0x09 or cp == 0x0A or cp == 0x0D) then
				table.insert(out, utf8.char(cp))
			end
		else
			table.insert(out, utf8.char(cp))
		end
	end

	return table.concat(out)
end

-- Note: this also removes variation selectors (U+FE00-FE0F), which turns
-- emoji-style symbols such as a heart + VS16 into their plain-text form.
function Utf8Module.stripCombiningMarks(str: string): string
	local out: { string } = {}
	for _, cp in utf8.codes(ensureValid(str)) do
		if not isCombiningMark(cp) then
			table.insert(out, utf8.char(cp))
		end
	end
	return table.concat(out)
end

--------------------------------------------------------------------------------
-- ASCII / Hex Escaping & Terminal Display Width
--------------------------------------------------------------------------------

-- Output uses \u{XXXX} escapes, so a literal backslash is written as "\\".
-- Fixed: backslashes used to pass through unescaped, which made the output
-- ambiguous (a real "\u{41}" in the input looked like an escape).
function Utf8Module.escapeNonAscii(str: string): string
	local out: { string } = {}
	for _, cp in utf8.codes(ensureValid(str)) do
		if cp == 0x5C then
			table.insert(out, "\\\\")
		elseif cp >= 0x20 and cp <= 0x7E then
			table.insert(out, string.char(cp))
		elseif cp <= 0xFFFF then
			table.insert(out, string.format("\\u{%04X}", cp))
		else
			table.insert(out, string.format("\\u{%X}", cp))
		end
	end
	return table.concat(out)
end

function Utf8Module.displayWidth(str: string): number
	local width = 0
	for _, cp in utf8.codes(ensureValid(str)) do
		-- Fixed: zero-width space/joiners, BOM and the remaining combining
		-- blocks were counted as width 1.
		local isZeroWidth = (cp < 0x20)
			or (cp >= 0x7F and cp <= 0x9F)
			or (cp >= 0x200B and cp <= 0x200F)
			or (cp >= 0x2060 and cp <= 0x2064)
			or cp == 0xFEFF
			or isCombiningMark(cp)

		if isZeroWidth then
			continue
		end

		-- CJK / fullwidth / common wide emoji blocks
		local isWide = (cp >= 0x1100 and cp <= 0x115F)
			or (cp >= 0x2E80 and cp <= 0x9FFF)
			or (cp >= 0xAC00 and cp <= 0xD7AF)
			or (cp >= 0xF900 and cp <= 0xFAFF)
			or (cp >= 0xFE10 and cp <= 0xFE19)
			or (cp >= 0xFE30 and cp <= 0xFE6F)
			or (cp >= 0xFF00 and cp <= 0xFF60)
			or (cp >= 0xFFE0 and cp <= 0xFFE6)
			or (cp >= 0x1F300 and cp <= 0x1FAFF)
			or (cp >= 0x20000 and cp <= 0x3FFFD)

		width += if isWide then 2 else 1
	end
	return width
end

return Utf8Module
