--!strict
--- Compressing large profiles, so data past the 4 MB a key may hold still saves (ProfileService#24,
--- ProfileStore#7, DocumentService#112).
---
---     KeepBlox.store("Profiles", { template = TEMPLATE, compress = { above = 1_000_000 } })
---
--- A profile whose data is over `above` bytes is stored as `{ __KeepBlox = "zstd1", z = <buffer> }`: its
--- JSON text compressed with Zstandard. Smaller profiles are stored as they are. The 4 MB limit applies to
--- what is stored, so a compressed profile may be many times larger in memory.
---
--- Off by default, and for a reason: ProfileStore cannot read a compressed profile. Turn it on only when
--- every server runs KeepBlox (it reads both forms, so it can be turned off again at any time). Data
--- holding buffers is never compressed (JSON cannot carry them); it is stored as it is.
const Services = require("./Services")
const Validate = require("./Validate")

export type Options = {
	--> Bytes of data from which a profile is compressed.
	above: number,
	--> Zstandard level 1-22 (default 9). Higher levels store smaller values at more CPU time.
	level: number?,
}

const Codec = {}

const MARK = "zstd1"
--> Zstandard's usual range; level 9 is the library default: much smaller than level 3 for a
--> fraction of the slowest levels' time (bench/Run measures it).
const DEFAULT_LEVEL = 9

Codec.DEFAULT_LEVEL = DEFAULT_LEVEL

--> Checks `options` when a store opens; nil stays nil.
function Codec.options(value: any): Options?
	if value == nil then
		return nil
	end
	assert(type(value) == "table", "KeepBlox: compress must be a table with `above`")
	assert(
		type(value.above) == "number" and value.above > 0,
		"KeepBlox: compress needs `above`, a positive number of bytes"
	)
	if value.level ~= nil then
		assert(
			type(value.level) == "number"
				and value.level == math.floor(value.level)
				and value.level >= 1
				and value.level <= 22,
			"KeepBlox: compress.level must be a whole number from 1 to 22"
		)
	end
	return { above = value.above, level = value.level }
end

--> Whether `data` is a compressed profile.
function Codec.packed(data: any): boolean
	return type(data) == "table" and data.__KeepBlox == MARK and typeof(data.z) == "buffer"
end

--> The data `stored` holds: unpacked when compressed, as it is otherwise.
function Codec.unpack(codec: Services.Codec?, stored: any): any
	if type(stored) == "table" and stored.__KeepBlox == "shards" then
		error("KeepBlox: this profile is sharded, and this server does not enable sharding", 0)
	end
	if not Codec.packed(stored) then
		return stored
	end
	assert(codec, "KeepBlox: this profile is compressed, and this server cannot decompress")
	return codec.decode(codec.decompress(stored.z))
end

--> What to store for `data` whose check is `encoded`: the data, or its compressed form. Nil and the
--> reason when it cannot be stored either way. The check knows the size and whether a buffer rules
--> compression out, so packing costs no second walk of the data.
function Codec.pack(codec: Services.Codec?, options: Options?, data: any, encoded: Validate.Encoded): (any, string?)
	local size = encoded.size
	if options == nil or size <= options.above or codec == nil or encoded.hasBuffer then
		if size > Validate.LIMIT then
			return nil, `Data: about {size} bytes, over the {Validate.LIMIT} byte limit`
		end
		return data, nil
	end
	-- The check built the JSON text already, and a profile holding a buffer is never compressed, so
	-- the text is valid JSON: compress it rather than encoding the whole profile a second time.
	const packed =
		{ __KeepBlox = MARK, z = codec.compress(encoded.text or codec.encode(data), options.level or DEFAULT_LEVEL) }
	const checked = Validate.check(packed, "Data")
	if checked == nil then
		return nil, `Data: about {size} bytes, still over the {Validate.LIMIT} byte limit when compressed`
	end
	return packed, nil
end

return Codec
