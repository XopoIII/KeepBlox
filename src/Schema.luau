--!strict
--- A description of a profile's data: its types, defaults and bounds, nested as deep as the data is.
---
---     const S = KeepBlox.schema
---     const schema = S.record({
---         coins = S.number({ default = 0, min = 0, integer = true }),
---         name = S.string({ default = "", maxLength = 20 }),
---         inventory = S.array(S.record({ id = S.string(), level = S.number({ default = 1, min = 1 }) }), { max = 500 }),
---         settings = S.record({ music = S.boolean({ default = true }) }),
---         pets = S.map(S.record({ kind = S.enum({ "cat", "dog" }, { default = "cat" }) })),
---         banned = S.optional(S.boolean()),
---     })
---
--- The schema gives new profiles their data (its defaults). On load it fills fields a record lacks
--- (`reconcile`). Before every save it checks the data (`check`); a refusal names the path, as
--- Validate does. Records are strict: a field the schema does not name is an error, unless the record
--- is `open`. Defaults are checked against their own bounds when the schema is built.
const SchemaAssign = require("./SchemaAssign")
const SchemaCore = require("./SchemaCore")
const SchemaExtras = require("./SchemaExtras")
const SchemaRules = require("./SchemaRules")
const SchemaTypes = require("./SchemaTypes")

export type Kind = SchemaTypes.Kind
export type Node = SchemaTypes.Node
export type Policy = SchemaTypes.Policy

type Options = SchemaTypes.Options

const Schema = {}

const build = SchemaCore.build
const policyOf = SchemaCore.policyOf
const positiveCount = SchemaCore.positiveCount

--> Checks `value` against `node`. Returns nil, or the first problem with its path under `root`.
function Schema.check(node: Node, value: any, root: string?): string?
	return SchemaRules.check(node, value, root)
end

--> Validates and coerces `value` for `node`, applying its `policy` (`clamp` or `reject`). Invalid
--> UTF-8 is always rejected. Returns the coerced value, or nil and the problem with its path.
function Schema.assign(node: Node, value: any, label: string?): (any?, string?)
	return SchemaAssign.assign(node, value, label)
end

--> A fresh copy of the default value of `node`.
Schema.default = SchemaCore.default

--> Fills what `value` lacks with defaults, in place, and returns it (or the default, when it is nil).
--> Present values are never changed, whatever they hold; `check` reports those.
Schema.reconcile = SchemaCore.reconcile

--> Whether a `timed` field's value is still live at Unix time `now` (nil when expired). A value with
--> no `expiresAt` never expires.
Schema.timedActive = SchemaCore.timedActive

function Schema.number(options: Options?): Node
	const o: Options = options or {}
	return build({
		kind = "number",
		default = o.default or 0,
		min = o.min,
		max = o.max,
		integer = o.integer,
		policy = policyOf(o),
	})
end

function Schema.string(options: Options?): Node
	const o: Options = options or {}
	return build({
		kind = "string",
		default = o.default or "",
		maxLength = positiveCount(o.maxLength, "maxLength"),
		policy = policyOf(o),
	})
end

function Schema.boolean(options: Options?): Node
	const o: Options = options or {}
	return build({ kind = "boolean", default = o.default == true })
end

function Schema.buffer(options: Options?): Node
	const o: Options = options or {}
	return build({
		kind = "buffer",
		default = o.default or buffer.create(0),
		maxLength = positiveCount(o.maxLength, "maxLength"),
	})
end

--> One of the given strings. The default is the first value unless given.
function Schema.enum(values: { string }, options: Options?): Node
	assert(#values > 0, "KeepBlox schema: an enum needs at least one value")
	const set = {}
	for _, value in values do
		set[value] = true
	end
	const o: Options = options or {}
	return build({ kind = "enum", default = o.default or values[1], values = set })
end

--> A table with named fields. `open = true` allows fields the schema does not name.
function Schema.record(fields: { [string]: Node }, options: Options?): Node
	const default = {}
	for name, field in fields do
		if field.kind ~= "derived" and field.kind ~= "transient" then
			default[name] = Schema.default(field)
		end
	end
	return build({
		kind = "record",
		default = default,
		fields = table.freeze(table.clone(fields)),
		open = options and options.open == true,
	})
end

--> A list of `item`, at most `max` long.
function Schema.array(item: Node, options: Options?): Node
	const o: Options = options or {}
	return build({
		kind = "array",
		default = {},
		item = item,
		maxItems = positiveCount(o.max or o.maxItems, "max"),
	})
end

--> A dictionary of string keys to `item`, at most `max` (or `maxKeys`) entries and `maxKeyLength`
--> bytes per key.
function Schema.map(item: Node, options: Options?): Node
	const o: Options = options or {}
	return build({
		kind = "map",
		default = {},
		item = item,
		maxItems = positiveCount(o.max or o.maxKeys, "maxKeys"),
		maxKeyLength = positiveCount(o.maxKeyLength, "maxKeyLength"),
	})
end

--> `item`, or nil. Its default is nil.
function Schema.optional(item: Node): Node
	return build({ kind = "optional", default = nil, item = item })
end

--> Anything storable; not checked.
function Schema.any(options: Options?): Node
	const o: Options = options or {}
	return build({ kind = "any", default = o.default })
end

--> Named boolean flags, stored as a table `{ [name]: boolean }`.
Schema.flags = SchemaExtras.flags
--> A list of unique `item` values (unique deeply), at most `max` long. Stored as an array.
Schema.set = SchemaExtras.set
--> A number past double precision, stored as `{ m = mantissa, e = exponent }`.
Schema.big = SchemaExtras.big
--> A value with an optional expiry: stored as `{ value = item, expiresAt = Unix seconds | nil }`.
Schema.timed = SchemaExtras.timed
--> A computed field: never stored or accepted from data; an accessor computes it on read.
Schema.derived = SchemaExtras.derived
--> Another name for `derived`, as Scribe and Strata call it.
Schema.computed = SchemaExtras.derived
--> Session-only field: in the accessor and its `read()`, never stored (see SchemaExtras.transient).
Schema.transient = SchemaExtras.transient
--> Porting aid from Strata: KeepBlox is server-only, so every field is private already.
Schema.private = SchemaExtras.private

--> Packed Roblox datatypes (opt-in with `datatypes = true` or `"compact"` on the store).
Schema.vector2 = SchemaExtras.vector2
Schema.vector3 = SchemaExtras.vector3
Schema.color3 = SchemaExtras.color3
Schema.udim2 = SchemaExtras.udim2
Schema.numberRange = SchemaExtras.numberRange
Schema.datetime = SchemaExtras.datetime
Schema.cframe = SchemaExtras.cframe
Schema.enumItem = SchemaExtras.enumItem

return Schema
