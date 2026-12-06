--!strict
--!native

export type Vec2 = { x: number, y: number }
export type Vec3 = { x: number, y: number, z: number }
export type UInt64 = { lo: number, hi: number }
export type Int64 = { lo: number, hi: number }

export type PRNG = {
	nextUint32: (self: PRNG) -> number,
	nextFloat: (self: PRNG) -> number,
	nextRange: (self: PRNG, min: number, max: number) -> number,
	getState: (self: PRNG) -> { [string]: any },
	setState: (self: PRNG, state: { [string]: any }) -> (),
}

local TAU = math.pi * 2
local MASK32 = 0xFFFFFFFF
local TWO_POW_32 = 4294967296

local MathModule = {}

--------------------------------------------------------------------------------
-- Internal Helpers
--------------------------------------------------------------------------------

local function collectNumbers(first: { number } | number, rest: { number }): { number }
	if typeof(first) == "table" then
		local arr = first :: { number }
		local out = table.create(#arr) :: { number }
		for i = 1, #arr do
			out[i] = arr[i]
		end
		return out
	end

	local count = #rest + 1
	local out = table.create(count) :: { number }
	out[1] = first :: number
	for i = 1, #rest do
		out[i + 1] = rest[i]
	end
	return out
end

local function defaultRng(): number
	return math.random()
end

--[[
	64-bit helpers. Luau numbers are doubles (exact integers only up to 2^53),
	so a 64-bit value is always carried as two unsigned 32-bit halves (hi, lo).
	Every intermediate below stays under 2^53, so all arithmetic is exact.
]]

-- Full 32x32 -> 64 bit product, returned as (hi, lo).
local function mul32(a: number, b: number): (number, number)
	local a0 = bit32.band(a, 0xFFFF)
	local a1 = bit32.rshift(a, 16)
	local b0 = bit32.band(b, 0xFFFF)
	local b1 = bit32.rshift(b, 16)
	local p00 = a0 * b0
	local mid = a0 * b1 + a1 * b0 + bit32.rshift(p00, 16)
	local lo = (mid % 65536) * 65536 + bit32.band(p00, 0xFFFF)
	local hi = a1 * b1 + math.floor(mid / 65536)
	return hi, lo
end

-- Low 32 bits of a 32x32 product.
local function mullo32(a: number, b: number): number
	local a0 = bit32.band(a, 0xFFFF)
	local a1 = bit32.rshift(a, 16)
	local b0 = bit32.band(b, 0xFFFF)
	local b1 = bit32.rshift(b, 16)
	local cross = (a0 * b1 + a1 * b0) % 65536
	return (cross * 65536 + a0 * b0) % TWO_POW_32
end

-- (ah:al) * (bh:bl) mod 2^64
local function mul64(ah: number, al: number, bh: number, bl: number): (number, number)
	local hi, lo = mul32(al, bl)
	hi = (hi + mullo32(al, bh) + mullo32(ah, bl)) % TWO_POW_32
	return hi, lo
end

-- (ah:al) + (bh:bl) mod 2^64
local function add64(ah: number, al: number, bh: number, bl: number): (number, number)
	local lo = al + bl
	local hi = ah + bh
	if lo >= TWO_POW_32 then
		lo -= TWO_POW_32
		hi += 1
	end
	if hi >= TWO_POW_32 then
		hi -= TWO_POW_32
	end
	return hi, lo
end

-- x ^ (x >> k) for a 64-bit x, 0 < k < 32
local function xorShiftRight64(h: number, l: number, k: number): (number, number)
	local nl = bit32.bor(bit32.rshift(l, k), bit32.lshift(h, 32 - k))
	local nh = bit32.rshift(h, k)
	return bit32.bxor(h, nh), bit32.bxor(l, nl)
end

-- Splits any number into two's-complement (hi, lo) halves (exact below 2^53).
local function splitNumber(value: number): (number, number)
	local v = if value ~= value then 0 else value
	local trunc = if v >= 0 then math.floor(v) else math.ceil(v)
	local lo = trunc % TWO_POW_32
	local hi = math.floor(trunc / TWO_POW_32) % TWO_POW_32
	return hi, lo
end

--------------------------------------------------------------------------------
-- 1. Smoothing, Shaping & Interpolation
--------------------------------------------------------------------------------

function MathModule.moveTowards(current: number, target: number, maxDelta: number): number
	local diff = target - current
	local step = math.max(maxDelta, 0)
	if math.abs(diff) <= step then
		return target
	end
	return current + math.sign(diff) * step
end

function MathModule.damp(current: number, target: number, lambda: number, dt: number): number
	local alpha = 1 - math.exp(-lambda * dt)
	return current + (target - current) * alpha
end

function MathModule.smoothstep(edge0: number, edge1: number, x: number): number
	if edge0 == edge1 then
		return if x < edge0 then 0 else 1
	end
	local t = math.clamp((x - edge0) / (edge1 - edge0), 0, 1)
	return t * t * (3 - 2 * t)
end

function MathModule.smootherstep(edge0: number, edge1: number, x: number): number
	if edge0 == edge1 then
		return if x < edge0 then 0 else 1
	end
	local t = math.clamp((x - edge0) / (edge1 - edge0), 0, 1)
	return t * t * t * (t * (t * 6 - 15) + 10)
end

function MathModule.pingPong(t: number, length: number): number
	if length <= 0 then
		return 0
	end
	-- Luau's % is a floored modulo, so the result is already in [0, 2*length).
	local mod = t % (length * 2)
	return length - math.abs(mod - length)
end

function MathModule.wrapAngle(radians: number): number
	-- Result is in [-pi, pi). Floored modulo keeps the intermediate non-negative.
	return (radians + math.pi) % TAU - math.pi
end

function MathModule.lerpAngle(a: number, b: number, t: number): number
	local diff = MathModule.wrapAngle(b - a)
	return MathModule.wrapAngle(a + diff * t)
end

--------------------------------------------------------------------------------
-- 2. Number & Floating-Point Helpers
--------------------------------------------------------------------------------

function MathModule.approx(a: number, b: number, epsilon: number?): boolean
	local eps = if epsilon ~= nil then epsilon else 1e-6
	return math.abs(a - b) <= eps
end

function MathModule.roundTo(x: number, step: number): number
	if step == 0 then
		return x
	end
	return math.floor(x / step + 0.5) * step
end

function MathModule.snap(x: number, gridSize: number): number
	return MathModule.roundTo(x, gridSize)
end

function MathModule.invLerp(a: number, b: number, value: number): number
	if a == b then
		return 0
	end
	return (value - a) / (b - a)
end

function MathModule.sum(first: { number } | number, ...: number): number
	local values = collectNumbers(first, { ... })
	local total = 0
	for i = 1, #values do
		total += values[i]
	end
	return total
end

function MathModule.mean(first: { number } | number, ...: number): number
	local values = collectNumbers(first, { ... })
	local n = #values
	if n == 0 then
		return 0
	end
	local total = 0
	for i = 1, n do
		total += values[i]
	end
	return total / n
end

function MathModule.median(first: { number } | number, ...: number): number
	local values = collectNumbers(first, { ... })
	local n = #values
	if n == 0 then
		return 0
	end
	table.sort(values)
	if n % 2 == 1 then
		return values[(n + 1) // 2]
	end
	return (values[n // 2] + values[n // 2 + 1]) * 0.5
end

function MathModule.variance(first: { number } | number, ...: number): number
	local values = collectNumbers(first, { ... })
	local n = #values
	if n == 0 then
		return 0
	end
	local avg = MathModule.mean(values)
	local acc = 0
	for i = 1, n do
		local d = values[i] - avg
		acc += d * d
	end
	return acc / n
end

--------------------------------------------------------------------------------
-- 3. Combinatorics, Probability & Weighted Selection
--------------------------------------------------------------------------------

function MathModule.factorial(n: number): number
	assert(n >= 0 and n % 1 == 0, "factorial requires a non-negative integer")
	local result = 1
	for i = 2, n do
		result *= i
	end
	return result
end

function MathModule.nPr(n: number, r: number): number
	assert(n >= 0 and r >= 0 and n % 1 == 0 and r % 1 == 0, "nPr requires non-negative integers")
	if r > n then
		return 0
	end
	local result = 1
	for i = n - r + 1, n do
		result *= i
	end
	return result
end

function MathModule.nCr(n: number, r: number): number
	assert(n >= 0 and r >= 0 and n % 1 == 0 and r % 1 == 0, "nCr requires non-negative integers")
	if r > n then
		return 0
	end
	local k = if r > n - r then n - r else r
	-- Multiplying then dividing by i at every step keeps each partial result an
	-- exact integer (C(n-k+i, i)), unlike dividing two huge products at the end.
	local result = 1
	for i = 1, k do
		result = result * (n - k + i) / i
	end
	return result
end

--[[
	Picks a key with probability proportional to its weight.
	Keys are visited in a sorted order (numbers/strings by value, anything else
	by tostring), so the same weights + the same rng sequence always give the
	same result. `pairs` order alone is not stable, which would break seeded use.
]]
function MathModule.weightedChoice(weights: { [any]: number }, rng: (() -> number)?): any
	local randFn = rng or defaultRng

	local keys = {}
	local total = 0
	for key, w in pairs(weights) do
		if w > 0 then
			table.insert(keys, key)
			total += w
		end
	end
	if total <= 0 then
		return nil
	end

	table.sort(keys, function(a: any, b: any): boolean
		local ta, tb = typeof(a), typeof(b)
		if ta == tb and (ta == "number" or ta == "string") then
			return a < b
		end
		return tostring(a) < tostring(b)
	end)

	local roll = randFn() * total
	local cumulative = 0
	for i = 1, #keys do
		local key = keys[i]
		cumulative += weights[key]
		if roll < cumulative then
			return key
		end
	end
	-- Floating-point rounding can leave roll just past the last boundary.
	return keys[#keys]
end

function MathModule.gaussian(mean: number?, stdDev: number?, rng: (() -> number)?): number
	local mu = if mean ~= nil then mean else 0
	local sigma = if stdDev ~= nil then stdDev else 1
	local randFn = rng or defaultRng

	local u1 = math.max(randFn(), 1e-12)
	local u2 = randFn()
	local z0 = math.sqrt(-2 * math.log(u1)) * math.cos(TAU * u2)
	return mu + z0 * sigma
end

--------------------------------------------------------------------------------
-- 4. Geometry & Vector/Spatial Math
--------------------------------------------------------------------------------

function MathModule.distSq2D(x1: number, y1: number, x2: number, y2: number): number
	local dx = x2 - x1
	local dy = y2 - y1
	return dx * dx + dy * dy
end

function MathModule.distance2D(x1: number, y1: number, x2: number, y2: number): number
	return math.sqrt(MathModule.distSq2D(x1, y1, x2, y2))
end

function MathModule.distSq3D(x1: number, y1: number, z1: number, x2: number, y2: number, z2: number): number
	local dx = x2 - x1
	local dy = y2 - y1
	local dz = z2 - z1
	return dx * dx + dy * dy + dz * dz
end

function MathModule.distance3D(x1: number, y1: number, z1: number, x2: number, y2: number, z2: number): number
	return math.sqrt(MathModule.distSq3D(x1, y1, z1, x2, y2, z2))
end

function MathModule.distSq(a: Vec2 | Vec3, b: Vec2 | Vec3): number
	local a3 = a :: Vec3
	local b3 = b :: Vec3
	local az = if a3.z ~= nil then a3.z else 0
	local bz = if b3.z ~= nil then b3.z else 0
	return MathModule.distSq3D(a3.x, a3.y, az, b3.x, b3.y, bz)
end

function MathModule.pointInBox2D(
	px: number,
	py: number,
	minX: number,
	minY: number,
	maxX: number,
	maxY: number
): boolean
	return px >= minX and px <= maxX and py >= minY and py <= maxY
end

function MathModule.pointInBox3D(
	px: number,
	py: number,
	pz: number,
	minX: number,
	minY: number,
	minZ: number,
	maxX: number,
	maxY: number,
	maxZ: number
): boolean
	return px >= minX and px <= maxX and py >= minY and py <= maxY and pz >= minZ and pz <= maxZ
end

function MathModule.pointInCircle(px: number, py: number, cx: number, cy: number, radius: number): boolean
	return MathModule.distSq2D(px, py, cx, cy) <= radius * radius
end

function MathModule.segmentClosestPoint2D(
	px: number,
	py: number,
	ax: number,
	ay: number,
	bx: number,
	by: number
): (number, number)
	local abx = bx - ax
	local aby = by - ay
	local abLenSq = abx * abx + aby * aby
	if abLenSq == 0 then
		return ax, ay
	end
	local t = math.clamp(((px - ax) * abx + (py - ay) * aby) / abLenSq, 0, 1)
	return ax + abx * t, ay + aby * t
end

function MathModule.segmentClosestPoint3D(
	px: number,
	py: number,
	pz: number,
	ax: number,
	ay: number,
	az: number,
	bx: number,
	by: number,
	bz: number
): (number, number, number)
	local abx = bx - ax
	local aby = by - ay
	local abz = bz - az
	local abLenSq = abx * abx + aby * aby + abz * abz
	if abLenSq == 0 then
		return ax, ay, az
	end
	local t = math.clamp(((px - ax) * abx + (py - ay) * aby + (pz - az) * abz) / abLenSq, 0, 1)
	return ax + abx * t, ay + aby * t, az + abz * t
end

--------------------------------------------------------------------------------
-- 5. Deterministic PRNGs & 64-Bit Math
--------------------------------------------------------------------------------

--[[
	PCG32 (PCG-XSH-RR, 64-bit state, 32-bit output), matching the reference
	implementation from pcg-random.org, including its seeding routine.

	seed   = initstate (any number; split into two's-complement 64 bits)
	stream = initseq   (selects one of 2^63 independent streams)

	With the reference demo inputs createPCG32(42, 54) the first outputs are
	0xa15c02b7, 0x7b47f409, 0xba1d3330, 0x83d2f293, 0xbfa4784b, 0xcbed606e.
]]
local PCG_MULT_HI = 0x5851F42D -- 6364136223846793005 = 0x5851F42D4C957F2D
local PCG_MULT_LO = 0x4C957F2D

function MathModule.createPCG32(seed: number?, stream: number?): PRNG
	local stateHi, stateLo = 0, 0
	local incHi, incLo = 0, 0

	local function step()
		stateHi, stateLo = mul64(stateHi, stateLo, PCG_MULT_HI, PCG_MULT_LO)
		stateHi, stateLo = add64(stateHi, stateLo, incHi, incLo)
	end

	-- Reference defaults (PCG32_INITIALIZER)
	local initHi, initLo = 0x853C49E6, 0x748FEA9B
	local seqHi, seqLo = 0xDA3E39CB, 0x94B95BDB
	if seed ~= nil then
		initHi, initLo = splitNumber(seed)
	end
	if stream ~= nil then
		seqHi, seqLo = splitNumber(stream)
	end

	-- pcg32_srandom_r: state = 0; inc = (initseq << 1) | 1; step; state += initstate; step
	incHi = bit32.bor(bit32.lshift(seqHi, 1), bit32.rshift(seqLo, 31))
	incLo = bit32.bor(bit32.lshift(seqLo, 1), 1)
	step()
	stateHi, stateLo = add64(stateHi, stateLo, initHi, initLo)
	step()

	local self: PRNG
	self = {
		nextUint32 = function(_: PRNG): number
			local oldHi, oldLo = stateHi, stateLo
			step()

			-- xorshifted = (uint32)(((old >> 18) ^ old) >> 27)
			local xl = bit32.bxor(oldLo, bit32.bor(bit32.rshift(oldLo, 18), bit32.lshift(oldHi, 14)))
			local xh = bit32.bxor(oldHi, bit32.rshift(oldHi, 18))
			local xorshifted = bit32.bor(bit32.rshift(xl, 27), bit32.lshift(xh, 5))
			-- rot = old >> 59
			local rot = bit32.rshift(oldHi, 27)
			return bit32.rrotate(xorshifted, rot)
		end,
		nextFloat = function(s: PRNG): number
			return s:nextUint32() / TWO_POW_32
		end,
		nextRange = function(s: PRNG, min: number, max: number): number
			return min + (max - min) * s:nextFloat()
		end,
		getState = function(_: PRNG): { [string]: any }
			return { engine = "pcg32", stateHi = stateHi, stateLo = stateLo, incHi = incHi, incLo = incLo }
		end,
		setState = function(_: PRNG, newState: { [string]: any })
			if typeof(newState.stateHi) == "number" then
				stateHi = newState.stateHi % TWO_POW_32
			end
			if typeof(newState.stateLo) == "number" then
				stateLo = newState.stateLo % TWO_POW_32
			end
			if typeof(newState.incHi) == "number" then
				incHi = newState.incHi % TWO_POW_32
			end
			if typeof(newState.incLo) == "number" then
				-- The increment must be odd for full period.
				incLo = bit32.bor(newState.incLo % TWO_POW_32, 1)
			end
		end,
	}
	return self
end

--[[
	xoshiro256** with a genuine 256-bit (4 x 64-bit) state. Each 64-bit word is
	stored as a hi/lo pair of 32-bit numbers. The state is seeded from the seed
	with SplitMix64, as the xoshiro authors recommend.

	nextUint32 returns the HIGH 32 bits of the 64-bit output (the better bits).
]]
function MathModule.createXoshiro256(seed: number?): PRNG
	local seedHi, seedLo = 0x853C49E6, 0x748FEA9B
	if seed ~= nil then
		seedHi, seedLo = splitNumber(seed)
	end

	-- SplitMix64 to expand the seed into four 64-bit words.
	local smHi, smLo = seedHi, seedLo
	local function splitmixNext(): (number, number)
		smHi, smLo = add64(smHi, smLo, 0x9E3779B9, 0x7F4A7C15)
		local zh, zl = smHi, smLo
		zh, zl = xorShiftRight64(zh, zl, 30)
		zh, zl = mul64(zh, zl, 0xBF58476D, 0x1CE4E5B9)
		zh, zl = xorShiftRight64(zh, zl, 27)
		zh, zl = mul64(zh, zl, 0x94D049BB, 0x133111EB)
		zh, zl = xorShiftRight64(zh, zl, 31)
		return zh, zl
	end

	local s0h, s0l = splitmixNext()
	local s1h, s1l = splitmixNext()
	local s2h, s2l = splitmixNext()
	local s3h, s3l = splitmixNext()

	local self: PRNG
	self = {
		nextUint32 = function(_: PRNG): number
			-- result = rotl(s1 * 5, 7) * 9
			local p = s1l * 5
			local mLo = p % TWO_POW_32
			local mHi = (s1h * 5 + (p - mLo) / TWO_POW_32) % TWO_POW_32
			local rHi = bit32.bor(bit32.lshift(mHi, 7), bit32.rshift(mLo, 25))
			local rLo = bit32.bor(bit32.lshift(mLo, 7), bit32.rshift(mHi, 25))
			local q = rLo * 9
			local resLo = q % TWO_POW_32
			local resHi = (rHi * 9 + (q - resLo) / TWO_POW_32) % TWO_POW_32

			-- t = s1 << 17
			local tHi = bit32.bor(bit32.lshift(s1h, 17), bit32.rshift(s1l, 15))
			local tLo = bit32.lshift(s1l, 17)

			s2h = bit32.bxor(s2h, s0h)
			s2l = bit32.bxor(s2l, s0l)
			s3h = bit32.bxor(s3h, s1h)
			s3l = bit32.bxor(s3l, s1l)
			s1h = bit32.bxor(s1h, s2h)
			s1l = bit32.bxor(s1l, s2l)
			s0h = bit32.bxor(s0h, s3h)
			s0l = bit32.bxor(s0l, s3l)
			s2h = bit32.bxor(s2h, tHi)
			s2l = bit32.bxor(s2l, tLo)

			-- s3 = rotl(s3, 45) = swap halves, then rotate left by 13
			local oldH, oldL = s3h, s3l
			s3h = bit32.bor(bit32.lshift(oldL, 13), bit32.rshift(oldH, 19))
			s3l = bit32.bor(bit32.lshift(oldH, 13), bit32.rshift(oldL, 19))

			return resHi
		end,
		nextFloat = function(s: PRNG): number
			return s:nextUint32() / TWO_POW_32
		end,
		nextRange = function(s: PRNG, min: number, max: number): number
			return min + (max - min) * s:nextFloat()
		end,
		getState = function(_: PRNG): { [string]: any }
			return {
				engine = "xoshiro256",
				s0h = s0h,
				s0l = s0l,
				s1h = s1h,
				s1l = s1l,
				s2h = s2h,
				s2l = s2l,
				s3h = s3h,
				s3l = s3l,
			}
		end,
		setState = function(_: PRNG, newState: { [string]: any })
			local keys = { "s0h", "s0l", "s1h", "s1l", "s2h", "s2l", "s3h", "s3l" }
			local vals = table.create(8, 0) :: { number }
			local anyNonZero = false
			for i, key in ipairs(keys) do
				local v = newState[key]
				assert(typeof(v) == "number", "xoshiro256 setState requires " .. key)
				vals[i] = v % TWO_POW_32
				if vals[i] ~= 0 then
					anyNonZero = true
				end
			end
			assert(anyNonZero, "xoshiro256 state must not be all zero")
			s0h, s0l, s1h, s1l, s2h, s2l, s3h, s3l =
				vals[1], vals[2], vals[3], vals[4], vals[5], vals[6], vals[7], vals[8]
		end,
	}
	return self
end

--------------------------------------------------------------------------------
-- 64-bit integers (hi/lo 32-bit halves, two's complement)
--
-- Int64 and UInt64 share the same bit-level operations; they differ only in
-- how a value is interpreted (comparison, toNumber). Prefer the matching
-- library for your type: `lt`, `le`, `gt`, `ge`, `cmp` and `toNumber` follow
-- signed rules in Int64 and unsigned rules in UInt64.
--------------------------------------------------------------------------------

local function i64Make(hi: number, lo: number): Int64
	return { hi = hi, lo = lo }
end

local function i64FromNumber(value: number): Int64
	assert(value == value and value ~= math.huge and value ~= -math.huge, "cannot convert NaN or infinity")
	local hi, lo = splitNumber(value)
	return { hi = hi, lo = lo }
end

local function i64FromParts(hi: number, lo: number): Int64
	return { hi = hi % TWO_POW_32, lo = lo % TWO_POW_32 }
end

local function i64FromHex(text: string): Int64
	local digits = string.gsub(text, "^0[xX]", "")
	assert(#digits >= 1 and #digits <= 16 and string.match(digits, "^%x+$") ~= nil, "invalid 64-bit hex string")
	local lo = tonumber(string.sub(digits, -8), 16) :: number
	local hiPart = string.sub(digits, 1, -9)
	local hi = if hiPart == "" then 0 else tonumber(hiPart, 16) :: number
	return { hi = hi, lo = lo }
end

local function i64Add(a: Int64, b: Int64): Int64
	local hi, lo = add64(a.hi, a.lo, b.hi, b.lo)
	return { hi = hi, lo = lo }
end

local function i64Sub(a: Int64, b: Int64): Int64
	local lo = a.lo - b.lo
	local borrow = 0
	if lo < 0 then
		lo += TWO_POW_32
		borrow = 1
	end
	return { hi = (a.hi - b.hi - borrow) % TWO_POW_32, lo = lo }
end

local function i64Neg(a: Int64): Int64
	return i64Sub({ hi = 0, lo = 0 }, a)
end

local function i64Mul(a: Int64, b: Int64): Int64
	local hi, lo = mul64(a.hi, a.lo, b.hi, b.lo)
	return { hi = hi, lo = lo }
end

local function i64Band(a: Int64, b: Int64): Int64
	return { lo = bit32.band(a.lo, b.lo), hi = bit32.band(a.hi, b.hi) }
end

local function i64Bor(a: Int64, b: Int64): Int64
	return { lo = bit32.bor(a.lo, b.lo), hi = bit32.bor(a.hi, b.hi) }
end

local function i64Bxor(a: Int64, b: Int64): Int64
	return { lo = bit32.bxor(a.lo, b.lo), hi = bit32.bxor(a.hi, b.hi) }
end

local function i64Bnot(a: Int64): Int64
	return { lo = bit32.bnot(a.lo), hi = bit32.bnot(a.hi) }
end

local function i64Lshift(a: Int64, shift: number): Int64
	local s = shift % 64
	if s == 0 then
		return { lo = a.lo, hi = a.hi }
	elseif s < 32 then
		local hi = bit32.bor(bit32.lshift(a.hi, s), bit32.rshift(a.lo, 32 - s))
		local lo = bit32.lshift(a.lo, s)
		return { lo = lo, hi = hi }
	else
		return { lo = 0, hi = bit32.lshift(a.lo, s - 32) }
	end
end

-- Logical (zero-filling) right shift.
local function i64Rshift(a: Int64, shift: number): Int64
	local s = shift % 64
	if s == 0 then
		return { lo = a.lo, hi = a.hi }
	elseif s < 32 then
		local lo = bit32.bor(bit32.rshift(a.lo, s), bit32.lshift(a.hi, 32 - s))
		local hi = bit32.rshift(a.hi, s)
		return { lo = lo, hi = hi }
	else
		return { lo = bit32.rshift(a.hi, s - 32), hi = 0 }
	end
end

-- Arithmetic (sign-extending) right shift.
local function i64Arshift(a: Int64, shift: number): Int64
	local s = shift % 64
	if s == 0 then
		return { lo = a.lo, hi = a.hi }
	elseif s < 32 then
		local lo = bit32.bor(bit32.rshift(a.lo, s), bit32.lshift(a.hi, 32 - s))
		local hi = bit32.arshift(a.hi, s)
		return { lo = lo, hi = hi }
	else
		local signFill = if bit32.band(a.hi, 0x80000000) ~= 0 then MASK32 else 0
		return { lo = bit32.arshift(a.hi, s - 32), hi = signFill }
	end
end

local function i64Eq(a: Int64, b: Int64): boolean
	return a.lo == b.lo and a.hi == b.hi
end

local function i64IsZero(a: Int64): boolean
	return a.lo == 0 and a.hi == 0
end

local function i64LtSigned(a: Int64, b: Int64): boolean
	local aSign = bit32.band(a.hi, 0x80000000) ~= 0
	local bSign = bit32.band(b.hi, 0x80000000) ~= 0
	if aSign ~= bSign then
		return aSign
	end
	if a.hi ~= b.hi then
		return a.hi < b.hi
	end
	return a.lo < b.lo
end

local function i64LtUnsigned(a: Int64, b: Int64): boolean
	if a.hi ~= b.hi then
		return a.hi < b.hi
	end
	return a.lo < b.lo
end

-- Unsigned value as a double (rounded if above 2^53).
local function i64ToNumberUnsigned(a: Int64): number
	return a.hi * TWO_POW_32 + a.lo
end

-- Signed value as a double (rounded if magnitude is above 2^53).
local function i64ToNumberSigned(a: Int64): number
	if bit32.band(a.hi, 0x80000000) ~= 0 then
		local n = i64Neg(a)
		return -(n.hi * TWO_POW_32 + n.lo)
	end
	return a.hi * TWO_POW_32 + a.lo
end

local function i64ToHex(a: Int64): string
	return string.format("0x%08x%08x", a.hi, a.lo)
end

local function makeCompare(lt: (Int64, Int64) -> boolean)
	local function le(a: Int64, b: Int64): boolean
		return not lt(b, a)
	end
	local function gt(a: Int64, b: Int64): boolean
		return lt(b, a)
	end
	local function ge(a: Int64, b: Int64): boolean
		return not lt(a, b)
	end
	local function cmp(a: Int64, b: Int64): number
		if i64Eq(a, b) then
			return 0
		end
		return if lt(a, b) then -1 else 1
	end
	return le, gt, ge, cmp
end

local sLe, sGt, sGe, sCmp = makeCompare(i64LtSigned)
local uLe, uGt, uGe, uCmp = makeCompare(i64LtUnsigned)

local Int64Lib = {
	new = i64Make,
	fromNumber = i64FromNumber,
	fromParts = i64FromParts,
	fromHex = i64FromHex,
	toNumber = i64ToNumberSigned,
	toHex = i64ToHex,
	add = i64Add,
	sub = i64Sub,
	neg = i64Neg,
	mul = i64Mul,
	band = i64Band,
	bor = i64Bor,
	bxor = i64Bxor,
	bnot = i64Bnot,
	lshift = i64Lshift,
	rshift = i64Rshift,
	arshift = i64Arshift,
	eq = i64Eq,
	isZero = i64IsZero,
	lt = i64LtSigned,
	le = sLe,
	gt = sGt,
	ge = sGe,
	cmp = sCmp,
	ltSigned = i64LtSigned,
	ltUnsigned = i64LtUnsigned,
}

local UInt64Lib = {
	new = i64Make,
	fromNumber = i64FromNumber,
	fromParts = i64FromParts,
	fromHex = i64FromHex,
	toNumber = i64ToNumberUnsigned,
	toHex = i64ToHex,
	add = i64Add,
	sub = i64Sub,
	neg = i64Neg,
	mul = i64Mul,
	band = i64Band,
	bor = i64Bor,
	bxor = i64Bxor,
	bnot = i64Bnot,
	lshift = i64Lshift,
	rshift = i64Rshift,
	arshift = i64Arshift,
	eq = i64Eq,
	isZero = i64IsZero,
	lt = i64LtUnsigned,
	le = uLe,
	gt = uGt,
	ge = uGe,
	cmp = uCmp,
	ltSigned = i64LtSigned,
	ltUnsigned = i64LtUnsigned,
}

MathModule.UInt64 = UInt64Lib
MathModule.Int64 = Int64Lib

return MathModule
