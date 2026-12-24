--!strict
--- Opt-in packing of Roblox datatypes (Vector2/3, Color3, UDim2, NumberRange, DateTime, CFrame,
--- EnumItem) into tagged buffers, declared by schema datatype nodes and enabled by a store's
--- `datatypes = true` (per-field) or `datatypes = "compact"` (arrays/sets in one grouped buffer).
--- Only schema-declared fields are packed; malformed buffers are left for the schema check to
--- refuse. Tests on Lune get marker tables with `__kbDatatype`; Roblox servers get real datatypes.
const Codec = require("./DatatypeCodec")
const Groups = require("./DatatypeGroups")
const Values = require("./DatatypeValues")

export type Kind = Codec.Kind
export type Precision = "axis" | "quaternion" | "exact"

const Datatype = {}

--> The datatype kind of `value`, or nil when it is not one of the packed kinds.
function Datatype.kind(value: any): string?
	if type(value) == "table" then
		const name = value.__kbDatatype
		return if type(name) == "string" and Codec.TAGS[name] ~= nil then name else nil
	end
	const name = typeof(value)
	return if Codec.TAGS[name] ~= nil then name else nil
end

--> The `Enum` type name of an EnumItem (or marker), e.g. "Material".
function Datatype.enumName(value: any): string
	return Codec.enumTypeName(value)
end

--> Packs a datatype value into its tagged buffer.
function Datatype.encode(kind: Kind, value: any, precision: string?): buffer
	return Codec.encode(kind, value, precision)
end

--> A value of `kind` built from named fields, as a real Roblox datatype when the engine has it and a
--> marker table otherwise (Lune tests).
function Datatype.make(kind: Kind, fields: { [string]: any }): any
	return Values.make(kind, fields)
end

--> Unpacks a buffer written by `Datatype.encode`, or nil when it is not one.
function Datatype.decode(b: buffer): any?
	if typeof(b) ~= "buffer" then
		return nil
	end
	const kind, fields = Codec.decode(b)
	if kind == nil or fields == nil then
		return nil
	end
	return Values.make(kind, fields)
end

--> The default value of a datatype schema node; `default` wins when given.
function Datatype.default(kind: Kind, enumName: string?, default: any?): any
	return Values.default(kind, enumName, default)
end

-- A grouped array is worth it once the per-element wrapper overhead exceeds the one header/wrapper;
-- smaller arrays keep the per-field tagged buffers.
const GROUP_MIN = 4

const function packNode(node: any, value: any, open: { [any]: boolean }, compact: boolean): any
	if node == nil or value == nil then
		return value
	end
	const kind = node.kind
	if kind == "optional" then
		return packNode(node.item, value, open, compact)
	elseif kind == "datatype" then
		if Datatype.kind(value) == node.dtype then
			const ok, packed = pcall(Codec.encode, node.dtype, value, node.precision)
			if ok then
				return packed
			end
		end
		return value
	elseif kind == "record" or kind == "map" then
		if type(value) ~= "table" or open[value] then
			return value
		end
		open[value] = true
		const out = {}
		for key, item in value do
			const field = if kind == "record" and type(key) == "string" then node.fields[key] else node.item
			out[key] = if field ~= nil then packNode(field, item, open, compact) else item
		end
		open[value] = nil
		return out
	elseif kind == "array" or kind == "set" then
		if type(value) ~= "table" or open[value] then
			return value
		end
		const item = node.item
		if compact and item ~= nil and item.kind == "datatype" and #value >= GROUP_MIN then
			const ok, group = pcall(Groups.encode, item.dtype, item.precision, value)
			if ok and group ~= nil then
				return group
			end
		end
		open[value] = true
		const out = {}
		for index, entry in value do
			out[index] = packNode(item, entry, open, compact)
		end
		open[value] = nil
		return out
	elseif kind == "timed" then
		if type(value) ~= "table" or open[value] then
			return value
		end
		return { value = packNode(node.item, value.value, open, compact), expiresAt = value.expiresAt }
	end
	return value
end

const function unpackNode(node: any, value: any, open: { [any]: boolean }): any
	if node == nil or value == nil then
		return value
	end
	const kind = node.kind
	if kind == "optional" then
		return unpackNode(node.item, value, open)
	elseif kind == "datatype" then
		if typeof(value) == "buffer" then
			const ok, decoded = pcall(Datatype.decode, value)
			if ok and decoded ~= nil and Datatype.kind(decoded) == node.dtype then
				return decoded
			end
		end
		return value
	elseif kind == "record" or kind == "map" then
		if type(value) ~= "table" or open[value] then
			return value
		end
		open[value] = true
		const out = {}
		for key, item in value do
			const field = if kind == "record" and type(key) == "string" then node.fields[key] else node.item
			out[key] = if field ~= nil then unpackNode(field, item, open) else item
		end
		open[value] = nil
		return out
	elseif kind == "array" or kind == "set" then
		const item = node.item
		if typeof(value) == "buffer" and item ~= nil and item.kind == "datatype" then
			const ok, group = pcall(Groups.decode, item.dtype, item.precision, value)
			if ok and group ~= nil then
				return group
			end
			return value
		end
		if type(value) ~= "table" or open[value] then
			return value
		end
		open[value] = true
		const out = {}
		for index, entry in value do
			out[index] = unpackNode(item, entry, open)
		end
		open[value] = nil
		return out
	elseif kind == "timed" then
		if type(value) ~= "table" or open[value] then
			return value
		end
		return { value = unpackNode(node.item, value.value, open), expiresAt = value.expiresAt }
	end
	return value
end

--> Whether `node` (or a field/item inside it) declares any Roblox datatype.
function Datatype.uses(node: any): boolean
	if type(node) ~= "table" then
		return false
	elseif node.kind == "transient" then
		return false
	elseif node.kind == "datatype" then
		return true
	elseif type(node.fields) == "table" then
		for _, field in node.fields do
			if Datatype.uses(field) then
				return true
			end
		end
	elseif node.item ~= nil then
		return Datatype.uses(node.item)
	end
	return false
end

--> `data` with every schema-declared datatype field packed to its buffer (used before storing).
--> With `compact` (store option `datatypes = "compact"`), arrays/sets of one datatype are grouped
--> into one buffer.
function Datatype.pack(schema: any, data: any, compact: boolean?): any
	return packNode(schema, data, {}, compact == true)
end

--> `data` with every schema-declared datatype buffer unpacked back to its Roblox datatype. Both
--> per-field buffers and compact groups are recognised.
function Datatype.unpack(schema: any, data: any): any
	return unpackNode(schema, data, {})
end

return Datatype
