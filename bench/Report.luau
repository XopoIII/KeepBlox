--!strict
--- Runs every library through every scenario and the cost measurements, and writes bench/Benchmarks.md.
---
--- The libraries games use today are the tables' body. A library that is none of that yet, but is
--- worth measuring (one ModuleScript, no release, no package), is marked `field = false` and reported
--- under *Measured separately*, with the same scenarios and seeds.
---
---     luneblox run bench/download        (once: the rivals)
---     luneblox run bench/Report [seeds]  (default 20)
const Cost = require("./Cost")
const KeepBloxAdapter = require("@sim/KeepBloxAdapter")
const Rival = require("./adapters/Rival")
const Scenarios = require("@sim/Scenarios")
const fs = require("@lune/fs")
const process = require("@lune/process")

--> Generates bench/Large.md first; its table is included below.
require("./Large")

const ORDER = {
	"rejoin",
	"handoff",
	"crash",
	"partitioned",
	"thirdRequester",
	"shutdown",
	"outage",
	"stranded",
	"poison",
	"soup",
}
const TYPES = { "StandardRead", "StandardWrite", "OrderedRead", "OrderedWrite", "OrderedList" }

--> `field = false`: measured apart from the libraries games use today, under *Measured separately*.
type Entry = { adapter: any, version: string, field: boolean? }

const LIBRARIES: { Entry } = {
	{ adapter = KeepBloxAdapter.default, version = "this branch" },
	{ adapter = require("@sim/ProfileStoreAdapter"), version = "1.0.3 (vendored, tests/reference)" },
	{ adapter = require("./adapters/ScribeAdapter"), version = Rival.version("Scribe") },
	{ adapter = require("./adapters/LyraAdapter"), version = Rival.version("Lyra") },
	{ adapter = require("./adapters/ProfileServiceAdapter"), version = Rival.version("ProfileService") },
	{ adapter = require("./adapters/DocumentServiceAdapter"), version = Rival.version("DocumentService") },
	{ adapter = require("./adapters/LapisAdapter"), version = Rival.version("Lapis") },
	{ adapter = require("./adapters/DataStore2Adapter"), version = Rival.version("DataStore2") },
	{
		adapter = require("./adapters/SuphiAdapter"),
		version = "Creator Store 11671168253 (vendored, tests/reference/Suphi)",
	},
	{ adapter = require("./adapters/BareAdapter"), version = "GetAsync / SetAsync, as the Roblox guides teach" },
	{ adapter = require("./adapters/CarryAdapter"), version = Rival.version("Carry"), field = false },
	{ adapter = require("./adapters/StrataAdapter"), version = Rival.version("Strata"), field = false },
}

const seeds = tonumber(process.args[1]) or 20
const out: { string } = {}
const function line(text: string?)
	table.insert(out, text or "")
end
const function fixed(value: number): string
	return string.format("%.1f", value)
end

type Row = { name: string, field: boolean, soaks: { [string]: Scenarios.Soak } }
const rows: { Row } = {}
for _, entry in LIBRARIES do
	const soaks = {}
	for _, name in ORDER do
		soaks[name] = Scenarios.soak(Scenarios.byName[name], entry.adapter, seeds)
	end
	const field = entry.field ~= false
	table.insert(rows, { name = entry.adapter.name, field = field, soaks = soaks })
	print(`{entry.adapter.name}: scenarios done`)
end

const function rowsOf(field: boolean): { Row }
	const chosen = {}
	for _, row in rows do
		if row.field == field then
			table.insert(chosen, row)
		end
	end
	return chosen
end

const function entriesOf(field: boolean): { Entry }
	const chosen = {}
	for _, entry in LIBRARIES do
		if (entry.field ~= false) == field then
			table.insert(chosen, entry)
		end
	end
	return chosen
end

const function safetyTable(chosen: { Row })
	line(`Worst case over seeds 1-{seeds} for each scenario.`)
	line()
	line(
		"| Library | Violations | Crash: progress lost (steps) | Longest stale owner (s) | Slowest open (s) | Failed opens | Library errors |"
	)
	line("|---|---|---|---|---|---|---|")
	for _, row in chosen do
		local violations, stale, slowest, failed, total, errors = 0, 0, 0, 0, 0, 0
		for _, soak in row.soaks do
			violations += #soak.violations
			stale = math.max(stale, soak.metrics.maxStaleSeconds)
			slowest = math.max(slowest, soak.metrics.maxOpenSeconds)
			failed += soak.metrics.failedOpens
			total += soak.metrics.opens + soak.metrics.failedOpens
			errors += #soak.failures
		end
		const crash = row.soaks.crash.metrics
		-- A library that locks the player out after a crash loses nothing on paper: say so in the cell.
		const lockedOut = if crash.failedOpens > 0
			then ` (player locked out: {crash.failedOpens} of {crash.opens + crash.failedOpens} rejoins)`
			else ""
		line(
			`| {row.name} | {violations} | {crash.maxProgressLost}{lockedOut} | {fixed(stale)} | {fixed(slowest)} | {failed} of {total} | {errors} |`
		)
	end
