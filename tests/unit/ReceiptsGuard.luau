--!strict
--- Receipts guard: a grant whose data would be repaired or refused is rolled back, and an id that
--- left the remembered history is outside the once guarantee (see Receipts).
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const PRODUCTS = {
	[1] = function(profile: any)
		profile.Data.coins += 100
	end,
}

const function receipt(id: string): any
	return { PlayerId = 7, PurchaseId = id, ProductId = 1 }
end

const function setup(): (World.World, World.Server, KeepBlox.Store, (any) -> string)
	const world = World.new(90)
	const server = world:server({ name = "A" })
	const store = KeepBlox.store("Profiles", { template = { coins = 0 }, services = server.services })
	const decide = store:receipts({
		keyFor = function(userId: number): string
			return `u_{userId}`
		end,
		products = PRODUCTS,
	})
	return world, server, store, decide
end

const function stored(world: World.World): any
	return (world.backend:latest("Profiles/global", "u_7") :: any).value
end

Spec.test("Receipts: history must be a positive integer", function()
	const _, _, store = setup()
	const keyFor = function(userId: number): string
		return `u_{userId}`
	end
	for _, bad in { 0, -1, 1.5, 0 / 0, "10" } do
		Spec.throws(function()
			store:receipts({ keyFor = keyFor, products = PRODUCTS, history = bad :: any })
		end, "KeepBlox: receipts history must be a positive integer")
	end
end)

Spec.test("Receipts: an id evicted by the history window is outside the once guarantee", function()
	const world, server = setup()
	const store = KeepBlox.store("Short", { template = { coins = 0 }, services = server.services })
	const decide = store:receipts({
		keyFor = function(userId: number): string
			return `u_{userId}`
		end,
		products = PRODUCTS,
		history = 2,
	})
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_7")
		assert(result.ok, "loaded")
		for _, id in { "r1", "r2", "r3" } do
			Spec.equal(decide(receipt(id)), "PurchaseGranted")
		end
		Spec.equal(result.profile.Data.coins, 300)
		Spec.equal(decide(receipt("r1")), "PurchaseGranted", "evicted id is granted again")
		Spec.equal(result.profile.Data.coins, 400)
		const record = (world.backend:latest("Short/global", "u_7") :: any).value
		Spec.equal(record.Data.coins, 400)
		Spec.equal(record.MetaData.KeepBlox.receipts, { "r3", "r1" })
		result.profile:release()
	end, 60)
end)

Spec.test("Receipts: a grant that writes NaN is rolled back and not reported granted", function()
	const world = World.new(91)
	const server = world:server({ name = "A" })
	const store = KeepBlox.store("Bad", { template = { coins = 50 }, services = server.services })
	const errors: { string } = {}
	store.onError:connect(function(_: string, message: string, kind: KeepBlox.ErrorKind)
		table.insert(errors, `{message} [{kind}]`)
	end)
	local broken = true
	const decide = store:receipts({
		keyFor = function(userId: number): string
			return `u_{userId}`
		end,
		products = {
			[1] = function(profile: any)
				if broken then
					profile.Data.coins = 0 / 0
				else
					profile.Data.coins += 100
				end
			end,
		},
	})
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_7")
		assert(result.ok, "loaded")
		const profile = result.profile
		Spec.equal(decide(receipt("r1")), "NotProcessedYet")
		Spec.equal(profile.Data.coins, 50, "the grant is rolled back")
		local record = (world.backend:latest("Bad/global", "u_7") :: any).value
		Spec.equal(record.Data.coins, 50, "the bad value was not stored")
		Spec.equal(record.MetaData.KeepBlox.receipts, nil, "the id was not stored")
		broken = false
		Spec.equal(decide(receipt("r1")), "PurchaseGranted", "a fixed grant is applied on retry")
		Spec.equal(profile.Data.coins, 150)
		record = (world.backend:latest("Bad/global", "u_7") :: any).value
		Spec.equal(record.Data.coins, 150)
		Spec.equal(record.MetaData.KeepBlox.receipts, { "r1" })
		profile:release()
	end, 120)
	Spec.equal(errors, {
		"not saved: Data.coins: NaN cannot be stored [refused]",
		"the grant for product 1 was rolled back: Data.coins: NaN cannot be stored; left out [receipt]",
	})
end)

