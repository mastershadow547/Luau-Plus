--!strict

export type Dictionary<K, V> = { [K]: V }
export type Array<T> = { T }

local TableModule = {}

--------------------------------------------------------------------------------
-- Deep Copy, Freeze, Reconcile & Equality
--------------------------------------------------------------------------------

-- Fixed: table KEYS are now kept by reference and metatables are shared, not
-- cloned. Cloning keys broke lookups by the original key object (sets of
-- tables), and cloning metatables silently duplicated whole class tables
-- reached through __index, so clones no longer shared their class.
local function copyInternal(value: any, seen: { [any]: any }): any
	if typeof(value) ~= "table" then
		return value
	end

	local existing = seen[value]
	if existing ~= nil then
		return existing
	end

	local clone: { [any]: any } = {}
	seen[value] = clone

	for k, v in pairs(value) do
		clone[k] = if typeof(v) == "table" then copyInternal(v, seen) else v
	end

	local mt = getmetatable(value)
	if typeof(mt) == "table" then
		setmetatable(clone, mt)
	end

	return clone
end

function TableModule.deepCopy<T>(value: T): T
	if typeof(value) ~= "table" then
		return value
	end
	local seen: { [any]: any } = {}
	return (copyInternal(value, seen) :: any) :: T
end

local function freezeInternal(value: { [any]: any }, visited: { [{ [any]: any }]: boolean }): ()
	if visited[value] then
		return
	end
	visited[value] = true

	for _, v in pairs(value) do
		if typeof(v) == "table" then
			freezeInternal(v :: { [any]: any }, visited)
		end
	end

	if not table.isfrozen(value) then
		-- Fixed: table.freeze throws for tables with a protected metatable
		-- (__metatable set). Skip those instead of aborting the whole freeze.
		pcall(table.freeze, value)
	end
end

function TableModule.deepFreeze<T>(tbl: T): T
	if typeof(tbl) ~= "table" then
		return tbl
	end
	local visited: { [{ [any]: any }]: boolean } = {}
	freezeInternal(tbl :: { [any]: any }, visited)
	return tbl
end

local function reconcileInternal(
	target: { [any]: any },
	template: { [any]: any },
	visited: { [any]: { [any]: boolean } },
	copiedDefaults: { [any]: any }
): ()
	local seenTargets = visited[template]
	if seenTargets ~= nil and seenTargets[target] then
		return
	end
	if seenTargets == nil then
		seenTargets = {}
		visited[template] = seenTargets
	end
	seenTargets[target] = true

	for k, defaultVal in pairs(template) do
		local currentVal = target[k]
		if currentVal == nil then
			if typeof(defaultVal) == "table" then
				target[k] = copyInternal(defaultVal, copiedDefaults)
			else
				target[k] = defaultVal
			end
		elseif typeof(currentVal) == "table" and typeof(defaultVal) == "table" then
			reconcileInternal(currentVal :: { [any]: any }, defaultVal :: { [any]: any }, visited, copiedDefaults)
		end
	end
end

function TableModule.reconcile<T>(target: T, template: T): T
	if typeof(target) ~= "table" or typeof(template) ~= "table" then
		return target
	end
	local visited: { [any]: { [any]: boolean } } = {}
	local copiedDefaults: { [any]: any } = {}
	reconcileInternal(target :: { [any]: any }, template :: { [any]: any }, visited, copiedDefaults)
	return target
end

local function equalInternal(a: any, b: any, pairsSeen: { [any]: { [any]: boolean } }): boolean
	if a == b then
		return true
	end
	-- Fixed: NaN ~= NaN made deepEqual({x = 0/0}, {x = 0/0}) false.
	if a ~= a and b ~= b then
		return true
	end
	if typeof(a) ~= "table" or typeof(b) ~= "table" then
		return false
	end

	local aSeen = pairsSeen[a]
	if aSeen ~= nil and aSeen[b] then
		return true
	end

	if aSeen == nil then
		aSeen = {}
		pairsSeen[a] = aSeen
	end
	aSeen[b] = true

	for k, vA in pairs(a) do
		local vB = b[k]
		if vB == nil then
			return false
		end
		if not equalInternal(vA, vB, pairsSeen) then
			return false
		end
	end

	-- Every key of `a` already matched, so `b` only needs a key-presence check
	-- (the old second pass re-compared every value a second time).
	for k in pairs(b) do
		if a[k] == nil then
			return false
		end
	end

	return true
