--!strict

local StringModule = {}

local HEX_CHARS = "0123456789ABCDEF"

--------------------------------------------------------------------------------
-- Trimming & Prefix / Suffix Checks
--
-- Fixed: trimming is now a byte scan instead of Lua patterns. The old "%s+$"
-- pattern is quadratic on strings with long interior whitespace runs, and the
-- hand-escaped character-class pattern was fragile.
--------------------------------------------------------------------------------

local function isSpaceByte(b: number): boolean
	return b == 32 or (b >= 9 and b <= 13)
end

local function buildSet(chars: string): { [number]: boolean }
	local set: { [number]: boolean } = {}
	for i = 1, #chars do
		set[string.byte(chars, i)] = true
	end
	return set
end

function StringModule.trimStart(str: string, chars: string?): string
	local n = #str
	local i = 1
	if chars ~= nil and #chars > 0 then
		local set = buildSet(chars)
		while i <= n and set[string.byte(str, i)] do
			i += 1
		end
	else
		while i <= n and isSpaceByte(string.byte(str, i)) do
			i += 1
		end
	end
	if i == 1 then
		return str
	end
	return string.sub(str, i)
end

function StringModule.trimEnd(str: string, chars: string?): string
	local j = #str
	if chars ~= nil and #chars > 0 then
		local set = buildSet(chars)
		while j >= 1 and set[string.byte(str, j)] do
			j -= 1
		end
	else
		while j >= 1 and isSpaceByte(string.byte(str, j)) do
			j -= 1
		end
	end
	if j == #str then
		return str
	end
	return string.sub(str, 1, j)
end

function StringModule.trim(str: string, chars: string?): string
	return StringModule.trimEnd(StringModule.trimStart(str, chars), chars)
end

function StringModule.startsWith(str: string, prefix: string): boolean
	local prefixLen = #prefix
	if prefixLen == 0 then
		return true
	end
	if #str < prefixLen then
		return false
	end
	return string.sub(str, 1, prefixLen) == prefix
end

function StringModule.endsWith(str: string, suffix: string): boolean
	local suffixLen = #suffix
	if suffixLen == 0 then
		return true
	end
	local strLen = #str
	if strLen < suffixLen then
		return false
	end
	return string.sub(str, strLen - suffixLen + 1, strLen) == suffix
end

--------------------------------------------------------------------------------
-- Splitting & Padding
--------------------------------------------------------------------------------

function StringModule.split(str: string, delimiter: string, plain: boolean?): { string }
	local out: { string } = {}
	if delimiter == "" then
		for i = 1, #str do
			out[i] = string.sub(str, i, i)
		end
		return out
	end

	local isPlain = if plain ~= nil then plain else true
	local strLen = #str

	-- Fixed: an empty string now gives { "" } (one piece, no delimiter found),
	-- consistent with "a" -> { "a" }; it used to give an empty table.
	if strLen == 0 then
		out[1] = ""
		return out
	end

	local startPos = 1
	while startPos <= strLen + 1 do
		-- Fixed: with plain = false, a pattern that can match the empty string
		-- (e.g. "x*") returned a zero-length match at startPos and looped
		-- forever. Empty matches are skipped.
		local foundStart: number? = nil
		local foundEnd: number? = nil
		local searchFrom = startPos
		while searchFrom <= strLen do
			local s, e = string.find(str, delimiter, searchFrom, isPlain)
			if s == nil or e == nil then
				break
			end
			if e >= s then
				foundStart, foundEnd = s, e
				break
			end
			searchFrom = s + 1
		end

		if foundStart == nil or foundEnd == nil then
			table.insert(out, string.sub(str, startPos, strLen))
			break
		end
		table.insert(out, string.sub(str, startPos, foundStart - 1))
		startPos = foundEnd + 1
	end

	return out
end

