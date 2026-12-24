--!strict
--- Opt-in sharding: a profile above `shard.above` is split across immutable keys in a separate scope,
--- the main key holds a small manifest, and a server without the option refuses it untouched.
const Delta = require("@keepblox/Delta")
const KeepBlox = require("@keepblox")
const Shards = require("@keepblox/Shards")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const SHARD = { above = 100_000 }
const TEMPLATE = { coins = 0, blob = "", panel = buffer.create(2) }
const PAYLOAD_A = "A" .. string.rep("😀abc", 650_000)
const PAYLOAD_B = "B" .. string.rep("😀abc", 650_000)

const function open(world: World.World, name: string, extra: { [string]: any }?): KeepBlox.Store
	const options: any = {
		template = TEMPLATE,
		services = world:server({ name = name, players = 1 }).services,
		shard = SHARD,
		config = { renew = 15, death = 35 },
	}
	for key, value in extra or {} do
		options[key] = value
	end
	return KeepBlox.store("Profiles", options)
end

const function main(world: World.World, key: string): any
	return (world.backend:latest("Profiles/global", key) :: any).value
end

const function shardKey(key: string, manifest: any, index: number): string
	return `{Delta.fingerprint(key)}.{manifest.g}.{index}`
end

const function shardValue(world: World.World, key: string, manifest: any, index: number): any
	const latest = world.backend:latest(`Profiles/{Shards.SCOPE}`, shardKey(key, manifest, index))
	return if latest then latest.value else nil
end

Spec.test("Shards: a profile over `above` is split across keys and loads back exactly", function()
	const world = World.new(1)
	const a = open(world, "A")
	const b = open(world, "B")
	local errors = 0
	a.onError:connect(function()
		errors += 1
	end)
	Sim.run(world.scheduler, "A", function()
		const loaded = a:load("u_1")
		assert(loaded.ok, "loaded")
		const profile = loaded.profile
		profile.Data.coins = 5
		profile.Data.blob = PAYLOAD_A
		profile.Data.panel = buffer.fromstring("panelA")
		Spec.equal(profile:save(), true)
		Spec.equal(profile.LastSavedData.blob, PAYLOAD_A, "LastSavedData is the data, not the manifest")
		Spec.equal(buffer.tostring(profile.LastSavedData.panel), "panelA")
		profile:release()
	end, world.scheduler.now + 180)
	const record = main(world, "u_1")
	Spec.equal(record.Data.__KeepBlox, "shards")
	Spec.equal(record.Data.v, 1)
	Spec.equal(record.Data.n, 2, `4.5 MiB split into {record.Data.n} shards, not one per 1.5 MiB`)
	const first = shardValue(world, "u_1", record.Data, 1)
	Spec.equal(first.__KeepBlox, "shard")
	Spec.equal(first.i, 1)
	Spec.equal(first.n, record.Data.n)
	Spec.equal(first.g, record.Data.g)
	Spec.equal(record.MetaData.ActiveSession, nil)
	Sim.run(world.scheduler, "B", function()
		const loaded = b:load("u_1")
		assert(loaded.ok, `loaded ({(loaded :: any).reason})`)
		Spec.equal(loaded.profile.Data.coins, 5)
		Spec.equal(loaded.profile.Data.blob, PAYLOAD_A)
		Spec.equal(buffer.tostring(loaded.profile.Data.panel), "panelA")
		loaded.profile:release()
	end, world.scheduler.now + 180)
	Spec.equal(errors, 0)
end)