end

function TableModule.deepEqual(a: any, b: any): boolean
	local pairsSeen: { [any]: { [any]: boolean } } = {}
	return equalInternal(a, b, pairsSeen)
end

--------------------------------------------------------------------------------
-- Array & Dictionary Helpers
--------------------------------------------------------------------------------

-- Order follows `pairs`: array parts come in index order, hash parts have no
-- guaranteed order.
function TableModule.keys<K, V>(tbl: { [K]: V }): { K }
	local out: { K } = {}
	for k in pairs(tbl) do
		table.insert(out, k)
	end
	return out
end

function TableModule.values<K, V>(tbl: { [K]: V }): { V }
	local out: { V } = {}
	for _, v in pairs(tbl) do
		table.insert(out, v)
	end
	return out
end

function TableModule.map<T, U>(list: { T }, fn: (value: T, index: number) -> U): { U }
	local out: { U } = table.create(#list) :: { U }
	for i = 1, #list do
		out[i] = fn(list[i], i)
	end
	return out
end

function TableModule.filter<T>(list: { T }, predicate: (value: T, index: number) -> boolean): { T }
	local out: { T } = {}
	for i = 1, #list do
		local item = list[i]
		if predicate(item, i) then
			table.insert(out, item)
		end
	end
	return out
end

function TableModule.reduce<T, Acc>(
	list: { T },
	reducer: (accumulator: Acc, value: T, index: number) -> Acc,
	initialValue: Acc
): Acc
	local acc = initialValue
	for i = 1, #list do
		acc = reducer(acc, list[i], i)
	end
	return acc
end

--------------------------------------------------------------------------------
-- Set Operations
--
-- Each argument is either an array (its elements are the members) or a
-- dictionary used as a set (its keys with truthy values are the members). A
-- table with a non-empty array part is treated as an array, so a set keyed by
-- the integers 1..n is ambiguous: pass it as an array of those integers.
--
-- Fixed: results are now de-duplicated and, for array inputs, keep first-seen
-- order (union: all of `a` then new members of `b`). Before, order came from
-- `pairs` over a hash and changed between runs. NaN members are skipped
-- because NaN cannot be a table key.
--------------------------------------------------------------------------------

local function toMembers<T>(items: { T } | { [T]: any }): ({ T }, { [T]: boolean })
	local list: { T } = {}
	local set: { [T]: boolean } = {}
	local n = #items

	if n > 0 then
		local arr = items :: { T }
		for i = 1, n do
			local item = arr[i]
			if item ~= nil and item == item and not set[item] then
				set[item] = true
				table.insert(list, item)
			end
		end
	else
		for k, v in pairs(items :: { [T]: any }) do
			if v ~= nil and v ~= false and k == k and not set[k] then
				set[k] = true
				table.insert(list, k)
			end
		end
	end

	return list, set
end

function TableModule.union<T>(a: { T } | { [T]: any }, b: { T } | { [T]: any }): { T }
	local listA, setA = toMembers(a)
	local listB = toMembers(b)

	local out: { T } = table.clone(listA)
	for i = 1, #listB do
		local item = listB[i]
		if not setA[item] then
			table.insert(out, item)
		end
	end
	return out
end

function TableModule.intersection<T>(a: { T } | { [T]: any }, b: { T } | { [T]: any }): { T }
	local listA = toMembers(a)
	local _, setB = toMembers(b)
	local out: { T } = {}

	for i = 1, #listA do
		local item = listA[i]
		if setB[item] then
			table.insert(out, item)
		end
	end
	return out
end

function TableModule.difference<T>(a: { T } | { [T]: any }, b: { T } | { [T]: any }): { T }
	local listA = toMembers(a)
	local _, setB = toMembers(b)
	local out: { T } = {}

	for i = 1, #listA do
		local item = listA[i]
		if not setB[item] then
			table.insert(out, item)
		end
	end
	return out
end

return TableModule
