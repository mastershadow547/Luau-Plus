--!strict

export type Stopwatch = {
	start: (self: Stopwatch) -> (),
	stop: (self: Stopwatch) -> number,
	reset: (self: Stopwatch) -> (),
	elapsed: (self: Stopwatch) -> number,
	lap: (self: Stopwatch) -> number,
	isRunning: (self: Stopwatch) -> boolean,
}

export type RateWindow = {
	allow: (self: RateWindow) -> boolean,
	remaining: (self: RateWindow) -> number,
	resetAfter: (self: RateWindow) -> number,
}

local OsModule = {}

local function isFinite(x: number): boolean
	return x == x and x ~= math.huge and x ~= -math.huge
end

--------------------------------------------------------------------------------
-- High-Resolution Timing & Benchmarking
--------------------------------------------------------------------------------

function OsModule.now(): number
	return os.clock()
end

function OsModule.since(startClock: number): number
	return math.max(0, os.clock() - startClock)
end

function OsModule.benchmark<T...>(fn: (...any) -> T..., ...: any): (number, boolean, ...any)
	local t0 = os.clock()
	local packed = table.pack(pcall(fn, ...))
	local elapsed = math.max(0, os.clock() - t0)
	local ok = packed[1] :: boolean
	return elapsed, ok, table.unpack(packed, 2, packed.n)
end

function OsModule.createStopwatch(autoStart: boolean?): Stopwatch
	local running = if autoStart ~= nil then autoStart else false
	local accumulated = 0
	local lastStart = if running then os.clock() else 0
	-- Fixed: laps are measured on the stopwatch's own elapsed time. The old
	-- version used wall-clock time, so time spent paused leaked into laps and
	-- lap() on a stopped stopwatch kept growing.
	local lastLapElapsed = 0

	local function currentTotal(): number
		if running then
			return accumulated + math.max(0, os.clock() - lastStart)
		end
		return accumulated
	end

	local sw: Stopwatch
	sw = {
		start = function(_: Stopwatch): ()
			if not running then
				lastStart = os.clock()
				running = true
			end
		end,

		stop = function(_: Stopwatch): number
			if running then
				accumulated += math.max(0, os.clock() - lastStart)
				running = false
			end
			return accumulated
		end,

		-- Zeroes the stopwatch and leaves it stopped.
		reset = function(_: Stopwatch): ()
			accumulated = 0
			lastStart = os.clock()
			lastLapElapsed = 0
			running = false
		end,

		elapsed = function(_: Stopwatch): number
			return currentTotal()
		end,

		lap = function(_: Stopwatch): number
			local total = currentTotal()
			local delta = math.max(0, total - lastLapElapsed)
			lastLapElapsed = total
			return delta
		end,

		isRunning = function(_: Stopwatch): boolean
			return running
		end,
	}

	return sw
end

--------------------------------------------------------------------------------
-- Duration Formatting & Time Conversions
--------------------------------------------------------------------------------

function OsModule.formatDuration(seconds: number, includeMillis: boolean?): string
	-- Fixed: NaN/infinity used to crash string.format("%d", ...).
	if not isFinite(seconds) then
		return if includeMillis then "--:--.---" else "--:--"
	end

	local absSec = math.abs(seconds)
	local totalWhole = math.floor(absSec)
	local hours = totalWhole // 3600
	local minutes = (totalWhole % 3600) // 60
	local secs = totalWhole % 60
	local millis = 0

	if includeMillis then
		millis = math.floor((absSec - totalWhole) * 1000 + 0.5)
		if millis >= 1000 then
			millis = 0
			secs += 1
			if secs >= 60 then
				secs = 0
				minutes += 1
				if minutes >= 60 then
					minutes = 0
					hours += 1
				end
			end
		end
	end

	-- Fixed: no "-00:00" for tiny negative values that display as zero.
	local isZero = hours == 0 and minutes == 0 and secs == 0 and millis == 0
	local sign = if seconds < 0 and not isZero then "-" else ""

	if includeMillis then
		if hours > 0 then
			return string.format("%s%02d:%02d:%02d.%03d", sign, hours, minutes, secs, millis)
		end
		return string.format("%s%02d:%02d.%03d", sign, minutes, secs, millis)
	end

	if hours > 0 then
		return string.format("%s%02d:%02d:%02d", sign, hours, minutes, secs)
	end
	return string.format("%s%02d:%02d", sign, minutes, secs)
end

