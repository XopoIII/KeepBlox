--!strict
--- Session overlay for schema `transient` fields: values live only in the accessor and the profile's
--- lifetime, start at the field's default, and never enter `profile.Data` or a stored record.
const Record = require("./Record")
const Schema = require("./Schema")

export type State = { values: { [string]: any } }

const Transient = {}

function Transient.new(): State
	return { values = {} }
end

-- A length-prefixed key of a path, so "a.b" and "a" + "b" differ.
const function keyOf(parts: { string | number }): string
	local text = ""
	for _, part in parts do
		const piece = tostring(part)
		text ..= `{#piece}:{piece}`
	end
	return text
end

function Transient.get(state: State, parts: { string | number }, node: any): any
	const value = state.values[keyOf(parts)]
	if value ~= nil then
		return Record.copy(value)
	end
	return Record.copy(node.default)
end

function Transient.set(state: State, parts: { string | number }, value: any): ()
	state.values[keyOf(parts)] = Record.copy(value)
end

function Transient.clear(state: State, parts: { string | number }): ()
	state.values[keyOf(parts)] = nil
end

const function mergeNode(state: State, node: any, value: any, path: { string | number }): any
	if type(node) ~= "table" then
		return Record.copy(value)
	end
	const kind = node.kind
	if kind == "optional" then
		if value == nil then
			return nil
		end
		return mergeNode(state, node.item, value, path)
	elseif kind == "derived" then
		return nil
	elseif kind == "transient" then
		return Transient.get(state, path, node)
	elseif kind == "record" then
		const out = if type(value) == "table" then Record.copy(value) else {}
		for name, field in node.fields :: { [string]: any } do
			table.insert(path, name)
			if field.kind == "transient" then
				out[name] = Transient.get(state, path, field)
			elseif field.kind == "derived" then
				out[name] = nil
			elseif field.kind == "record" or field.kind == "optional" then
				if out[name] ~= nil or field.kind == "record" then
					out[name] = mergeNode(state, field, out[name], path)
				end
			end
			table.remove(path)
		end
		return out
	end
	return Record.copy(value)
end

const function childOf(node: any, key: string | number): any
	while node ~= nil and node.kind == "optional" do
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
	elseif node.kind == "transient" then
		return childOf(node.item, key)
	end
	return nil
end

const function label(parts: { string | number }): string
	local text = "Data"
	for _, key in parts do
		text ..= if type(key) == "number" then `[{key}]` else `.{key}`
	end
	return text
end

const function slice(parts: { string | number }, stop: number): { string | number }
	const out: { string | number } = {}
	for index = 1, stop do
		out[index] = parts[index]
	end
	return out
end

--> The first transient node on `parts`, as its index and node, or nil.
function Transient.find(schema: any, parts: { string | number }): (number?, any?)
	local node = schema
	for index, key in parts do
		node = childOf(node, key)
		if node ~= nil and node.kind == "transient" then
			return index, node
		end
	end
	return nil, nil
end

--> Validates `value` for `parts` under the transient node found at `count` and returns the new
--> overlay value for the prefix and that prefix path. Throws a schema message on refusal.
function Transient.assign(
	state: State,
	parts: { string | number },
	count: number,
	node: any,
	value: any
): (any, { string | number })
	const prefix = slice(parts, count)
	if count == #parts then
		const assigned, problem = Schema.assign(node, value, label(parts))
		if problem then
			error(problem, 0)
		end
		return assigned, prefix
	end
	const base = Transient.get(state, prefix, node)
	local inner = base
	local innerNode = node.item
	for index = count + 1, #parts do
		const key = parts[index]
		if type(inner) ~= "table" then
			error(`{label(parts)}: parent is missing or not a table`, 0)
		end
		const child = childOf(innerNode, key)
		if index == #parts then
			if child ~= nil and child.kind == "derived" then
				error(`{label(parts)}: derived field is computed and cannot be set`, 0)
			end
			local assigned = Record.copy(value)
			if child ~= nil then
				const coerced, problem = Schema.assign(child, value, label(parts))
				if problem then
					error(problem, 0)
				end
				assigned = coerced
			end
			inner[key] = assigned
		else
			if inner[key] == nil then
				error(`{label(parts)}: path does not exist`, 0)
			end
			inner, innerNode = inner[key], child
		end
	end
	const problem = Schema.check(node.item, base, label(prefix))
	if problem then
		error(problem, 0)
	end
	return base, prefix
end

--> `data` as the game sees it through the accessor: stored data plus every transient field's
--> current value (its session default until set).
function Transient.merge(state: State, schema: any, data: any): any
	if schema == nil then
		return Record.copy(data)
	end
	return mergeNode(state, schema, data, {})
end

return Transient