end

const function costTable(chosen: { Entry })
	line("Requests per player per hour of play (20 players, one hour), and 50 players joining one server at once.")
	line()
	line(
		"| Library | Read | Write | Ordered read | Ordered write | Ordered list | Publishes | MemoryStore units | Join storm p50 / p99 / max (s) | Storm failures |"
	)
	line("|---|---|---|---|---|---|---|---|---|---|")
	for _, entry in chosen do
		const hour = Cost.hour(entry.adapter, 1)
		const storm = Cost.storm(entry.adapter, 1)
		const cells = {}
		for _, requestType in TYPES do
			table.insert(cells, fixed(hour.perPlayerHour[requestType] or 0))
		end
		line(
			`| {entry.adapter.name} | {table.concat(cells, " | ")} | {fixed(hour.publishes)} | {fixed(hour.memory)} | {fixed(
				storm.p50
			)} / {fixed(storm.p99)} / {fixed(storm.max)} | {storm.failed} of {storm.total} |`
		)
		print(`{entry.adapter.name}: cost done`)
	end
end

const function scenarioTables(chosen: { Row })
	for _, row in chosen do
		line()
		line(`### {row.name}`)
		line()
		line(
			"| Scenario | Progress lost (steps) | Stale owner (s) | Slowest open (s) | Failed opens | Shutdown (s) | Violations | Library errors |"
		)
		line("|---|---|---|---|---|---|---|---|")
		for _, name in ORDER do
			const soak = row.soaks[name]
			const m = soak.metrics
			const kinds: { [string]: number } = {}
			for _, violation in soak.violations do
				kinds[violation.invariant] = (kinds[violation.invariant] or 0) + 1
			end
			const listed = {}
			for kind, count in kinds do
				table.insert(listed, `{kind} x{count}`)
			end
			table.sort(listed)
			line(
				`| {name} | {m.maxProgressLost} | {fixed(m.maxStaleSeconds)} | {fixed(m.maxOpenSeconds)} | {m.failedOpens} of {m.opens + m.failedOpens} | {if soak.maxShutdownSeconds
						> 0
					then fixed(soak.maxShutdownSeconds)
					else "-"} | {if #listed == 0 then "none" else table.concat(listed, ", ")} | {#soak.failures} |`
			)
		end
	end
end

line("# Benchmarks: KeepBlox and the libraries games use today")
line()
line(`Generated by \`luneblox run bench/Report {seeds}\` on {os.date("!%Y-%m-%d")}. Every library runs unmodified`)
line("in the same simulator (tests/sim): the same fakes of DataStore, MessagingService and the engine, the")
line("same players, the same faults, and the same seeds. See Methodology below.")
line()
line("## Data safety")
line()
safetyTable(rowsOf(true))
line()
line("## Cost")
line()
costTable(entriesOf(true))
line()
line("## Every scenario")
scenarioTables(rowsOf(true))

const apart = rowsOf(false)
if #apart > 0 then
	line()
	line("## Measured separately")
	line()
	line("Not part of the field above: projects that are not packages games can install and adopt today.")
	line("They are measured the same way, with the same scenarios and seeds. Carry is one ModuleScript with")
	line("no release or package; Strata ships a released `.rbxm` and is a typed replication layer over")
	line("ProfileStore, so its storage figures are ProfileStore's.")
	line()
	line("### Data safety")
	line()
	safetyTable(apart)
	line()
	line("### Cost")
	line()
	costTable(entriesOf(false))
	line()
	line("### Every scenario")
	scenarioTables(apart)
end

if fs.isFile("bench/Large.md") then
	line()
	const largeText = fs.readFile("bench/Large.md")
	const body = string.gsub(largeText, "^# Large profiles[^\n]*\n+", "", 1)
	line("## Large profiles")
	line()
	line(body)
end

line()
line("## Versions")
line()
for _, entry in LIBRARIES do
	line(`- {entry.adapter.name}: {entry.version}`)
end
line()
line(fs.readFile("bench/METHODOLOGY.md"))
fs.writeFile("bench/Benchmarks.md", table.concat(out, "\n"))
print("wrote bench/Benchmarks.md")
