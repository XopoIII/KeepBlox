--!strict
--- Observable store health and counters for `store:metrics()`: bounded duration windows, counts of
--- outcomes and report kinds, profile sizes, a service-health state with hysteresis, and the current
--- DataStore/MemoryStore request budgets. Hot-path work is only counters and a capped ring append.
const Report = require("./Report")
const Services = require("./Services")

export type Percentiles = {
	count: number,
	window: number,
	p50: number?,
	p90: number?,
	p99: number?,
	max: number?,
}

export type HealthState = "healthy" | "degraded" | "outage"

export type Health = {
	state: HealthState,
	recentServiceErrors: number,
	windowSeconds: number,
}

export type Budget = {
	dataStore: { [string]: number },
	memoryStore: { available: boolean, values: { [string]: number }? },
}

export type Snapshot = {
	loads: { total: number, ok: number, failed: number, byReason: { [string]: number } },
	saves: { total: number, stored: number, refused: number, failed: number, lost: number, handOver: number },
	releases: { total: number, released: number, lost: number, failed: number },
	errors: { [string]: number },
	durations: { load: Percentiles, save: Percentiles, release: Percentiles },
	profiles: { open: number, lastSize: number, maxSize: number },
	health: Health,
	budget: Budget,
}

export type Metrics = {
	observe: (self: Metrics, operation: string, outcome: string, duration: number) -> (),
	size: (self: Metrics, bytes: number) -> (),
	error: (self: Metrics, kind: Report.ErrorKind) -> (),
	snapshot: (self: Metrics, services: Services.Services, openProfiles: number) -> Snapshot,
}

const WINDOW_SAMPLES = 256
const HEALTH_WINDOW = 120
const HEALTH_KINDS: { [string]: boolean } = {
	save = true,
	load = true,
	release = true,
	snapshot = true,
	import = true,
}
const REQUEST_TYPES: { string } = {
	"StandardRead",
	"StandardWrite",
	"StandardList",
	"StandardRemove",
	"OrderedRead",
	"OrderedWrite",
	"OrderedList",
	"OrderedRemove",
}

const Metrics = {}

const function percentiles(samples: { number }): Percentiles
	const count = #samples
	if count == 0 then
		return { count = 0, window = WINDOW_SAMPLES, p50 = nil, p90 = nil, p99 = nil, max = nil }
	end
	const sorted = table.clone(samples)
	table.sort(sorted)
	const function at(ratio: number): number
		return sorted[math.clamp(math.ceil(ratio * count), 1, count)]
	end
	return {
		count = count,
		window = WINDOW_SAMPLES,
		p50 = at(0.5),
		p90 = at(0.9),
		p99 = at(0.99),
		max = sorted[count],
	}
end

function Metrics.new(clock: Services.Clock): Metrics
	const durations: { [string]: { number } } = { load = {}, save = {}, release = {} }
	const loads = { total = 0, ok = 0, failed = 0, byReason = {} :: { [string]: number } }
	const saves = { total = 0, stored = 0, refused = 0, failed = 0, lost = 0, handOver = 0 }
	const releases = { total = 0, released = 0, lost = 0, failed = 0 }
	const errors: { [string]: number } = {}
	const serviceFailures: { number } = {}
	local lastSize, maxSize = 0, 0
	local health: HealthState = "healthy"

	const function prune(now: number, failures: { number }): { number }
		const kept = {}
		for _, at in failures do
			if now - at <= HEALTH_WINDOW then
				table.insert(kept, at)
			end
		end
		return kept
	end

	const function notice(): HealthState
		const now = clock.now()
		const kept = prune(now, serviceFailures)
		table.clear(serviceFailures)
		for _, at in kept do
			table.insert(serviceFailures, at)
		end
		while #serviceFailures > 64 do
			table.remove(serviceFailures, 1)
		end
		const count = #serviceFailures
		if count >= 5 or (health == "outage" and count > 2) then
			health = "outage"
		elseif count >= 2 or (health == "degraded" and count >= 1) then
			health = "degraded"
		else
			health = "healthy"
		end
		return health
	end

	const function append(samples: { number }, duration: number)
		if #samples >= WINDOW_SAMPLES then
			table.remove(samples, 1)
		end
		table.insert(samples, duration)
	end

	return {
		observe = function(_: Metrics, operation: string, outcome: string, duration: number)
			if operation == "load" then
				loads.total += 1
				if outcome == "ok" then
					loads.ok += 1
				else
					loads.failed += 1
					loads.byReason[outcome] = (loads.byReason[outcome] or 0) + 1
				end
			elseif operation == "save" then
				saves.total += 1
				if outcome == "stored" then
					saves.stored += 1
				elseif outcome == "refused" then
					saves.refused += 1
				elseif outcome == "failed" then
					saves.failed += 1
				elseif outcome == "lost" then
					saves.lost += 1
				elseif outcome == "handOver" then
					saves.handOver += 1
				end
			elseif operation == "release" then
				releases.total += 1
				if outcome == "released" then
					releases.released += 1
				elseif outcome == "lost" then
					releases.lost += 1
				else
					releases.failed += 1
				end
			end
			const samples = durations[operation]
			if samples then
				append(samples, duration)
			end
		end,
		size = function(_: Metrics, bytes: number)
			lastSize = bytes
			maxSize = math.max(maxSize, bytes)
		end,
		error = function(_: Metrics, kind: Report.ErrorKind)
			errors[kind] = (errors[kind] or 0) + 1
			if HEALTH_KINDS[kind] then
				table.insert(serviceFailures, clock.now())
				if #serviceFailures > 64 then
					table.remove(serviceFailures, 1)
				end
			end
		end,
		snapshot = function(_: Metrics, services: Services.Services, openProfiles: number): Snapshot
			const state = notice()
			const dataBudget: { [string]: number } = {}
			for _, requestType in REQUEST_TYPES do
				const ok, value =
					pcall(services.dataStores.GetRequestBudgetForRequestType, services.dataStores, requestType :: any)
				if ok and type(value) == "number" then
					dataBudget[requestType] = value
				end
			end
			const memoryValues: { [string]: number } = {}
			local memoryAvailable = false
			const memory: any = services.memory
			if memory ~= nil and type(memory.GetRequestBudgetForRequestType) == "function" then
				for _, requestType in REQUEST_TYPES do
					const ok, value = pcall(memory.GetRequestBudgetForRequestType, memory, requestType)
					if ok and type(value) == "number" then
						memoryAvailable = true
						memoryValues[requestType] = value
					end
				end
			end
			const errorCopy = table.clone(errors)
			const reasonCopy = table.clone(loads.byReason)
			return {
				loads = {
					total = loads.total,
					ok = loads.ok,
					failed = loads.failed,
					byReason = reasonCopy,
				},
				saves = {
					total = saves.total,
					stored = saves.stored,
					refused = saves.refused,
					failed = saves.failed,
					lost = saves.lost,
					handOver = saves.handOver,
				},
				releases = {
					total = releases.total,
					released = releases.released,
					lost = releases.lost,
					failed = releases.failed,
				},
				errors = errorCopy,
				durations = {
					load = percentiles(durations.load),
					save = percentiles(durations.save),
					release = percentiles(durations.release),
				},
				profiles = { open = openProfiles, lastSize = lastSize, maxSize = maxSize },
				health = { state = state, recentServiceErrors = #serviceFailures, windowSeconds = HEALTH_WINDOW },
				budget = {
					dataStore = dataBudget,
					memoryStore = {
						available = memoryAvailable,
						values = if memoryAvailable then memoryValues else nil,
					},
				},
			}
		end,
	}
end

return Metrics
