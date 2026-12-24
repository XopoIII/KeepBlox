--!strict
--- Large profiles: what happens when one player's data goes past the DataStore key limit (4 MiB).
--- Runs each library through the same simulator, writes one big string, releases, then loads the key
--- on a second server and checks the string came back. Two 6 MiB payloads: random printable ASCII
--- (which does not compress below the limit) and a long repeated string. Reports saved-or-not, bytes
--- written, requests and errors.
---
---     luneblox run bench/Large
const Adapter = require("@sim/Adapter")
const Encoding = require("@fakes/Encoding")
const KeepBloxAdapter = require("@sim/KeepBloxAdapter")
const LargeShards = require("./LargeShards")
const LyraAdapter = require("./adapters/LyraAdapter")
const ProfileStoreAdapter = require("@sim/ProfileStoreAdapter")
const RobloxEnv = require("@sim/RobloxEnv")
const ScribeAdapter = require("./adapters/ScribeAdapter")
const StrataAdapter = require("./adapters/StrataAdapter")
const World = require("@fakes/World")
const fs = require("@lune/fs")

const NOISE_BYTES = 6_291_456 -- 6 MiB
const REPEAT_BYTES = 6_291_456 -- 6 MiB
const OPEN_TIMEOUT = 120
const SAVE_TIMEOUT = 180

const function noise(): string
	local state = 0x12345678
	const parts = table.create(6144)
	for index = 1, 6144 do
		const chars = table.create(1024)
		for position = 1, 1024 do
			state = bit32.bxor(state, bit32.lshift(state, 13))
			state = bit32.bxor(state, bit32.rshift(state, 17))
			state = bit32.bxor(state, bit32.lshift(state, 5))
			state = bit32.band(state, 0xFFFFFFFF)
			chars[position] = string.char(33 + (state % 94))
		end
		parts[index] = table.concat(chars)
	end
	return table.concat(parts)
end

type Outcome = {
	payload: string,
	bytes: number,
	loaded: boolean,
	matches: boolean,
	releaseDone: boolean,
	written: number,
	reads: number,
	writes: number,
	openSeconds: number,
	errors: number,
	errorText: string?,
}

const function requestCount(spent: { [any]: number }, kind: string): number
	local total = 0
	for name, count in spent do
		if string.find(name, kind, 1, true) ~= nil then
			total += count
		end
	end
	return total
end

--> Runs one job on a server's scheduler until it calls `done` or the deadline passes.
const function settle(scheduler: any, group: string, seconds: number, job: () -> (), done: (() -> boolean)?): boolean
	local finished = false
	scheduler:spawn(function()
		job()
		finished = true
	end, group)
	local deadline = scheduler.now + seconds
	while scheduler.now < deadline and not finished and not (done ~= nil and done()) do
		if not scheduler:step() then
			break
		end
	end
	if not finished and done ~= nil and done() then
		finished = true
	end
	return finished
end

const function run(adapter: Adapter.Adapter, payload: string, size: number, payloadName: string): Outcome
	const world = World.new(1)
	const scheduler = world.scheduler
	local written = 0
	world.backend:observe(function(event)
		if event.writer == "A" then
			written += Encoding.size(event.version.value)
		end
	end)
	const serverA = world:server({ name = "A", players = 1 })
	const envA = RobloxEnv.new(world, serverA)
	local libraryA: Adapter.Library? = nil
	settle(scheduler, "A", 2, function()
		libraryA = adapter.boot(envA)
	end)
	const hooks: Adapter.Hooks = {
		acked = function() end,
		ended = function() end,
		cancelled = function(): boolean
			return false
		end,
	}
	local sessionA: Adapter.Session? = nil
	local openA = settle(scheduler, "A", OPEN_TIMEOUT, function()
		if libraryA then
			sessionA = libraryA.open("u_1", hooks)
		end
	end)
	if openA and sessionA then
		const session = sessionA :: Adapter.Session
		if session.write then
			settle(scheduler, "A", 60, function()
				const write = session.write
				if write then
					write(function(data: any)
						data.blob = payload
					end)
				end
			end)
		else
			(session.data :: any).blob = payload
		end
	end
	local releaseStarted = false
	if sessionA then
		releaseStarted = settle(scheduler, "A", SAVE_TIMEOUT, function()
			(sessionA :: Adapter.Session).release()
		end)
	end
	const readsA = requestCount(serverA.budget.spent, "Read")
	const writesA = requestCount(serverA.budget.spent, "Write")

	const serverB = world:server({ name = "B", players = 1 })
	const envB = RobloxEnv.new(world, serverB)
	local libraryB: Adapter.Library? = nil
	settle(scheduler, "B", 2, function()
		libraryB = adapter.boot(envB)
	end)
	local sessionB: Adapter.Session? = nil
	local openedAt: number? = nil
	const openStart = scheduler.now
	settle(scheduler, "B", OPEN_TIMEOUT, function()
		if libraryB then
			sessionB = libraryB.open("u_1", hooks)
		end
	end, function(): boolean
		return sessionB ~= nil
	end)
	if sessionB ~= nil then
		openedAt = scheduler.now - openStart
	end
	const loaded: any = if sessionB then (sessionB :: Adapter.Session).data else nil
	const matches = loaded ~= nil and loaded.blob == payload
	const failures = scheduler.failures
	return {
		payload = payloadName,
		bytes = size,
		loaded = loaded ~= nil,
		matches = matches,
		releaseDone = releaseStarted,
		written = written,
		reads = readsA,
		writes = writesA,
		openSeconds = openedAt or OPEN_TIMEOUT,
		errors = #failures,
		errorText = if #failures > 0 then failures[1].message else nil,
	}
