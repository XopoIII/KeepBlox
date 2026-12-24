--!strict
--- Schema extensions (flags, sets, big values, timed and derived fields, map key limits) and the
--- typed accessor with write-time clamping/refusal and server-side observers.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const S = KeepBlox.schema
const COINS = S.number({ default = 10, min = 0, max = 100, policy = "clamp" })
const NAME = S.string({ default = "play", maxLength = 4, policy = "clamp" })
const STRICT = S.number({ default = 0, min = 0 })
const STRICT_NAME = S.string({ default = "ok" })
const TAGS = S.set(S.string(), { max = 2 })
const FLAGS = S.flags({ "trade", "chat" }, { default = { trade = true } })
const BIG = S.big({ default = { m = 1, e = 3 } })
const BOOST = S.timed(S.number({ default = 0, min = 0 }), { default = 2 })
const DERIVED = S.derived(S.number(), function(data: any): number
	return data.coins * 2
end)
const SCHEMA = S.record({
	coins = COINS,
	name = NAME,
	strict = STRICT,
	strictName = STRICT_NAME,
	tags = TAGS,
	flags = FLAGS,
	big = BIG,
	boost = BOOST,
	double = DERIVED,
	stats = S.record({ level = S.number({ default = 1, min = 1, max = 10 }) }),
	items = S.map(S.string(), { maxKeys = 2, maxKeyLength = 3 }),
})

Spec.test("Schema extensions: defaults, checks, coercion and helpers", function()
	const defaults = S.default(SCHEMA)
	Spec.equal(defaults, {
		coins = 10,
		name = "play",
		strict = 0,
		strictName = "ok",
		tags = {},
		flags = { trade = true, chat = false },
		big = { m = 1, e = 3 },
		boost = { value = 2 },
		stats = { level = 1 },
		items = {},
	})
	Spec.equal(S.check(SCHEMA, defaults), nil)

	-- Clamp policy fixes bounds and string length (in UTF-8 bytes), while reject policy reports them.
	const clamped = S.assign(COINS, 999, "Data.coins")
	Spec.equal(clamped, 100)
	const clampedLow = S.assign(COINS, -5, "Data.coins")
	Spec.equal(clampedLow, 0)
	const rejected, rejectedMessage = S.assign(STRICT, -2, "Data.strict")
	Spec.equal(rejected, nil)
	Spec.equal(rejectedMessage, "Data.strict: -2 is below the minimum 0")
	const trimmed = S.assign(NAME, "😀abc", "Data.name")
	Spec.equal(trimmed, "😀")
	const badUtf8, badMessage = S.assign(STRICT_NAME, "bad\xFF", "Data.strictName")
	Spec.equal(badUtf8, nil)
	Spec.equal(badMessage, "Data.strictName: string is not valid UTF-8")

	const flagsBad = S.assign(FLAGS, { trade = true, unknown = true }, "Data.flags")
	Spec.equal(flagsBad, nil)
	Spec.equal(S.check(STRICT, nil), "Data: missing")
	const setBad = S.check(TAGS, { "a", "a" })
	Spec.equal(setBad, "Data[2]: duplicate set item")
	const setCoerced = S.assign(TAGS, { "a", "b" }, "Data.tags")
	Spec.equal(setCoerced, { "a", "b" })
	const bigBad = S.check(BIG, { m = 0 / 0, e = 0 })
	Spec.equal(bigBad, "Data: expected a finite mantissa")
	const timedBad = S.check(BOOST, { value = -1 })
	Spec.equal(timedBad, "Data.value: -1 is below the minimum 0")
	Spec.equal(S.timedActive(BOOST, { value = 7, expiresAt = 500 }, 100), 7)
	Spec.equal(S.timedActive(BOOST, { value = 7, expiresAt = 500 }, 600), nil)
	Spec.equal(S.check(DERIVED, 5), "Data: derived field cannot be stored")
	const mapBad = S.check(SCHEMA, {
		coins = 1,
		name = "a",
		strict = 1,
		strictName = "a",
		tags = {},
		flags = { trade = true, chat = false },
		big = { m = 1, e = 0 },
		boost = { value = 1 },
		stats = { level = 1 },
		items = { toolong = "x" },
	})
	Spec.equal(mapBad, "Data.items.toolong: key is 7 bytes, over the maximum 3")
	Spec.equal(S.check(TAGS, { "a", "b", "c" }), "Data: 3 items, over the maximum 2")
end)

