--!strict

local EncodingModule = {}

--------------------------------------------------------------------------------
-- Backend selection
--
-- Fixed: the old module called game:GetService("EncodingService") at require
-- time, so requiring it errored anywhere the service (or `game`) is missing.
-- The service is now looked up lazily inside pcall, with a pure-Luau RFC 4648
-- implementation as a fallback.
--------------------------------------------------------------------------------

local serviceLookedUp = false
local cachedService: any = nil

local function getService(): any
	if not serviceLookedUp then
		serviceLookedUp = true
		local ok, svc = pcall(function()
			return (game :: any):GetService("EncodingService")
		end)
		if ok then
			cachedService = svc
		end
	end
	return cachedService
end

local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local ENCODE_CHARS: { string } = table.create(64, "") :: { string }
local DECODE_MAP: { [number]: number } = {}
for i = 1, 64 do
	ENCODE_CHARS[i] = string.sub(ALPHABET, i, i)
	DECODE_MAP[string.byte(ALPHABET, i)] = i - 1
end

local function luauEncode(data: string): string
	local len = #data
	local parts: { string } = {}
	local count = 0
	for i = 1, len, 3 do
		local b1, b2, b3 = string.byte(data, i, i + 2)
		local n = b1 * 65536 + (b2 or 0) * 256 + (b3 or 0)
		local c1 = n // 262144
		local c2 = (n // 4096) % 64
		local c3 = (n // 64) % 64
		local c4 = n % 64
		count += 1
		parts[count] = ENCODE_CHARS[c1 + 1]
			.. ENCODE_CHARS[c2 + 1]
			.. (if b2 ~= nil then ENCODE_CHARS[c3 + 1] else "=")
			.. (if b3 ~= nil then ENCODE_CHARS[c4 + 1] else "=")
	end
	return table.concat(parts)
end

local function luauDecode(data: string): string?
	local len = #data
	if len == 0 then
		return ""
	end
	if len % 4 ~= 0 then
		return nil
	end

	local padding = 0
	if string.byte(data, len) == 61 then
		padding = 1
		if string.byte(data, len - 1) == 61 then
			padding = 2
		end
	end

	local parts: { string } = {}
	local count = 0
	for i = 1, len, 4 do
		local a, b, c, d = string.byte(data, i, i + 3)
		local va, vb = DECODE_MAP[a], DECODE_MAP[b]
		local vc = if c == 61 then 0 else DECODE_MAP[c]
		local vd = if d == 61 then 0 else DECODE_MAP[d]
		if va == nil or vb == nil or vc == nil or vd == nil then
			return nil
		end
		-- '=' is only legal in the last quartet.
		if (c == 61 or d == 61) and i + 3 ~= len then
			return nil
		end
		if c == 61 and d ~= 61 then
			return nil
		end

		local n = va * 262144 + vb * 4096 + vc * 64 + vd
		local b1 = n // 65536
		local b2 = (n // 256) % 256
		local b3 = n % 256
		count += 1
		if i + 3 == len and padding == 2 then
			parts[count] = string.char(b1)
		elseif i + 3 == len and padding == 1 then
			parts[count] = string.char(b1, b2)
		else
			parts[count] = string.char(b1, b2, b3)
		end
	end
	return table.concat(parts)
end

--------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------

function EncodingModule.Base64Encode(data: string): string?
	if type(data) ~= "string" then
		return nil
	end

	local service = getService()
	if service ~= nil then
		local ok, result = pcall(function()
			return buffer.tostring(service:Base64Encode(buffer.fromstring(data)))
		end)
		if ok and type(result) == "string" then
			return result
		end
	end

	return luauEncode(data)
end

function EncodingModule.Base64Decode(data: string): string?
	if type(data) ~= "string" then
		return nil
	end

	local service = getService()
	if service ~= nil then
		local ok, result = pcall(function()
			return buffer.tostring(service:Base64Decode(buffer.fromstring(data)))
		end)
		if ok and type(result) == "string" then
			return result
		end
		-- The service rejected the input; treat that as invalid Base64 rather
		-- than retrying with a different decoder and returning different results.
		return nil
	end

	return luauDecode(data)
end

return EncodingModule