end

const function megabytes(bytes: number): string
	return string.format("%.1f MiB", bytes / 1048576)
end

const function wrote(count: number): string
	if count >= 1024 * 1024 then
		return string.format("%.1f MiB", count / 1048576)
	end
	return `{count} B`
end

const ADAPTERS: { { name: string, adapter: Adapter.Adapter } } = {
	{ name = "KeepBlox (compress)", adapter = KeepBloxAdapter.with(nil, { compress = { above = 100_000 } }) },
	{
		name = "KeepBlox (compress + shard)",
		adapter = KeepBloxAdapter.with(nil, {
			compress = { above = 100_000 },
			shard = { above = 3_000_000 },
		}),
	},
	{ name = "Lyra", adapter = LyraAdapter },
	{ name = "Scribe", adapter = ScribeAdapter },
	{ name = "Strata", adapter = StrataAdapter },
	{ name = "ProfileStore", adapter = ProfileStoreAdapter },
}

const function main()
	const payloads = {
		{ name = "random", blob = noise(), bytes = NOISE_BYTES },
		{ name = "repeated", blob = string.rep("repeatable data ", 393_216), bytes = REPEAT_BYTES },
	}
	const lines = {
		"# Large profiles",
		"",
		`Generated by \`luneblox run bench/Large\` on {os.date("!%Y-%m-%d")}. One 6 MiB string of random`,
		"printable ASCII (which does not compress below the limit) and one 6 MiB repeated string, written",
		"through each library, released, then loaded on a second server and compared byte for byte.",
		"",
		"| Library | Payload | Stored and read back | Bytes written | Reads | Writes | Open on B (s) | Errors |",
		"|---|---|---|---|---|---|---|---|",
	}
	for _, payload in payloads do
		for _, entry in ADAPTERS do
			const outcome = run(entry.adapter, payload.blob, payload.bytes, payload.name)
			const stored = if outcome.matches
				then "yes"
				elseif outcome.loaded then "no (loaded without it)"
				elseif outcome.releaseDone then "no (not stored)"
				else "no (save did not finish)"
			table.insert(
				lines,
				`| {entry.name} | {megabytes(outcome.bytes)} {outcome.payload} | {stored} | {wrote(outcome.written)} | {outcome.reads} | {outcome.writes} | {string.format(
					"%.1f",
					outcome.openSeconds
				)} | {outcome.errors} |`
			)
			print(`{entry.name} {outcome.payload}: {stored} ({outcome.errorText or "no errors"})`)
		end
	end
	local random = noise()
	table.insert(lines, "")
	table.insert(lines, "## Sharded failure and cleanup checks")
	table.insert(lines, "")
	table.insert(
		lines,
		"KeepBlox with `compress` and `shard` on the 6 MiB random payload: the first save commits, then one"
			.. " failure or crash is injected and a second server loads the key. *Saved as expected* means the"
			.. " save answered as the case requires and the main key was left or committed accordingly."
	)
	table.insert(lines, "")
	table.insert(lines, "| Scenario | Saved as expected | Reloaded on B | Byte for byte | What happened to shards |")
	table.insert(lines, "|---|---|---|---|---|")
	for _, row in LargeShards.rows(random, "Z" .. string.sub(random, 2)) do
		table.insert(lines, row)
		print(`sharded: {row}`)
	end
	fs.writeFile("bench/Large.md", table.concat(lines, "\n") .. "\n")
	print("wrote bench/Large.md")
end

main()

return nil
