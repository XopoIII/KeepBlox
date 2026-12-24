--!strict
--- Size comparison for packed datatypes: the same values as plain legacy tables and as packed buffers.
--- Run with `luneblox run bench/Datatypes`.
const Datatype = require("@keepblox/Datatype")
const KeepBlox = require("@keepblox")
const Validate = require("@keepblox/Validate")

const S = KeepBlox.schema
const COUNT = 200
const IDENTITY = {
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

const function frameFields(i: number): { [string]: any }
	const fields: { [string]: any } = table.clone(IDENTITY)
	fields.X, fields.Y, fields.Z = i, i * 2, i * 3
	return fields
end

const FIELDS = {
	Vector3 = { node = S.array(S.vector3(), { max = COUNT }), legacy = {}, live = {} },
	CFrame = { node = S.array(S.cframe(), { max = COUNT }), legacy = {}, live = {} },
	Color3 = { node = S.array(S.color3(), { max = COUNT }), legacy = {}, live = {} },
	UDim2 = { node = S.array(S.udim2(), { max = COUNT }), legacy = {}, live = {} },
}
for i = 1, COUNT do
	table.insert(FIELDS.Vector3.live, Datatype.make("Vector3", { X = i, Y = i * 2, Z = i * 3 }))
	table.insert(FIELDS.Vector3.legacy, { X = i, Y = i * 2, Z = i * 3 })
	table.insert(FIELDS.CFrame.live, Datatype.make("CFrame", frameFields(i)))
	table.insert(FIELDS.CFrame.legacy, frameFields(i))
	table.insert(FIELDS.Color3.live, Datatype.make("Color3", { R = i / COUNT, G = 0.5, B = 1 - i / COUNT }))
	table.insert(FIELDS.Color3.legacy, { R = i / COUNT, G = 0.5, B = 1 - i / COUNT })
	table.insert(
		FIELDS.UDim2.live,
		Datatype.make("UDim2", { XScale = i / COUNT, XOffset = i, YScale = 0.5, YOffset = -i })
	)
	table.insert(FIELDS.UDim2.legacy, { XScale = i / COUNT, XOffset = i, YScale = 0.5, YOffset = -i })
end

print("# Datatypes: packed byte size")
print()
print(`| {COUNT} values | Legacy tables | Packed buffers | Difference |`)
print("|---|---:|---:|---:|")
for _, name in { "Vector3", "CFrame", "Color3", "UDim2" } do
	const field = (FIELDS :: any)[name]
	const legacy = Validate.check(field.legacy, "Data", math.huge)
	const packed = Validate.check(Datatype.pack(field.node, field.live), "Data", math.huge)
	assert(legacy and packed, "sample values are storable")
	print(
		`| {name} | {legacy.size} B | {packed.size} B | {string.format("%+.1f%%", (packed.size / legacy.size - 1) * 100)} |`
	)
end