Spec.test("Shards: a server without the option refuses the profile and leaves it untouched", function()
	const world = World.new(2)
	const a = open(world, "A")
	Sim.run(world.scheduler, "A", function()
		const loaded = a:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.blob = PAYLOAD_A
		Spec.equal(loaded.profile:save(), true)
		loaded.profile:release()
	end, world.scheduler.now + 180)
	const before = main(world, "u_1")
	const plainServer = world:server({ name = "B", players = 1 })
	const plain = KeepBlox.store("Profiles", { template = TEMPLATE, services = plainServer.services })
	const errors: { string } = {}
	plain.onError:connect(function(key: string, message: string, kind: KeepBlox.ErrorKind)
		table.insert(errors, `{key}: {message} [{kind}]`)
	end)
	Sim.run(world.scheduler, "B", function()
		Spec.equal(plain:load("u_1"), { ok = false, reason = "sharded" })
		world.scheduler:wait(0.2)
	end, world.scheduler.now + 60)
	Spec.equal(errors, { "u_1: this profile is sharded, and this store does not enable sharding [load]" })
	Spec.equal(main(world, "u_1").Data, before.Data, "the manifest is untouched")
	Spec.equal(main(world, "u_1").MetaData.ActiveSession, nil, "the key is given back")
	local restored: any = nil
	local version = ""
	Sim.run(world.scheduler, "A", function()
		version = a:versions("u_1")[1].version
	end, world.scheduler.now + 10)
	Sim.run(world.scheduler, "B", function()
		restored = plain:restore("u_1", version)
	end, world.scheduler.now + 60)
	-- A no-shard store cannot restore a sharded version either; it refuses before writing.
	Spec.equal(restored, { ok = false, reason = "sharded" })
	const c = open(world, "C")
	Sim.run(world.scheduler, "C", function()
		const loaded = c:load("u_1")
		assert(loaded.ok, `loaded on C ({(loaded :: any).reason})`)
		Spec.equal(loaded.profile.Data.blob, PAYLOAD_A)
		loaded.profile:release()
	end, world.scheduler.now + 180)
end)

Spec.test("Shards: the profile goes back to one key when it shrinks, and edit works on it", function()
	const world = World.new(3)
	const a = open(world, "A")
	Sim.run(world.scheduler, "A", function()
		const loaded = a:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.blob = PAYLOAD_A
		Spec.equal(loaded.profile:save(), true)
		Spec.equal(main(world, "u_1").Data.__KeepBlox, "shards")
		loaded.profile:release()
		const edited = a:edit("u_1", function(data: any)
			data.coins = 7
		end)
		Spec.equal(edited.ok, true)
		Spec.equal((edited :: any).data.blob, PAYLOAD_A)
		Spec.equal(main(world, "u_1").Data.__KeepBlox, "shards", "edit stores through shards")
		const shrunk = a:edit("u_1", function(data: any)
			data.blob = "small"
		end)
		Spec.equal(shrunk.ok, true)
	end, world.scheduler.now + 240)
	const record = main(world, "u_1")
	Spec.equal(record.Data.__KeepBlox, nil, "small data is stored directly again")
	Spec.equal(record.Data.blob, "small")
	const plain = open(world, "B", { shard = nil })
	Sim.run(world.scheduler, "B", function()
		const loaded = plain:load("u_1")
		assert(loaded.ok, `a server without sharding reads it once small ({(loaded :: any).reason})`)
		Spec.equal(loaded.profile.Data, { coins = 7, blob = "small", panel = loaded.profile.Data.panel })
		loaded.profile:release()
	end, world.scheduler.now + 120)
end)

