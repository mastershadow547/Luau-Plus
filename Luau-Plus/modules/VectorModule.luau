--!strict
--!native

local VectorModule = {}

local EPSILON = 1e-6
local EPSILON_SQ = EPSILON * EPSILON

-- True for a finite, usable magnitude above the threshold. Written as a
-- positive test so NaN fails it (NaN <= EPSILON is false, which used to let
-- NaN vectors slip through as "non-zero").
local function isUsable(mag: number): boolean
	return mag > EPSILON and mag < math.huge
end

--------------------------------------------------------------------------------
-- Construction & Conversion
--------------------------------------------------------------------------------

function VectorModule.vec2(x: number, y: number): vector
	return vector.create(x, y, 0)
end

function VectorModule.vec3(x: number, y: number, z: number): vector
	return vector.create(x, y, z)
end

function VectorModule.fromAngle2D(radians: number, length: number?): vector
	local mag = if length ~= nil then length else 1
	return vector.create(math.cos(radians) * mag, math.sin(radians) * mag, 0)
end

function VectorModule.toTuple3(v: vector): (number, number, number)
	return v.x, v.y, v.z
end

function VectorModule.toTuple2(v: vector): (number, number)
	return v.x, v.y
end

--------------------------------------------------------------------------------
-- Lengths, Distances & Comparisons
--------------------------------------------------------------------------------

function VectorModule.length(v: vector): number
	return vector.magnitude(v)
end

function VectorModule.lengthSq(v: vector): number
	return vector.dot(v, v)
end

function VectorModule.distance(a: vector, b: vector): number
	return vector.magnitude(b - a)
end

function VectorModule.distanceSq(a: vector, b: vector): number
	local d = b - a
	return vector.dot(d, d)
end

function VectorModule.normalizeSafe(v: vector, fallback: vector?): vector
	local mag = vector.magnitude(v)
	if not isUsable(mag) then
		return if fallback ~= nil then fallback else vector.zero
	end
	return v / mag
end

function VectorModule.withLength(v: vector, exactLength: number): vector
	local mag = vector.magnitude(v)
	if not isUsable(mag) then
		return vector.zero
	end
	return (v / mag) * exactLength
end

-- Fixed: math.clamp throws when min > max, so swapped bounds crashed. They are
-- now reordered.
function VectorModule.clampMagnitude(v: vector, minLen: number, maxLen: number): vector
	local lo = math.min(minLen, maxLen)
	local hi = math.max(minLen, maxLen)
	local mag = vector.magnitude(v)
	if not isUsable(mag) then
		return if lo > 0 then vector.create(lo, 0, 0) else vector.zero
	end
	local clampedMag = math.clamp(mag, lo, hi)
	if clampedMag == mag then
		return v
	end
	return (v / mag) * clampedMag
end

function VectorModule.approx(a: vector, b: vector, epsilon: number?): boolean
	local eps = if epsilon ~= nil then epsilon else EPSILON
	return math.abs(a.x - b.x) <= eps and math.abs(a.y - b.y) <= eps and math.abs(a.z - b.z) <= eps
end

function VectorModule.isZero(v: vector, epsilon: number?): boolean
	local eps = if epsilon ~= nil then epsilon else EPSILON
	return vector.magnitude(v) <= eps
end

--------------------------------------------------------------------------------
-- Interpolation & Smoothing
--------------------------------------------------------------------------------

function VectorModule.lerp(a: vector, b: vector, t: number): vector
	return a + (b - a) * t
end

function VectorModule.lerpClamped(a: vector, b: vector, t: number): vector
	local alpha = math.clamp(t, 0, 1)
	return a + (b - a) * alpha
end

-- Fixed: maxDelta <= 0 used to teleport straight to the target. It now moves
-- by max(maxDelta, 0), so a zero or negative step stays put.
function VectorModule.moveTowards(current: vector, target: vector, maxDelta: number): vector
	local delta = target - current
	local dist = vector.magnitude(delta)
	local step = math.max(maxDelta, 0)
	if dist <= step or dist <= EPSILON then
		return target
	end
	return current + (delta / dist) * step
end

function VectorModule.damp(current: vector, target: vector, lambda: number, dt: number): vector
	local alpha = 1 - math.exp(-lambda * dt)
	return current + (target - current) * alpha
end

