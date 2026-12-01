--!strict
--- A save the store refuses answers false, and the last good data stays: a heartbeat never carries data
--- the schema refuses, and an older beat never replaces a newer save.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const TEMPLATE = { coins = 0, gifts = {} }

-- A table with an array part and a string key: a shape no data store holds, and no repair makes one.
const function mixed(): any
	const shape: any = { 1 }
	shape.x = 2
	return shape
end

const function stored(world: World.World, key: string): any
	return (world.backend:latest("Profiles/global", key) :: any).value
end

const function store(world: World.World, name: string): KeepBlox.Store
	return KeepBlox.store("Profiles", { template = TEMPLATE, services = world:server({ name = name }).services })
end

Spec.test("Snapshot: a beat never carries data the schema refuses", function()
	const world = World.new(11)
	const schema = KeepBlox.schema.record({ coins = KeepBlox.schema.number({ default = 0, min = 0 }) })
	const a = KeepBlox.store("Profiles", {
		schema = schema,
		services = world:server({ name = "A" }).services,
	})
	local refused: any = nil
	Sim.run(world.scheduler, "A", function()
		const result = a:load("u_1")
		assert(result.ok, "A loaded")
		result.profile.Data.coins = 10
		Spec.equal(result.profile:save(), true, "a valid save is stored")
		result.profile.Data.coins = -5
		world.scheduler:wait(6) -- the beat at 4 s sees the schema-broken data
		refused = result.profile:save()
		Spec.equal(stored(world, "u_1").Data.coins, 10, "the beat did not store the broken data")
		result.profile:release()
	end, world.scheduler.now + 30)
	Spec.equal(refused, false, "a save the schema refuses says so")
	const b = KeepBlox.store("Profiles", {
		schema = schema,
		services = world:server({ name = "B" }).services,
	})
	Sim.run(world.scheduler, "B", function()
		const result = b:load("u_1")
		assert(result.ok, "the next load reads schema-valid data")
		Spec.equal(result.profile.Data.coins, 10)
		result.profile:release()
	end, world.scheduler.now + 30)
end)

Spec.test("Snapshot: a save that fails never puts back a beat older than the last save", function()
	const world = World.new(12)
	const a = store(world, "A")
	local refused: any = nil
	Sim.run(world.scheduler, "A", function()
		const result = a:load("u_1")
		assert(result.ok, "A loaded")
		result.profile.Data.coins = 5
		world.scheduler:wait(6) -- a beat carries the 5
		result.profile.Data.coins = 9
		Spec.equal(result.profile:save(), true, "9 is stored")
		result.profile.Data.coins = mixed()
		refused = result.profile:save()
		Spec.equal(stored(world, "u_1").Data.coins, 9, "the older beat was not put back")
		result.profile:release()
	end, world.scheduler.now + 30)
	Spec.equal(refused, false)
end)

return nil
