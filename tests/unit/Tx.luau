--!strict
--- `store:tx`: one change to several profiles, landing in all or in none.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const TEMPLATE = { coins = 0 }

const function setup(seed: number?): (World.World, KeepBlox.Store, any, any, any)
	const world = World.new(seed or 31)
	const server = world:server({ name = "A", players = 3 })
	const store = KeepBlox.store("Profiles", { template = TEMPLATE, services = server.services })
	local a: any = nil
	local b: any = nil
	local c: any = nil
	Sim.run(world.scheduler, "A", function()
		const loadedA = store:load("u_a")
		const loadedB = store:load("u_b")
		const loadedC = store:load("u_c")
		assert(loadedA.ok, "loaded a")
		assert(loadedB.ok, "loaded b")
		assert(loadedC.ok, "loaded c")
		a, b, c = loadedA.profile, loadedB.profile, loadedC.profile
		a.Data.coins = 300
		loadedA.profile:save()
	end, 10)
	return world, store, a, b, c
end

const function stored(world: World.World, key: string): any
	return (world.backend:latest("Profiles/global", key) :: any).value
end

-- Loads all three keys on a fresh server B; returns their coins.
const function reload(world: World.World): (number, number, number)
	const other = KeepBlox.store(
		"Profiles",
		{ template = TEMPLATE, services = world:server({ name = "B", players = 3 }).services }
	)
	local a, b, c = -1, -1, -1
	Sim.run(world.scheduler, "B", function()
		const loadedA = other:load("u_a")
		const loadedB = other:load("u_b")
		const loadedC = other:load("u_c")
		assert(loadedA.ok, "reloaded a")
		assert(loadedB.ok, "reloaded b")
		assert(loadedC.ok, "reloaded c")
		a, b, c = loadedA.profile.Data.coins, loadedB.profile.Data.coins, loadedC.profile.Data.coins
		loadedA.profile:release()
		loadedB.profile:release()
		loadedC.profile:release()
	end, world.scheduler.now + 200)
	return a, b, c
end

Spec.test("Tx: three profiles change together, journals clear, and a reload keeps all three", function()
	const world, store, a, b, c = setup()
	Sim.run(world.scheduler, "A", function()
		local called = 0
		Spec.equal(
			store:tx({ "u_a", "u_b", "u_c" }, function(x: any, y: any, z: any)
				called += 1
				x.coins -= 100
				y.coins += 60
				z.coins += 40
			end),
			{ ok = true }
		)
		Spec.equal(called, 1)
		Spec.equal({ a.Data.coins, b.Data.coins, c.Data.coins }, { 200, 60, 40 })
		a:release()
		b:release()
		c:release()
	end, world.scheduler.now + 60)
	Spec.equal(
		{ stored(world, "u_a").Data.coins, stored(world, "u_b").Data.coins, stored(world, "u_c").Data.coins },
		{ 200, 60, 40 }
	)
	Spec.equal(stored(world, "u_a").MetaData.KeepBlox.trade, nil)
	Spec.equal(stored(world, "u_b").MetaData.KeepBlox.trade, nil)
	Spec.equal(stored(world, "u_c").MetaData.KeepBlox.trade, nil)
	const reloadedA, reloadedB, reloadedC = reload(world)
	Spec.equal({ reloadedA, reloadedB, reloadedC }, { 200, 60, 40 })
end)

Spec.test("Tx: a named transaction whose profile write fails is aborted, not committed", function()
	const world, store, a, b, c = setup(32)
	world.faults:add({ op = "UpdateAsync", key = "u_b", server = "A", error = "502: down", times = 1 })
	Sim.run(world.scheduler, "A", function()
		const change = function(x: any, y: any, z: any)
			x.coins -= 100
			y.coins += 60
			z.coins += 40
		end
		const result = store:tx({ "u_a", "u_b", "u_c" }, change, { id = "tx:failed-leg" })
		Spec.equal(result.ok, false)
		Spec.equal({ a.Data.coins, b.Data.coins, c.Data.coins }, { 300, 0, 0 })
		const record = (world.backend:latest("Profiles__trades/global", "tx:failed-leg") :: any).value
		Spec.equal(record.state, "aborted")
		const retry = store:tx({ "u_a", "u_b", "u_c" }, change, { id = "tx:failed-leg" })
		Spec.equal(retry, { ok = false, reason = "failed", message = "the transaction was aborted" })
		Spec.equal({ a.Data.coins, b.Data.coins, c.Data.coins }, { 300, 0, 0 })
	end, world.scheduler.now + 120)
end)

Spec.test("Tx: a named transaction applies once", function()
	const world, store, a, b, c = setup()
	Sim.run(world.scheduler, "A", function()
		const change = function(x: any, y: any, z: any)
			x.coins -= 100
			y.coins += 60
			z.coins += 40
		end
		Spec.equal(store:tx({ "u_a", "u_b", "u_c" }, change, { id = "tx:1" }), { ok = true, applied = true })
		Spec.equal(store:tx({ "u_a", "u_b", "u_c" }, change, { id = "tx:1" }), { ok = true, applied = false })
		Spec.equal({ a.Data.coins, b.Data.coins, c.Data.coins }, { 200, 60, 40 })
	end, world.scheduler.now + 120)
end)

Spec.test("Tx: a change that throws puts all three back", function()
	const world, store, a, b, c = setup()
	Sim.run(world.scheduler, "A", function()
		const result = store:tx({ "u_a", "u_b", "u_c" }, function(x: any, y: any)
			x.coins -= 100
			y.coins += 100
			error("not enough", 0)
		end)
		Spec.equal(result, { ok = false, reason = "error", message = "not enough" })
		Spec.equal({ a.Data.coins, b.Data.coins, c.Data.coins }, { 300, 0, 0 })
	end, world.scheduler.now + 60)
end)

Spec.test("Tx: a value that cannot be stored refuses the whole change", function()
	const world, store, a, b, c = setup()
	Sim.run(world.scheduler, "A", function()
		const result = store:tx({ "u_a", "u_b", "u_c" }, function(x: any, _: any, z: any)
			x.coins -= 100
			z.coins = 0 / 0
		end)
		Spec.equal(result, { ok = false, reason = "refused", message = "data3.coins: NaN cannot be stored" })
		Spec.equal({ a.Data.coins, b.Data.coins, c.Data.coins }, { 300, 0, 0 })
	end, world.scheduler.now + 60)
end)

Spec.test("Tx: a key that is not open here refuses at once", function()
	const world, store = setup()
	Sim.run(world.scheduler, "A", function()
		Spec.equal(store:tx({ "u_a", "u_other", "u_c" }, function() end), { ok = false, reason = "notHere" })
	end, world.scheduler.now + 30)
end)

Spec.test("Tx: two of the same key are refused", function()
	const world, store = setup()
	Sim.run(world.scheduler, "A", function()
		Spec.throws(function()
			store:tx({ "u_a", "u_a" }, function() end)
		end, "different keys")
	end, world.scheduler.now + 30)
end)

return nil
