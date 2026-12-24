--!strict
--- Issue 71: trade argument order, idempotent trade retries and concurrent ids, and edits and
--- purchases that share a session's lane.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const function tradeSetup(seed: number?): (World.World, KeepBlox.Store, any, any)
	const world = World.new(seed or 71)
	const server = world:server({ name = "A", players = 2 })
	const store = KeepBlox.store("Profiles", { template = { coins = 1000 }, services = server.services })
	local bob: any = nil
	local amy: any = nil
	Sim.run(world.scheduler, "A", function()
		const loadedBob = store:load("u_bob")
		const loadedAmy = store:load("u_amy")
		assert(loadedBob.ok and loadedAmy.ok, "loaded both")
		bob, amy = loadedBob.profile, loadedAmy.profile
	end, 20)
	return world, store, bob, amy
end

const function give(amount: number): (any, any) -> ()
	return function(from: any, to: any)
		from.coins -= amount
		to.coins += amount
	end
end

Spec.test("Issue71: trade passes data in the caller's order, not sorted key order", function()
	const world, store, bob, amy = tradeSetup()
	Sim.run(world.scheduler, "A", function()
		Spec.equal(store:trade("u_bob", "u_amy", give(100)), { ok = true })
		Spec.equal({ bob.Data.coins, amy.Data.coins }, { 900, 1100 })
	end, 60)
end)

Spec.test("Issue71: a named trade retried with any key order sees the same set of keys", function()
	const world, store, bob, amy = tradeSetup()
	Sim.run(world.scheduler, "A", function()
		Spec.equal(store:trade("u_bob", "u_amy", give(1), { id = "deal" }), { ok = true, applied = true })
		Spec.equal(store:trade("u_bob", "u_amy", give(1), { id = "deal" }), { ok = true, applied = false })
		Spec.equal(store:trade("u_amy", "u_bob", give(1), { id = "deal" }), { ok = true, applied = false })
		Spec.equal({ bob.Data.coins, amy.Data.coins }, { 999, 1001 })
		bob:release()
		amy:release()
	end, 120)
end)

Spec.test("Issue71: the same trade id sent twice at once applies once", function()
	const world, store, bob, amy = tradeSetup()
	const results: { any } = {}
	Sim.run(world.scheduler, "A", function()
		for _ = 1, 2 do
			world.scheduler:spawn(function()
				table.insert(results, store:trade("u_amy", "u_bob", give(100), { id = "deal" }))
			end, "A")
		end
	end, world.scheduler.now + 120)
	Spec.equal(#results, 2)
	local applied, refused = 0, 0
	for _, result in results do
		Spec.equal(result.ok, true)
		if result.applied then
			applied += 1
		else
			refused += 1
		end
	end
	Spec.equal({ applied, refused }, { 1, 1 })
	Spec.equal({ amy.Data.coins, bob.Data.coins }, { 900, 1100 })
	for _, key in { "u_amy", "u_bob" } do
		const record = (world.backend:latest("Profiles/global", key) :: any).value
		Spec.truthy(record.MetaData.KeepBlox.trade ~= nil, `{key}'s done journal waits for the next write`)
	end
	Sim.run(world.scheduler, "A", function()
		const profiles = store:profiles()
		Spec.equal(profiles.u_amy:save(), true)
		Spec.equal(profiles.u_bob:save(), true)
	end, world.scheduler.now + 30)
	for _, key in { "u_amy", "u_bob" } do
		const record = (world.backend:latest("Profiles/global", key) :: any).value
		Spec.equal(record.MetaData.KeepBlox.trade, nil, `{key}'s journal cleared on the next write`)
	end
end)

Spec.test("Issue71: a purchase while an idempotent edit errors keeps its grant", function()
	const world = World.new(72)
	const server = world:server({ name = "A" })
	const store = KeepBlox.store("Profiles", {
		template = { coins = 0 },
		features = { idempotency = true },
		services = server.services,
	})
	const decide = store:receipts({
		keyFor = function(userId: number): string
			return `u_{userId}`
		end,
		products = {
			[1] = function(profile: any)
				profile.Data.coins += 500
			end,
		},
	})
	local profile: any = nil
	local edited: any = nil
	local decision: string? = nil
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_7")
		assert(loaded.ok, "loaded")
		profile = loaded.profile
		profile.Data.coins = 10
		world.faults:add({ op = "UpdateAsync", key = "u_7", delay = 5, times = 1 })
		world.scheduler:spawn(function()
			profile:save()
		end, "A")
		world.scheduler:wait(1)
		world.scheduler:spawn(function()
			edited = store:edit("u_7", function()
				error("not allowed")
			end, { id = "support" })
		end, "A")
		world.scheduler:wait(0.2)
		world.scheduler:spawn(function()
			decision = decide({ PlayerId = 7, PurchaseId = "robux", ProductId = 1 })
		end, "A")
		world.scheduler:wait(0.2)
		const started = world.scheduler.now
		while (edited == nil or decision == nil) and world.scheduler.now - started < 30 do
			world.scheduler:wait(0.2)
		end
	end, world.scheduler.now + 60)
	Spec.equal(edited.ok, false)
	Spec.equal(decision, "PurchaseGranted", "the receipt is granted")
	Spec.equal(profile.Data.coins, 510)
	Spec.equal((world.backend:latest("Profiles/global", "u_7") :: any).value.Data.coins, 510)
	Sim.run(world.scheduler, "A", function()
		profile:release()
	end, world.scheduler.now + 30)
end)

