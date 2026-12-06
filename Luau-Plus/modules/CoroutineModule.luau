--!strict

local CoroutineModule = {}

export type TaskStatus = "suspended" | "running" | "normal" | "dead"

export type ResumableRunner<TArgs..., TResult...> = {
	start: (self: ResumableRunner<TArgs..., TResult...>, TArgs...) -> boolean,
	resume: (self: ResumableRunner<TArgs..., TResult...>, ...any) -> (boolean, ...any),
	reset: (self: ResumableRunner<TArgs..., TResult...>, fn: ((TArgs...) -> TResult...)?) -> (),
	status: (self: ResumableRunner<TArgs..., TResult...>) -> TaskStatus,
	isDead: (self: ResumableRunner<TArgs..., TResult...>) -> boolean,
	getResult: (self: ResumableRunner<TArgs..., TResult...>) -> (boolean, ...any),
}

--------------------------------------------------------------------------------
-- Safe Execution & Error Context
--------------------------------------------------------------------------------

function CoroutineModule.safeResume(co: thread, ...: any): (boolean, string?, ...any)
	local currentStatus = coroutine.status(co)
	if currentStatus == "dead" then
		return false, "Cannot resume a dead coroutine"
	end
	if currentStatus == "running" then
		return false, "Cannot resume a currently running coroutine"
	end
	-- Fixed: a coroutine that is itself waiting on the current one ("normal")
	-- cannot be resumed either; previously this fell through to a confusing error.
	if currentStatus ~= "suspended" then
		return false, "Cannot resume a coroutine that is not suspended (status: " .. currentStatus .. ")"
	end

	local results = table.pack(coroutine.resume(co, ...))
	local ok = results[1] :: boolean

	if ok then
		return true, nil, table.unpack(results, 2, results.n)
	end

	local errMsg = tostring(results[2])
	local trace = debug.traceback(co, errMsg, 1)
	return false, trace
end

-- Fixed: uses pcall instead of a throwaway coroutine. The old version treated
-- the first yield as "finished", returned the yielded values as results and
-- abandoned the thread. pcall lets yields pass through to the caller correctly.
function CoroutineModule.tryCreate<TArgs..., TResult...>(fn: (TArgs...) -> TResult...): (TArgs...) -> (boolean, ...any)
	return function(...: TArgs...): (boolean, ...any)
		return pcall(fn, ...)
	end
end

-- Fixed: same yield problem as tryCreate. xpcall keeps yields working and the
-- handler captures the traceback at the point of the error.
function CoroutineModule.wrapWithCatch<TArgs..., TResult...>(
	fn: (TArgs...) -> TResult...,
	onError: (err: string, traceback: string) -> ()
): (TArgs...) -> ...any
	return function(...: TArgs...): ...any
		local errText = ""
		local trace = ""
		local results = table.pack(xpcall(fn, function(err: any): any
			errText = tostring(err)
			trace = debug.traceback(errText, 2)
			return err
		end, ...))

		if results[1] == true then
			return table.unpack(results, 2, results.n)
		end

		onError(errText, trace)
		return nil
	end
end

--------------------------------------------------------------------------------
-- Cooperative Yielding & Throttling
--------------------------------------------------------------------------------

function CoroutineModule.yieldIfNeeded(startClock: number, budgetSeconds: number): number
	local now = os.clock()
	if (now - startClock) >= budgetSeconds then
		-- Cannot yield from a non-yieldable context (e.g. inside a metamethod
		-- or pcall boundary on some hosts); keep working instead of erroring.
		if not coroutine.isyieldable() then
			return startClock
		end
		coroutine.yield()
		return os.clock()
	end
	return startClock
end

function CoroutineModule.stepYield(stepIndex: number, everyN: number): ()
	if everyN > 0 and (stepIndex % everyN) == 0 and coroutine.isyieldable() then
		coroutine.yield()
	end
end

function CoroutineModule.awaitSignal<T...>(
	connectFn: (callback: (T...) -> ()) -> any,
	disconnectFn: ((conn: any) -> ())?
): T...
	assert(coroutine.isyieldable(), "awaitSignal must be called inside a coroutine")
	local threadRef = coroutine.running()

	local conn: any
	local resumed = false
	local payload: { any } = {}
	local payloadLen = 0

	local function cleanup()
		if conn ~= nil then
			local c = conn
			conn = nil
			if disconnectFn ~= nil then
				disconnectFn(c)
			elseif typeof(c) == "RBXScriptConnection" then
				c:Disconnect()
			elseif typeof(c) == "function" then
				c()
			end
		end
	end

	conn = connectFn(function(...: any)
		if resumed then
			return
		end
		resumed = true
		payload = table.pack(...)
		payloadLen = select("#", ...)
		cleanup()

		if coroutine.status(threadRef) == "suspended" then
			coroutine.resume(threadRef, table.unpack(payload, 1, payloadLen))
		end
	end)

	if resumed then
		-- Fixed: the signal fired synchronously, before `conn` was assigned, so
		-- the callback's cleanup() had nothing to disconnect. Clean up now.
		cleanup()
	else
		coroutine.yield()
	end

	return table.unpack(payload, 1, payloadLen)
end

--------------------------------------------------------------------------------
-- Multi-Coroutine Orchestration (All / Race)
--
-- These drive plain coroutines cooperatively: each pass resumes every
-- suspended task once, then yields the caller. Tasks should yield with
-- coroutine.yield(). A task that yields through a host scheduler (such as
-- task.wait) will be resumed early by these helpers, because the helpers, not
-- the scheduler, own the resume calls.
--------------------------------------------------------------------------------

