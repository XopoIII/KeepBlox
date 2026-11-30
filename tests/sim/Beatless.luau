--!strict
--- The stories where MemoryStore answers nothing at all: no beat, no snapshot, and the data store alone
--- decides. They hold the protocol's memoryless path (see Claim and Lease): what a crash costs, how a
--- dead owner's key is taken, and that a live owner is not taken for a dead one.
const Adapter = require("./Adapter")
const Simulation = require("./Simulation")

const Beatless = {}

--> MemoryStore answers nothing, so there is no beat and no snapshot, and the data store dies for longer
--> than a load may take. The player leaves during the outage: the release keeps retrying, and lands when
--> the store answers again, so nothing is lost even though no snapshot covers the session. How long a
--> release keeps trying has no deadline; only shutdown has one (see `stranded`).
function Beatless.noBeat(seed: number, adapter: Adapter.Adapter): Simulation.Report
	const sim = Simulation.new(seed, adapter)
	const a, b = sim:server("A"), sim:server("B")
	a.server.services.memory = nil
	b.server.services.memory = nil
	a:join("u_1")
	-- The last write before the outage is the fallback one, about `renewFallback` after the claim.
	sim:run(75)
	sim.world.faults:add({ error = "502: API Services rejected request" })
	a:leave("u_1")
	-- Longer than `loadTimeout` (120 s): a load would have given up, a release does not.
	sim:run(180)
	sim.world.faults:clear()
	b:join("u_1")
	sim:run(400)
	b:leave("u_1")
	sim:run(60)
	return sim:finish()
end

--> The owner crashes with no MemoryStore anywhere, and the player comes back long after the dead
--> server's lease: the record's own write time (the service's clock) says the owner is gone, so the key
--> is taken at once rather than after a watch no load can outlast.
function Beatless.noBeatCrash(seed: number, adapter: Adapter.Adapter): Simulation.Report
	const sim = Simulation.new(seed, adapter)
	const a, b = sim:server("A"), sim:server("B")
	a.server.services.memory = nil
	b.server.services.memory = nil
	a:join("u_1")
	sim:run(45)
	a:crash()
	-- Past `death` (605 s), and past the beat's `snapshotTtl`: nothing but the record is left.
	sim:run(700)
	b:join("u_1")
	sim:run(120)
	b:leave("u_1")
	sim:run(60)
	return sim:finish()
end

--> The owner crashes with no MemoryStore anywhere, and the player comes back at once: the record is
--> fresh, so the newcomer watches the lease and takes the key only after `noBeatSteal`, which outlasts
--> the write an owner without a beat makes at `renewFallback`.
function Beatless.noBeatSoon(seed: number, adapter: Adapter.Adapter): Simulation.Report
	const sim = Simulation.new(seed, adapter)
	const a, b = sim:server("A"), sim:server("B")
	a.server.services.memory = nil
	b.server.services.memory = nil
	a:join("u_1")
	sim:run(45)
	a:crash()
	b:join("u_1")
	sim:run(200)
	b:leave("u_1")
	sim:run(60)
	return sim:finish()
end

--> A live owner with no beat, cut off from MessagingService: the newcomer must wait for the owner's
--> own fallback write to carry the request, not take a living session for a dead one.
function Beatless.noBeatPartitioned(seed: number, adapter: Adapter.Adapter): Simulation.Report
	const sim = Simulation.new(seed, adapter)
	const a, b = sim:server("A"), sim:server("B")
	a.server.services.memory = nil
	b.server.services.memory = nil
	a:join("u_1")
	sim:run(10)
	sim.world.bus.partitioned.A = true
	b:join("u_1")
	sim:run(200)
	a:leave("u_1")
	b:leave("u_1")
	sim:run(120)
	return sim:finish()
end

--> A release is still retrying when the server shuts down, and the data store is still down when
--> BindToClose runs out of time: the one corner a session's own retries cannot cover, and the reason a
--> server leaves a beat behind (see Upkeep's LAST_BEAT). The player comes back long after the dead
--> server's lease, and the ledger says what the last store held.
function Beatless.stranded(seed: number, adapter: Adapter.Adapter): Simulation.Report
	const sim = Simulation.new(seed, adapter)
	const a, b = sim:server("A"), sim:server("B")
	a:join("u_1")
	-- Play long enough for the final save to hold something.
	sim:run(75)
	sim.world.faults:add({ error = "502: API Services rejected request" })
	a:leave("u_1")
	sim:run(10)
	a:shutdown()
	-- The shutdown deadline (25 s) and the harness's (30 s) pass while the store is down.
	sim:run(60)
	sim.world.faults:clear()
	-- Long past the crashed server's lease, and past its beat's TTL.
	sim:run(700)
	b:join("u_1")
	sim:run(120)
	b:leave("u_1")
	sim:run(60)
	return sim:finish()
end

return Beatless
