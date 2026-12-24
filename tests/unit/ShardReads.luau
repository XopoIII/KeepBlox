--!strict
--- Shard reads run together in index order, keep retry/deadline/closing semantics and stay within
--- the DataStore wrapper limit for escaped payloads.
const Delta = require("@keepblox/Delta")
const Encoding = require("@fakes/Encoding")
const KeepBlox = require("@keepblox")
const ShardChunks = require("@keepblox/ShardChunks")
const ShardReads = require("@keepblox/ShardReads")
const Shards = require("@keepblox/Shards")
const Sim = require("./Sim")
const Spec = require("../Spec")
const Validate = require("@keepblox/Validate")
const World = require("@fakes/World")

const function contextFor(server: World.Server): any
	return {
		services = server.services,
		config = { loadTimeout = 20, callTimeout = 5, backoffMin = 0.1, backoffMax = 1 },
		closing = function(): boolean
			return false
		end,
	}
end

Spec.test("ShardReads: chunks are fetched together, in index order, and retries keep their index", function()
	const world = World.new(1)
	const server = world:server({ name = "A", players = 1 })
	const clock = server.services.clock
	const calls: { string } = {}
	local failedOnce = false
	const function getAsync(_: any, key: string): (any, any)
		table.insert(calls, key)
		clock.wait(1)
		if key == "2" and not failedOnce then
			failedOnce = true
			error("502: try again", 0)
		end
		return `value-{key}`, nil
	end
	const store: any = { GetAsync = getAsync }
	const start = world.scheduler.now
	local values: any = nil
	local failure: string? = nil
	local elapsed = 0
	world.scheduler:spawn(function()
		values, failure = ShardReads.fetch(contextFor(server), store, { n = 3 }, function(index: number): string
			return tostring(index)
		end)
		elapsed = world.scheduler.now - start
	end, "A")
	world.scheduler:run(start + 10)
	Spec.equal(failure, nil)
	Spec.equal(values, { "value-1", "value-2", "value-3" })
	Spec.equal(failedOnce, true, "the failing shard was retried")
	Spec.truthy(#calls >= 4, "all three shards were requested")
	Spec.truthy(elapsed < 4, `shards overlap instead of adding their waits ({elapsed})`)
end)

Spec.test("Shards: escaped payload chunks stay under the key limit and reload exactly", function()
	const world = World.new(3)
	const server = world:server({ name = "A", players = 1 })
	const store = KeepBlox.store("Profiles", {
		template = { blob = "" },
		services = server.services,
		shard = { above = 100_000 },
	})
	const payload = string.rep('"\\\n', 1_000_000) -- 3 MB of escapes (JSON expands to about 6 MB)
	Sim.run(world.scheduler, "A", function()
		const first = store:load("u_1")
		assert(first.ok, "loaded")
		first.profile.Data.blob = payload
		Spec.equal(first.profile:save(), true)
		first.profile:release()
		const record = (world.backend:latest("Profiles/global", "u_1") :: any).value
		Spec.truthy(record.Data.n >= 2, "the escaped payload needs several shards")
		for index = 1, record.Data.n do
			const key = `{Delta.fingerprint("u_1")}.{record.Data.g}.{index}`
			const shard = (world.backend:latest(`Profiles/{Shards.SCOPE}`, key) :: any).value
			Spec.truthy(Encoding.size(shard) <= Validate.LIMIT, `shard {index} fits the key limit`)
			Spec.truthy(string.find(shard.s, '"') ~= nil, "the slice is preserved")
		end
		const again = store:load("u_1")
		assert(again.ok, "reloaded")
		Spec.equal(again.profile.Data.blob, payload)
		again.profile:release()
	end, world.scheduler.now + 180)
end)

Spec.test("ShardReads: a failing shard reports its error and index; closing ends the wait", function()
	const world = World.new(2)
	const server = world:server({ name = "A", players = 1 })
	const store: any = {
		GetAsync = function(_: any, key: string): any
			if key == "2" then
				error("502: shard down", 0)
			end
			return `value-{key}`, nil
		end,
	}
	const context = contextFor(server)
	context.config = { loadTimeout = 0.6, callTimeout = 0.25, backoffMin = 0.1, backoffMax = 0.2 }
	local values: any, reason: any, message: any = nil, nil, nil
	world.scheduler:spawn(function()
		values, reason, message = ShardReads.fetch(context, store, { n = 3 }, function(index: number): string
			return tostring(index)
		end)
	end, "A")
	world.scheduler:run(world.scheduler.now + 5)
	Spec.equal(values, nil)
	Spec.equal(reason, "timeout")
	Spec.truthy(string.find(message or "", "shard 2 of 3", 1, true) ~= nil, tostring(message))
	Spec.truthy(string.find(message or "", "502: shard down", 1, true) ~= nil, tostring(message))

	const closingWorld = World.new(4)
	const closingServer = closingWorld:server({ name = "A", players = 1 })
	local closing = false
	const slow: any = {
		GetAsync = function(_: any, key: string): any
			closingServer.services.clock.wait(10)
			return key, nil
		end,
	}
	const closingContext = contextFor(closingServer)
	closingContext.closing = function(): boolean
		return closing
	end
	local stopped = false
	local closeReason: any = nil
	closingWorld.scheduler:spawn(function()
		values, closeReason = ShardReads.fetch(closingContext, slow, { n = 2 }, function(index: number): string
			return tostring(index)
		end)
		stopped = true
	end, "A")
	closingWorld.scheduler:run(closingWorld.scheduler.now + 0.2)
	Spec.equal(stopped, false, "the slow read is still waiting")
	closing = true
	closingWorld.scheduler:run(closingWorld.scheduler.now + 0.2)
	Spec.equal(stopped, true)
	Spec.equal(values, nil)
	Spec.equal(closeReason, "closing")
end)

Spec.test("ShardChunks: empty text, wrapper-fit chunks and UTF-8 boundaries", function()
	Spec.equal(ShardChunks.split("", "g"), { ok = true, chunks = { "" } })
	const split = ShardChunks.split(string.rep("a", 100), "123456789012")
	assert(split.ok, "split succeeds")
	Spec.equal(split.chunks, { string.rep("a", 100) })
	const gen = "123456789012"
	const unicode = ShardChunks.split(string.rep("\u{4E2D}", 1_500_000), gen)
	assert(unicode.ok, "a multibyte payload splits")
	Spec.truthy(#unicode.chunks >= 2, "the multibyte payload needs several shards")
	for index, chunk in unicode.chunks do
		Spec.truthy(utf8.len(chunk) ~= nil, `chunk {index} is valid UTF-8`)
		const wrapper = {
			__KeepBlox = "shard",
			v = 1,
			i = index,
			n = #unicode.chunks,
			g = gen,
			s = chunk,
		}
		Spec.truthy(Encoding.size(wrapper) <= Validate.LIMIT, `chunk {index} fits its wrapper`)
	end
end)

return nil
