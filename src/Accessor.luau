--!strict
--- Typed, server-side access to an open profile's data over its schema: `read`, `get`/`set`/`update`
--- by path, and `observe`/`onChanged` for field changes. Writes are checked and coerced against the
--- schema (clamp or reject as the field's policy says) and validated as storable; a refused write
--- changes nothing and raises an error naming the path. `read()` returns a copy typed as the store's
--- data shape; path writes change `profile.Data` in place, and the game still saves with `profile:save`.
const Datatype = require("./Datatype")
const Record = require("./Record")
const Schema = require("./Schema")
const Transient = require("./Transient")
const Undo = require("./Undo")
const Validate = require("./Validate")

export type Path = string | { string | number }
export type Listener = (value: any, old: any) -> ()

export type Connection = {
	connected: boolean,
	disconnect: (self: Connection) -> (),
}

export type Accessor<T = any> = {
	read: (self: Accessor<T>) -> T,
	get: (self: Accessor<T>, path: Path?) -> any,
	set: (self: Accessor<T>, path: Path, value: any) -> (),
	update: (self: Accessor<T>, path: Path, change: (value: any) -> any) -> (),
	observe: (self: Accessor<T>, path: Path?, listener: Listener) -> Connection,
	onChanged: (self: Accessor<T>, path: Path?, listener: Listener) -> Connection,
}

type Entry = { path: { string | number }, fn: Listener, live: boolean }

const Accessor = {}

const function parse(path: Path?): { string | number }
	if path == nil then
		return {}
	end
	assert(
		type(path) == "string" or type(path) == "table",
		"KeepBlox accessor: a path is a dot string or a list of keys"
	)
	const parts: { string | number } = {}
	if type(path) == "table" then
		for _, key in path :: { string | number } do
			assert(
				type(key) == "string" or type(key) == "number",
				"KeepBlox accessor: a path key is a string or number"
			)
			table.insert(parts, key)
		end
		return parts
	end
	const text = path :: string
	assert(#text > 0, "KeepBlox accessor: a path is not empty")
	for part in string.gmatch(text, "[^%.]+") do
		const number = tonumber(part)
		table.insert(parts, if number ~= nil and string.match(part, "^%d+$") then number else part)
	end
	return parts
end

const function label(parts: { string | number }): string
	local text = "Data"
	for _, key in parts do
		text ..= if type(key) == "number" then `[{key}]` else `.{key}`
	end
	return text
end

const function childOf(node: any, key: string | number): any
	while node ~= nil and (node.kind == "optional" or node.kind == "transient") do
		node = node.item
	end
	if node == nil then
		return nil
	elseif node.kind == "record" then
		return if type(key) == "string" then node.fields[key] else nil
	elseif node.kind == "array" or node.kind == "set" then
		return if type(key) == "number" then node.item else nil
	elseif node.kind == "map" then
		return node.item
	elseif node.kind == "timed" then
		return if key == "value" then node.item else nil
	end
	return nil
end

const function isPrefix(a: { string | number }, b: { string | number }): boolean
	if #a > #b then
		return false
	end
	for index = 1, #a do
		if a[index] ~= b[index] then
			return false
		end
	end
	return true
end

const function related(a: { string | number }, b: { string | number }): boolean
	return isPrefix(a, b) or isPrefix(b, a)
end

function Accessor.new(
	profile: any,
	schema: any,
	spawn: (...any) -> (),
	datatypes: (boolean | "compact")?
): Accessor<any>
	const entries: { Entry } = {}
	const overlay = Transient.new()

	const function getAt(parts: { string | number }): any
		local node = schema
		local current: any = profile.Data
		const path: { string | number } = {}
		for index, key in parts do
			table.insert(path, key)
			const child = childOf(node, key)
			if child ~= nil and child.kind == "derived" then
				const computed = Record.copy((child.compute :: any)(profile.Data))
				if index == #parts then
					return computed
				end
				if type(computed) ~= "table" then
					return nil
				end
				current, node = computed, child.item
			elseif child ~= nil and child.kind == "transient" then
				current = Transient.get(overlay, path, child)
				node = child
			else
				if type(current) ~= "table" then
					return nil
				end
				current, node = current[key], child
			end
		end
		return Record.copy(current)
	end

	const function resolve(parts: { string | number }): ({ [any]: any }, string | number, any)
		local node = schema
		local current: any = profile.Data
		for index, key in parts do
			const child = childOf(node, key)
			if index == #parts then
				if type(current) ~= "table" then
					error(`{label(parts)}: parent is missing or not a table`, 0)
				end
				return current, key, child
			end
			if type(current) ~= "table" or current[key] == nil then
				error(`{label(parts)}: path does not exist`, 0)
			end
			current, node = current[key], child
		end
		error("KeepBlox accessor: a write needs a path", 0)
	end

	const function watch(parts: { string | number }): ({ Entry }, { any })
		const listened: { Entry } = {}
		const oldValues = {}
		for _, entry in entries do
			if entry.live and related(entry.path, parts) then
				table.insert(listened, entry)
				oldValues[#listened] = getAt(entry.path)
			end
		end
		return listened, oldValues
	end

	const function notify(listened: { Entry }, oldValues: { any })
		for index, entry in listened do
			if entry.live then
				const current = getAt(entry.path)
				const previous = oldValues[index]
				if not Record.equal(previous, current) then
					const fn = entry.fn
					spawn(function()
						pcall(fn, current, previous)
					end)
				end
			end
		end
	end

	local function setAt(parts: { string | number }, value: any)
		if #parts == 0 then
			error("KeepBlox accessor: a write needs a path", 0)
		end
		local transientIndex: number? = nil
		local transientNode: any = nil
		if schema then
			transientIndex, transientNode = Transient.find(schema, parts)
		end
		if transientIndex ~= nil then
			const newValue, prefix = Transient.assign(overlay, parts, transientIndex, transientNode, value)
			const listened, oldValues = watch(parts)
			Transient.set(overlay, prefix, newValue)
			notify(listened, oldValues)
			return
		end
		const parent, key, node = resolve(parts)
		if node ~= nil and node.kind == "derived" then
			error(`{label(parts)}: derived field is computed and cannot be set`, 0)
		end
		local assigned = Record.copy(value)
		if node ~= nil then
			const coerced, problem = Schema.assign(node, value, label(parts))
			if problem then
				error(problem, 0)
			end
			assigned = coerced
		end
		const listened, oldValues = watch(parts)
		const snapshot = Undo.take(profile.Data)
		parent[key] = assigned
		local problem: string? = if schema then Schema.check(schema, profile.Data) else nil
		if problem == nil then
			const stored = if datatypes and schema
				then Datatype.pack(schema, profile.Data, datatypes == "compact")
				else profile.Data
			const encoded, refusal = Validate.check(stored, "Data", math.huge, nil, false)
			if encoded == nil then
				problem = refusal
			end
		end
		if problem then
			Undo.restore(profile.Data, snapshot)
			error(problem, 0)
		end
		notify(listened, oldValues)
	end

	const function observe(path: Path?, listener: Listener): Connection
		assert(type(listener) == "function", "KeepBlox accessor: observe needs a function")
		const entry: Entry = { path = parse(path), fn = listener, live = true }
		table.insert(entries, entry)
		const connection: Connection = {
			connected = true,
			disconnect = function(self: Connection)
				if not self.connected then
					return
				end
				self.connected = false
				entry.live = false
				const index = table.find(entries, entry)
				if index then
					table.remove(entries, index)
				end
			end,
		}
		return connection
	end

	return {
		read = function(_: Accessor<any>): any
			return Transient.merge(overlay, schema, profile.Data)
		end,
		get = function(_: Accessor<any>, path: Path?): any
			return getAt(parse(path))
		end,
		set = function(_: Accessor<any>, path: Path, value: any)
			setAt(parse(path), value)
		end,
		update = function(_: Accessor<any>, path: Path, change: (value: any) -> any)
			assert(type(change) == "function", "KeepBlox accessor: update needs a function")
			const parts = parse(path)
			const next = change(getAt(parts))
			setAt(parts, next)
		end,
		observe = function(_: Accessor<any>, path: Path?, listener: Listener): Connection
			return observe(path, listener)
		end,
		onChanged = function(_: Accessor<any>, path: Path?, listener: Listener): Connection
			return observe(path, listener)
		end,
	}
end

return Accessor
