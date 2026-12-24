--!strict
--- Compact packed form for arrays/sets of one datatype: one tagged buffer holds all values, paying
--- the JSON buffer wrapper once instead of once per element. Format: four magic bytes ("KBG" + version
--- 1), a little-endian u32 count, then each element's raw payload (the tag byte each tagged buffer
--- carries is not repeated; every element has the schema node's datatype and precision).
const Codec = require("./DatatypeCodec")
const Values = require("./DatatypeValues")

const MAGIC = { 0x4B, 0x42, 0x47, 0x01 }
const HEADER = 8

const DatatypeGroups = {}

const function payloadLength(dtype: string, precision: string?): number?
	if dtype == "Vector2" then
		return 8
	elseif dtype == "Vector3" or dtype == "Color3" then
		return 12
	elseif dtype == "UDim2" then
		return 16
	elseif dtype == "NumberRange" or dtype == "DateTime" then
		return 8
	elseif dtype == "CFrame" then
		return if precision == "exact" then 48 elseif precision == "axis" then 12 else 28
	end
	return nil
end

--> Packs `values` (a non-empty array of `dtype`) into one buffer, or nil and a reason.
function DatatypeGroups.encode(dtype: string, precision: string?, values: { any }): (buffer?, string?)
	local packed = {}
	local total = HEADER
	for index = 1, #values do
		const ok, bytes = pcall(Codec.encode, dtype, values[index], precision)
		if not ok or typeof(bytes) ~= "buffer" then
			return nil, "a value did not match the datatype"
		end
		packed[index] = bytes
		total += buffer.len(bytes) - 1
	end
	const out = buffer.create(total)
	for index, byte in MAGIC do
		buffer.writeu8(out, index - 1, byte)
	end
	buffer.writeu32(out, 4, #values)
	local offset = HEADER
	for _, bytes in packed do
		const length = buffer.len(bytes) - 1
		buffer.copy(out, offset, bytes, 1, length)
		offset += length
	end
	return out, nil
end

--> Unpacks a group buffer written by `encode` for `dtype`/`precision`, or nil when it is not one.
function DatatypeGroups.decode(dtype: string, precision: string?, value: any): { any }?
	if typeof(value) ~= "buffer" or buffer.len(value) < HEADER then
		return nil
	end
	for index, byte in MAGIC do
		if buffer.readu8(value, index - 1) ~= byte then
			return nil
		end
	end
	const count = buffer.readu32(value, 4)
	const tag = Codec.TAGS[dtype]
	if tag == nil then
		return nil
	end
	const fixed = payloadLength(dtype, precision)
	const out = {}
	local offset = HEADER
	for index = 1, count do
		local length: number? = fixed
		if length == nil then
			if dtype ~= "EnumItem" or offset + 2 > buffer.len(value) then
				return nil
			end
			const typeLength = buffer.readu8(value, offset)
			if offset + 2 + typeLength > buffer.len(value) then
				return nil
			end
			const nameLength = buffer.readu8(value, offset + 1 + typeLength)
			length = 2 + typeLength + nameLength
		end
		const element = length :: number
		if offset + element > buffer.len(value) then
			return nil
		end
		const tagged = buffer.create(element + 1)
		buffer.writeu8(tagged, 0, tag)
		buffer.copy(tagged, 1, value, offset, element)
		const kind, fields = Codec.decode(tagged)
		if kind ~= dtype or fields == nil then
			return nil
		end
		out[index] = Values.make(dtype, fields)
		offset += element
	end
	if offset ~= buffer.len(value) then
		return nil
	end
	return out
end

return DatatypeGroups
