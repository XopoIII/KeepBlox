--!strict
--- Opt-in store features that write extra record metadata.
---
---     const store = KeepBlox.store("Profiles", {
---         template = { coins = 0 },
---         features = { idempotency = true },
---     })
---
--- Off by default: a store shared with ProfileStore servers keeps its record exactly as ProfileStore
--- writes it, because an older server may drop what it does not know.
export type Features = {
	--> Named edits (`store:edit(..., { id = ... })`) apply once (see Edit).
	idempotency: boolean?,
}

const Features = {}

--> The features a store was given, checked; nil means every feature is off.
function Features.check(features: Features?): Features?
	assert(features == nil or type(features) == "table", "KeepBlox: features must be a table")
	assert(
		features == nil or features.idempotency == nil or type(features.idempotency) == "boolean",
		"KeepBlox: features.idempotency must be a boolean"
	)
	return features
end

--> Whether named idempotent edits are on.
function Features.idempotency(features: Features?): boolean
	return features ~= nil and features.idempotency == true
end

return Features
