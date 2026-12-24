--!strict
--- Sharded failure checks for bench/Large: a 6 MiB random profile committed once, then a partial shard
--- write, a failed manifest commit, a crash after a commit, and a shrink back below the shard
--- threshold. Each must leave the previous (or new) committed data readable byte for byte on another
--- server; unreferenced and old-generation shards stay as documented.
const Delta = require("@keepblox/Delta")
const KeepBlox = require("@keepblox")
const Shards = require("@keepblox/Shards")
const World = require("@fakes/World")

const LargeShards = {}

const OPTIONS: any = {
	compress = { above = 100_000 },
	shard = { above = 3_000_000 },
	config = { renew = 15, death = 35 },
}

const SHARDS_SCOPE = `Profiles/{Shards.SCOPE}`
const MAIN_SCOPE = "Profiles/global"

const function job(world: any, group: string, seconds: number, fn: () -> ()): boolean
	local done = false
	world.scheduler:spawn(function()
		fn()
		done = true
	end, group)
	const deadline = world.scheduler.now + seconds
	while world.scheduler.now < deadline and not done do
		if not world.scheduler:step() then
			break
		end
	end
	return done
end

const function openStore(world: any, name: string): (any, any)
	const server = world:server({ name = name, players = 1 })
	const options: any = { template = { coins = 0, blob = "" }, services = server.services }
	for key, value in OPTIONS do
		options[key] = value
	end
	return server, KeepBlox.store("Profiles", options)
end

const function entry(world: any, scope: string, key: string): any
	const latest = world.backend:latest(scope, key)
	return if latest then latest.value else nil
end

const function start(payload: string): any
	const world = World.new(1)
	const server, store = openStore(world, "A")
	const ok = job(world, "A", 240, function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "baseline load")
		loaded.profile.Data.blob = payload
		assert(loaded.profile:save(), "baseline save")
	end)
	assert(ok, "baseline job finished")
	return { world = world, server = server, store = store, baseline = entry(world, MAIN_SCOPE, "u_1") }
end

const function reload(world: any, expected: string): (boolean, boolean)
	world.faults:clear()
	const _, store = openStore(world, "B")
	local loaded, matches = false, false
	job(world, "B", 240, function()
		const result = store:load("u_1")
		loaded = result.ok
		matches = result.ok and result.profile.Data.blob == expected
		if result.ok then
			result.profile:release()
		end
	end)
	return loaded, matches
end

const function row(scenario: string, saved: boolean, loaded: boolean, matches: boolean, note: string): string
	return `| {scenario} | {if saved then "yes" else "no"} | {if loaded then "yes" else "no"} | {if matches
		then "yes"
		else "no"} | {note} |`
end

--> Markdown rows for the sharded failure table, with the payload and a distinct replacement of it.
function LargeShards.rows(payload: string, changed: string): { string }
	const rows: { string } = {}
	const tag = Delta.fingerprint("u_1")

	-- A shard write fails after the previous one was stored: partial generation left unreferenced.
	const partial = start(payload)
	partial.server.services.guid = function(): string
		return "PARTIALGEN1"
	end
	partial.world.faults:add({
		op = "SetAsync",
		key = `{tag}.PARTIALGEN1.2`,
		server = "A",
		error = "502: shard write failed",
		times = 1,
	})
	local savedPartial: boolean? = nil
	job(partial.world, "A", 120, function()
		const profile = partial.store:profiles().u_1
		profile.Data.blob = changed
		savedPartial = profile:save()
	end)
	const keptManifest = entry(partial.world, MAIN_SCOPE, "u_1").Data.g == partial.baseline.Data.g
	const orphan = partial.world.backend:latest(SHARDS_SCOPE, `{tag}.PARTIALGEN1.1`) ~= nil
	partial.server:crash()
	const loadedPartial, matchedPartial = reload(partial.world, payload)
	table.insert(
		rows,
		row(
			"partial shard write (shard 2 fails)",
			savedPartial == false and keptManifest,
			loadedPartial,
			matchedPartial,
			if orphan then "previous manifest kept; partial shard left as unreferenced garbage" else "no shard written"
		)
	)

	-- The manifest commit fails after the new shards landed: previous manifest and data stay.
	const manifest = start(payload)
	manifest.world.faults:add({
		op = "UpdateAsync",
		key = "u_1",
		server = "A",
		error = "503: manifest commit failed",
		times = 1,
	})
	local savedManifest: boolean? = nil
	job(manifest.world, "A", 120, function()
		const profile = manifest.store:profiles().u_1
		profile.Data.coins = 1
		profile.Data.blob = changed
		savedManifest = profile:save()
	end)
	const manifestKept = entry(manifest.world, MAIN_SCOPE, "u_1").Data.g == manifest.baseline.Data.g
	manifest.server:crash()
	const loadedManifest, matchedManifest = reload(manifest.world, payload)
	table.insert(
		rows,
		row(
			"manifest commit fails after shards",
			savedManifest == false and manifestKept,
			loadedManifest,
			matchedManifest,
			"previous manifest kept; new generation left as unreferenced garbage"
		)
	)

	-- A crash after a successful save: another server loads the new generation; old shards stay.
	const crashed = start(payload)
	local savedCrash: boolean? = nil
	job(crashed.world, "A", 120, function()
		const profile = crashed.store:profiles().u_1
		profile.Data.blob = changed
		savedCrash = profile:save()
	end)
	const newGeneration = entry(crashed.world, MAIN_SCOPE, "u_1").Data.g
	const oldShardKept = crashed.world.backend:latest(SHARDS_SCOPE, `{tag}.{crashed.baseline.Data.g}.1`) ~= nil
	crashed.server:crash()
	const loadedCrash, matchedCrash = reload(crashed.world, changed)
	table.insert(
		rows,
		row(
			"crash after a committed sharded save",
			savedCrash == true and newGeneration ~= crashed.baseline.Data.g,
			loadedCrash,
			matchedCrash,
			if oldShardKept then "new generation loaded; old generation shards kept for versions" else "old shards gone"
		)
	)

	-- Shrinking below the threshold stores one key again; old shards remain for version history.
	const shrunk = start(payload)
	local savedShrink: boolean? = nil
	job(shrunk.world, "A", 120, function()
		const profile = shrunk.store:profiles().u_1
		profile.Data.blob = "small"
		savedShrink = profile:save()
	end)
	const shrunkData = entry(shrunk.world, MAIN_SCOPE, "u_1").Data
	const direct = shrunkData.__KeepBlox == nil and shrunkData.blob == "small"
	const shrinkShardsKept = shrunk.world.backend:latest(SHARDS_SCOPE, `{tag}.{shrunk.baseline.Data.g}.1`) ~= nil
	shrunk.server:crash()
	const loadedShrink, matchedShrink = reload(shrunk.world, "small")
	table.insert(
		rows,
		row(
			"shrinks below the threshold",
			savedShrink == true and direct,
			loadedShrink,
			matchedShrink,
			if shrinkShardsKept then "one key again; old generation shards kept" else "old shards gone"
		)
	)

	return rows
end

return LargeShards