local function closeAllSuspended(threads: { thread }, total: number, except: number?)
	for j = 1, total do
		local other = threads[j]
		if other ~= nil and j ~= except and coroutine.status(other) == "suspended" then
			coroutine.close(other)
		end
	end
end

function CoroutineModule.all(tasks: { () -> any }): (boolean, { any } | string)
	local total = #tasks
	if total == 0 then
		return true, {}
	end

	local threads: { thread } = table.create(total) :: { thread }
	local results: { any } = table.create(total) :: { any }
	local completed = 0

	for i = 1, total do
		local co = coroutine.create(function()
			return tasks[i]()
		end)
		threads[i] = co

		local pack = table.pack(coroutine.resume(co))
		if not pack[1] then
			closeAllSuspended(threads, total, nil)
			return false, tostring(pack[2])
		end

		if coroutine.status(co) == "dead" then
			completed += 1
			results[i] = pack[2]
		end
	end

	while completed < total do
		-- Yield first so every pass gives the caller's scheduler a turn. If we
		-- are not yieldable, closing the tasks is safer than spinning forever.
		if not coroutine.isyieldable() then
			closeAllSuspended(threads, total, nil)
			return false, "CoroutineModule.all: tasks yielded but the caller cannot yield"
		end
		coroutine.yield()

		for i = 1, total do
			local co = threads[i]
			if coroutine.status(co) == "suspended" then
				local pack = table.pack(coroutine.resume(co))
				if not pack[1] then
					closeAllSuspended(threads, total, nil)
					return false, tostring(pack[2])
				end
				if coroutine.status(co) == "dead" then
					completed += 1
					results[i] = pack[2]
				end
			end
		end
	end

	return true, results
end

function CoroutineModule.race(tasks: { () -> any }): (boolean, any)
	local total = #tasks
	if total == 0 then
		return false, "No tasks provided to race"
	end

	local threads: { thread } = table.create(total) :: { thread }
	for i = 1, total do
		threads[i] = coroutine.create(tasks[i])
	end

	local first = true
	while true do
		if not first then
			if not coroutine.isyieldable() then
				closeAllSuspended(threads, total, nil)
				return false, "CoroutineModule.race: tasks yielded but the caller cannot yield"
			end
			coroutine.yield()
		end
		first = false

		for i = 1, total do
			local co = threads[i]
			if coroutine.status(co) == "suspended" then
				local pack = table.pack(coroutine.resume(co))
				if not pack[1] then
					closeAllSuspended(threads, total, i)
					return false, tostring(pack[2])
				end
				if coroutine.status(co) == "dead" then
					closeAllSuspended(threads, total, i)
					return true, pack[2]
				end
			end
		end
	end
end

--------------------------------------------------------------------------------
-- Reusable / Resettable Coroutine Runner
--------------------------------------------------------------------------------

function CoroutineModule.createRunner<TArgs..., TResult...>(initialFn: (TArgs...) -> TResult...): ResumableRunner<TArgs..., TResult...>
	local currentFn: (TArgs...) -> TResult... = initialFn
	local thread: thread? = nil
	local lastOk = false
	local lastValues: { any } = {}
	local lastValuesLen = 0

	local function closeExisting()
		if thread ~= nil and coroutine.status(thread) == "suspended" then
			coroutine.close(thread)
		end
		thread = nil
	end

	local function record(pack: { [number]: any, n: number })
		lastOk = pack[1] :: boolean
		lastValuesLen = math.max(0, pack.n - 1)
		lastValues = table.create(lastValuesLen)
		for i = 1, lastValuesLen do
			lastValues[i] = pack[i + 1]
		end
	end

	local runner: ResumableRunner<TArgs..., TResult...>
	runner = {
		start = function(_: ResumableRunner<TArgs..., TResult...>, ...: TArgs...): boolean
			closeExisting()
			local co = coroutine.create(currentFn)
			thread = co
			record(table.pack(coroutine.resume(co, ...)))
			return lastOk
		end,

		resume = function(_: ResumableRunner<TArgs..., TResult...>, ...: any): (boolean, ...any)
			local co = thread
			if co == nil or coroutine.status(co) ~= "suspended" then
				return false, "Runner is not suspended"
			end
			record(table.pack(coroutine.resume(co, ...)))
			return lastOk, table.unpack(lastValues, 1, lastValuesLen)
		end,

		reset = function(_: ResumableRunner<TArgs..., TResult...>, fn: ((TArgs...) -> TResult...)?)
			closeExisting()
			if fn ~= nil then
				currentFn = fn
			end
			lastOk = false
			lastValues = {}
			lastValuesLen = 0
		end,

		status = function(_: ResumableRunner<TArgs..., TResult...>): TaskStatus
			if thread == nil then
				return "dead"
			end
			return coroutine.status(thread)
		end,

		isDead = function(_: ResumableRunner<TArgs..., TResult...>): boolean
			return thread == nil or coroutine.status(thread) == "dead"
		end,

		getResult = function(_: ResumableRunner<TArgs..., TResult...>): (boolean, ...any)
			return lastOk, table.unpack(lastValues, 1, lastValuesLen)
		end,
	}

	return runner
end

return CoroutineModule
