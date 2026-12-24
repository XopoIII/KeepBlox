--!strict
--- Lessons from the other libraries, kept as specs: an offline edit is a compare-and-set, a restore
--- cannot take a key a player just claimed, simultaneous receipts grant once, a partial grant is
--- rolled back, a stale local DataStore cache cannot hide a newer profile (Lyra#23), invalid UTF-8
--- is refused on every write path without holding a release, and a full message queue refuses.
const KeepBlox = require("@keepblox")
const Messages = require("@keepblox/Messages")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const TEMPLATE = { coins = 0, note = "ok" }

const function stored(world: World.World, key: string, storeName: string?): any
	return (world.backend:latest(`{storeName or "Profiles"}/global`, key) :: any).value
end

const function raw(server: World.Server, storeName: string?): any
	return server.services.dataStores:GetDataStore(storeName or "Profiles")
end

Spec.test("Lessons: two offline edits at once never lose an edit both reported stored", function()
	for seed = 1, 8 do
		const world = World.new(100 + seed)
		world.faults.latency = { min = 0.1, max = 0.1 }
		const a = KeepBlox.store("Profiles", { template = TEMPLATE, services = world:server({ name = "A" }).services })
		const b = KeepBlox.store("Profiles", { template = TEMPLATE, services = world:server({ name = "B" }).services })
		local resultA: any = nil
		local resultB: any = nil
		const add = function(data: any)
			data.coins += 1
		end
		world.scheduler:spawn(function()
			resultA = a:edit("u_1", add)
		end, "A")
		world.scheduler:spawn(function()
			resultB = b:edit("u_1", add)
		end, "B")
		world.scheduler:run(world.scheduler.now + 120)
		const applied = (if resultA and resultA.ok then 1 else 0) + (if resultB and resultB.ok then 1 else 0)
		Spec.equal(stored(world, "u_1").Data.coins, applied, `seed {seed}: every answered edit is stored`)
		Spec.equal(applied >= 1, true, `seed {seed}: at least one edit lands`)
		for _, result in { resultA, resultB } do
			if result and not result.ok then
				Spec.equal(result.reason, "inUse", `seed {seed}: the overlapping edit is told the key is in use`)
			end
		end
		Spec.equal(stored(world, "u_1").MetaData.ActiveSession, nil, `seed {seed}: the key is let go`)
	end
end)

Spec.test("Lessons: a restore leaves a key a player claimed while the version was read", function()
	const world = World.new(111)
	const serverA = world:server({ name = "A", players = 1 })
	const serverB = world:server({ name = "B", players = 1 })
	const a = KeepBlox.store("Profiles", { template = { coins = 0 }, services = serverA.services })
	const b = KeepBlox.store("Profiles", { template = { coins = 0 }, services = serverB.services })
	Sim.run(world.scheduler, "A", function()
		for coins = 1, 2 do
			const loaded = a:load("u_1")
			assert(loaded.ok, "loaded")
			loaded.profile.Data.coins = coins
			loaded.profile:release()
			world.scheduler:wait(3600)
		end
	end, world.scheduler.now + 2 * 3600 + 60)
	local version = ""
	Sim.run(world.scheduler, "A", function()
		version = a:versions("u_1")[1].version
	end, world.scheduler.now + 10)
	local restored: any = nil
	world.faults:add({ op = "UpdateAsync", key = "u_1", server = "A", delay = 5, times = 1 })
	world.scheduler:spawn(function()
		restored = a:restore("u_1", version)
	end, "A")
	Sim.run(world.scheduler, "B", function()
		world.scheduler:wait(1)
		const loaded = b:load("u_1")
		assert(loaded.ok, "B claimed the key")
		loaded.profile.Data.coins = 7
		world.scheduler:wait(8)
		loaded.profile:release()
	end, world.scheduler.now + 30)
	world.scheduler:run(world.scheduler.now + 5)
	Spec.equal(restored, { ok = false, reason = "inUse" })
	Spec.equal(stored(world, "u_1").Data.coins, 7, "the player's play is not replaced by the old version")
	Spec.equal(stored(world, "u_1").MetaData.ActiveSession, nil)
end)

Spec.test("Lessons: two receipts for one purchase arriving at once grant once", function()
	const world = World.new(112)
	const server = world:server({ name = "A", players = 1 })
	const store = KeepBlox.store("Profiles", { template = { coins = 0 }, services = server.services })
	local grantCalls = 0
	const decide = store:receipts({
		keyFor = function(userId: number): string
			return `u_{userId}`
		end,
		products = {
			[1] = function(profile: any)
				grantCalls += 1
				profile.Data.coins += 100
			end,
		},
	})
	const answers: { string } = {}
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_7")
		assert(loaded.ok, "loaded")
		world.faults:add({ op = "UpdateAsync", key = "u_7", server = "A", delay = 2, times = 1 })
		for _ = 1, 2 do
			world.scheduler:spawn(function()
				table.insert(answers, decide({ PlayerId = 7, PurchaseId = "r1", ProductId = 1 }))
			end, "A")
		end
		world.scheduler:wait(10)
		loaded.profile:release()
	end, 30)
	Spec.equal(answers, { "PurchaseGranted", "PurchaseGranted" })
	Spec.equal(grantCalls, 1, "the grant ran once")
	Spec.equal(stored(world, "u_7").Data.coins, 100)
	Spec.equal(stored(world, "u_7").MetaData.KeepBlox.receipts, { "r1" })
end)

