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
const Record = require("./Record")
const SchemaAssign = require("./SchemaAssign")
const SchemaRules = require("./SchemaRules")
const SchemaTypes = require("./SchemaTypes")

export type Kind = SchemaTypes.Kind
export type Node = SchemaTypes.Node
export type Policy = SchemaTypes.Policy

type Options = SchemaTypes.Options

const Schema = {}

const function copy(value: any): any
	return Record.copy(value)
end

const function policyOf(options: Options): Policy?
	local policy: any = options.policy
	if policy == nil and options.clamp == true then
		policy = "clamp"
	end
	assert(
		policy == nil or policy == "reject" or policy == "clamp",
		`KeepBlox schema: policy is "reject" or "clamp", not "{tostring(policy)}"`
	)
	return policy
end

const function positiveCount(value: any, name: string): number?
	if value == nil then
		return nil
	end
	assert(
		type(value) == "number" and value >= 0 and value == math.floor(value),
		`KeepBlox schema: {name} must be a non-negative whole number`
	)
	return value
end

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
function Schema.default(node: Node): any
	return copy(node.default)
end

--> Fills what `value` lacks with defaults, in place, and returns it (or the default, when it is nil).
--> Present values are never changed, whatever they hold; `check` reports those.
function Schema.reconcile(node: Node, value: any): any
	if node.kind == "derived" then
		return nil
	elseif value == nil then
		return Schema.default(node)
	elseif type(value) ~= "table" then
		return value
	end
	const kind = node.kind
	if kind == "record" then
		for name, field in node.fields :: { [string]: Node } do
			if field.kind == "derived" then
				value[name] = nil
			else
				value[name] = Schema.reconcile(field, value[name])
			end
		end
	elseif kind == "flags" then
		for _, name in node.names or {} do
			if value[name] == nil then
				value[name] = false
			end
		end
	elseif kind == "array" or kind == "set" or kind == "map" then
		for key, item in value do
			value[key] = Schema.reconcile(node.item :: Node, item)
		end
	elseif kind == "timed" then
		if value.value ~= nil then
			value.value = Schema.reconcile(node.item :: Node, value.value)
		end
	elseif kind == "optional" then
		return Schema.reconcile(node.item :: Node, value)
	end
	return value
end

--> Whether a `timed` field's value is still live at Unix time `now` (nil when expired). A value with
--> no `expiresAt` never expires.
function Schema.timedActive(node: Node, value: any, now: number): any?
	if node.kind ~= "timed" or type(value) ~= "table" then
		return nil
	end
	if value.expiresAt ~= nil and value.expiresAt <= now then
		return nil
	end
	return value.value
end

-- A node, with its default checked against its own rules.
const function build(node: Node): Node
	if node.kind ~= "optional" and node.kind ~= "any" and node.kind ~= "derived" then
		const found = Schema.check(node, node.default, "default")
		assert(found == nil, `KeepBlox schema: {found}`)
	end
	return table.freeze(node)
end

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
		default[name] = Schema.default(field)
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

--> A list of unique `item` values (unique deeply), at most `max` long. Stored as an array.
function Schema.set(item: Node, options: Options?): Node
	const o: Options = options or {}
	return build({
		kind = "set",
		default = if o.default ~= nil then o.default else {},
		item = item,
		maxItems = positiveCount(o.max or o.maxItems, "max"),
	})
end

--> Named boolean flags, stored as a table `{ [name]: boolean }`.
function Schema.flags(names: { string }, options: Options?): Node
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
	return build({ kind = "flags", default = default, values = values, names = unique })
end

--> A number past double precision, stored as `{ m = mantissa, e = exponent }`.
function Schema.big(options: Options?): Node
	const o: Options = options or {}
	const default = if o.default ~= nil then o.default else { m = 0, e = 0 }
	return build({ kind = "big", default = default })
end

--> A value with an optional expiry: stored as `{ value = item, expiresAt = Unix seconds | nil }`.
function Schema.timed(item: Node, options: Options?): Node
	const o: Options = options or {}
	const initial = if o.default ~= nil then o.default else Schema.default(item)
	return build({
		kind = "timed",
		default = { value = copy(initial), expiresAt = nil },
		item = item,
		ttl = positiveCount(o.ttl, "ttl"),
	})
end

--> A computed field: never stored or accepted from data; an accessor computes it on read.
function Schema.derived(item: Node, compute: (data: any) -> any): Node
	assert(type(compute) == "function", "KeepBlox schema: derived needs a compute function")
	return build({ kind = "derived", default = nil, item = item, compute = compute })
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

return Schema
