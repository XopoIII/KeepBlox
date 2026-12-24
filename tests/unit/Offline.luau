--!strict
--- Offline access without a Player or a session: loadOffline/export read copies, updateOffline is the
--- quiet CAS edit, erase takes the lock and removes the key, and a live server still owns its key.
const Datatype = require("@keepblox/Datatype")
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const TEMPLATE = { coins = 0 }
const function stored(world: World.World, key: string): any
	const latest = world.backend:latest("Profiles/global", key)
	return if latest then latest.value else nil
end

Spec.test("Offline: loadOffline and export read a stored profile as a copy, without a session", function()
	const world = World.new(1)
	const liveServer = world:server({ name = "Live", players = 1 })
	const taskServer = world:server({ name = "Task", players = 0 })
	const live = KeepBlox.store("Profiles", { template = TEMPLATE, services = liveServer.services })
	const task = KeepBlox.store("Profiles", { template = TEMPLATE, services = taskServer.services })
	Sim.run(world.scheduler, "Live", function()
		const loaded = live:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.coins = 5
		loaded.profile:release()
	end, world.scheduler.now + 30)
	local read: any = nil
	local exported: any = nil
	local missing: any = nil
	local foreign: any = nil
	Sim.run(world.scheduler, "Task", function()
		read = task:loadOffline("u_1")
		exported = task:export("u_1")
		missing = task:loadOffline("never")
		liveServer.services.dataStores:GetDataStore("Profiles"):SetAsync("foreign", "not a profile")
		foreign = task:loadOffline("foreign")
	end, world.scheduler.now + 60)
	Spec.equal(read.ok, true)
	Spec.equal(read.data, { coins = 5 })
	Spec.equal(read.loadCount, 1)
	read.data.coins = 99
	Spec.equal(stored(world, "u_1").Data.coins, 5, "the stored data is untouched")
	Spec.equal(exported.data, { coins = 5 })
	Spec.equal(missing, { ok = false, reason = "none" })
	Spec.equal(foreign, { ok = false, reason = "foreign" })
	Spec.equal(stored(world, "u_1").MetaData.ActiveSession, nil, "reading claims nothing")
end)

Spec.test("Offline: updateOffline changes an unheld key and refuses a live one", function()
	const world = World.new(2)
	const live = KeepBlox.store("Profiles", {
		template = TEMPLATE,
		services = world:server({ name = "Live", players = 1 }).services,
	})
	const task = KeepBlox.store("Profiles", {
		template = TEMPLATE,
		services = world:server({ name = "Task", players = 0 }).services,
	})
	local inUse: any = nil
	local updated: any = nil
	Sim.run(world.scheduler, "Live", function()
		const loaded = live:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.coins = 10
	end, world.scheduler.now + 5)
	Sim.run(world.scheduler, "Task", function()
		inUse = task:updateOffline("u_1", function(data: any)
			data.coins += 100
		end)
	end, world.scheduler.now + 30)
	Spec.equal(inUse, { ok = false, reason = "inUse" })
	Spec.equal(stored(world, "u_1").Data.coins, 0)
	Sim.run(world.scheduler, "Live", function()
		const profile = live:profiles().u_1
		profile.Data.coins = 10
		profile:release()
	end, world.scheduler.now + 30)
	Sim.run(world.scheduler, "Task", function()
		updated = task:updateOffline("u_1", function(data: any)
			data.coins += 100
		end)
	end, world.scheduler.now + 60)
	Spec.equal(updated, { ok = true, data = { coins = 110 } })
	Spec.equal(stored(world, "u_1").Data.coins, 110)
	Spec.equal(stored(world, "u_1").MetaData.ActiveSession, nil)
end)

Spec.test("Offline: erase removes an unheld key and leaves a live key alone", function()
	const world = World.new(3)
	const live = KeepBlox.store("Profiles", {
		template = TEMPLATE,
		services = world:server({ name = "Live", players = 1 }).services,
	})
	const task = KeepBlox.store("Profiles", {
		template = TEMPLATE,
		services = world:server({ name = "Task", players = 0 }).services,
	})
	local held: any = nil
	local erased: any = nil
	local after: any = nil
	Sim.run(world.scheduler, "Live", function()
		const loaded = live:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.coins = 7
	end, world.scheduler.now + 5)
	Sim.run(world.scheduler, "Task", function()
		held = task:erase("u_1")
	end, world.scheduler.now + 30)
	Spec.equal(held, { ok = false, reason = "inUse" })
	Spec.equal(stored(world, "u_1").Data.coins, 0)
	Sim.run(world.scheduler, "Live", function()
		const profile = live:profiles().u_1
		profile.Data.coins = 8
		profile:release()
	end, world.scheduler.now + 30)
	Spec.equal(stored(world, "u_1").Data.coins, 8)
	Sim.run(world.scheduler, "Task", function()
		erased = task:erase("u_1")
		after = task:loadOffline("u_1")
	end, world.scheduler.now + 60)
	Spec.equal(erased, { ok = true })
	Spec.equal(after, { ok = false, reason = "none" })
	Sim.run(world.scheduler, "Live", function()
		const fresh = live:load("u_1")
		assert(fresh.ok, "a new load starts from the template")
		Spec.equal(fresh.profile.Data, TEMPLATE)
		fresh.profile:release()
	end, world.scheduler.now + 30)
end)

Spec.test("Offline: loadOffline decodes datatype fields and reports migration refusals", function()
	const world = World.new(4)
	const liveServer = world:server({ name = "Live", players = 1 })
	const taskServer = world:server({ name = "Task", players = 0 })
	const schema = KeepBlox.schema.record({ pos = KeepBlox.schema.vector3(), coins = KeepBlox.schema.number() })
	const live = KeepBlox.store("Profiles", { schema = schema, datatypes = true, services = liveServer.services })
	const task = KeepBlox.store("Profiles", { schema = schema, datatypes = true, services = taskServer.services })
	Sim.run(world.scheduler, "Live", function()
		const loaded = live:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.pos = Datatype.make("Vector3", { X = 1, Y = 2, Z = 3 })
		loaded.profile.Data.coins = 4
		loaded.profile:release()
	end, world.scheduler.now + 60)
	local read: any = nil
	Sim.run(world.scheduler, "Task", function()
		read = task:loadOffline("u_1")
	end, world.scheduler.now + 120)
	Spec.equal(read.ok, true)
	Spec.equal(Datatype.kind(read.data.pos), "Vector3")
	Spec.equal({ read.data.pos.X, read.data.pos.Z }, { 1, 3 })
	Spec.equal(read.data.coins, 4)
	Sim.run(world.scheduler, "Live", function()
		liveServer.services.dataStores:GetDataStore("Profiles"):SetAsync("newer", {
			Data = { pos = { X = 1, Y = 2, Z = 3 }, coins = 1 },
			MetaData = { SessionLoadCount = 0 },
			GlobalUpdates = { 0, {} },
		})
	end, world.scheduler.now + 30)
	Sim.run(world.scheduler, "Task", function()
		const refused: any = task:loadOffline("newer")
		Spec.equal({ refused.ok, refused.reason }, { false, "schema" })
		Spec.equal(refused.message, "the data does not fit the schema: Data.pos: expected Vector3, got a table")
	end, world.scheduler.now + 60)
end)

return nil