Spec.test("Lessons: a grant that throws after changing data is rolled back, and its retry grants once", function()
	const world = World.new(113)
	const store =
		KeepBlox.store("Profiles", { template = { coins = 0 }, services = world:server({ name = "A" }).services })
	const products: { [number]: (any) -> () } = {
		[1] = function(profile: any)
			profile.Data.coins += 500
			error("the grant broke", 0)
		end,
	}
	const decide = store:receipts({
		keyFor = function(userId: number): string
			return `u_{userId}`
		end,
		products = products :: any,
	})
	local first, second: any = nil, nil
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_7")
		assert(loaded.ok, "loaded")
		first = decide({ PlayerId = 7, PurchaseId = "r1", ProductId = 1 })
		Spec.equal(loaded.profile.Data.coins, 0, "the partial grant is rolled back")
		products[1] = function(profile: any)
			profile.Data.coins += 500
		end
		second = decide({ PlayerId = 7, PurchaseId = "r1", ProductId = 1 })
		loaded.profile:release()
	end, 60)
	Spec.equal(first, "NotProcessedYet")
	Spec.equal(second, "PurchaseGranted")
	Spec.equal(stored(world, "u_7").Data.coins, 500)
end)

Spec.test("Lessons: a load does not trust a stale local DataStore cache (Lyra#23)", function()
	const world = World.new(114)
	world.faults.latency = { min = 0.02, max = 0.02 }
	const serverA = world:server({ name = "A", players = 1 })
	const serverB = world:server({ name = "B", players = 1 })
	const a = KeepBlox.store("Profiles", { template = { coins = 0 }, services = serverA.services })
	const b = KeepBlox.store("Profiles", { template = { coins = 0 }, services = serverB.services })
	Sim.run(world.scheduler, "A", function()
		const loaded = a:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.coins = 5
		loaded.profile:release()
	end, 10)
	-- B reads the key into its 4 s local cache before A stores newer data.
	local cached: any = nil
	Sim.run(world.scheduler, "B", function()
		cached = raw(serverB):GetAsync("u_1")
	end, world.scheduler.now + 10)
	Spec.equal(cached.Data.coins, 5, "B cached the old data")
	Sim.run(world.scheduler, "A", function()
		const loaded = a:load("u_1")
		assert(loaded.ok, "loaded again")
		loaded.profile.Data.coins = 9
		loaded.profile:release()
	end, world.scheduler.now + 10)
	local loadedB: any = nil
	Sim.run(world.scheduler, "B", function()
		loadedB = b:load("u_1")
		if loadedB.ok then
			(loadedB.profile :: any):release()
		end
	end, world.scheduler.now + 10)
	assert(loadedB and loadedB.ok, `B loaded ({(loadedB and loadedB.reason)})`)
	Spec.equal(loadedB.profile.Data.coins, 9, "the load read through to the stored data")
end)

