--!strict
--- Issue 71: a held wipe stays out of MemoryStore snapshots, survives an unstoreable value, offline
--- edits force it through, and Studio recognizes the current no-API-access message.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const function stored(world: World.World, key: string): any
	return (world.backend:latest("Profiles/global", key) :: any).value
end

const function guarded(world: World.World, name: string): KeepBlox.Store
	return KeepBlox.store("Profiles", {
		template = { coins = 5, inventory = { "sword" } },
		wipeGuard = "block",
		reconcile = false,
		services = world:server({ name = name, players = 1 }).services,
	})
end

Spec.test("Issue71: a held wipe is not carried in a MemoryStore snapshot to the next server", function()
	const world = World.new(80)
	const a = world:server({ name = "A", players = 1 })
	const storeA = KeepBlox.store("Profiles", {
		template = { coins = 5, inventory = { "sword" } },
		wipeGuard = "block",
		reconcile = false,
		services = a.services,
	})
	Sim.run(world.scheduler, "A", function()
		const loaded = storeA:load("u_1")
		assert(loaded.ok, "loaded")
		Spec.equal(loaded.profile:save(), true, "the baseline save")
		loaded.profile.Data.inventory = nil
		Spec.equal(loaded.profile:save(), false, "the wipe is held")
		world.scheduler:wait(10)
	end, 30)
	world.scheduler:crash("A")
	world.bus:disconnectServer("A")
	const b = world:server({ name = "B", players = 1 })
	const storeB = KeepBlox.store("Profiles", {
		template = { coins = 5, inventory = { "sword" } },
		wipeGuard = "block",
		reconcile = false,
		services = b.services,
	})
	local taken: any = nil
	Sim.run(world.scheduler, "B", function()
		const loaded = storeB:load("u_1")
		assert(loaded.ok, `loaded on B ({(loaded :: any).reason})`)
		taken = loaded.profile
	end, world.scheduler.now + 240)
	Spec.equal(taken.Data.inventory ~= nil, true, "B keeps the inventory")
	Spec.equal(stored(world, "u_1").Data.inventory ~= nil, true, "the store keeps the inventory")
	Sim.run(world.scheduler, "B", function()
		taken:release()
	end, world.scheduler.now + 30)
end)

Spec.test("Issue71: a held wipe is not the last good snapshot an unstoreable value falls back to", function()
	const world = World.new(81)
	const store = guarded(world, "A")
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		const profile = loaded.profile
		Spec.equal(profile:save(), true, "the baseline save")
		profile.Data.inventory = nil
		Spec.equal(profile:save(), false, "the wipe is held")
		world.scheduler:wait(10)
		const bad: any = { 1, 2 }
		bad.x = 3
		profile.Data.bad = bad
		Spec.equal(profile:save(), false, "the bad value is not stored")
		Spec.equal(stored(world, "u_1").Data.inventory ~= nil, true, "the inventory stays")
		profile.Data.bad = nil
		profile.Data.inventory = { "sword" }
		profile:release()
	end, 90)
end)

Spec.test("Issue71: an offline edit removing a key forces the wipe guard", function()
	const world = World.new(82)
	const store = guarded(world, "A")
	local edited: any = nil
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		Spec.equal(loaded.profile:save(), true, "the baseline save")
		loaded.profile:release()
		edited = store:edit("u_1", function(data: any)
			data.inventory = nil
		end)
	end, 120)
	Spec.equal(edited.ok, true, "the offline edit is not held")
	Spec.equal(stored(world, "u_1").Data.inventory, nil)
end)

Spec.test("Issue71: Studio recognizes the 'access to APIs' refusal and switches to memory", function()
	const world = World.new(83)
	const server = world:server({ name = "A" })
	const services: any = server.services
	services.isStudio = true
	world.faults:add({
		op = "GetAsync",
		error = "502: InternalError Studio access to APIs is not allowed",
	})
	const store = KeepBlox.store("Profiles", { template = { coins = 0 }, services = services })
	const errors: { string } = {}
	store.onError:connect(function(_: string, message: string, kind: KeepBlox.ErrorKind)
		table.insert(errors, `{message} [{kind}]`)
	end)
	local loaded: any = nil
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_1")
		loaded = result
		if result.ok then
			result.profile:release()
		end
	end, 60)
	Spec.equal(loaded.ok, true, "loaded in memory")
	Spec.equal(errors, { "Studio has no API access: profiles are kept in memory, and nothing is saved [studio]" })
end)

return nil
