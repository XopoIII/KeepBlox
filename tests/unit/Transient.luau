--!strict
--- Strata-style fields: computed (derived), transient (session-only overlay in the accessor) and
--- private (server-only data; every KeepBlox field is private).
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const S = KeepBlox.schema
const CACHE = S.transient(S.record({ hits = S.number({ default = 0, min = 0 }), tag = S.string({ default = "new" }) }))
const TOTAL = S.computed(S.number(), function(data: any): number
	return data.coins * 3
end)
const SCHEMA = S.record({
	coins = S.number({ default = 0, min = 0 }),
	secret = S.private(S.string({ default = "x", maxLength = 4 })),
	cache = CACHE,
	total = TOTAL,
	stats = S.record({
		level = S.number({ default = 1 }),
		seen = S.transient(S.boolean({ default = false })),
	}),
})

Spec.test("Transient: defaults leave transient fields out of stored data and checks reject them", function()
	Spec.equal(S.default(SCHEMA), { coins = 0, secret = "x", stats = { level = 1 } })
	Spec.equal(S.check(SCHEMA, { coins = 0, secret = "x", stats = { level = 1 } }), nil)
	Spec.equal(
		S.check(SCHEMA, { coins = 0, secret = "x", stats = { level = 1 }, cache = { hits = 1, tag = "a" } }),
		"Data.cache: transient field cannot be stored"
	)
	Spec.equal(S.check(CACHE, { hits = 1, tag = "a" }), "Data: transient field cannot be stored")
	Spec.equal((S.assign(CACHE, { hits = 3, tag = "ok" }, "Data.cache")), { hits = 3, tag = "ok" })
	const assigned = S.assign(SCHEMA, { coins = 1, secret = "y", stats = { level = 2 }, cache = { hits = 9 } }, "Data")
	Spec.equal(assigned, { coins = 1, secret = "y", stats = { level = 2 } })
	Spec.equal(S.check(TOTAL, 5), "Data: derived field cannot be stored")
end)

Spec.test("Transient: accessor reads and writes the session overlay; direct Data writes are refused", function()
	const world = World.new(1)
	const server = world:server({ name = "A", players = 1 })
	const store = KeepBlox.store("Profiles", { schema = SCHEMA, services = server.services })
	local checked = false
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		const profile = loaded.profile
		const accessor = profile:accessor()
		Spec.equal(profile.Data.cache, nil)
		Spec.equal(profile.Data.total, nil)
		Spec.equal(profile.Data.stats.seen, nil)
		Spec.equal(accessor:get("cache"), { hits = 0, tag = "new" })
		Spec.equal(accessor:get("total"), 0)
		const seen = {}
		const connection = accessor:onChanged("cache.hits", function(value: any, old: any)
			table.insert(seen, { value, old })
		end)
		accessor:set("cache.hits", 4)
		Spec.equal(accessor:get("cache.hits"), 4)
		Spec.equal(seen, { { 4, 0 } })
		accessor:set("cache", { hits = 7, tag = "ok" })
		Spec.equal(seen[#seen], { 7, 4 })
		const bad, problem = pcall(function()
			accessor:set("cache.hits", -1)
		end)
		Spec.equal(bad, false)
		Spec.truthy(string.find(tostring(problem), "below the minimum 0", 1, true) ~= nil)
		Spec.equal(accessor:get("cache.hits"), 7)
		accessor:set("stats.seen", true)
		Spec.equal(accessor:get("stats.seen"), true)
		accessor:set("coins", 5)
		Spec.equal(accessor:get("total"), 15)
		const view = accessor:read()
		Spec.equal(view.cache, { hits = 7, tag = "ok" })
		Spec.equal(view.stats, { level = 1, seen = true })
		Spec.equal(view.total, nil)
		connection:disconnect()
		Spec.equal(profile:save(), true)
		-- A transient value put straight into Data cannot be stored.
		profile.Data.cache = { hits = 1, tag = "bad" }
		checked = not profile:save()
		profile.Data.cache = nil
		profile:release()
	end, 120)
	Spec.equal(checked, true, "a transient value in Data is refused")
	const record = (world.backend:latest("Profiles/global", "u_1") :: any).value
	Spec.equal(record.Data.cache, nil)
	Spec.equal(record.Data.total, nil)
	Spec.equal(record.Data.stats.seen, nil)
	Spec.equal(record.Data.coins, 5)
	Spec.equal(record.Data.secret, "x")
end)

Spec.test("Transient: a reload starts the overlay at its defaults, not the last session's values", function()
	const world = World.new(2)
	const a =
		KeepBlox.store("Profiles", { schema = SCHEMA, services = world:server({ name = "A", players = 1 }).services })
	const b =
		KeepBlox.store("Profiles", { schema = SCHEMA, services = world:server({ name = "B", players = 1 }).services })
	Sim.run(world.scheduler, "A", function()
		const loaded = a:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile:accessor():set("cache.hits", 9)
		Spec.equal(loaded.profile:save(), true)
		loaded.profile:release()
	end, 120)
	Sim.run(world.scheduler, "B", function()
		const loaded = b:load("u_1")
		assert(loaded.ok, "loaded on B")
		Spec.equal(loaded.profile:accessor():get("cache.hits"), 0)
		Spec.equal(loaded.profile:accessor():get("stats.seen"), false)
		loaded.profile:release()
	end, 180)
end)

return nil
