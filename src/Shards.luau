--!strict
--- Sharding profiles too large for one data store key (Lyra's answer to the 4 MB ceiling, kept
--- strictly opt-in). A profile over `above` bytes is serialized as JSON and split across immutable
--- chunk keys in a scope of its own, `"<store>/__KeepBlox_shards"`; the main key's `Data` becomes a
--- small manifest `{ __KeepBlox = "shards", v = 1, n = count, g = generation, z = textLength }`.
---
---     KeepBlox.store("Profiles", { template = TEMPLATE, shard = { above = 3_000_000 } })
---
--- Compatibility: a KeepBlox without `shard` refuses to load a manifest ("sharded"), and ProfileStore
--- sees only the manifest table it does not understand, so turn this on only when every server runs
--- KeepBlox. Old generations are left in place because versions of the main key point at them
--- (`versions`, `readVersion`, `restore`); the space they take is the price of keeping history.
---
--- Writes put every shard first and commit the main key's manifest last, through the session lock.
--- A crash or failed shard write leaves the previous manifest and its shards untouched; unreferenced
--- new shards are harmless garbage.
local Call = require("./Call")
const Codec = require("./Codec")
const Delta = require("./Delta")
const Services = require("./Services")
const ShardChunks = require("./ShardChunks")
const ShardReads = require("./ShardReads")
const Validate = require("./Validate")

export type Options = {
	--> JSON bytes of data from which a profile is sharded.
	above: number,
}

const MARK = "shards"
const SHARD_MARK = "shard"
const VERSION = 1
const SCOPE = "__KeepBlox_shards"

const Shards = {}

Shards.SCOPE = SCOPE

--> The checked `shard` option: nil, or `{ above = positive number }`.
function Shards.options(value: any): Options?
	if value == nil then
		return nil
	end
	assert(type(value) == "table", "KeepBlox: shard must be a table with `above`")
	assert(
		type(value.above) == "number" and value.above > 0,
		"KeepBlox: shard needs `above`, a positive number of bytes"
	)
	return { above = value.above }
end

--> Whether `data` is a sharded profile's manifest.
function Shards.marker(data: any): boolean
	return type(data) == "table" and data.__KeepBlox == MARK
end

const function keyTag(key: string): string
	return Delta.fingerprint(key)
end

const function generation(context: any): string
	const raw = string.gsub(context.services.guid(), "[^%w]", "")
	return string.sub(raw, 1, 12)
end

const function shardKey(key: string, gen: string, index: number): string
	return `{keyTag(key)}.{gen}.{index}`
end

const function storeOf(context: any): Services.DataStore
	return context.services.dataStores:GetDataStore(context.storeName, SCOPE)
end

--> Writes `data` as shards and returns its manifest, or nil, a problem and whether it was a
--> transient data store failure (true) rather than a refusal/encoding failure (false).
function Shards.write(context: any, key: string, data: any): (any?, string?, boolean?)
	const codec = context.services.codec :: Services.Codec?
	if codec == nil then
		return nil, "sharding needs the engine's codec", false
	end
	const encoded, text = pcall(codec.encode, data)
	if not encoded then
		return nil, `the profile could not be encoded for sharding: {text}`, false
	end
	if type(text) ~= "string" then
		return nil, "the profile could not be encoded for sharding", false
	end
	const gen = generation(context)
	const split = ShardChunks.split(text, gen)
	if not split.ok then
		return nil, split.error, false
	end
	const chunks = split.chunks
	const store = storeOf(context)
	const clock = context.services.clock
	const timeout = context.config.callTimeout
	for index, chunk in chunks do
		const value = {
			__KeepBlox = SHARD_MARK,
			v = VERSION,
			i = index,
			n = #chunks,
			g = gen,
			s = chunk,
		}
		const ok, err = Call.run(clock, timeout, store.SetAsync, store, shardKey(key, gen, index), value)
		if not ok then
			return nil, `shard {index} of {#chunks} could not be written: {err}`, true
		end
	end
	return { __KeepBlox = MARK, v = VERSION, n = #chunks, g = gen, z = #text }, nil, false
end

--> Reads `stored` through the shard scope when it is a manifest; anything else is returned as it
--> was. On failure returns nil, a load reason ("sharded", "shard", "timeout" or "closing") and a
--> message.
function Shards.read(context: any, key: string, stored: any): (any?, string?, string?)
	if not Shards.marker(stored) then
		return stored, nil, nil
	end
	if context.shard == nil then
		return nil, "sharded", "this profile is sharded, and this store does not enable sharding"
	end
	const codec = context.services.codec :: Services.Codec?
	if codec == nil then
		return nil, "sharded", "this profile is sharded, and these services cannot decode it"
	end
	const manifest = stored :: any
	if
		manifest.v ~= VERSION
		or type(manifest.n) ~= "number"
		or manifest.n < 1
		or manifest.n ~= math.floor(manifest.n)
		or type(manifest.g) ~= "string"
		or #manifest.g == 0
		or type(manifest.z) ~= "number"
	then
		return nil, "shard", "the sharded profile has an unreadable manifest"
	end
	const store = storeOf(context)
	const values, failure, failureMessage = ShardReads.fetch(context, store, manifest, function(index: number): string
		return shardKey(key, manifest.g, index)
	end)
	if failure ~= nil or values == nil then
		return nil, failure or "timeout", failureMessage
	end
	const chunks = {}
	for index = 1, manifest.n do
		const value = values[index]
		if
			type(value) ~= "table"
			or value.__KeepBlox ~= SHARD_MARK
			or value.v ~= VERSION
			or value.i ~= index
			or value.n ~= manifest.n
			or value.g ~= manifest.g
			or type(value.s) ~= "string"
		then
			return nil, "shard", `shard {index} of {manifest.n} is missing or does not match the manifest`
		end
		chunks[index] = value.s
	end
	const text = table.concat(chunks)
	if #text ~= manifest.z then
		return nil, "shard", "the profile's shards do not add up to the manifest size"
	end
	const decoded, value = pcall(codec.decode, text)
	if not decoded then
		return nil, "shard", `the sharded profile could not be decoded: {value}`
	end
	return value, nil, nil
end

--> What one write puts in the main key, or nil, a problem and whether writing it failed
--> transiently. When both options are set, compression is tried first; if the compressed value
--> fits one key it is used, otherwise the raw data is sharded.
function Shards.pack(
	context: any,
	key: string,
	data: any,
	encoded: Validate.Encoded,
	compress: Codec.Options?
): (any?, string?, boolean?)
	const options = context.shard :: Options?
	if options ~= nil and (encoded.size > options.above or encoded.size > Validate.LIMIT) then
		if compress ~= nil and encoded.size > compress.above then
			const packed = Codec.pack(context.services.codec, compress, data, encoded)
			if packed ~= nil then
				return packed, nil, false
			end
		end
		return Shards.write(context, key, data)
	end
	const packed, problem = Codec.pack(context.services.codec, compress, data, encoded)
	return packed, problem, false
end

return Shards
