--!strict
--- Importing Lyra's records: direct files, sharded files, transaction envelopes and markers, and
--- Lyra's MemoryStore lock (respected, or ignored with steal). See Importers.Lyra.
const KeepBlox = require("@keepblox")
const Rig = require("./ImportRig")
const Sim = require("./Sim")
const Spec = require("../Spec")

const setup, stored, seed = Rig.setup, Rig.stored, Rig.seed

const function userId(key: string): string
	const digits = string.match(key, "(%d+)")
	assert(digits, `no user id in {key}`)
	return digits
end

const function lyra(extra: { [string]: any }?): any
	const options: any = { store = "PlayerData", key = userId }
	for key, value in extra or {} do
		options[key] = value
	end
	return KeepBlox.importers.Lyra(options)
end

const function record(file: any): any
	return { appliedMigrations = {}, file = file, orphanedFiles = {} }
end

Spec.test("Import Lyra: a direct record's committed data and user ids move on the first load", function()
	const world, server, store = setup({ import = lyra() })
	seed(world, server, "lyra/records/PlayerData", "7", record({ data = { committedData = { coins = 33 } } }), { 7 })
	const before = #world.backend:versions("lyra/records/PlayerData/global", "7")
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_7")
		assert(result.ok, "loaded")
		Spec.equal(result.profile.Data, { coins = 33, level = 1 })
		Spec.equal(result.profile.UserIds, { 7 })
		result.profile:release()
	end, 120)
	Spec.equal(stored(world, "Profiles", "u_7").MetaData.KeepBlox.importedFrom, "Lyra")
	Spec.equal(#world.backend:versions("lyra/records/PlayerData/global", "7"), before, "old record untouched")
end)

Spec.test("Import Lyra: a sharded file is rebuilt from lyra/shards and decoded twice", function()
	const world, server, store = setup({ import = lyra() })
	const data = { coins = 44, level = 2, note = string.rep("lyra-", 300) }
	const codec: any = server.services.codec
	const text = codec.encode(buffer.fromstring(codec.encode({ committedData = data })))
	local chunks = {}
	for index = 1, 3 do
		const from = math.floor((index - 1) * #text / 3) + 1
		const to = math.floor(index * #text / 3)
		chunks[index] = string.sub(text, from, to)
	end
	Sim.run(world.scheduler, "A", function()
		const shards = server.services.dataStores:GetDataStore("lyra/shards/PlayerData")
		for index, chunk in chunks do
			shards:SetAsync(`shard-a-{index}`, chunk)
		end
		server.services.dataStores
			:GetDataStore("lyra/records/PlayerData")
			:SetAsync("7", record({ shard = "shard-a", count = #chunks }))
	end, 2)
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_7")
		assert(result.ok, "loaded")
		Spec.equal(result.profile.Data, data)
		result.profile:release()
	end, 180)
end)

Spec.test("Import Lyra: a committed transaction applies its patch; a pending marker keeps committed data", function()
	const world, server, store = setup({ import = lyra() })
	seed(
		world,
		server,
		"lyra/records/PlayerData",
		"7",
		record({
			data = {
				txId = "tx-7",
				committedData = { coins = 1, old = 1 },
				txPatch = {
					{ op = "replace", path = "/coins", value = 5 },
					{ op = "add", path = "/new", value = true },
					{ op = "remove", path = "/old" },
				},
			},
		})
	)
	seed(
		world,
		server,
		"lyra/records/PlayerData",
		"8",
		record({
			data = {
				txId = "tx-8",
				committedData = { coins = 7 },
				txPatch = { { op = "replace", path = "/coins", value = 99 } },
			},
		})
	)
	seed(world, server, "lyra/tx/PlayerData", "tx-8", false)
	Sim.run(world.scheduler, "A", function()
		const committed = store:load("u_7")
		assert(committed.ok, "committed loaded")
		Spec.equal(committed.profile.Data, { coins = 5, level = 1, new = true })
		committed.profile:release()
		const pending = store:load("u_8")
		assert(pending.ok, "pending loaded")
		Spec.equal(pending.profile.Data, { coins = 7, level = 1 })
		pending.profile:release()
	end, 180)
end)

Spec.test("Import Lyra: a missing shard or a bad patch leaves the key foreign and writes nothing", function()
	const world, server, store = setup({ import = lyra() })
	seed(world, server, "lyra/records/PlayerData", "7", record({ shard = "gone", count = 2 }))
	seed(
		world,
		server,
		"lyra/records/PlayerData",
		"8",
		record({
			data = { txId = "tx-bad", committedData = { coins = 1 }, txPatch = { { op = "explode", path = "/coins" } } },
		})
	)
	Sim.run(world.scheduler, "A", function()
		Spec.equal(store:load("u_7"), { ok = false, reason = "foreign" })
		Spec.equal(store:load("u_8"), { ok = false, reason = "foreign" })
	end, 120)
	Spec.equal(stored(world, "Profiles", "u_7"), nil)
	Spec.equal(stored(world, "Profiles", "u_8"), nil)
end)

Spec.test("Import Lyra: Lyra's MemoryStore lock is waited on, and steal or expiry lets the load through", function()
	const world, server, store = setup({ import = lyra(), config = { loadTimeout = 20 } })
	seed(world, server, "lyra/records/PlayerData", "7", record({ data = { committedData = { coins = 9 } } }))
	Sim.run(world.scheduler, "A", function()
		server.memoryStores:GetHashMap("lyra/locks/PlayerData"):UpdateAsync("7", function()
			return "lyra-session"
		end, 90)
	end, 2)
	local waited: any = nil
	world.scheduler:spawn(function()
		waited = store:load("u_7")
	end, "A")
	world.scheduler:run(world.scheduler.now + 60)
	Spec.equal(waited, { ok = false, reason = "legacyLocked" })
	Spec.equal(stored(world, "Profiles", "u_7"), nil)
	-- Steal ignores the old lock and takes the record.
	Sim.run(world.scheduler, "A", function()
		const taken = store:load("u_7", { steal = true })
		assert(taken.ok, "stolen")
		Spec.equal(taken.profile.Data.coins, 9)
		taken.profile:release()
	end, world.scheduler.now + 30)
	-- Once the lock's TTL passes, an ordinary load of another key proceeds.
	seed(world, server, "lyra/records/PlayerData", "8", record({ data = { committedData = { coins = 10 } } }))
	Sim.run(world.scheduler, "A", function()
		server.memoryStores:GetHashMap("lyra/locks/PlayerData"):UpdateAsync("8", function()
			return "lyra-session"
		end, 10)
	end, 2)
	world.scheduler:run(world.scheduler.now + 20)
	Sim.run(world.scheduler, "A", function()
		const later = store:load("u_8")
		assert(later.ok, "after expiry")
		Spec.equal(later.profile.Data.coins, 10)
		later.profile:release()
	end, 120)
end)

return nil
