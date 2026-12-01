--!strict
--!native
--- Checks a value before it is written, and encodes it.
---
--- A data store rejects the whole write for one value it cannot encode: one broken string would fail
--- every save of the session and lose all of it (the "poison" scenario). Other shapes it changes without
--- a word (measured live, 2026-09-30): `{1, 2, x = 3}` is stored as `{1, 2}`, keys past a hole are
--- dropped, number keys of a dictionary become strings; and it keeps NaN, which breaks every sum. So
--- everything is checked here first, and a refusal names the exact path: `Data.inventory[12].name:
--- string is not valid UTF-8`. The last good save stays; nothing is written.
---
--- Refused (per https://create.roblox.com/docs/cloud-services/data-stores/versioning-listing-and-caching):
--- - NaN and infinities;
--- - strings and keys that are not valid UTF-8;
--- - tables that are neither an array (keys 1..n, no holes) nor a dictionary of string keys;
--- - cycles;
--- - functions, threads, userdata, Instances and other engine types.
---
--- The encoding serves to spot unchanged data and skip the write, so it is built for speed. It runs on
--- every renewal (bench/Run.luau holds its budget), and it is compiled natively. Dictionary keys come
--- in iteration order, which is stable for a table that did not change; a reordered but equal table at
--- worst costs one extra write. `size` estimates the stored JSON length the 4 MB limit applies to.
const Encode = require("./ValidateEncode")
const Services = require("./Services")

export type Encoded = {
	--> Equal texts mean equal data. Nil when the check was asked for no text, which a profile too
	--> large to snapshot does not need: it is compared against the last stored copy instead.
	text: string?,
	--> The estimated stored size in bytes (JSON; a buffer as its base64 text).
	size: number,
	--> The data holds a buffer somewhere, so it cannot be compressed (JSON cannot carry one).
	hasBuffer: boolean,
}

-- The most CPU time one check spends before it lets a frame pass.
const SLICE_SECONDS = 0.002

const Validate = {}

--> The data store's value limit, in bytes of JSON.
Validate.LIMIT = 4_194_304

-- Only for a refusal: follows the biggest field down while it holds most of its parent's size, so
-- the error says what grew (" (most of it: Data.log, 4100000 bytes)").
const function largest(value: any, root: string, size: number): string
	local path = root
	local current = value
	local currentSize = size
	for _ = 1, 8 do
		if type(current) ~= "table" then
			break
		end
		local bestKey: any = nil
		local bestSize = 0
		for key, item in current do
			const encoded = Validate.check(item, "", math.huge)
			const itemSize = if encoded then encoded.size else 0
			if itemSize > bestSize then
				bestKey, bestSize = key, itemSize
			end
		end
		if bestKey == nil or bestSize * 2 < currentSize then
			break
		end
		path ..= if type(bestKey) == "number" then `[{bestKey}]` else `.{bestKey}`
		current, currentSize = current[bestKey], bestSize
	end
	return if path == root then "" else ` (most of it: {path}, {currentSize} bytes)`
end

--> A `pause` for `check` that lets a frame pass after every `SLICE_SECONDS` of CPU time, so a large
--> profile is checked over several frames and never stalls one.
function Validate.slicer(clock: Services.Clock): () -> ()
	local started = os.clock()
	return function()
		if os.clock() - started >= SLICE_SECONDS then
			clock.wait()
			started = os.clock()
		end
	end
end

--> Checks `value` and encodes it; `root` names it in errors ("Data"). Returns the encoding, or nil and
--> the reason, with the path of the first bad value. Refuses anything over `limit` bytes. `pause`, if
--> given, is called every few hundred values: a caller that yields there spreads the work over frames.
--> The value must then not change meanwhile, so check a copy. `text = false` measures and checks the
--> value without building the text, for a profile compared against its last stored copy instead.
function Validate.check(
	value: any,
	root: string,
	limit: number?,
	pause: (() -> ())?,
	text: boolean?
): (Encoded?, string?)
	const wanted = text ~= false
	const state: Encode.State = {
		parts = {},
		count = 0,
		chunks = {},
		size = 0,
		path = {},
		depth = 0,
		open = {},
		root = root,
		untilPause = Encode.PAUSE_EVERY,
		pause = pause,
		hasBuffer = false,
		text = wanted,
	}
	const ok, problem = pcall(Encode.walk, state, value)
	if not ok then
		return nil, tostring(problem)
	end
	const cap = limit or Validate.LIMIT
	if state.size > cap then
		return nil, `{root}: about {state.size} bytes, over the {cap} byte limit{largest(value, root, state.size)}`
	end
	local encoded: string? = nil
	if wanted then
		const chunks = state.chunks
		if state.count > 0 then
			table.insert(chunks, table.concat(state.parts, "", 1, state.count))
		end
		encoded = table.concat(chunks, "")
	end
	return { text = encoded, size = state.size, hasBuffer = state.hasBuffer }, nil
end

return Validate
