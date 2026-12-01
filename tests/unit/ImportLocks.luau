--!strict
--- Importing from libraries with a lock in the old value: DataKeep and Lapis, in each format they
--- wrote. See Import for the rest.
const KeepBlox = require("@keepblox")
const Rig = require("./ImportRig")
const Sim = require("./Sim")
const Spec = require("../Spec")

const setup, stored, seed = Rig.setup, Rig.stored, Rig.seed

Spec.test("Import: a DataKeep v6 keep at the same key is converted in place, inside the claim", function()
	const world, server, store = setup({ import = KeepBlox.importers.DataKeep({}) })
	seed(
		world,
		server,
		"Profiles",
		"u_1",
		{ Data = { coins = 12 }, GlobalUpdates = { Id = 0, Updates = {} } },
		{ 1 },
		{ Created = 0, LastUpdate = 0, LoadCount = 4 }
	)
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_1")
		assert(result.ok, "loaded")
		Spec.equal(result.profile.Data, { coins = 12, level = 1 })
		Spec.equal(result.profile.UserIds, { 1 })
		result.profile:release()
	end, 60)
	Spec.equal(stored(world, "Profiles", "u_1").MetaData.KeepBlox.importedFrom, "DataKeep")
	Spec.equal(world.backend:latest("Profiles__quarantine/global", "u_1"), nil, "not quarantined")
end)

Spec.test("Import: a DataKeep v6 keep in another store is read from the key's metadata", function()
	const world, server, store = setup({ import = KeepBlox.importers.DataKeep({ store = "PlayerData" }) })
	seed(
		world,
		server,
		"PlayerData",
		"u_1",
		{ Data = { coins = 21 }, GlobalUpdates = { Id = 0, Updates = {} } },
		{ 7 },
		{ Created = 0, LastUpdate = 0, LoadCount = 4 }
	)
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_1")
		assert(result.ok, "loaded")
		Spec.equal(result.profile.Data, { coins = 21, level = 1 })
		Spec.equal(result.profile.UserIds, { 7 })
		result.profile:release()
	end, 60)
	Spec.equal(stored(world, "Profiles", "u_1").MetaData.KeepBlox.importedFrom, "DataKeep")
end)

Spec.test("Import: a DataKeep keep from before v6 keeps its MetaData and UserIds", function()
	const world, server, store = setup({ import = KeepBlox.importers.DataKeep({ store = "PlayerData" }) })
	seed(world, server, "PlayerData", "u_1", {
		Data = { coins = 13 },
		MetaData = { ActiveSession = nil, LastUpdate = 0, Created = 0, LoadCount = 4 },
		GlobalUpdates = { Id = 0, Updates = {} },
		UserIds = { 9 },
	})
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_1")
		assert(result.ok, "loaded")
		Spec.equal(result.profile.Data, { coins = 13, level = 1 })
		Spec.equal(result.profile.UserIds, { 9 })
		result.profile:release()
	end, 60)
end)

Spec.test("Import: a same-key DataKeep keep the old library still holds is waited on", function()
	const world, server, store = setup({ import = KeepBlox.importers.DataKeep({}), config = { loadTimeout = 20 } })
	seed(
		world,
		server,
		"Profiles",
		"u_1",
		{ Data = { coins = 1 }, GlobalUpdates = { Id = 0, Updates = {} } },
		{},
		{ ActiveSession = { PlaceId = 1, JobId = "old" }, LastUpdate = world.epoch + 10_000 }
	)
	local result: any = nil
	Sim.run(world.scheduler, "A", function()
		result = store:load("u_1")
	end, 60)
	Spec.equal(result, { ok = false, reason = "legacyLocked" })
	Spec.equal((world.backend:latest("Profiles/global", "u_1") :: any).value.Data, { coins = 1 }, "left as it was")
end)

Spec.test("Import: a DataKeep keep with key metadata and a legacy lock in the value is honoured", function()
	const world, server, store =
		setup({ import = KeepBlox.importers.DataKeep({ store = "PlayerData" }), config = { loadTimeout = 20 } })
	seed(world, server, "PlayerData", "u_1", {
		Data = { coins = 1 },
		MetaData = { ActiveSession = { PlaceId = 1, JobId = "old" }, LastUpdate = world.epoch + 10_000 },
		GlobalUpdates = { Id = 0, Updates = {} },
		UserIds = { 2 },
	}, {}, { Created = 0 })
	local result: any = nil
	Sim.run(world.scheduler, "A", function()
		result = store:load("u_1")
	end, 60)
	Spec.equal(result, { ok = false, reason = "legacyLocked" })
end)

Spec.test("Import: Lapis's lock lasts 30 minutes from the key's last update", function()
	const world, server, store = setup({ import = KeepBlox.importers.Lapis({ store = "Lapis" }) })
	seed(
		world,
		server,
		"Lapis",
		"u_1",
		{ migrationVersion = 0, lastCompatibleVersion = 0, lockId = "x", data = { coins = 6 } }
	)
	local result: any = nil
	world.scheduler:spawn(function()
		result = store:load("u_1", {})
	end, "A")
	world.scheduler:run(world.scheduler.now + 100)
	Spec.equal(result, nil, "held by a live Lapis session")
	Spec.equal(stored(world, "Profiles", "u_1"), nil)
end)

Spec.test("Import: a dead Lapis lock at the same key expires from the key's own update time", function()
	const world, server, store = setup({ import = KeepBlox.importers.Lapis({}) })
	seed(world, server, "Profiles", "u_1", {
		migrationVersion = 0,
		lastCompatibleVersion = 0,
		lockId = "x",
		data = { coins = 6 },
	})
	-- Lapis calls a lock dead 30 minutes (1800 s) after the key was last updated.
	world.scheduler:run(world.scheduler.now + 1900)
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_1")
		assert(result.ok, "loaded")
		Spec.equal(result.profile.Data, { coins = 6, level = 1 })
		result.profile:release()
	end, world.scheduler.now + 60)
	Spec.equal(stored(world, "Profiles", "u_1").MetaData.KeepBlox.importedFrom, "Lapis")
end)

Spec.test("Import: steal takes a same-key value a Lapis session still holds", function()
	const world, server, store = setup({ import = KeepBlox.importers.Lapis({}) })
	seed(world, server, "Profiles", "u_1", {
		migrationVersion = 0,
		lastCompatibleVersion = 0,
		lockId = "x",
		data = { coins = 8 },
	})
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_1", { steal = true })
		assert(result.ok, "loaded")
		Spec.equal(result.profile.Data, { coins = 8, level = 1 })
		result.profile:release()
	end, 60)
	Spec.equal(stored(world, "Profiles", "u_1").Data.coins, 8)
end)

return nil