function StringModule.padStart(str: string, targetLength: number, padChar: string?): string
	local currentLen = #str
	if currentLen >= targetLength then
		return str
	end
	local pad = if padChar ~= nil and #padChar > 0 then padChar else " "
	local needed = math.floor(targetLength) - currentLen
	local repeated = string.rep(pad, math.ceil(needed / #pad))
	return string.sub(repeated, 1, needed) .. str
end

function StringModule.padEnd(str: string, targetLength: number, padChar: string?): string
	local currentLen = #str
	if currentLen >= targetLength then
		return str
	end
	local pad = if padChar ~= nil and #padChar > 0 then padChar else " "
	local needed = math.floor(targetLength) - currentLen
	local repeated = string.rep(pad, math.ceil(needed / #pad))
	return str .. string.sub(repeated, 1, needed)
end

--------------------------------------------------------------------------------
-- Wildcard / Glob Matching (* and ?)
--------------------------------------------------------------------------------

function StringModule.globMatch(str: string, pattern: string): boolean
	local sLen = #str
	local pLen = #pattern
	local si = 1
	local pi = 1
	local starIdx: number? = nil
	local matchIdx = 1

	while si <= sLen do
		if pi <= pLen then
			local pChar = string.sub(pattern, pi, pi)
			-- Fixed: '*' must be checked first. Before, a '*' in the pattern was
			-- compared to the subject character, so "a*b" failed to match "a*xb"
			-- because the pattern's '*' was consumed as a literal '*'.
			if pChar == "*" then
				starIdx = pi
				matchIdx = si
				pi += 1
				continue
			elseif pChar == "?" or pChar == string.sub(str, si, si) then
				si += 1
				pi += 1
				continue
			end
		end

		if starIdx ~= nil then
			pi = starIdx + 1
			matchIdx += 1
			si = matchIdx
		else
			return false
		end
	end

	while pi <= pLen and string.sub(pattern, pi, pi) == "*" do
		pi += 1
	end

	return pi > pLen
end

--------------------------------------------------------------------------------
-- Edit Distance (Levenshtein, byte-based)
--------------------------------------------------------------------------------

function StringModule.levenshtein(a: string, b: string): number
	local lenA = #a
	local lenB = #b
	if lenA == 0 then
		return lenB
	end
	if lenB == 0 then
		return lenA
	end

	local prev: { number } = table.create(lenB + 1) :: { number }
	local curr: { number } = table.create(lenB + 1) :: { number }

	for j = 0, lenB do
		prev[j + 1] = j
	end

	for i = 1, lenA do
		curr[1] = i
		local charA = string.byte(a, i)

		for j = 1, lenB do
			local cost = if charA == string.byte(b, j) then 0 else 1
			local deletion = prev[j + 1] + 1
			local insertion = curr[j] + 1
			local substitution = prev[j] + cost

			local best = deletion
			if insertion < best then
				best = insertion
			end
			if substitution < best then
				best = substitution
			end
			curr[j + 1] = best
		end

		prev, curr = curr, prev
	end

	return prev[lenB + 1]
end

--------------------------------------------------------------------------------
-- Buffer / String Hex Dump Inspector
--------------------------------------------------------------------------------

function StringModule.hexDump(data: buffer | string, bytesPerRow: number?): string
	local rowWidth = if bytesPerRow ~= nil and bytesPerRow >= 1 then math.floor(bytesPerRow) else 16
	local isBuffer = typeof(data) == "buffer"
	local totalBytes = if isBuffer then buffer.len(data :: buffer) else #(data :: string)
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
				local byteVal = if isBuffer
					then buffer.readu8(data :: buffer, idx)
					else string.byte(data :: string, idx + 1) :: number

				local hi = bit32.rshift(byteVal, 4) + 1
				local lo = bit32.band(byteVal, 0x0F) + 1
				hexParts[col + 1] = string.sub(HEX_CHARS, hi, hi) .. string.sub(HEX_CHARS, lo, lo)

				if byteVal >= 32 and byteVal <= 126 then
					asciiChars[col + 1] = string.char(byteVal)
				else
					asciiChars[col + 1] = "."
				end
			else
				hexParts[col + 1] = "  "
				asciiChars[col + 1] = " "
			end
		end

		local offsetStr = string.format("%04X", offset)
		local hexStr = table.concat(hexParts, " ")
		local asciiStr = table.concat(asciiChars)
		table.insert(lines, offsetStr .. ": " .. hexStr .. " | " .. asciiStr)
	end

	return table.concat(lines, "\n")
end

return StringModule
