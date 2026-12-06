# luau-Plus

A collection of ten standalone, strictly typed utility modules for Luau (Roblox and standalone Luau). Each module is a single file with no dependencies on the others, so you can copy just the ones you need.

```
luauPlus/
└── modules/
    ├── Bit32Module.luau
    ├── BufferModule.luau
    ├── CoroutineModule.luau
    ├── EncodingModule.luau
    ├── MathModule.luau
    ├── OsModule.luau
    ├── StringModule.luau
    ├── TableModule.luau
    ├── Utf8Module.luau
    └── VectorModule.luau
```

## Contents

- [Design principles](#design-principles)
- [Installation and usage](#installation-and-usage)
- [Bit32Module](#bit32module)
- [BufferModule](#buffermodule)
- [CoroutineModule](#coroutinemodule)
- [EncodingModule](#encodingmodule)
- [MathModule](#mathmodule)
- [OsModule](#osmodule)
- [StringModule](#stringmodule)
- [TableModule](#tablemodule)
- [Utf8Module](#utf8module)
- [VectorModule](#vectormodule)
- [Notes and caveats](#notes-and-caveats)

## Design principles

- **Strict typing.** Every file starts with `--!strict`, and all public functions are annotated.
- **Native codegen where it helps.** Number-crunching modules (`Bit32`, `Buffer`, `Math`, `Vector`) also use `--!native`.
- **Edge cases handled.** NaN, infinity, empty inputs, out-of-range arguments and invalid UTF-8 are handled deliberately rather than left to crash or loop.
- **Deterministic where it matters.** The PRNGs match their reference algorithms, and `weightedChoice` and the set operations give repeatable results.
- **Exact 64-bit math.** Luau numbers are doubles, so 64-bit values are carried as two 32-bit halves and every intermediate stays under 2^53.

## Installation and usage

Copy the `.luau` files you want into your project (for example `ReplicatedStorage/luauPlus`) and `require` them:

```lua
local MathPlus = require(script.Parent.MathModule)
local StringPlus = require(script.Parent.StringModule)

print(MathPlus.damp(0, 10, 5, 1 / 60))
print(StringPlus.padStart("7", 3, "0")) --> 007
```

---

## Bit32Module

Bit manipulation helpers built on `bit32`. All inputs are truncated to unsigned 32-bit integers first, so negative numbers and fractions behave predictably.

| Group | Functions |
| --- | --- |
| Rotation and byte order | `rotl`, `rotr`, `swap16`, `swap32` |
| Counting and scanning | `popcount`, `bitWidth`, `clz`, `ctz`, `parity`, `reverseBits` |
| Single bits | `getBit`, `setBit`, `toggleBit` |
| Bit fields | `packFields`, `unpackFields`, `signExtend` |
| Powers of two | `isPowerOfTwo`, `nextPowerOfTwo` |

```lua
Bit32.rotl(0x80000001, 1)        --> 3
Bit32.popcount(0xFF)             --> 8
Bit32.clz(1)                     --> 31
Bit32.signExtend(0xFF, 8)        --> -1
Bit32.nextPowerOfTwo(100)        --> 128

local packed = Bit32.packFields({ { value = 5, width = 3 }, { value = 2, width = 4 } })
Bit32.unpackFields(packed, { 3, 4 }) --> { 5, 2 }
```

Notes: `nextPowerOfTwo` saturates at 2^31. `clz` and `ctz` return 32 for zero. `signExtend` returns a normal signed number.

## BufferModule

Tools for working with Luau `buffer` values.

| Group | Functions |
| --- | --- |
| Slicing and search | `clone`, `slice`, `concat`, `equals`, `indexOfByte`, `indexOf` |
| Varint and ZigZag | `zigZagEncode32`, `zigZagDecode32`, `writeVarUint32`, `readVarUint32`, `writeVarInt32`, `readVarInt32` |
| Length-prefixed data | `writeString16`, `readString16`, `writeBuffer32`, `readBuffer32` |
| Bitstreams | `createBitReader`, `createBitWriter` |
| Hex | `toHex`, `fromHex`, `toHexDump` |

Write functions take `(buffer, offset, value)` and return the next offset; read functions return `(value, nextOffset)`.

```lua
local b = buffer.create(16)
local pos = Buffer.writeVarInt32(b, 0, -300)
local value, nextPos = Buffer.readVarInt32(b, 0) --> -300, pos

local w = Buffer.createBitWriter()
w:writeBits(5, 3)
w:writeBool(true)
w:writeSignedBits(-2, 4)
local r = Buffer.createBitReader(w:toBuffer())
r:readBits(3)       --> 5
r:readBool()        --> true
r:readSignedBits(4) --> -2

Buffer.toHex(buffer.fromstring("Hi")) --> "4869"
```

Notes: bitstreams are least-significant-bit first. Reads past the end, corrupt length prefixes and overlong varints raise clear errors. `writeSignedBits` rejects values that do not fit.

## CoroutineModule

Safer coroutine handling and small orchestration helpers.

| Group | Functions |
| --- | --- |
| Safe execution | `safeResume`, `tryCreate`, `wrapWithCatch` |
| Cooperative yielding | `yieldIfNeeded`, `stepYield`, `awaitSignal` |
| Orchestration | `all`, `race` |
| Reusable runner | `createRunner` (`start`, `resume`, `reset`, `status`, `isDead`, `getResult`) |

```lua
local safe = Coroutine.tryCreate(function(x) return x * 2 end)
safe(21) --> true, 42

local ok, results = Coroutine.all({
	function() coroutine.yield() return "a" end,
	function() return "b" end,
})

local runner = Coroutine.createRunner(function(n)
	local got = coroutine.yield(n + 1)
	return got * 2
end)
runner:start(1)   --> true
runner:resume(10) --> true, 20
```

Notes: `tryCreate` and `wrapWithCatch` use `pcall`/`xpcall`, so yields pass through correctly. `all` and `race` resume tasks themselves, so a task that yields through a scheduler call such as `task.wait` is resumed early. Use `coroutine.yield()` inside those tasks. `awaitSignal` needs a yieldable context.

## EncodingModule

| Function | Description |
| --- | --- |
| `Base64Encode(data)` | Returns the Base64 string, or `nil` if the input is not a string. |
| `Base64Decode(data)` | Returns the decoded string, or `nil` for invalid input. |

Uses Roblox's `EncodingService` when it is available, and a pure-Luau RFC 4648 implementation otherwise, so requiring the module never errors outside Roblox.

```lua
Encoding.Base64Encode("Hello") --> "SGVsbG8="
Encoding.Base64Decode("SGVsbG8=") --> "Hello"
```

## MathModule

The largest module: smoothing, statistics, probability, geometry, seeded random generators and 64-bit integers.

| Group | Functions |
| --- | --- |
| Smoothing and interpolation | `moveTowards`, `damp`, `smoothstep`, `smootherstep`, `pingPong`, `wrapAngle`, `lerpAngle`, `invLerp` |
| Number helpers | `approx`, `roundTo`, `snap` |
| Statistics | `sum`, `mean`, `median`, `variance` (accept an array or varargs) |
| Combinatorics and probability | `factorial`, `nPr`, `nCr`, `weightedChoice`, `gaussian` |
| Geometry | `distSq2D`, `distance2D`, `distSq3D`, `distance3D`, `distSq`, `pointInBox2D`, `pointInBox3D`, `pointInCircle`, `segmentClosestPoint2D`, `segmentClosestPoint3D` |
| Seeded PRNGs | `createPCG32`, `createXoshiro256` |
| 64-bit integers | `Int64`, `UInt64` libraries |

```lua
Math.damp(current, target, 8, dt)         -- frame-rate independent smoothing
Math.median({ 5, 1, 3 })                  --> 3
Math.nCr(5, 2)                            --> 10
Math.weightedChoice({ common = 70, rare = 25, epic = 5 })
```

### Seeded random generators

Both return a `PRNG` with `nextUint32`, `nextFloat`, `nextRange`, `getState` and `setState`, so a run can be saved and replayed exactly.

- **`createPCG32(seed?, stream?)`** is PCG-XSH-RR with 64-bit state and matches the reference implementation. `createPCG32(42, 54)` yields `0xa15c02b7, 0x7b47f409, 0xba1d3330, ...`.
- **`createXoshiro256(seed?)`** is xoshiro256** with a real 256-bit state, seeded through SplitMix64. `nextUint32` returns the high 32 bits of each 64-bit output.

```lua
local rng = Math.createPCG32(12345)
local saved = rng:getState()
local a = rng:nextFloat()
rng:setState(saved)
assert(rng:nextFloat() == a) -- identical replay

Math.weightedChoice(weights, function() return rng:nextFloat() end)
```

### 64-bit integers

`Int64` and `UInt64` store `{ hi, lo }` 32-bit halves. They share the bit-level operations and differ in how comparison and `toNumber` read the value.

```
new, fromNumber, fromParts, fromHex, toNumber, toHex,
add, sub, neg, mul, band, bor, bxor, bnot,
lshift, rshift, arshift, eq, isZero,
lt, le, gt, ge, cmp, ltSigned, ltUnsigned
```

```lua
local a = Math.UInt64.fromHex("0xFFFFFFFFFFFFFFFF")
local b = Math.UInt64.fromNumber(1)
Math.UInt64.toHex(Math.UInt64.add(a, b)) --> "0x0000000000000000"
```

Notes: `fromNumber` and `toNumber` are exact only up to 2^53. Use `fromHex` or `fromParts` for larger values.

## OsModule

Timing, duration formatting and rate limiting.

| Group | Functions |
| --- | --- |
| Timing and benchmarking | `now`, `since`, `benchmark`, `createStopwatch`, `hasTimedOut` |
| Formatting and dates | `formatDuration`, `formatCompact`, `secondsUntil`, `isSameUtcDay`, `isoDateUtc` |
| Rate limiting | `createRateWindow` (`allow`, `remaining`, `resetAfter`) |
| Safe wrappers | `safeDate`, `safeClock` |

```lua
OsModule.formatDuration(3725)          --> "01:02:05"
OsModule.formatDuration(65.5, true)    --> "01:05.500"
OsModule.formatCompact(0.0042)         --> "4.2ms"

local sw = OsModule.createStopwatch(true)
sw:lap()      -- time since the last lap, excluding paused time
sw:stop()

local limiter = OsModule.createRateWindow(5, 10) -- 5 calls per 10 seconds
if limiter:allow() then --[[ do the thing ]] end
```

## StringModule

| Group | Functions |
| --- | --- |
| Trimming and checks | `trim`, `trimStart`, `trimEnd`, `startsWith`, `endsWith` |
| Splitting and padding | `split`, `padStart`, `padEnd` |
| Matching and distance | `globMatch`, `levenshtein` |
| Inspection | `hexDump` |

```lua
String.trim("  hi  ")                 --> "hi"
String.trim("--hi--", "-")           --> "hi"
String.split("a,b,,c", ",")          --> { "a", "b", "", "c" }
String.globMatch("report_v2.txt", "report_*.t?t") --> true
String.levenshtein("kitten", "sitting")           --> 3
String.padStart("7", 3, "0")         --> "007"
```

Notes: `split` treats the delimiter as plain text by default; pass `false` as the third argument for pattern matching. `levenshtein` and the trim functions work on bytes.

## TableModule

| Group | Functions |
| --- | --- |
| Copy, freeze, compare | `deepCopy`, `deepFreeze`, `reconcile`, `deepEqual` |
| Array and dictionary | `keys`, `values`, `map`, `filter`, `reduce` |
| Set operations | `union`, `intersection`, `difference` |

```lua
local copy = Table.deepCopy(config)          -- handles cycles, shares metatables
Table.deepFreeze(settings)
Table.reconcile(playerData, defaultData)     -- fills in missing keys only
Table.deepEqual({ 1, { 2 } }, { 1, { 2 } })  --> true

Table.union({ 1, 2, 3 }, { 3, 4 })           --> { 1, 2, 3, 4 }
Table.intersection({ 1, 2, 3 }, { 2, 3, 4 }) --> { 2, 3 }
```

Notes: set operations accept arrays or dictionaries used as sets, remove duplicates, and keep first-seen order. `deepCopy` and `deepEqual` handle cyclic tables, and `deepEqual` treats NaN as equal to NaN.

## Utf8Module

Unicode-aware string handling. Functions that iterate characters work on a sanitized copy, so invalid UTF-8 never throws.

| Group | Functions |
| --- | --- |
| Validation | `isValid`, `invalidOffset`, `sanitize` |
| Inspection and iteration | `charCount`, `toCodepoints`, `fromCodepoints`, `entries`, `forEach` |
| Slicing and transforms | `sub`, `reverse`, `stripControlChars`, `stripCombiningMarks` |
| Escaping and width | `escapeNonAscii`, `displayWidth` |

```lua
Utf8.sub("héllo", 1, 2)          --> "hé"
Utf8.sanitize("ok\255bad")       --> "ok\u{FFFD}bad"
Utf8.escapeNonAscii("héllo")     --> "h\u{00E9}llo"
Utf8.displayWidth("日本語")        --> 6
Utf8.stripCombiningMarks("é")    -- removes accents from decomposed text
```

Notes: `sub` uses 1-based inclusive character indices and accepts negative indices. `displayWidth` is an approximation based on common wide and zero-width blocks. `reverse` keeps combining marks attached to their letter but does not understand multi-codepoint emoji sequences.

## VectorModule

Helpers for the native Luau `vector` type (3 components; 2D helpers use `x` and `y`).

| Group | Functions |
| --- | --- |
| Construction and conversion | `vec2`, `vec3`, `fromAngle2D`, `toTuple2`, `toTuple3` |
| Length and comparison | `length`, `lengthSq`, `distance`, `distanceSq`, `normalizeSafe`, `withLength`, `clampMagnitude`, `approx`, `isZero` |
| Interpolation | `lerp`, `lerpClamped`, `moveTowards`, `damp`, `nlerp` |
| Projection and reflection | `project`, `reject`, `reflect`, `slide` |
| Angles and rotation | `angleBetween`, `signedAngle2D`, `rotate2D`, `rotateAroundAxis` |
| Components | `snap`, `componentClamp`, `withX`, `withY`, `withZ` |

```lua
local dir = Vector.normalizeSafe(target - origin, vector.create(0, 0, 1))
local bounced = Vector.reflect(velocity, wallNormal)
local slid = Vector.slide(velocity, groundNormal)
local turned = Vector.rotateAroundAxis(forward, vector.create(0, 1, 0), math.rad(90))
```

Notes: zero, NaN and infinite vectors never produce NaN results; functions return a fallback or the zero vector instead.

## Notes and caveats

- The 64-bit integer and PRNG code relies on every intermediate staying below 2^53. This is true by construction, but keep it in mind if you modify those functions.
- `EncodingModule` is the only module that touches a Roblox service, and it does so lazily and safely.
- Contributions and bug reports are welcome. Please include a minimal reproduction and the Luau version you are using.

## License

Add your preferred license here (for example MIT).
