--!strict
--- What the import specs need: a store with an importer, the old value seeded under a key, and the
--- record a key now holds. Shared by Import and ImportLocks.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const World = require("@fakes/World")

const Rig = {}

Rig.TEMPLATE = { coins = 0, level = 1 }

--> A world with server A, and a store named "Profiles" with the given options.
function Rig.setup(options: { [string]: any }): (World.World, World.Server, KeepBlox.Store)
	const world = World.new(5)
	const server = world:server({ name = "A", players = 1 })
	const storeOptions: any = { template = Rig.TEMPLATE, services = server.services }
	for key, value in options do
		storeOptions[key] = value
	end
	return world, server, KeepBlox.store("Profiles", storeOptions)
end

--> The record stored at `key` of `store`, or nil.
function Rig.stored(world: World.World, store: string, key: string): any
	const latest = world.backend:latest(`{store}/global`, key)
	return if latest then latest.value else nil
end

--> Writes `value` (and the key's user ids and metadata) as the old library would have.
function Rig.seed(
	world: World.World,
	server: World.Server,
	store: string,
	key: string,
	value: any,
	userIds: { number }?,
	metadata: { [string]: any }?
)
	Sim.run(world.scheduler, "A", function()
		server.services.dataStores:GetDataStore(store):SetAsync(key, value, userIds, metadata)
	end, world.scheduler.now + 2)
end

return Rig