function VectorModule.nlerp(a: vector, b: vector, t: number): vector
	local blended = a + (b - a) * math.clamp(t, 0, 1)
	return VectorModule.normalizeSafe(blended, VectorModule.normalizeSafe(a))
end

--------------------------------------------------------------------------------
-- Projection, Rejection, Reflection & Sliding
--------------------------------------------------------------------------------

-- Fixed: the threshold was compared against the SQUARED length with the
-- unsquared epsilon, so any axis shorter than 0.001 was treated as zero.
function VectorModule.project(v: vector, onto: vector): vector
	local denom = vector.dot(onto, onto)
	if not (denom > EPSILON_SQ and denom < math.huge) then
		return vector.zero
	end
	local scale = vector.dot(v, onto) / denom
	return onto * scale
end

function VectorModule.reject(v: vector, fromAxis: vector): vector
	return v - VectorModule.project(v, fromAxis)
end

function VectorModule.reflect(incident: vector, normal: vector): vector
	local n = VectorModule.normalizeSafe(normal)
	local d = vector.dot(incident, n)
	return incident - n * (2 * d)
end

function VectorModule.slide(velocity: vector, surfaceNormal: vector): vector
	local n = VectorModule.normalizeSafe(surfaceNormal)
	local intoSurface = vector.dot(velocity, n)
	if intoSurface < 0 then
		return velocity - n * intoSurface
	end
	return velocity
end

--------------------------------------------------------------------------------
-- Angles, Rotation & Component Helpers
--------------------------------------------------------------------------------

function VectorModule.angleBetween(a: vector, b: vector): number
	local magA = vector.magnitude(a)
	local magB = vector.magnitude(b)
	if not isUsable(magA) or not isUsable(magB) then
		return 0
	end
	local cosTheta = math.clamp(vector.dot(a, b) / (magA * magB), -1, 1)
	return math.acos(cosTheta)
end

function VectorModule.signedAngle2D(a: vector, b: vector): number
	local crossZ = a.x * b.y - a.y * b.x
	local dotAB = a.x * b.x + a.y * b.y
	return math.atan2(crossZ, dotAB)
end

function VectorModule.rotate2D(v: vector, radians: number): vector
	local c = math.cos(radians)
	local s = math.sin(radians)
	return vector.create(v.x * c - v.y * s, v.x * s + v.y * c, v.z)
end

function VectorModule.rotateAroundAxis(v: vector, axis: vector, radians: number): vector
	-- Rodrigues' rotation formula
	-- Fixed: a zero axis used to return v * cos(angle), shrinking the vector.
	-- With no valid axis there is nothing to rotate around, so v is unchanged.
	if not isUsable(vector.magnitude(axis)) then
		return v
	end
	local k = VectorModule.normalizeSafe(axis)
	local cosA = math.cos(radians)
	local sinA = math.sin(radians)
	local term1 = v * cosA
	local term2 = vector.cross(k, v) * sinA
	local term3 = k * (vector.dot(k, v) * (1 - cosA))
	return term1 + term2 + term3
end

function VectorModule.snap(v: vector, gridSize: number): vector
	if gridSize == 0 then
		return v
	end
	return vector.create(
		math.floor(v.x / gridSize + 0.5) * gridSize,
		math.floor(v.y / gridSize + 0.5) * gridSize,
		math.floor(v.z / gridSize + 0.5) * gridSize
	)
end

-- Fixed: math.clamp throws when a component's min > max; the bounds are now
-- ordered per component first.
function VectorModule.componentClamp(v: vector, minVec: vector, maxVec: vector): vector
	return vector.create(
		math.clamp(v.x, math.min(minVec.x, maxVec.x), math.max(minVec.x, maxVec.x)),
		math.clamp(v.y, math.min(minVec.y, maxVec.y), math.max(minVec.y, maxVec.y)),
		math.clamp(v.z, math.min(minVec.z, maxVec.z), math.max(minVec.z, maxVec.z))
	)
end

function VectorModule.withX(v: vector, x: number): vector
	return vector.create(x, v.y, v.z)
end

function VectorModule.withY(v: vector, y: number): vector
	return vector.create(v.x, y, v.z)
end

function VectorModule.withZ(v: vector, z: number): vector
	return vector.create(v.x, v.y, z)
end

return VectorModule
