--!strict
--- store:metrics(): counters, bounded duration percentiles, profile sizes, health with hysteresis and
--- the request budget snapshot.
const KeepBlox = require("@keepblox")
const Metrics = require("@keepblox/Metrics")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

Spec.test("Metrics: loads, saves, releases, errors and sizes are counted in a store", function()
	const world = World.new(1)
	const server = world:server({ name = "A", players = 1 })
	const store = KeepBlox.store("Profiles", { template = { coins = 0 }, services = server.services })
	Sim.run(world.scheduler, "A", function()
		const first = store:load("u_1")
		assert(first.ok, "loaded")
		first.profile.Data.coins = 5
		Spec.equal(first.profile:save(), true)
		first.profile:release()
		const second = store:load("u_2")
		assert(second.ok, "loaded")
		const mixed: any = { 1 }
		mixed.x = 2
		second.profile.Data.bad = mixed
		Spec.equal(second.profile:save(), false, "refused")
		second.profile.Data.bad = nil
		second.profile:release()
	end, world.scheduler.now + 5)
	const snapshot = store:metrics()
	Spec.equal(snapshot.loads.total, 2)
	Spec.equal(snapshot.loads.ok, 2)
	Spec.equal(snapshot.loads.failed, 0)
	Spec.equal(snapshot.saves.total, 2)
	Spec.equal(snapshot.saves.stored, 1)
	Spec.equal(snapshot.saves.refused, 1)
	Spec.equal(snapshot.releases.total, 2)
	Spec.equal(snapshot.releases.released, 2)
	Spec.truthy((snapshot.errors.refused or 0) >= 1, "refusal counted")
	Spec.truthy((snapshot.durations.load.count or 0) == 2)
	Spec.truthy((snapshot.durations.save.count or 0) == 2)
	Spec.truthy((snapshot.durations.release.count or 0) == 2)
	Spec.truthy((snapshot.durations.save.p50 or -1) >= 0)
	Spec.truthy((snapshot.durations.save.p99 or 0) >= (snapshot.durations.save.p50 or 0))
	Spec.truthy((snapshot.durations.save.max or 0) >= (snapshot.durations.save.p99 or 0))
	Spec.equal(snapshot.profiles.open, 0)
	Spec.truthy(snapshot.profiles.lastSize > 0)
	Spec.truthy(snapshot.profiles.maxSize >= snapshot.profiles.lastSize)
	Spec.equal(snapshot.health.state, "healthy")
	-- A returned snapshot is a copy: mutating it does not change the store's counters.
	const originalRefused = snapshot.errors.refused
	snapshot.loads.total = 999
	snapshot.errors.refused = 999
	Spec.equal(store:metrics().loads.total, 2)
	Spec.equal(store:metrics().errors.refused, originalRefused)
end)

Spec.test("Metrics: duration samples stay in a bounded window while totals keep counting", function()
	const world = World.new(2)
	const server = world:server({ name = "A", players = 1 })
	const clock = server.services.clock
	const metrics = Metrics.new(clock)
	for index = 1, 300 do
		metrics:observe("save", "stored", index / 300)
	end
	const snapshot = metrics:snapshot(server.services, 0)
	Spec.equal(snapshot.saves.total, 300)
	Spec.equal(snapshot.durations.save.count, 256)
	Spec.equal(snapshot.durations.save.window, 256)
	Spec.equal(snapshot.durations.save.max, 1)
	Spec.truthy((snapshot.durations.save.p50 or 0) < (snapshot.durations.save.p99 or 1))
end)

Spec.test(
	"Metrics: health rises degraded -> outage, holds through hysteresis, and recovers after the window",
	function()
		const world = World.new(3)
		const server = world:server({ name = "A", players = 1 })
		const metrics = Metrics.new(server.services.clock)
		Spec.equal(metrics:snapshot(server.services, 0).health.state, "healthy")
		metrics:error("load")
		Spec.equal(metrics:snapshot(server.services, 0).health.state, "healthy", "one error is not a health problem")
		metrics:error("load")
		Spec.equal(metrics:snapshot(server.services, 0).health.state, "degraded")
		metrics:error("save")
		metrics:error("save")
		metrics:error("load")
		Spec.equal(metrics:snapshot(server.services, 0).health.state, "outage")
		-- At 100 s the five errors are still in the 120 s window; adding two errors and moving past
		-- 120 s leaves two, which holds at degraded rather than snapping to healthy.
		world.scheduler:run(world.scheduler.now + 100)
		metrics:error("save")
		metrics:error("save")
		Spec.equal(metrics:snapshot(server.services, 0).health.state, "outage")
		world.scheduler:run(world.scheduler.now + 30)
		Spec.equal(metrics:snapshot(server.services, 0).health.state, "degraded")
		world.scheduler:run(world.scheduler.now + 120)
		Spec.equal(metrics:snapshot(server.services, 0).health.state, "healthy")
		Spec.equal(metrics:snapshot(server.services, 0).health.recentServiceErrors, 0)
		-- Non-service errors count in errors but do not change service health.
		metrics:error("receipt")
		metrics:error("receipt")
		metrics:error("receipt")
		Spec.equal(metrics:snapshot(server.services, 0).health.state, "healthy")
		Spec.equal(metrics:snapshot(server.services, 0).errors.receipt, 3)
	end
)

Spec.test("Metrics: the budget snapshot reads DataStore and optional MemoryStore budgets", function()
	const world = World.new(4)
	const server = world:server({ name = "A", players = 1 })
	const store = KeepBlox.store("Profiles", { template = { coins = 0 }, services = server.services })
	const first = store:metrics().budget
	Spec.equal(type(first.dataStore.StandardRead), "number")
	Spec.equal(type(first.dataStore.StandardWrite), "number")
	Spec.equal(first.memoryStore.available, false)
	const memory: any = server.services.memory
	memory.GetRequestBudgetForRequestType = function(_, requestType: string): number
		return if requestType == "StandardRead" then 123 else 45
	end
	const second = store:metrics().budget
	Spec.equal(second.memoryStore.available, true)
	Spec.equal((second.memoryStore.values :: any).StandardRead, 123)
	Spec.equal((second.memoryStore.values :: any).StandardWrite, 45)
	-- Mutating the returned budget table does not reach the next snapshot.
	const mutable: any = second
	mutable.dataStore.StandardRead = -1
	Spec.truthy(store:metrics().budget.dataStore.StandardRead ~= -1)
end)

return nil
