--!strict
--- Opt-in packing of Roblox datatypes (Vector2/3, Color3, UDim2, NumberRange, DateTime, CFrame,
--- EnumItem) into tagged buffers, declared by schema datatype nodes and enabled by a store's
--- `datatypes = true`. Only schema-declared fields are packed; malformed buffers are left for the
--- schema check to refuse. Tests on Lune get marker tables with `__kbDatatype`; Roblox servers get
--- real datatypes from the engine's constructors.
const Codec = require("./DatatypeCodec")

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

const function make(kind: string, fields: { [string]: any }): any
	if kind == "Vector2" then
		if Vector2 ~= nil then
			return Vector2.new(fields.X, fields.Y)
		end
	elseif kind == "Vector3" then
		if Vector3 ~= nil then
			return Vector3.new(fields.X, fields.Y, fields.Z)
		end
	elseif kind == "Color3" then
		if Color3 ~= nil then
			return Color3.new(fields.R, fields.G, fields.B)
		end
	elseif kind == "UDim2" then
		if UDim2 ~= nil then
			return UDim2.new(fields.XScale, fields.XOffset, fields.YScale, fields.YOffset)
		end
	elseif kind == "NumberRange" then
		if NumberRange ~= nil then
			return NumberRange.new(fields.Min, fields.Max)
		end
	elseif kind == "DateTime" then
		if DateTime ~= nil then
			return DateTime.fromUnixTimestampMillis(fields.UnixTimestampMillis)
		end
	elseif kind == "CFrame" then
		if CFrame ~= nil then
			return CFrame.new(
				fields.X,
				fields.Y,
				fields.Z,
				fields.R00,
				fields.R01,
				fields.R02,
				fields.R10,
				fields.R11,
				fields.R12,
				fields.R20,
				fields.R21,
				fields.R22
			)
		end
	elseif kind == "EnumItem" then
		if Enum ~= nil then
			const enumType = (Enum :: any)[fields.EnumTypeName]
			if enumType ~= nil then
				const item = enumType[fields.Name]
				if item ~= nil then
					return item
				end
			end
		end
	end
	const result: any = { __kbDatatype = kind }
	for key, value in fields do
		result[key] = value
	end
	return result
end

--> A value of `kind` built from named fields, as a real Roblox datatype when the engine has it and a
--> marker table otherwise (Lune tests).
function Datatype.make(kind: Kind, fields: { [string]: any }): any
	return make(kind, fields)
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
	return make(kind, fields)
end

const function cframeIdentity(): { [string]: any }
	return {
		X = 0,
		Y = 0,
		Z = 0,
		R00 = 1,
		R01 = 0,
		R02 = 0,
		R10 = 0,
		R11 = 1,
		R12 = 0,
		R20 = 0,
		R21 = 0,
		R22 = 1,
	}
end

--> The default value of a datatype schema node; `default` wins when given.
function Datatype.default(kind: Kind, enumName: string?, default: any?): any
	if default ~= nil then
		return default
	end
	if kind == "Vector2" then
		return make("Vector2", { X = 0, Y = 0 })
	elseif kind == "Vector3" then
		return make("Vector3", { X = 0, Y = 0, Z = 0 })
	elseif kind == "Color3" then
		return make("Color3", { R = 0, G = 0, B = 0 })
	elseif kind == "UDim2" then
		return make("UDim2", { XScale = 0, XOffset = 0, YScale = 0, YOffset = 0 })
	elseif kind == "NumberRange" then
		return make("NumberRange", { Min = 0, Max = 0 })
	elseif kind == "DateTime" then
		return make("DateTime", { UnixTimestampMillis = 0 })
	elseif kind == "CFrame" then
		return make("CFrame", cframeIdentity())
	elseif kind == "EnumItem" then
		assert(enumName ~= nil and #enumName > 0, "KeepBlox schema: enumItem needs an enum name")
		if Enum ~= nil then
			const enumType = (Enum :: any)[enumName :: string]
			if enumType ~= nil then
				const ok, items = pcall(function(): any
					return enumType:GetEnumItems()
				end)
				if ok and type(items) == "table" and items[1] ~= nil then
					return items[1]
				end
			end
		end
		return make("EnumItem", { EnumTypeName = enumName, Name = "Plastic" })
	end
	error(`KeepBlox datatype: unknown kind {kind}`)
end

const function packNode(node: any, value: any, open: { [any]: boolean }): any
	if node == nil or value == nil then
		return value
	end
	const kind = node.kind
	if kind == "optional" then
		return packNode(node.item, value, open)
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
			out[key] = if field ~= nil then packNode(field, item, open) else item
		end
		open[value] = nil
		return out
	elseif kind == "array" or kind == "set" then
		if type(value) ~= "table" or open[value] then
			return value
		end
		open[value] = true
		const out = {}
		for index, item in value do
			out[index] = packNode(node.item, item, open)
		end
		open[value] = nil
		return out
	elseif kind == "timed" then
		if type(value) ~= "table" or open[value] then
			return value
		end
		return { value = packNode(node.item, value.value, open), expiresAt = value.expiresAt }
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
		if type(value) ~= "table" or open[value] then
			return value
		end
		open[value] = true
		const out = {}
		for index, item in value do
			out[index] = unpackNode(node.item, item, open)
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
function Datatype.pack(schema: any, data: any): any
	return packNode(schema, data, {})
end

--> `data` with every schema-declared datatype buffer unpacked back to its Roblox datatype.
function Datatype.unpack(schema: any, data: any): any
	return unpackNode(schema, data, {})
end

return Datatype