Spec.test(
	"Lessons: invalid UTF-8 is refused on save, edit, shared update and trade, and never holds release",
	function()
		const world = World.new(115)
		const server = world:server({ name = "A", players = 2 })
		const store = KeepBlox.store("Profiles", { template = TEMPLATE, services = server.services })
		const shared = KeepBlox.shared("Guilds", { template = { note = "ok" }, services = server.services })
		const BAD = "\xFF"
		local saved: any = nil
		local edited: any = nil
		local sharedResult: any = nil
		local traded: any = nil
		Sim.run(world.scheduler, "A", function()
			const one = store:load("u_1")
			const two = store:load("u_2")
			assert(one.ok and two.ok, "loaded")
			one.profile.Data.note = BAD
			saved = one.profile:save()
			Spec.equal(saved, true, "a save repairs the bad string instead of losing the play")
			Spec.equal(stored(world, "u_1").Data.note, utf8.char(0xFFFD), "the repaired value is stored, not garbage")
			one.profile.Data.note = "ok"
			Spec.equal(one.profile:save(), true, "the profile keeps saving")
			edited = store:edit("u_1", function(data: any)
				data.note = BAD
			end)
			sharedResult = shared:update("g_1", function(data: any)
				data.note = BAD
			end)
			traded = store:trade("u_1", "u_2", function(dataA: any)
				dataA.note = BAD
			end)
			Spec.equal(one.profile.Data.note, "ok", "the profile is unchanged")
			one.profile:release()
			two.profile:release()
		end, 120)
		Spec.equal(saved, true)
		Spec.equal(edited.ok, false)
		Spec.equal(edited.reason, "refused")
		Spec.equal(sharedResult.ok, false)
		Spec.equal(sharedResult.reason, "refused")
		Spec.equal(traded.ok, false)
		Spec.equal(traded.reason, "refused")
		Spec.equal(stored(world, "u_1").Data.note, "ok")
		Spec.equal(stored(world, "u_1").MetaData.ActiveSession, nil, "release is not blocked")
		Spec.equal(stored(world, "u_2").MetaData.ActiveSession, nil, "release is not blocked")
	end
)

Spec.test("Lessons: a full message queue refuses a new message and reports why", function()
	const world = World.new(116)
	const server = world:server({ name = "A", players = 1 })
	const store = KeepBlox.store("Profiles", { template = { gifts = 0 }, services = server.services })
	const errors: { string } = {}
	store.onError:connect(function(key: string, message: string, kind: KeepBlox.ErrorKind)
		table.insert(errors, `{key}: {message} [{kind}]`)
	end)
	local refused: any = nil
	Sim.run(world.scheduler, "A", function()
		Spec.equal(store:message("u_1", { n = 0 }), { ok = true })
		const record = stored(world, "u_1")
		const queue = {}
		for index = 1, Messages.LIMIT do
			queue[index] = { index, { n = index } }
		end
		record.GlobalUpdates = { Messages.LIMIT, queue }
		world.backend:write("Profiles/global", "u_1", record, {}, {}, world.scheduler.now * 1000, "B")
		refused = store:message("u_1", { n = Messages.LIMIT + 1 })
	end, 60)
	Spec.equal(refused, { ok = false, reason = "full" })
	Spec.equal(#stored(world, "u_1").GlobalUpdates[2], Messages.LIMIT, "nothing queued is dropped")
	Spec.equal(errors, { "u_1: message refused: the queue is full [message]" })
end)

return nil
