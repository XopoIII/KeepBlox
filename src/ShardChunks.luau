--!strict
--- Splits sharded profile JSON text into slices that each fit one DataStore key, using the exact
--- serialized-size check (`Validate`) on the shard wrapper rather than a fixed raw byte count. A
--- 6 MiB random profile becomes two slices instead of five; escaped text shrinks the slice as needed
--- so every wrapper stays under the 4 MB limit.
const Validate = require("./Validate")

export type Result = { ok: true, chunks: { string } } | { ok: false, error: string }

const SHARD_MARK = "shard"
const VERSION = 1
const MARGIN = 64

const ShardChunks = {}

-- A conservative wrapper for size measurement: larger `i`/`n` than any real manifest and the
-- generation's real length.
const function probe(gen: string, chunk: string): any
	return {
		__KeepBlox = SHARD_MARK,
		v = VERSION,
		i = 999_999_999,
		n = 999_999_999,
		g = gen,
		s = chunk,
	}
end

const function ending(text: string, position: number, stop: number): number
	local cut = stop
	while cut > position and cut < #text do
		const following = string.byte(text, cut + 1)
		if following < 0x80 or following >= 0xC0 then
			break
		end
		cut -= 1
	end
	return cut
end

--> Slices `text` into chunks whose shard wrappers fit a key; an error when the text cannot be
--> measured for sharding.
function ShardChunks.split(text: string, gen: string): Result
	if #text == 0 then
		return { ok = true, chunks = { "" } }
	end
	const chunks: { string } = {}
	local position = 1
	while position <= #text do
		local stop = math.min(#text, position + Validate.LIMIT - 1)
		while true do
			stop = ending(text, position, stop)
			const chunk = string.sub(text, position, stop)
			const measured = Validate.check(probe(gen, chunk), "Data", math.huge)
			if measured == nil then
				return { ok = false, error = "the profile text is not valid UTF-8" }
			end
			if measured.size <= Validate.LIMIT - MARGIN then
				if utf8.len(chunk) == nil then
					return { ok = false, error = "the profile text is not valid UTF-8" }
				end
				table.insert(chunks, chunk)
				position = stop + 1
				break
			end
			const length = stop - position + 1
			const target = math.max(1, math.floor(length * (Validate.LIMIT - MARGIN) / measured.size * 0.99))
			if stop == position then
				return { ok = false, error = "the profile text could not be split under the data store limit" }
			elseif target >= length then
				stop -= 1
			else
				stop = position + target - 1
			end
		end
	end
	return { ok = true, chunks = chunks }
end

return ShardChunks
