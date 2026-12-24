--!strict
--- The pure check behind `Schema.check`: returns the first broken rule with its path.
const Datatype = require("./Datatype")
const Record = require("./Record")
const SchemaTypes = require("./SchemaTypes")

type Node = SchemaTypes.Node
type Path = { string | number }

const SchemaRules = {}

const function where(path: Path, root: string): string
	local text = root
	for _, key in path do
		text ..= if type(key) == "number" then `[{key}]` else `.{key}`
	end
	return text
end

const function describe(value: any): string
	return if typeof(value) == "table" then "a table" else typeof(value)
end

-- The first problem with `value` under `node`, or nil.
local function problem(node: Node, value: any, path: Path, root: string): string?
	const kind = node.kind
	if kind == "derived" then
		return if value == nil then nil else `{where(path, root)}: derived field cannot be stored`
	elseif kind == "transient" then
		return if value == nil then nil else `{where(path, root)}: transient field cannot be stored`
	elseif kind == "any" then
		return nil
	elseif kind == "optional" then
		return if value == nil then nil else problem(node.item :: Node, value, path, root)
	elseif value == nil then
		return `{where(path, root)}: missing`
	elseif kind == "number" then
		if type(value) ~= "number" then
			return `{where(path, root)}: expected a number, got {describe(value)}`
		elseif node.integer and value ~= math.floor(value) then
			return `{where(path, root)}: expected a whole number, got {value}`
		elseif node.min and value < node.min then
			return `{where(path, root)}: {value} is below the minimum {node.min}`
		elseif node.max and value > node.max then
			return `{where(path, root)}: {value} is above the maximum {node.max}`
		end
	elseif kind == "string" or kind == "enum" then
		if type(value) ~= "string" then
			return `{where(path, root)}: expected a string, got {describe(value)}`
		elseif utf8.len(value) == nil then
			return `{where(path, root)}: string is not valid UTF-8`
		elseif node.maxLength and #value > node.maxLength then
			return `{where(path, root)}: {#value} bytes, over the maximum {node.maxLength}`
		elseif node.values and not node.values[value] then
			return `{where(path, root)}: "{value}" is not one of the allowed values`
		end
	elseif kind == "boolean" then
		if type(value) ~= "boolean" then
			return `{where(path, root)}: expected a boolean, got {describe(value)}`
		end
	elseif kind == "buffer" then
		if typeof(value) ~= "buffer" then
			return `{where(path, root)}: expected a buffer, got {describe(value)}`
		elseif node.maxLength and buffer.len(value) > node.maxLength then
			return `{where(path, root)}: {buffer.len(value)} bytes, over the maximum {node.maxLength}`
		end
	elseif kind == "datatype" then
		const expected = node.dtype :: string
		if Datatype.kind(value) ~= expected then
			return `{where(path, root)}: expected {expected}, got {describe(value)}`
		elseif expected == "EnumItem" and node.enumName and Datatype.enumName(value) ~= node.enumName then
			return `{where(path, root)}: expected an EnumItem of {node.enumName}, got {Datatype.enumName(value)}`
		end
	elseif kind == "big" then
		if type(value) ~= "table" then
			return `{where(path, root)}: expected a big value (m, e), got {describe(value)}`
		end
		if type(value.m) ~= "number" or value.m ~= value.m or value.m == math.huge or value.m == -math.huge then
			return `{where(path, root)}: expected a finite mantissa`
		end
		if type(value.e) ~= "number" or value.e ~= math.floor(value.e) then
			return `{where(path, root)}: expected a whole exponent`
		end
		for key in value do
			if key ~= "m" and key ~= "e" then
				return `{where(path, root)}: unexpected field "{tostring(key)}" in a big value`
			end
		end
	elseif kind == "flags" then
		if type(value) ~= "table" then
			return `{where(path, root)}: expected a table of flags, got {describe(value)}`
		end
		const values = node.values :: { [string]: boolean }
		for key, enabled in value do
			if type(key) ~= "string" or not values[key] then
				return `{where(path, root)}: unknown flag "{tostring(key)}"`
			elseif type(enabled) ~= "boolean" then
				return `{where(path, root)}.{key}: expected a boolean, got {describe(enabled)}`
			end
		end
	elseif kind == "timed" then
		if type(value) ~= "table" then
			return `{where(path, root)}: expected a timed value (value, expiresAt), got {describe(value)}`
		end
		if value.expiresAt ~= nil and type(value.expiresAt) ~= "number" then
			return `{where(path, root)}.expiresAt: expected a number or nil, got {describe(value.expiresAt)}`
		end
		for key in value do
			if key ~= "value" and key ~= "expiresAt" then
				return `{where(path, root)}: unexpected field "{tostring(key)}" in a timed value`
			end
		end
		table.insert(path, "value")
		const found = problem(node.item :: Node, value.value, path, root)
		table.remove(path)
		if found then
			return found
		end
	elseif type(value) ~= "table" then
		return `{where(path, root)}: expected a table, got {describe(value)}`
	elseif kind == "record" then
		const fields = node.fields :: { [string]: Node }
		for name, field in fields do
			table.insert(path, name)
			const found = problem(field, value[name], path, root)
			table.remove(path)
			if found then
				return found
			end
		end
		if not node.open then
			for name in value do
				if type(name) ~= "string" or fields[name] == nil then
					table.insert(path, tostring(name))
					const text = `{where(path, root)}: not in the schema`
					table.remove(path)
					return text
				end
			end
		end
	elseif kind == "array" or kind == "set" then
		local count = 0
		for _ in value do
			count += 1
		end
		if count ~= #value then
			return `{where(path, root)}: expected an array`
		elseif node.maxItems and count > node.maxItems then
			return `{where(path, root)}: {count} items, over the maximum {node.maxItems}`
		end
		const seen: { any } = {}
		for index, item in value do
			table.insert(path, index)
			const found = problem(node.item :: Node, item, path, root)
			table.remove(path)
			if found then
				return found
			end
			if kind == "set" then
				for _, earlier in seen do
					if Record.equal(earlier, item) then
						table.insert(path, index)
						const text = `{where(path, root)}: duplicate set item`
						table.remove(path)
						return text
					end
				end
				table.insert(seen, item)
			end
		end
	elseif kind == "map" then
		local count = 0
		for key, item in value do
			count += 1
			if type(key) ~= "string" then
				return `{where(path, root)}: expected string keys, got a {type(key)} key`
			elseif node.maxKeyLength and #key > node.maxKeyLength then
				return `{where(path, root)}.{key}: key is {#key} bytes, over the maximum {node.maxKeyLength}`
			end
			table.insert(path, key)
			const found = problem(node.item :: Node, item, path, root)
			table.remove(path)
			if found then
				return found
			end
		end
		if node.maxItems and count > node.maxItems then
			return `{where(path, root)}: {count} entries, over the maximum {node.maxItems}`
		end
	end
	return nil
end

--> Checks `value` against `node`. Returns nil, or the first problem with its path under `root`.
function SchemaRules.check(node: Node, value: any, root: string?): string?
	return problem(node, value, {}, root or "Data")
end

return SchemaRules
