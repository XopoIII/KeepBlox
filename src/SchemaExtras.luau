--!strict
--- Schema builders for the extended node kinds: sets, flags, big numbers, timed/derived fields and
--- packed Roblox datatypes.
const Datatype = require("./Datatype")
const SchemaCore = require("./SchemaCore")
const SchemaTypes = require("./SchemaTypes")

type Node = SchemaTypes.Node
type Options = SchemaTypes.Options

const SchemaExtras = {}

function SchemaExtras.flags(names: { string }, options: Options?): Node
	assert(#names > 0, "KeepBlox schema: flags needs at least one name")
	const values = {}
	const unique = {}
	const default = {}
	for _, name in names do
		assert(type(name) == "string" and #name > 0, "KeepBlox schema: a flag name is a non-empty string")
		assert(not values[name], `KeepBlox schema: duplicate flag "{name}"`)
		values[name] = true
		table.insert(unique, name)
		default[name] = false
	end
	const o: Options = options or {}
	if type(o.default) == "table" then
		for name, enabled in o.default do
			default[name] = enabled
		end
	end
	return SchemaCore.build({ kind = "flags", default = default, values = values, names = unique })
end

function SchemaExtras.set(item: Node, options: Options?): Node
	const o: Options = options or {}
	return SchemaCore.build({
		kind = "set",
		default = if o.default ~= nil then o.default else {},
		item = item,
		maxItems = SchemaCore.positiveCount(o.max or o.maxItems, "max"),
	})
end

function SchemaExtras.big(options: Options?): Node
	const o: Options = options or {}
	const default = if o.default ~= nil then o.default else { m = 0, e = 0 }
	return SchemaCore.build({ kind = "big", default = default })
end

function SchemaExtras.timed(item: Node, options: Options?): Node
	const o: Options = options or {}
	const initial = if o.default ~= nil then o.default else SchemaCore.default(item)
	return SchemaCore.build({
		kind = "timed",
		default = { value = SchemaCore.copy(initial), expiresAt = nil },
		item = item,
		ttl = SchemaCore.positiveCount(o.ttl, "ttl"),
	})
end

function SchemaExtras.derived(item: Node, compute: (data: any) -> any): Node
	assert(type(compute) == "function", "KeepBlox schema: derived needs a compute function")
	return SchemaCore.build({ kind = "derived", default = nil, item = item, compute = compute })
end

--> A field that lives only for the session: starts at `item`'s default each session, is read and
--> written through the profile's accessor, and is never stored in `profile.Data` or a record.
function SchemaExtras.transient(item: Node): Node
	assert(type(item) == "table" and item.kind ~= nil, "KeepBlox schema: transient needs a schema node")
	return SchemaCore.build({ kind = "transient", default = SchemaCore.default(item), item = item })
end

--> Kept for templates ported from Strata: KeepBlox data is server-side only and never replicated,
--> so every saved field is already private. The field is validated and stored as `item`.
function SchemaExtras.private(item: Node): Node
	assert(type(item) == "table" and item.kind ~= nil, "KeepBlox schema: private needs a schema node")
	return item
end

const function datatypeNode(kind: Datatype.Kind, options: Options?, precision: string?, enumName: string?): Node
	const o: Options = options or {}
	const value = Datatype.default(kind, enumName, o.default)
	return SchemaCore.build({
		kind = "datatype",
		default = value,
		dtype = kind,
		precision = precision,
		enumName = enumName,
	})
end

function SchemaExtras.vector2(options: Options?): Node
	return datatypeNode("Vector2", options)
end

function SchemaExtras.vector3(options: Options?): Node
	return datatypeNode("Vector3", options)
end

function SchemaExtras.color3(options: Options?): Node
	return datatypeNode("Color3", options)
end

function SchemaExtras.udim2(options: Options?): Node
	return datatypeNode("UDim2", options)
end

function SchemaExtras.numberRange(options: Options?): Node
	return datatypeNode("NumberRange", options)
end

function SchemaExtras.datetime(options: Options?): Node
	return datatypeNode("DateTime", options)
end

--> CFrame packing precision: "quaternion" (29 B, default), "axis" (13 B position only, identity
--> rotation expected) or "exact" (49 B, full 3x3 matrix).
function SchemaExtras.cframe(options: Options?): Node
	const o: Options = options or {}
	const precision = o.precision or "quaternion"
	assert(
		precision == "quaternion" or precision == "axis" or precision == "exact",
		`KeepBlox schema: CFrame precision is "axis", "quaternion" or "exact", not "{tostring(precision)}"`
	)
	return datatypeNode("CFrame", o, precision)
end

--> An `EnumItem` of the enum type named `enumName` (a string such as `"Material"`, or an Enum table
--> from the engine).
function SchemaExtras.enumItem(enumType: any, options: Options?): Node
	local enumName: string
	if type(enumType) == "string" then
		enumName = enumType
	elseif type(enumType) == "table" then
		const text = tostring(enumType)
		enumName = string.match(text, "^Enum%.([%w_]+)$") or string.match(text, "^([%w_]+)$") or text
	else
		error("KeepBlox schema: enumItem needs an enum type name or Enum table", 3)
	end
	assert(#enumName > 0, "KeepBlox schema: enumItem needs an enum name")
	return datatypeNode("EnumItem", options, nil, enumName)
end

return SchemaExtras
