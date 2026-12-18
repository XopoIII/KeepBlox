--!strict
--- Issue 74: a grant that yields (profile:save(), profile:release(), task.wait, an edit or a trade)
--- is stopped at its first yield, rolled back with a clear error and answered NotProcessedYet, while
--- the profile goes on saving and releasing.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

type Products = { [number]: (profile: any) -> () }

const function setup(products: Products, seed: number): (World.World, KeepBlox.Store, (any) -> string, { string })
	const world = World.new(seed)
	const server = world:server({ name = "A", players = 2 })
	const store = KeepBlox.store("Profiles", {
		template = { coins = 5 },
		features = { idempotency = true },
		services = server.services,
	})
	const errors: { string } = {}
	store.onError:connect(function(_: string, message: string, kind: KeepBlox.ErrorKind)
		table.insert(errors, `{message} [{kind}]`)
	end)
	const decide = store:receipts({
		keyFor = function(userId: number): string
			return `u_{userId}`
		end,
		products = products :: any,
	})
	return world, store, decide, errors
end

const function purchase(id: string, product: number?): any
	return { PlayerId = 7, PurchaseId = id, ProductId = product or 1 }
end

Spec.test("Issue74: profile:save() inside a grant fails clearly, and the profile goes on", function()
	const products: Products = {
		[1] = function(profile: any)
			profile.Data.coins += 500
			profile:save()
		end,
	}
	const world, store, decide, errors = setup(products, 741)
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_7")
		assert(loaded.ok, "loaded")
		const profile = loaded.profile
		const writes = #world.backend:versions("Profiles/global", "u_7")
		const start = world.scheduler.now
		Spec.equal(decide(purchase("r1")), "NotProcessedYet", "not granted")
		Spec.equal(world.scheduler.now, start, "answered at once, not hung")
		Spec.equal(profile.Data.coins, 5, "the partial grant is rolled back")
		Spec.equal(#world.backend:versions("Profiles/global", "u_7"), writes, "no write was queued")
		Spec.equal(profile:isActive(), true)
		products[1] = function(inside: any)
			inside.Data.coins += 500
		end
		Spec.equal(decide(purchase("r1")), "PurchaseGranted", "the retry grants once")
		Spec.equal(profile.Data.coins, 505)
		Spec.equal(profile:save(), true, "a later save works")
		Spec.equal((world.backend:latest("Profiles/global", "u_7") :: any).value.Data.coins, 505)
		profile:release()
		Spec.equal(profile:isActive(), false)
	end, 120)
	Spec.equal(errors, {
		"the grant for product 1 failed: a purchase grant must not yield (it called profile:save()) [receipt]",
	})
end)

Spec.test("Issue74: a grant that waits is stopped at its yield, and a change made meanwhile is kept", function()
	const world = World.new(742)
	const server = world:server({ name = "A", players = 1 })
	const store = KeepBlox.store("Profiles", { template = { coins = 5 }, services = server.services })
	const errors: { string } = {}
	store.onError:connect(function(_: string, message: string, kind: KeepBlox.ErrorKind)
		table.insert(errors, `{message} [{kind}]`)
	end)
	local resumed = false
	const decide = store:receipts({
		keyFor = function(userId: number): string
			return `u_{userId}`
		end,
		products = {
			[1] = function(profile: any)
				profile.Data.coins += 100
				world.scheduler:wait(2)
				resumed = true
				error("failed", 0)
			end,
		},
	})
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_7")
		assert(loaded.ok, "loaded")
		const profile = loaded.profile
		world.scheduler:spawn(function()
			world.scheduler:wait(1)
			profile.Data.coins += 10
		end, "A")
		const start = world.scheduler.now
		Spec.equal(decide(purchase("r1")), "NotProcessedYet")
		Spec.equal(world.scheduler.now, start, "answered before the grant's wait would end")
		Spec.equal(profile.Data.coins, 5, "the grant's change is rolled back")
		world.scheduler:wait(3)
		Spec.equal(resumed, false, "the yielded grant never ran again")
		Spec.equal(profile.Data.coins, 15, "the ten coins earned meanwhile are kept")
		Spec.equal(profile:save(), true)
		Spec.equal((world.backend:latest("Profiles/global", "u_7") :: any).value.Data.coins, 15)
		profile:release()
	end, 120)
	Spec.equal(errors, { "the grant for product 1 failed: a purchase grant must not yield [receipt]" })
end)

Spec.test("Issue74: profile:release() inside a grant leaves the session alive", function()
	const products: Products = {
		[1] = function(profile: any)
			profile.Data.coins += 500
			profile:release()
		end,
	}
	const world, store, decide, errors = setup(products, 743)
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_7")
		assert(loaded.ok, "loaded")
		const profile = loaded.profile
		Spec.equal(decide(purchase("r1")), "NotProcessedYet")
		Spec.equal(profile:isActive(), true, "the session did not end")
		Spec.equal(table.isfrozen(profile.Data), false, "the data is not frozen")
		Spec.equal(profile.Data.coins, 5, "the partial grant is rolled back")
		profile.Data.coins = 12
		Spec.equal(profile:save(), true, "the session still saves")
		profile:release()
		Spec.equal(profile:isActive(), false)
		Spec.equal((world.backend:latest("Profiles/global", "u_7") :: any).value.Data.coins, 12)
	end, 120)
	Spec.equal(errors, {
		"the grant for product 1 failed: a purchase grant must not yield (it called profile:release()) [receipt]",
	})
end)

Spec.test("Issue74: a grant cannot start an edit, a trade or another receipt", function()
	local decide: any = nil
	local storeRef: any = nil
	const products: Products = {
		[1] = function(profile: any)
			profile.Data.coins += 1
			storeRef:edit("u_7", function(data: any)
				data.coins += 100
			end, { id = "support" })
		end,
		[2] = function(profile: any)
			profile.Data.coins += 1
			storeRef:trade("u_7", "u_8", function(a: any, b: any)
				a.coins -= 1
				b.coins += 1
			end)
		end,
		[3] = function(profile: any)
			profile.Data.coins += 1
			decide(purchase("nested", 4))
		end,
		[4] = function(profile: any)
			profile.Data.coins += 1000
		end,
	}
	const world, store, receipts, errors = setup(products, 744)
	storeRef = store
	decide = receipts
	Sim.run(world.scheduler, "A", function()
		const seven = store:load("u_7")
		const eight = store:load("u_8")
		assert(seven.ok and eight.ok, "loaded")
		Spec.equal(decide(purchase("r1", 1)), "NotProcessedYet")
		Spec.equal(decide(purchase("r2", 2)), "NotProcessedYet")
		Spec.equal(decide(purchase("r3", 3)), "NotProcessedYet")
		world.scheduler:wait(5)
		Spec.equal({ seven.profile.Data.coins, eight.profile.Data.coins }, { 5, 5 }, "nothing ran later")
		Spec.equal(seven.profile:save(), true)
		seven.profile:release()
		eight.profile:release()
	end, 120)
	Spec.equal(errors, {
		"the grant for product 1 failed: a purchase grant must not yield (it called store:edit()) [receipt]",
		"the grant for product 2 failed: a purchase grant must not yield (it called store:trade() or store:tx()) [receipt]",
		"the grant for product 3 failed: a purchase grant must not yield (it called another receipt handler) [receipt]",
	})
end)

return nil
