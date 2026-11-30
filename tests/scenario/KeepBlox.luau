--!strict
--- KeepBlox in every scenario, held to the guarantees and to bounds that beat the ProfileStore
--- baseline (tests/reference/BASELINE.md) on each weak spot.
const KeepBlox = require("@keepblox")
const KeepBloxAdapter = require("@sim/KeepBloxAdapter")
const Scenarios = require("@sim/Scenarios")
const Spec = require("../Spec")

const SEEDS = 5
const RENEW, DEATH, BACKOFF = KeepBlox.defaults.renew, KeepBlox.defaults.death, KeepBlox.defaults.backoffMax
-- Most play a crash loses when no snapshot covers the session: the fallback write, plus a beat.
const FALLBACK_LOSS = KeepBlox.defaults.renewFallback + KeepBlox.defaults.heartbeat + 1

const function soak(name: string): Scenarios.Soak
	const result = Scenarios.soak(Scenarios.byName[name], KeepBloxAdapter.default, SEEDS)
	Spec.equal(result.violations, {}, `{name}: violations`)
	Spec.equal(result.failures, {}, `{name}: thread failures`)
	return result
end

Spec.test("KeepBlox: hand-overs lose nothing and leave no stale owner", function()
	-- The bound on each open: a live owner hands over within the message's delivery (1-2 s) and a
	-- half-second poll; three servers asking at once take turns (baseline: 5.4 s, and 20 of 60 fail).
	const bounds: { [string]: number } = { rejoin = 2, handoff = 3.05, thirdRequester = 5, outage = 10 }
	for name, bound in bounds do
		const metrics = soak(name).metrics
		Spec.equal(metrics.maxProgressLost, 0, `{name}: progress lost`)
		Spec.equal(metrics.maxStaleSeconds, 0, `{name}: stale seconds`)
		Spec.equal(metrics.failedOpens, 0, `{name}: failed opens`)
		Spec.truthy(metrics.maxOpenSeconds < bound, `{name}: open took {metrics.maxOpenSeconds} s`)
	end
end)

Spec.test("KeepBlox: a crash loses at most one renewal interval (baseline: 287 s)", function()
	const metrics = soak("crash").metrics
	Spec.truthy(metrics.maxProgressLost <= RENEW, `lost {metrics.maxProgressLost} steps`)
	-- The dead owner's lease is watched for `death` seconds, then taken at the next poll.
	Spec.truthy(metrics.maxOpenSeconds <= DEATH + BACKOFF + 1, `open took {metrics.maxOpenSeconds} s`)
	Spec.truthy(metrics.maxOpenSeconds < 46, "faster than the baseline's 46 s")
	-- A dead server is known by its beat standing still for two beats (8 s), looked at again the moment
	-- it could be judged dead.
	Spec.truthy(metrics.maxOpenSeconds < 9.3, `open took {metrics.maxOpenSeconds} s`)
end)

Spec.test("KeepBlox: an owner cut off from messaging hands over at its next renewal (baseline: 244 s stale)", function()
	const metrics = soak("partitioned").metrics
	Spec.equal(metrics.maxStaleSeconds, 0)
	Spec.equal(metrics.maxProgressLost, 0)
	Spec.truthy(metrics.maxOpenSeconds <= RENEW + BACKOFF + 1, `open took {metrics.maxOpenSeconds} s`)
end)

Spec.test("KeepBlox: bad data never blocks the release (baseline: the next server waits 46 s)", function()
	const metrics = soak("poison").metrics
	Spec.truthy(metrics.maxOpenSeconds < 5, `the next server waited {metrics.maxOpenSeconds} s`)
	-- The bad value is repaired in what is stored, so the play around it is kept (baseline: 258 steps).
	Spec.equal(metrics.maxProgressLost, 0)
	Spec.equal(metrics.failedOpens, 0)
end)

Spec.test("KeepBlox: shutdown with 50 players on a slow data store fits the deadline", function()
	const result = soak("shutdown")
	Spec.equal(result.missedShutdowns, 0)
	Spec.truthy(result.maxShutdownSeconds < 10, `shutdown took {result.maxShutdownSeconds} s`)
	Spec.equal(result.metrics.maxProgressLost, 0)
end)

Spec.test(
	"KeepBlox: without MemoryStore, a release the data store refused is stored when another server asks",
	function()
		-- No beat, no snapshot: if the session's play were dropped with the failed release, this is where it
		-- would show. The owner that could not release still holds the session and stores it at the hand-over.
		const result = soak("noBeat")
		Spec.equal(result.metrics.maxProgressLost, 0)
		Spec.equal(result.metrics.failedOpens, 0)
	end
)

Spec.test("KeepBlox: a shutdown during an outage loses at most one beat and meets the deadline", function()
	-- The release keeps retrying, but BindToClose has a deadline: the last beat carries the session, and
	-- the newcomer recovers from it (see Upkeep's LAST_BEAT).
	const result = soak("stranded")
	Spec.equal(result.missedShutdowns, 0)
	Spec.truthy(result.maxShutdownSeconds < 30, `shutdown took {result.maxShutdownSeconds} s`)
	Spec.truthy(
		result.metrics.maxProgressLost <= KeepBlox.defaults.heartbeat,
		`lost {result.metrics.maxProgressLost} steps`
	)
end)

Spec.test("KeepBlox: without MemoryStore, a dead owner whose record is old is taken at once", function()
	-- The record's write time is the service's clock, not another server's: `death` of it is proof
	-- enough, and no load can outlast the 605 s watch the beat used to make unnecessary.
	const metrics = soak("noBeatCrash").metrics
	Spec.equal(metrics.failedOpens, 0, "failed opens")
	Spec.truthy(metrics.maxOpenSeconds < 3, `open took {metrics.maxOpenSeconds} s`)
	Spec.truthy(metrics.maxProgressLost <= FALLBACK_LOSS, `lost {metrics.maxProgressLost} steps`)
end)

Spec.test("KeepBlox: without MemoryStore, a fresh dead owner is taken within noBeatSteal, never locked out", function()
	const metrics = soak("noBeatSoon").metrics
	Spec.equal(metrics.failedOpens, 0, "failed opens")
	const bound = KeepBlox.defaults.noBeatSteal + KeepBlox.defaults.backoffMax + 3
	Spec.truthy(metrics.maxOpenSeconds <= bound, `open took {metrics.maxOpenSeconds} s`)
	Spec.truthy(metrics.maxProgressLost <= FALLBACK_LOSS, `lost {metrics.maxProgressLost} steps`)
end)

Spec.test("KeepBlox: without MemoryStore, a live owner hands over and is not taken for dead", function()
	-- MessagingService is cut off and there is no beat, so only the owner's own fallback write carries
	-- the request. The newcomer must wait for it: taking the key early would end a live session.
	const result = soak("noBeatPartitioned")
	const metrics = result.metrics
	Spec.equal(metrics.maxProgressLost, 0, "progress lost")
	Spec.equal(metrics.maxStaleSeconds, 0, "stale seconds")
	const bound = KeepBlox.defaults.renewFallback + KeepBlox.defaults.heartbeat + KeepBlox.defaults.backoffMax + 3
	Spec.truthy(metrics.maxOpenSeconds <= bound, `open took {metrics.maxOpenSeconds} s`)
end)

Spec.test("KeepBlox: random play with crashes keeps every invariant", function()
	const metrics = soak("soup").metrics
	Spec.truthy(metrics.maxProgressLost <= RENEW, `lost {metrics.maxProgressLost} steps`)
end)

return nil
