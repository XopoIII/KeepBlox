--!strict
--- Helpers shared by the schema builders: defaults, reconciliation and coercion helpers.
const Record = require("./Record")
const SchemaRules = require("./SchemaRules")
const SchemaTypes = require("./SchemaTypes")

type Node = SchemaTypes.Node
type Policy = SchemaTypes.Policy
type Options = SchemaTypes.Options

const SchemaCore = {}

function SchemaCore.copy(value: any): any
	return Record.copy(value)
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

SchemaCore.positiveCount = positiveCount

function SchemaCore.policyOf(options: Options): Policy?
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

-- A node, with its default checked against its own rules.
function SchemaCore.build(node: Node): Node
	if node.kind == "transient" then
		-- A transient node's default is its inner value; the node itself is never stored.
		const found = SchemaRules.check(node.item :: Node, node.default, "default")
		assert(found == nil, `KeepBlox schema: {found}`)
	elseif node.kind ~= "optional" and node.kind ~= "any" and node.kind ~= "derived" then
		const found = SchemaRules.check(node, node.default, "default")
		assert(found == nil, `KeepBlox schema: {found}`)
	end
	return table.freeze(node)
end

--> A fresh copy of the default value of `node`.
function SchemaCore.default(node: Node): any
	return Record.copy(node.default)
end

--> Fills what `value` lacks with defaults, in place, and returns it (or the default, when it is nil).
--> Present values are never changed, whatever they hold; `check` reports those.
function SchemaCore.reconcile(node: Node, value: any): any
	if node.kind == "derived" or node.kind == "transient" then
		return nil
	elseif value == nil then
		return SchemaCore.default(node)
	elseif type(value) ~= "table" then
		return value
	end
	const kind = node.kind
	if kind == "record" then
		for name, field in node.fields :: { [string]: Node } do
			if field.kind == "derived" or field.kind == "transient" then
				value[name] = nil
			else
				value[name] = SchemaCore.reconcile(field, value[name])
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
			value[key] = SchemaCore.reconcile(node.item :: Node, item)
		end
	elseif kind == "timed" then
		if value.value ~= nil then
			value.value = SchemaCore.reconcile(node.item :: Node, value.value)
		end
	elseif kind == "optional" then
		return SchemaCore.reconcile(node.item :: Node, value)
	end
	return value
end

--> Whether a `timed` field's value is still live at Unix time `now` (nil when expired). A value with
--> no `expiresAt` never expires.
function SchemaCore.timedActive(node: Node, value: any, now: number): any?
	if node.kind ~= "timed" or type(value) ~= "table" then
		return nil
	end
	if value.expiresAt ~= nil and value.expiresAt <= now then
		return nil
	end
	return value.value
end

return SchemaCore
