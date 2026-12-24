--!strict
--- Consumer types for the schema extensions, packed datatypes and importers: checked under both Luau
--- solvers, like tests/consumer/Game.luau, so new public types stay usable by games on either solver.
--- Never run.
const KeepBlox = require("@keepblox")

const DT_SCHEMA = KeepBlox.schema.record({
	position = KeepBlox.schema.vector3(),
	view = KeepBlox.schema.cframe({ precision = "exact" }),
	material = KeepBlox.schema.enumItem("Material"),
	flags = KeepBlox.schema.flags({ "trade", "chat" }),
	boost = KeepBlox.schema.timed(KeepBlox.schema.number({ default = 0 })),
	doubled = KeepBlox.schema.derived(KeepBlox.schema.number(), function(data: any): number
		return data.position.X * 2
	end),
})
const STRATA_SCHEMA = KeepBlox.schema.record({
	cache = KeepBlox.schema.transient(KeepBlox.schema.number({ default = 0 })),
	secret = KeepBlox.schema.private(KeepBlox.schema.string({ default = "x" })),
	tripled = KeepBlox.schema.computed(KeepBlox.schema.number(), function(data: any): number
		return data.cache * 3
	end),
})
const lyraImport = KeepBlox.importers.Lyra({
	store = "PlayerData",
	key = function(key: string): string
		return key
	end,
})
print(STRATA_SCHEMA, lyraImport)
const datatypeStore: KeepBlox.Store = KeepBlox.store("Datatypes", { schema = DT_SCHEMA, datatypes = true })
const compactStore: KeepBlox.Store = KeepBlox.store("Datatypes", { schema = DT_SCHEMA, datatypes = "compact" })
print(compactStore)
const datatypeLoad = datatypeStore:load("u_1")
if datatypeLoad.ok then
	const data = datatypeLoad.profile:accessor():read()
	const position: Vector3 = data.position
	print(position, data.view, data.material)
end

return nil
