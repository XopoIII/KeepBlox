--!strict
--- Wire format for the Roblox datatypes declared by schema nodes: tagged buffers and their readers.
--- Vector2 9 B, Vector3 13 B, Color3 13 B, UDim2 17 B, NumberRange 9 B, DateTime 9 B, CFrame 13/29/49
--- B (position / quaternion / exact matrix), EnumItem variable.
const DatatypeCodec = {}

export type Kind = "Vector2" | "Vector3" | "Color3" | "UDim2" | "NumberRange" | "DateTime" | "CFrame" | "EnumItem"
export type Fields = { [string]: any }

const TAGS: { [string]: number } = {
	Vector2 = 1,
	Vector3 = 2,
	Color3 = 3,
	UDim2 = 4,
	NumberRange = 5,
	DateTime = 6,
	CFrame = 7,
	EnumItem = 8,
}

DatatypeCodec.TAGS = TAGS

const function marker(value: any): boolean
	return type(value) == "table" and type(value.__kbDatatype) == "string"
end

const function number(value: any, field: string): number
	const found = value[field]
	assert(type(found) == "number", `KeepBlox datatype: expected a number at {field}`)
	return found
end

const function readVector2(value: any): { number }
	if marker(value) then
		return { number(value, "X"), number(value, "Y") }
	end
	return { value.X, value.Y }
end

const function readVector3(value: any): { number }
	if marker(value) then
		return { number(value, "X"), number(value, "Y"), number(value, "Z") }
	end
	return { value.X, value.Y, value.Z }
end

const function readColor3(value: any): { number }
	if marker(value) then
		return { number(value, "R"), number(value, "G"), number(value, "B") }
	end
	return { value.R, value.G, value.B }
end

const function readUDim2(value: any): { number }
	if marker(value) then
		return { number(value, "XScale"), number(value, "XOffset"), number(value, "YScale"), number(value, "YOffset") }
	end
	return { value.X.Scale, value.X.Offset, value.Y.Scale, value.Y.Offset }
end

const function readNumberRange(value: any): { number }
	if marker(value) then
		return { number(value, "Min"), number(value, "Max") }
	end
	return { value.Min, value.Max }
end

const function readDateTime(value: any): number
	if marker(value) then
		return number(value, "UnixTimestampMillis")
	end
	return value.UnixTimestampMillis
end

const function readCFrame(value: any): { number }
	if marker(value) then
		const out = {}
		for _, name in { "X", "Y", "Z", "R00", "R01", "R02", "R10", "R11", "R12", "R20", "R21", "R22" } do
			table.insert(out, number(value, name))
		end
		return out
	end
	return table.pack(value:GetComponents())
end

--> The `Enum` type name of an EnumItem (or marker), e.g. "Material".
function DatatypeCodec.enumTypeName(value: any): string
	if marker(value) then
		return value.EnumTypeName :: string
	end
	const text = tostring(value)
	return string.match(text, "^Enum%.([%w_]+)%.") or ""
end

--> The item name of an EnumItem (or marker), e.g. "Plastic".
function DatatypeCodec.enumItemName(value: any): string
	if marker(value) then
		return value.Name :: string
	end
	const text = tostring(value)
	return string.match(text, "^Enum%.%w+%.([%w_]+)$") or tostring(value.Name)
end

-- Rotation matrix to quaternion (x, y, z, w).
const function quaternion(c: { number }): { number }
	const r00, r01, r02 = c[4], c[5], c[6]
	const r10, r11, r12 = c[7], c[8], c[9]
	const r20, r21, r22 = c[10], c[11], c[12]
	const trace = r00 + r11 + r22
	local x, y, z, w: number
	if trace > 0 then
		const s = math.sqrt(trace + 1) * 2
		w, x, y, z = 0.25 * s, (r21 - r12) / s, (r02 - r20) / s, (r10 - r01) / s
	elseif r00 > r11 and r00 > r22 then
		const s = math.sqrt(1 + r00 - r11 - r22) * 2
		w, x, y, z = (r21 - r12) / s, 0.25 * s, (r01 + r10) / s, (r02 + r20) / s
	elseif r11 > r22 then
		const s = math.sqrt(1 + r11 - r00 - r22) * 2
		w, x, y, z = (r02 - r20) / s, (r01 + r10) / s, 0.25 * s, (r12 + r21) / s
	else
		const s = math.sqrt(1 + r22 - r00 - r11) * 2
		w, x, y, z = (r10 - r01) / s, (r02 + r20) / s, (r12 + r21) / s, 0.25 * s
	end
	const length = math.sqrt(x * x + y * y + z * z + w * w)
	return { x / length, y / length, z / length, w / length }
end

const function rotationFields(q: { number }): Fields
	const x, y, z, w = q[1], q[2], q[3], q[4]
	return {
		R00 = 1 - 2 * (y * y + z * z),
		R01 = 2 * (x * y - w * z),
		R02 = 2 * (x * z + w * y),
		R10 = 2 * (x * y + w * z),
		R11 = 1 - 2 * (x * x + z * z),
		R12 = 2 * (y * z - w * x),
		R20 = 2 * (x * z - w * y),
		R21 = 2 * (y * z + w * x),
		R22 = 1 - 2 * (x * x + y * y),
	}
end

const function f32(b: buffer, offset: number, count: number): { number }
	const out = {}
	for i = 1, count do
		out[i] = buffer.readf32(b, offset + (i - 1) * 4)
	end
	return out