Spec.test("Receipts: a grant whose string would be repaired is rolled back", function()
	const world = World.new(92)
	const server = world:server({ name = "A" })
	const store = KeepBlox.store("Bad", { template = { items = {} }, services = server.services })
	const errors: { string } = {}
	store.onError:connect(function(_: string, message: string, kind: KeepBlox.ErrorKind)
		table.insert(errors, `{message} [{kind}]`)
	end)
	const decide = store:receipts({
		keyFor = function(userId: number): string
			return `u_{userId}`
		end,
		products = {
			[1] = function(profile: any)
				table.insert(profile.Data.items, { name = "bad\xFF" })
			end,
		},
	})
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_7")
		assert(result.ok, "loaded")
		const profile = result.profile
		Spec.equal(decide(receipt("r1")), "NotProcessedYet")
		Spec.equal(profile.Data.items, {}, "the grant is rolled back")
		const record = (world.backend:latest("Bad/global", "u_7") :: any).value
		Spec.equal(record.Data.items, {})
		Spec.equal(record.MetaData.KeepBlox.receipts, nil)
		profile:release()
	end, 60)
	Spec.truthy(
		string.find(errors[#errors], "was rolled back: Data.items[1].name:", 1, true) ~= nil,
		"the repair that touched the grant is reported"
	)
end)

Spec.test("Receipts: a grant that breaks the schema is rolled back", function()
	const S = KeepBlox.schema
	const schema = S.record({ coins = S.number({ default = 0 }) })
	const world = World.new(93)
	const server = world:server({ name = "A" })
	const store = KeepBlox.store("Schema", { schema = schema, services = server.services })
	const errors: { string } = {}
	store.onError:connect(function(_: string, message: string, kind: KeepBlox.ErrorKind)
		table.insert(errors, `{message} [{kind}]`)
	end)
	local broken = true
	const decide = store:receipts({
		keyFor = function(userId: number): string
			return `u_{userId}`
		end,
		products = {
			[1] = function(profile: any)
				if broken then
					profile.Data.coins = nil
				else
					profile.Data.coins += 100
				end
			end,
		},
	})
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_7")
		assert(result.ok, "loaded")
		const profile = result.profile
		Spec.equal(decide(receipt("r1")), "NotProcessedYet")
		Spec.equal(profile.Data.coins, 0, "the grant is rolled back")
		local record = (world.backend:latest("Schema/global", "u_7") :: any).value
		Spec.equal(record.Data.coins, 0)
		Spec.equal(record.MetaData.KeepBlox.receipts, nil)
		broken = false
		Spec.equal(decide(receipt("r1")), "PurchaseGranted")
		Spec.equal(profile.Data.coins, 100)
		record = (world.backend:latest("Schema/global", "u_7") :: any).value
		Spec.equal(record.Data.coins, 100)
		Spec.equal(record.MetaData.KeepBlox.receipts, { "r1" })
		profile:release()
	end, 120)
	Spec.equal(errors, {
		"not saved: Data.coins: missing [refused]",
		"the grant for product 1 was rolled back: Data.coins: missing [receipt]",
	})
end)

Spec.test("Receipts: a pending grant is not confirmed when the data would be repaired", function()
	const world, _, store, decide = setup()
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_7")
		assert(result.ok, "loaded")
		const profile = result.profile
		world.faults:add({ op = "UpdateAsync", error = "502: down" })
		Spec.equal(decide(receipt("r1")), "NotProcessedYet")
		Spec.equal(profile.Data.coins, 100, "the grant waits in memory")
		world.faults:clear()
		profile.Data.bad = 0 / 0
		Spec.equal(decide(receipt("r1")), "NotProcessedYet", "the repair is refused")
		Spec.equal(profile.Data.coins, 100, "the pending grant is still in memory")
		Spec.equal(stored(world).Data.coins, 0, "nothing was stored")
		Spec.equal(stored(world).MetaData.KeepBlox.receipts, nil)
		profile.Data.bad = nil
		Spec.equal(decide(receipt("r1")), "PurchaseGranted")
		Spec.equal(profile.Data.coins, 100, "granted once, not twice")
		Spec.equal(stored(world).Data.coins, 100)
		Spec.equal(stored(world).MetaData.KeepBlox.receipts, { "r1" })
		profile:release()
	end, 120)
end)

return nil