Spec.test("Issue71: a purchase while a trade fails keeps its grant", function()
	const world = World.new(73)
	const server = world:server({ name = "A", players = 2 })
	const store = KeepBlox.store("Profiles", { template = { coins = 1000 }, services = server.services })
	local one: any = nil
	local two: any = nil
	Sim.run(world.scheduler, "A", function()
		const loadedOne = store:load("u_1")
		const loadedTwo = store:load("u_2")
		assert(loadedOne.ok and loadedTwo.ok, "loaded both")
		one, two = loadedOne.profile, loadedTwo.profile
	end, 20)
	const decide = store:receipts({
		keyFor = function(userId: number): string
			return `u_{userId}`
		end,
		products = {
			[1] = function(profile: any)
				profile.Data.coins += 500
			end,
		},
	})
	world.faults:add({ op = "UpdateAsync", key = "u_2", error = "502: down", times = 1 })
	local traded: any = nil
	local decision: string? = nil
	Sim.run(world.scheduler, "A", function()
		world.scheduler:spawn(function()
			traded = store:trade("u_1", "u_2", give(100))
		end, "A")
		world.scheduler:spawn(function()
			decision = decide({ PlayerId = 1, PurchaseId = "robux", ProductId = 1 })
		end, "A")
		const started = world.scheduler.now
		while (traded == nil or decision == nil) and world.scheduler.now - started < 30 do
			world.scheduler:wait(0.2)
		end
	end, world.scheduler.now + 60)
	Spec.equal(traded.ok, false)
	Spec.equal(decision, "PurchaseGranted", "the receipt is granted")
	Spec.equal((world.backend:latest("Profiles/global", "u_1") :: any).value.Data.coins, 1500)
	Spec.equal((world.backend:latest("Profiles/global", "u_2") :: any).value.Data.coins, 1000)
	Spec.equal({ one.Data.coins, two.Data.coins }, { 1500, 1000 })
	Sim.run(world.scheduler, "A", function()
		one:release()
		two:release()
	end, world.scheduler.now + 30)
end)

Spec.test("Issue71: an edit without an id that fails to save is rolled back, and a retry applies once", function()
	const world = World.new(74)
	const server = world:server({ name = "A" })
	const store = KeepBlox.store("Profiles", { template = { coins = 0 }, services = server.services })
	const add = function(data: any)
		data.coins += 500
	end
	local failed: any = nil
	local retried: any = nil
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		const profile = loaded.profile
		world.faults:add({ op = "UpdateAsync", key = "u_1", error = "502: down", times = 1 })
		failed = store:edit("u_1", add)
		world.faults:clear()
		retried = store:edit("u_1", add)
		profile:release()
	end, 120)
	Spec.equal(failed, { ok = false, reason = "failed", message = "the save was not stored" })
	Spec.equal(retried, { ok = true, data = { coins = 500 } })
	Spec.equal((world.backend:latest("Profiles/global", "u_1") :: any).value.Data.coins, 500)
end)

return nil
