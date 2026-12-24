--!strict
--- Constructors and defaults for the packed Roblox datatypes: real engine values on Roblox, and
--- marker tables (`__kbDatatype`) on Lune tests where the engine types do not exist.
const Codec = require("./DatatypeCodec")

export type Kind = Codec.Kind

const Values = {}

--> Builds a value of `kind` from named fields, as a real Roblox datatype when the engine has it and
--> a marker table otherwise (Lune tests).
function Values.make(kind: string, fields: { [string]: any }): any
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
function Values.default(kind: Kind, enumName: string?, default: any?): any
	if default ~= nil then
		return default
	end
	if kind == "Vector2" then
		return Values.make("Vector2", { X = 0, Y = 0 })
	elseif kind == "Vector3" then
		return Values.make("Vector3", { X = 0, Y = 0, Z = 0 })
	elseif kind == "Color3" then
		return Values.make("Color3", { R = 0, G = 0, B = 0 })
	elseif kind == "UDim2" then
		return Values.make("UDim2", { XScale = 0, XOffset = 0, YScale = 0, YOffset = 0 })
	elseif kind == "NumberRange" then
		return Values.make("NumberRange", { Min = 0, Max = 0 })
	elseif kind == "DateTime" then
		return Values.make("DateTime", { UnixTimestampMillis = 0 })
	elseif kind == "CFrame" then
		return Values.make("CFrame", cframeIdentity())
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
		return Values.make("EnumItem", { EnumTypeName = enumName, Name = "Plastic" })
	end
	error(`KeepBlox datatype: unknown kind {kind}`)
end

return Values