Spec.test("Shards: failed shard or manifest writes keep the previous data", function()
	const world = World.new(4)
	-- Keep background renewals and MemoryStore snapshots out of this test: it checks the main key's
	-- committed manifest right after a failed save.
	const a = open(world, "A", { config = { renew = 1000, death = 2000, heartbeat = 10_000 } })
	Sim.run(world.scheduler, "A", function()
		const loaded = a:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.blob = PAYLOAD_A
		Spec.equal(loaded.profile:save(), true)
		const before = main(world, "u_1").Data
		loaded.profile.Data.blob = PAYLOAD_B
		world.faults:add({ op = "SetAsync", server = "A", error = "502: down", times = 1 })
		Spec.equal(loaded.profile:save(), false, "a failed shard write is not a stored save")
		Spec.equal(main(world, "u_1").Data.g, before.g, "the previous manifest stays")
		world.faults:clear()
		Spec.equal(loaded.profile:save(), true, "the retry stores a new generation")
		const second = main(world, "u_1").Data
		Spec.equal(second.g ~= before.g, true, "a new generation")
		loaded.profile.Data.blob = PAYLOAD_A
		world.faults:add({ op = "UpdateAsync", key = "u_1", server = "A", error = "503: down", times = 1 })
		Spec.equal(loaded.profile:save(), false, "a failed manifest commit is not a stored save")
		Spec.equal(main(world, "u_1").Data.g, second.g)
	end, world.scheduler.now + 240)
	world.scheduler:crash("A")
	world.bus:disconnectServer("A")
	const b = open(world, "B")
	Sim.run(world.scheduler, "B", function()
		const loaded = b:load("u_1")
		assert(loaded.ok, `loaded ({(loaded :: any).reason})`)
		const blob = loaded.profile.Data.blob
		Spec.equal(#blob, #PAYLOAD_B, "the committed generation survived the crash")
		Spec.equal(string.sub(blob, 1, 6), string.sub(PAYLOAD_B, 1, 6))
		loaded.profile:release()
	end, world.scheduler.now + 180)
end)

Spec.test("Shards: versions read and restore sharded data", function()
	const world = World.new(5)
	const a = open(world, "A")
	Sim.run(world.scheduler, "A", function()
		for index, payload in { PAYLOAD_A, PAYLOAD_B } do
			const loaded = a:load("u_1")
			assert(loaded.ok, "loaded")
			loaded.profile.Data.coins = index
			loaded.profile.Data.blob = payload
			Spec.equal(loaded.profile:save(), true)
			loaded.profile:release()
			world.scheduler:wait(3600)
		end
		local versions = a:versions("u_1")
		Spec.equal(#versions, 2, "two versions")
		Spec.equal(a:readVersion("u_1", versions[1].version).blob, PAYLOAD_A)
		Spec.equal(a:restore("u_1", versions[1].version), { ok = true, purchasesSince = {} })
	end, world.scheduler.now + 2 * 3600 + 500)
	const b = open(world, "B")
	Sim.run(world.scheduler, "B", function()
		const loaded = b:load("u_1")
		assert(loaded.ok, `loaded ({(loaded :: any).reason})`)
		Spec.equal(loaded.profile.Data.coins, 1)
		Spec.equal(loaded.profile.Data.blob, PAYLOAD_A)
		loaded.profile:release()
	end, world.scheduler.now + 180)
end)

Spec.test("Shards: a missing shard refuses the load and leaves the manifest untouched", function()
	const world = World.new(6)
	const a = open(world, "A")
	Sim.run(world.scheduler, "A", function()
		const loaded = a:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.blob = PAYLOAD_A
		Spec.equal(loaded.profile:save(), true)
		loaded.profile:release()
	end, world.scheduler.now + 180)
	const manifest = main(world, "u_1").Data
	const eraser = world:server({ name = "E", players = 1 }).services.dataStores
	Sim.run(world.scheduler, "E", function()
		eraser:GetDataStore("Profiles", Shards.SCOPE):RemoveAsync(shardKey("u_1", manifest, 2))
	end, world.scheduler.now + 60)
	const b = open(world, "B")
	const errors: { string } = {}
	b.onError:connect(function(_: string, message: string, kind: KeepBlox.ErrorKind)
		table.insert(errors, `{message} [{kind}]`)
	end)
	Sim.run(world.scheduler, "B", function()
		Spec.equal(b:load("u_1"), { ok = false, reason = "shard" })
		world.scheduler:wait(0.2)
	end, world.scheduler.now + 120)
	Spec.equal(main(world, "u_1").Data, manifest)
	Spec.equal(main(world, "u_1").MetaData.ActiveSession, nil)
	Spec.equal(string.find(errors[1], "shard 2 of", 1, true) ~= nil, true, errors[1])
	Spec.equal(string.sub(errors[1], -7), " [load]", errors[1])
end)

Spec.test("Shards: compression wins when both are set and the compressed value fits; options are checked", function()
	const world = World.new(7)
	const both = open(world, "A", {
		compress = { above = 100_000 },
		template = { coins = 0, blob = "" },
	})
	const repeatable = "R" .. string.rep("repeatable data ", 400_000)
	local shardWrites = 0
	world.backend:observe(function(event)
		if event.store == `Profiles/{Shards.SCOPE}` then
			shardWrites += 1
		end
	end)
	Sim.run(world.scheduler, "A", function()
		const loaded = both:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.blob = repeatable
		Spec.equal(loaded.profile:save(), true)
		loaded.profile:release()
	end, world.scheduler.now + 180)
	Spec.equal(main(world, "u_1").Data.__KeepBlox, "zstd1")
	Spec.equal(shardWrites, 0, "no shard keys were written")
	Spec.throws(function()
		KeepBlox.store("P", {
			template = {},
			shard = {} :: any,
			services = world:server({ name = "B" }).services,
		})
	end, "shard needs `above`")
	Spec.throws(function()
		KeepBlox.store("P", {
			template = {},
			shard = { above = 0 },
			services = world:server({ name = "C" }).services,
		})
	end, "shard needs `above`")
end)

return nil
