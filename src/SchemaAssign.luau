--!strict
--- Write-time validation and coercion for an accessor's `set`/`update`: checks a value against its
--- schema node, clamps or rejects bounds and string length according to the node's policy, and names
--- the broken path exactly as `Schema.check` does. Invalid UTF-8 is always rejected.
const Datatype = require("./Datatype")
const Record = require("./Record")
const SchemaTypes = require("./SchemaTypes")

type Node = SchemaTypes.Node
type Path = { string | number }

const SchemaAssign = {}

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

local function refuse(path: Path, root: string, reason: string): never
	error(`{where(path, root)}: {reason}`, 0)
end

-- The longest UTF-8 prefix of `value` that fits in `limit` bytes.
const function trimUtf8(value: string, limit: number): string
	if #value <= limit then
		return value
	end
	local stop = limit
	while stop > 0 do
		const following = string.byte(value, stop + 1)
		if following == nil or following < 0x80 or following >= 0xC0 then
			break
		end
		stop -= 1
	end
	const result = string.sub(value, 1, stop)
	assert(utf8.len(result) ~= nil, "a valid UTF-8 cut stays valid")
	return result
end

local function assign(node: Node, value: any, path: Path, root: string): any
	const kind = node.kind
	if kind == "optional" then
		if value == nil then
			return nil
		end
		return assign(node.item :: Node, value, path, root)
	elseif kind == "derived" then
		refuse(path, root, "derived field is computed and cannot be set")
	elseif kind == "transient" then
		return assign(node.item :: Node, value, path, root)
	elseif value == nil then
		refuse(path, root, "missing")
	elseif kind == "any" then
		return Record.copy(value)
	elseif kind == "number" then
		if type(value) ~= "number" then
			refuse(path, root, `expected a number, got {describe(value)}`)
		elseif value ~= value then
			refuse(path, root, "NaN cannot be stored")
		elseif value == math.huge or value == -math.huge then
			refuse(path, root, "infinity cannot be stored")
		end
		local result = value
		const clamp = node.policy == "clamp"
		if clamp then
			if node.min then
				result = math.max(result, node.min)
			end
			if node.max then
				result = math.min(result, node.max)
			end
		end
		if node.integer and result ~= math.floor(result) then
			refuse(path, root, `expected a whole number, got {result}`)
		elseif node.min and result < node.min then
			refuse(path, root, `{result} is below the minimum {node.min}`)
		elseif node.max and result > node.max then
			refuse(path, root, `{result} is above the maximum {node.max}`)
		end
		return result
	elseif kind == "string" then
		if type(value) ~= "string" then
			refuse(path, root, `expected a string, got {describe(value)}`)
		elseif utf8.len(value) == nil then
			refuse(path, root, "string is not valid UTF-8")
		end
		if node.maxLength and #value > node.maxLength then
			if node.policy == "clamp" then
				return trimUtf8(value, node.maxLength)
			end
			refuse(path, root, `{#value} bytes, over the maximum {node.maxLength}`)
		end
		return value
	elseif kind == "enum" then
		if type(value) ~= "string" then
			refuse(path, root, `expected a string, got {describe(value)}`)
		elseif utf8.len(value) == nil then
			refuse(path, root, "string is not valid UTF-8")
		elseif node.values and not node.values[value] then
			refuse(path, root, `"{value}" is not one of the allowed values`)
		end
		return value
	elseif kind == "boolean" then
		if type(value) ~= "boolean" then
			refuse(path, root, `expected a boolean, got {describe(value)}`)
		end
		return value
	elseif kind == "buffer" then
		if typeof(value) ~= "buffer" then
			refuse(path, root, `expected a buffer, got {describe(value)}`)
		elseif node.maxLength and buffer.len(value) > node.maxLength then
			refuse(path, root, `{buffer.len(value)} bytes, over the maximum {node.maxLength}`)
		end
		return Record.copy(value)
	elseif kind == "datatype" then
		const expected = node.dtype :: string
		if Datatype.kind(value) ~= expected then
			refuse(path, root, `expected {expected}, got {describe(value)}`)
		elseif expected == "EnumItem" and node.enumName and Datatype.enumName(value) ~= node.enumName then
			refuse(path, root, `expected an EnumItem of {node.enumName}, got {Datatype.enumName(value)}`)
		end
		return Record.copy(value)
	elseif kind == "big" then
		if type(value) ~= "table" then
			refuse(path, root, `expected a big value (m, e), got {describe(value)}`)
		end
		if type(value.m) ~= "number" or value.m ~= value.m or value.m == math.huge or value.m == -math.huge then
			refuse(path, root, "expected a finite mantissa")
		end
		if type(value.e) ~= "number" or value.e ~= math.floor(value.e) then
			refuse(path, root, "expected a whole exponent")
		end
		for key in value do
			if key ~= "m" and key ~= "e" then
				refuse(path, root, `unexpected field "{tostring(key)}" in a big value`)
			end
		end
		return { m = value.m, e = value.e }
	elseif kind == "flags" then
		if type(value) ~= "table" then
			refuse(path, root, `expected a table of flags, got {describe(value)}`)
		end
		const values = node.values :: { [string]: boolean }
		for key in value do
			if type(key) ~= "string" or not values[key] then
				refuse(path, root, `unknown flag "{tostring(key)}"`)
			elseif type(value[key]) ~= "boolean" then
				table.insert(path, key)
				refuse(path, root, `expected a boolean, got {describe(value[key])}`)
			end
		end
		const result: { [string]: boolean } = {}
		for _, name in node.names or {} do
			result[name] = value[name] == true
		end
		return result
	elseif kind == "timed" then
		if type(value) ~= "table" then
			refuse(path, root, `expected a timed value (value, expiresAt), got {describe(value)}`)
		end
		if value.expiresAt ~= nil and type(value.expiresAt) ~= "number" then
			table.insert(path, "expiresAt")
			refuse(path, root, `expected a number or nil, got {describe(value.expiresAt)}`)
		end
		for key in value do
			if key ~= "value" and key ~= "expiresAt" then
				refuse(path, root, `unexpected field "{tostring(key)}" in a timed value`)
			end
		end
		table.insert(path, "value")
		const inner = assign(node.item :: Node, value.value, path, root)
		table.remove(path)
		return { value = inner, expiresAt = value.expiresAt }
	elseif type(value) ~= "table" then
		refuse(path, root, `expected a table, got {describe(value)}`)
	elseif kind == "record" then
		const fields = node.fields :: { [string]: Node }
		const result = {}
		for name, field in fields do
			if field.kind == "derived" then
				if value[name] ~= nil then
					table.insert(path, name)
					refuse(path, root, "derived field cannot be stored")
				end
			elseif field.kind ~= "transient" then
				table.insert(path, name)
				const item = assign(field, value[name], path, root)
				table.remove(path)
				if item ~= nil then
					result[name] = item
				end
			end
		end
		if not node.open then
			for name in value do
				if type(name) ~= "string" or fields[name] == nil then
					table.insert(path, tostring(name))
					refuse(path, root, "not in the schema")
				end
			end
		else
			for name, item in value do
				if fields[name] == nil then
					result[name] = Record.copy(item)
				end
			end
		end
		return result
	elseif kind == "array" or kind == "set" then
		local count = 0
		for _ in value do
			count += 1
		end
		if count ~= #value then
			refuse(path, root, "expected an array")
		elseif node.maxItems and count > node.maxItems then
			refuse(path, root, `{count} items, over the maximum {node.maxItems}`)
		end
		const result = {}
		const seen: { any } = {}
		for index, item in value do
			table.insert(path, index)
			const coerced = assign(node.item :: Node, item, path, root)
			table.remove(path)
			if kind == "set" then
				for _, earlier in seen do
					if Record.equal(earlier, coerced) then
						table.insert(path, index)
						refuse(path, root, "duplicate set item")
					end
				end
				table.insert(seen, coerced)
			end
			result[index] = coerced
		end
		return result
	elseif kind == "map" then
		local count = 0
		const result = {}
		for key, item in value do
			count += 1
			if type(key) ~= "string" then
				refuse(path, root, `expected string keys, got a {type(key)} key`)
			elseif utf8.len(key) == nil then
				refuse(path, root, "a key is not valid UTF-8")
			elseif node.maxKeyLength and #key > node.maxKeyLength then
				table.insert(path, key)
				refuse(path, root, `key is {#key} bytes, over the maximum {node.maxKeyLength}`)
			end
			table.insert(path, key)
			result[key] = assign(node.item :: Node, item, path, root)
			table.remove(path)
		end
		if node.maxItems and count > node.maxItems then
			refuse(path, root, `{count} entries, over the maximum {node.maxItems}`)
		end
		return result
	end
	return Record.copy(value)
end

--> Validates and coerces `value` for `node`. `label` names the value in errors (default `"Data"`).
--> Returns the coerced value, or nil and the problem with its path.
function SchemaAssign.assign(node: Node, value: any, label: string?): (any?, string?)
	const ok, result = pcall(assign, node, value, {}, label or "Data")
	if ok then
		return result, nil
	end
	return nil, tostring(result)
end

return SchemaAssign
