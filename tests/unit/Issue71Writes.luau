--!strict
--- Issue 71: failed writes, idempotent edit ids that may have landed, saved force, optional schema
--- keys under the wipe guard, and onSaved staying silent for a held save.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const function stored(world: World.World, key: string): any
	return (world.backend:latest("Profiles/global", key) :: any).value
end

Spec.test("Issue71: a save that landed but errored is stored again when the data goes back", function()
	const world = World.new(75)
	const server = world:server({ name = "A" })
	const store = KeepBlox.store("Profiles", {
		template = { inventory = { "sword" } },
		services = server.services,
	})
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		const profile = loaded.profile
		Spec.equal(profile:save(), true, "the baseline save")
		table.remove(profile.Data.inventory, 1)
		world.faults:add({ op = "UpdateAsync", key = "u_1", error = "502: down", after = true, times = 1 })
		Spec.equal(profile:save(), false, "the write landed but failed to answer")
		table.insert(profile.Data.inventory, "sword")
		Spec.equal(profile:save(), true, "the data going back is stored again")
		Spec.equal(stored(world, "u_1").Data.inventory[1], "sword")
		profile:release()
	end, 90)
end)

Spec.test("Issue71: an edit whose write landed but failed is retried once after a rejoin", function()
	const world = World.new(76)
	const server = world:server({ name = "A" })
	const store = KeepBlox.store("Profiles", {
		template = { coins = 0 },
		features = { idempotency = true },
		services = server.services,
	})
	const add = function(data: any)
		data.coins += 500
	end
	local failed: any = nil
	local retried: any = nil
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		const profile = loaded.profile
		world.faults:add({ op = "UpdateAsync", key = "u_1", error = "502: down", after = true, times = 1 })
		failed = store:edit("u_1", add, { id = "grant" })
		Spec.equal(profile.Data.coins, 0, "the failed edit is rolled back in memory")
		profile.Data.coins += 10
		profile:release()
		Spec.equal(stored(world, "u_1").Data.coins, 10)
		Spec.equal(stored(world, "u_1").MetaData.KeepBlox.once, nil, "the failed id is gone")
		const again = store:load("u_1")
		assert(again.ok, "loaded again")
		Spec.equal(again.profile.Data.coins, 10)
		retried = store:edit("u_1", add, { id = "grant" })
		Spec.equal(again.profile.Data.coins, 510)
		again.profile:release()
	end, 150)
	Spec.equal(failed, { ok = false, reason = "failed", message = "the save was not stored" })
	Spec.equal(retried, { ok = true, applied = true, data = { coins = 510 } })
	Spec.equal(stored(world, "u_1").Data.coins, 510)
end)

Spec.test("Issue71: save(true) keeps its force when it joins a queued save", function()
	const world = World.new(77)
	const server = world:server({ name = "A" })
	const store = KeepBlox.store("Profiles", {
		template = { coins = 5, inventory = { "sword" } },
		wipeGuard = "block",
		services = server.services,
	})
	local first: any = nil
	local second: any = nil
	local forced: any = nil
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		const live = loaded.profile
		Spec.equal(live:save(), true, "the baseline save")
		live.Data.inventory = nil
		world.faults:add({ op = "UpdateAsync", key = "u_1", delay = 5, times = 1 })
		world.scheduler:spawn(function()
			first = live:save()
		end, "A")
		world.scheduler:wait(1)
		world.scheduler:spawn(function()
			second = live:save()
		end, "A")
		world.scheduler:wait(0.1)
		forced = live:save(true)
		Spec.equal(forced, true, "the forced save lands")
		Spec.equal(stored(world, "u_1").Data.inventory, nil)
		world.scheduler:wait(1)
		Spec.equal(second, true, "the queued save it joined lands with it")
		Spec.equal(first, false, "the write before the force was held")
		live.Data.inventory = { "sword" }
		live:release()
	end, 60)
end)

Spec.test("Issue71: clearing an optional schema field is not a wipe", function()
	const S = KeepBlox.schema
	const schema = S.record({ coins = S.number({ default = 0 }), pet = S.optional(S.string()) })
	const world = World.new(78)
	const server = world:server({ name = "A" })
	const store = KeepBlox.store("Profiles", {
		schema = schema,
		wipeGuard = "block",
		services = server.services,
	})
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.pet = "cat"
		Spec.equal(loaded.profile:save(), true, "the baseline save")
		loaded.profile.Data.pet = nil
		loaded.profile.Data.coins = 500
		loaded.profile:release()
	end, 60)
	Spec.equal(stored(world, "u_1").Data.coins, 500)
	Spec.equal(stored(world, "u_1").Data.pet, nil)
end)

Spec.test("Issue71: onSaved does not fire for a save the wipe guard held", function()
	const world = World.new(79)
	const server = world:server({ name = "A" })
	const store = KeepBlox.store("Profiles", {
		template = { coins = 5, inventory = { "sword" } },
		wipeGuard = "block",
		services = server.services,
	})
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		const profile = loaded.profile
		Spec.equal(profile:save(), true, "the baseline save")
		local fired = 0
		profile.onSaved:connect(function()
			fired += 1
		end)
		profile.Data.inventory = nil
		Spec.equal(profile:save(), false, "the wipe is held")
		world.scheduler:wait(1)
		Spec.equal(fired, 0, "onSaved stays silent for the held save")
		profile.Data.inventory = { "sword" }
		profile:release()
	end, 60)
end)

return nil