function OsModule.formatCompact(seconds: number): string
	if not isFinite(seconds) then
		return "--"
	end

	local absSec = math.abs(seconds)
	local sign = if seconds < 0 and absSec >= 0.00005 then "-" else ""

	-- Fixed: values that round up to the next unit (999.96ms, 59.999s) used to
	-- print as "1000.0ms" / "60.00s" / "0m 59s". Promote them to the next unit.
	if absSec >= 59.995 and absSec < 60 then
		absSec = 60
	end

	if absSec < 1 then
		local ms = absSec * 1000
		if ms < 999.95 then
			return string.format("%s%.1fms", sign, ms)
		end
	end

	if absSec < 60 then
		return string.format("%s%.2fs", sign, absSec)
	elseif absSec < 3600 then
		local m = math.floor(absSec // 60)
		local s = math.floor(absSec % 60)
		return string.format("%s%dm %ds", sign, m, s)
	elseif absSec < 86400 then
		local h = math.floor(absSec // 3600)
		local m = math.floor((absSec % 3600) // 60)
		return string.format("%s%dh %dm", sign, h, m)
	end

	local d = math.floor(absSec // 86400)
	local h = math.floor((absSec % 86400) // 3600)
	return string.format("%s%dd %dh", sign, d, h)
end

function OsModule.secondsUntil(targetUnixTimestamp: number, fromTimestamp: number?): number
	local base = if fromTimestamp ~= nil then fromTimestamp else os.time()
	return math.max(0, targetUnixTimestamp - base)
end

local function utcFields(timestamp: number): { [string]: any }?
	if not isFinite(timestamp) then
		return nil
	end
	local ok, result = pcall(function()
		return os.date("!*t", timestamp)
	end)
	if ok and type(result) == "table" then
		return result :: { [string]: any }
	end
	return nil
end

-- Fixed: out-of-range timestamps made os.date return nil and the old code
-- errored indexing it; they now compare as "not the same day".
function OsModule.isSameUtcDay(timestampA: number, timestampB: number): boolean
	local a = utcFields(timestampA)
	local b = utcFields(timestampB)
	if a == nil or b == nil then
		return false
	end
	return a.year == b.year and a.yday == b.yday
end

function OsModule.isoDateUtc(timestamp: number?): string
	local t = if timestamp ~= nil then timestamp else os.time()
	local dt = utcFields(t)
	assert(dt ~= nil, "timestamp is out of range for a UTC date")
	return string.format("%04d-%02d-%02d", dt.year, dt.month, dt.day)
end

--------------------------------------------------------------------------------
-- Clock-Based Rate Window & Timeout Helpers
--------------------------------------------------------------------------------

function OsModule.createRateWindow(maxCalls: number, windowSeconds: number): RateWindow
	assert(maxCalls > 0, "maxCalls must be greater than 0")
	assert(windowSeconds > 0, "windowSeconds must be greater than 0")

	local timestamps: { number } = {}

	local function prune(now: number)
		local cutoff = now - windowSeconds
		local writeIdx = 1
		for i = 1, #timestamps do
			if timestamps[i] > cutoff then
				timestamps[writeIdx] = timestamps[i]
				writeIdx += 1
			end
		end
		for i = #timestamps, writeIdx, -1 do
			timestamps[i] = nil
		end
	end

	local rw: RateWindow
	rw = {
		allow = function(_: RateWindow): boolean
			local now = os.clock()
			prune(now)
			if #timestamps >= maxCalls then
				return false
			end
			table.insert(timestamps, now)
			return true
		end,

		remaining = function(_: RateWindow): number
			prune(os.clock())
			return math.max(0, maxCalls - #timestamps)
		end,

		resetAfter = function(_: RateWindow): number
			local now = os.clock()
			prune(now)
			if #timestamps == 0 then
				return 0
			end
			return math.max(0, (timestamps[1] + windowSeconds) - now)
		end,
	}

	return rw
end

function OsModule.hasTimedOut(startClock: number, timeoutSeconds: number): boolean
	return (os.clock() - startClock) >= timeoutSeconds
end

--------------------------------------------------------------------------------
-- Safe Environment & Date Wrappers
--------------------------------------------------------------------------------

function OsModule.safeDate(format: string?, time: number?): string | { [string]: any }?
	local ok, result = pcall(function()
		if time ~= nil then
			return os.date(format, time)
		elseif format ~= nil then
			return os.date(format)
		end
		return os.date()
	end)
	return if ok then result else nil
end

function OsModule.safeClock(): number
	local ok, val = pcall(os.clock)
	return if ok and typeof(val) == "number" then val else 0
end

return OsModule