Spec.test("Accessor: read, get, set, update and clamping over a live schema profile", function()
	const world = World.new(1)
	const server = world:server({ name = "A", players = 1 })
	const store = KeepBlox.store("Profiles", { schema = SCHEMA, services = server.services })
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		const profile = loaded.profile
		const accessor = profile:accessor()
		Spec.truthy(accessor == profile:accessor(), "one accessor per profile")
		Spec.truthy(accessor == KeepBlox.access(store, "u_1"), "KeepBlox.access finds it")
		Spec.equal(KeepBlox.access(store, "missing"), nil)
		const copy = accessor:read()
		copy.coins = 99
		Spec.equal(profile.Data.coins, 10, "read returns a copy")
		Spec.equal(accessor:get("coins"), 10)
		Spec.equal(accessor:get({ "stats", "level" }), 1)
		Spec.equal(accessor:get("stats.level"), 1)
		Spec.equal(accessor:get("double"), 20, "derived field is computed on read")

		accessor:set("coins", 999)
		Spec.equal(profile.Data.coins, 100, "set clamps to the schema maximum")
		accessor:set({ "stats", "level" }, 4)
		Spec.equal(profile.Data.stats.level, 4)
		accessor:update("stats.level", function(level: number): number
			return level + 2
		end)
		Spec.equal(profile.Data.stats.level, 6)
		accessor:set("name", "😀abc")
		Spec.equal(profile.Data.name, "😀", "string length clamps on a UTF-8 boundary")
		Spec.equal(accessor:get("double"), 200, "derived recomputes from the live data")

		Spec.throws(function()
			accessor:set("strict", -2)
		end, "Data.strict: -2 is below the minimum 0")
		Spec.equal(profile.Data.strict, 0, "a refused write changes nothing")
		Spec.throws(function()
			accessor:set("strictName", "bad\xFF")
		end, "Data.strictName: string is not valid UTF-8")
		Spec.throws(function()
			accessor:set("double", 5)
		end, "Data.double: derived field is computed and cannot be set")
		Spec.throws(function()
			accessor:set("nope", 1)
		end, "Data.nope: not in the schema")
	end, 60)
end)

Spec.test("Accessor: observers fire for changed related paths, not unchanged writes or after disconnect", function()
	const world = World.new(2)
	const server = world:server({ name = "A", players = 1 })
	const store = KeepBlox.store("Profiles", { schema = SCHEMA, services = server.services })
	const seen: { any } = {}
	local disconnected: any = nil
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		const profile = loaded.profile
		const accessor = profile:accessor()
		const connection = accessor:observe("coins", function(value: any, old: any)
			table.insert(seen, { value, old })
		end)
		const statsConnection = accessor:onChanged("stats", function()
			table.insert(seen, "stats")
		end)
		accessor:set("coins", 999)
		Spec.equal(seen, { { 100, 10 } })
		accessor:set("coins", 500)
		Spec.equal(seen, { { 100, 10 } }, "a clamped no-op does not fire")
		accessor:set("name", "x")
		Spec.equal(seen, { { 100, 10 } }, "an unrelated path does not fire")
		accessor:set("stats.level", 4)
		Spec.equal(seen, { { 100, 10 }, "stats" })
		connection:disconnect()
		Spec.equal(connection.connected, false)
		accessor:set("coins", 50)
		Spec.equal(seen, { { 100, 10 }, "stats" }, "a disconnected listener stays silent")
		statsConnection:disconnect()
		disconnected = accessor
	end, 60)
	Spec.truthy(disconnected ~= nil)
end)

Spec.test("Accessor: values saved through it reload on another server, derived is not stored", function()
	const world = World.new(3)
	const aServer = world:server({ name = "A", players = 1 })
	const bServer = world:server({ name = "B", players = 1 })
	const a = KeepBlox.store("Profiles", { schema = SCHEMA, services = aServer.services })
	const b = KeepBlox.store("Profiles", { schema = SCHEMA, services = bServer.services })
	Sim.run(world.scheduler, "A", function()
		const loaded = a:load("u_1")
		assert(loaded.ok, "loaded")
		const accessor = loaded.profile:accessor()
		accessor:set("flags", { trade = true, chat = true })
		accessor:set("tags", { "one", "two" })
		accessor:set("big", { m = 2, e = 10 })
		accessor:set("boost", { value = 7, expiresAt = 500 })
		accessor:set("items", { a = "x", b = "y" })
		accessor:set("stats", { level = 8 })
		Spec.equal(loaded.profile:save(), true)
		loaded.profile:release()
	end, 120)
	const record = (world.backend:latest("Profiles/global", "u_1") :: any).value
	Spec.equal(record.Data.double, nil, "a derived field is never stored")
	Spec.equal(KeepBlox.access(a, "u_1"), nil, "no accessor for a released key")
	Sim.run(world.scheduler, "B", function()
		const loaded = b:load("u_1")
		assert(loaded.ok, "loaded on B")
		const data = loaded.profile:accessor():read()
		Spec.equal(data.flags, { trade = true, chat = true })
		Spec.equal(data.tags, { "one", "two" })
		Spec.equal(data.big, { m = 2, e = 10 })
		Spec.equal(data.boost, { value = 7, expiresAt = 500 })
		Spec.equal(data.items, { a = "x", b = "y" })
		Spec.equal(data.stats, { level = 8 })
		Spec.equal(data.double, nil)
		Spec.equal(loaded.profile:accessor():get("double"), 200)
		loaded.profile:release()
	end, 120)
end)

return nil