end

const function writes32(b: buffer, offset: number, values: { number })
	for i, value in values do
		buffer.writef32(b, offset + (i - 1) * 4, value)
	end
end

--> Packs `value` of datatype `kind` into a tagged buffer. CFrame precision: "axis" (13 B position
--> only, identity rotation expected), "quaternion" (29 B, default) or "exact" (49 B).
function DatatypeCodec.encode(kind: string, value: any, precision: string?): buffer
	const tag = TAGS[kind]
	if kind == "Vector2" then
		const b = buffer.create(9)
		buffer.writeu8(b, 0, tag)
		writes32(b, 1, readVector2(value))
		return b
	elseif kind == "Vector3" or kind == "Color3" then
		const c = if kind == "Vector3" then readVector3(value) else readColor3(value)
		const b = buffer.create(13)
		buffer.writeu8(b, 0, tag)
		writes32(b, 1, c)
		return b
	elseif kind == "UDim2" then
		const b = buffer.create(17)
		buffer.writeu8(b, 0, tag)
		writes32(b, 1, readUDim2(value))
		return b
	elseif kind == "NumberRange" then
		const b = buffer.create(9)
		buffer.writeu8(b, 0, tag)
		writes32(b, 1, readNumberRange(value))
		return b
	elseif kind == "DateTime" then
		const b = buffer.create(9)
		buffer.writeu8(b, 0, tag)
		buffer.writef64(b, 1, readDateTime(value))
		return b
	elseif kind == "CFrame" then
		const c = readCFrame(value)
		if precision == "exact" then
			const b = buffer.create(49)
			buffer.writeu8(b, 0, tag)
			writes32(b, 1, c)
			return b
		elseif precision == "axis" then
			const b = buffer.create(13)
			buffer.writeu8(b, 0, tag)
			writes32(b, 1, { c[1], c[2], c[3] })
			return b
		end
		const q = quaternion(c)
		const b = buffer.create(29)
		buffer.writeu8(b, 0, tag)
		writes32(b, 1, { c[1], c[2], c[3] })
		writes32(b, 13, q)
		return b
	elseif kind == "EnumItem" then
		const typeName, name = DatatypeCodec.enumTypeName(value), DatatypeCodec.enumItemName(value)
		const b = buffer.create(3 + #typeName + #name)
		buffer.writeu8(b, 0, tag)
		buffer.writeu8(b, 1, #typeName)
		buffer.writestring(b, 2, typeName)
		buffer.writeu8(b, 2 + #typeName, #name)
		buffer.writestring(b, 3 + #typeName, name)
		return b
	end
	error(`KeepBlox datatype: cannot pack {kind}`)
end

--> Unpacks a tagged buffer to its kind and named fields, or nil when it is not one.
function DatatypeCodec.decode(b: buffer): (string?, Fields?)
	if typeof(b) ~= "buffer" or buffer.len(b) < 1 then
		return nil, nil
	end
	const tag = buffer.readu8(b, 0)
	const len = buffer.len(b)
	if tag == TAGS.Vector2 and len == 9 then
		const c = f32(b, 1, 2)
		return "Vector2", { X = c[1], Y = c[2] }
	elseif tag == TAGS.Vector3 and len == 13 then
		const c = f32(b, 1, 3)
		return "Vector3", { X = c[1], Y = c[2], Z = c[3] }
	elseif tag == TAGS.Color3 and len == 13 then
		const c = f32(b, 1, 3)
		return "Color3", { R = c[1], G = c[2], B = c[3] }
	elseif tag == TAGS.UDim2 and len == 17 then
		const c = f32(b, 1, 4)
		return "UDim2", { XScale = c[1], XOffset = c[2], YScale = c[3], YOffset = c[4] }
	elseif tag == TAGS.NumberRange and len == 9 then
		const c = f32(b, 1, 2)
		return "NumberRange", { Min = c[1], Max = c[2] }
	elseif tag == TAGS.DateTime and len == 9 then
		return "DateTime", { UnixTimestampMillis = buffer.readf64(b, 1) }
	elseif tag == TAGS.CFrame then
		if len == 13 then
			const c = f32(b, 1, 3)
			return "CFrame",
				{
					X = c[1],
					Y = c[2],
					Z = c[3],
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
		elseif len == 29 then
			const p = f32(b, 1, 3)
			const fields = rotationFields(f32(b, 13, 4))
			fields.X, fields.Y, fields.Z = p[1], p[2], p[3]
			return "CFrame", fields
		elseif len == 49 then
			const c = f32(b, 1, 12)
			return "CFrame",
				{
					X = c[1],
					Y = c[2],
					Z = c[3],
					R00 = c[4],
					R01 = c[5],
					R02 = c[6],
					R10 = c[7],
					R11 = c[8],
					R12 = c[9],
					R20 = c[10],
					R21 = c[11],
					R22 = c[12],
				}
		end
	elseif tag == TAGS.EnumItem and len >= 3 then
		const typeLength = buffer.readu8(b, 1)
		if len >= 3 + typeLength then
			const typeName = buffer.readstring(b, 2, typeLength)
			const nameLength = buffer.readu8(b, 2 + typeLength)
			if len == 3 + typeLength + nameLength then
				const name = buffer.readstring(b, 3 + typeLength, nameLength)
				return "EnumItem", { EnumTypeName = typeName, Name = name }
			end
		end
	end
	return nil, nil
end

return DatatypeCodec
