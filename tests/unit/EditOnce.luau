--!strict
--- `store:edit` with `id`: the same logical edit applies once, on a live profile and on a quiet one.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const TEMPLATE = { coins = 0 }

const function setup(idempotency: boolean?): (World.World, KeepBlox.Store)
	const world = World.new(1)
	const server = world:server({ name = "A", players = 1 })
	const features: { idempotency: boolean? }? = if idempotency == false then nil else { idempotency = true }
	return world, KeepBlox.store("Profiles", { template = TEMPLATE, features = features, services = server.services })
end

const function stored(world: World.World, key: string): any
	const latest = world.backend:latest("Profiles/global", key)
	return if latest then latest.value else nil
end

const function grant(): (data: any) -> ()
	return function(data: any)
		data.coins += 1
	end
end

Spec.test("EditOnce: the same id applies once on a live profile, and the record holds it", function()
	const world, store = setup()
	local first, second
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		first = store:edit("u_1", grant(), { id = "grant:1" })
		second = store:edit("u_1", grant(), { id = "grant:1" })
	end, 60)
	Spec.equal(first, { ok = true, applied = true, data = { coins = 1 } })
	Spec.equal(second, { ok = true, applied = false, data = { coins = 1 } })
	Spec.equal(stored(world, "u_1").Data.coins, 1)
	Spec.equal(stored(world, "u_1").MetaData.KeepBlox.once[1][1], "grant:1")
end)

Spec.test("EditOnce: the same id applies once on a quiet key", function()
	const world, store = setup()
	local first, second
	Sim.run(world.scheduler, "A", function()
		first = store:edit("u_9", grant(), { id = "grant:9" })
		second = store:edit("u_9", grant(), { id = "grant:9" })
	end, 120)
	Spec.equal(first, { ok = true, applied = true, data = { coins = 1 } })
	Spec.equal(second, { ok = true, applied = false, data = { coins = 1 } })
	Spec.equal(stored(world, "u_9").Data.coins, 1)
end)

Spec.test("EditOnce: a no-op edit still stores its id, so a retry applies nothing", function()
	const world, store = setup()
	local first, second
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		first = store:edit("u_1", function() end, { id = "noop" })
		second = store:edit("u_1", function() end, { id = "noop" })
	end, 60)
	Spec.equal(first, { ok = true, applied = true, data = { coins = 0 } })
	Spec.equal(second, { ok = true, applied = false, data = { coins = 0 } })
	Spec.equal(stored(world, "u_1").MetaData.KeepBlox.once[1][1], "noop")
end)

Spec.test("EditOnce: concurrent calls with one id apply exactly once", function()
	const world, store = setup()
	const results = {}
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		world.scheduler:spawn(function()
			table.insert(results, store:edit("u_1", grant(), { id = "race" }))
		end)
		world.scheduler:spawn(function()
			table.insert(results, store:edit("u_1", grant(), { id = "race" }))
		end)
		world.scheduler:wait(10)
	end, 120)
	local applied = 0
	for _, result in results do
		if result.ok and result.applied then
			applied += 1
		end
	end
	Spec.equal(applied, 1, "exactly one call applied")
	Spec.equal(stored(world, "u_1").Data.coins, 1)
end)

Spec.test("EditOnce: a failed save puts the data back, and a retry applies once", function()
	const world, store = setup()
	local failed, retried, coinsAfterFail
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		world.faults:add({ op = "UpdateAsync", key = "u_1", error = "503: down" })
		failed = store:edit("u_1", grant(), { id = "retry" })
		coinsAfterFail = loaded.profile.Data.coins
		world.faults:clear()
		retried = store:edit("u_1", grant(), { id = "retry" })
	end, 120)
	Spec.equal(failed, { ok = false, reason = "failed", message = "the save was not stored" })
	Spec.equal(coinsAfterFail, 0)
	Spec.equal(retried, { ok = true, applied = true, data = { coins = 1 } })
end)

Spec.test("EditOnce: an id without features.idempotency is refused", function()
	const world, store = setup(false)
	Sim.run(world.scheduler, "A", function()
		Spec.throws(function()
			store:edit("u_1", grant(), { id = "grant:1" })
		end, "features.idempotency")
	end, 60)
end)

return nil
