--!strict
--!native
--- The walk behind `Validate.check`: it measures a value, builds the JSON text Roblox stores, and
--- refuses what the store would lose or break on. `Validate` holds the public API; this module holds
--- the part that visits every value, so the two stay inside the file-size cap.
export type State = {
	parts: { string },
	count: number,
	--> Parts already joined, a chunk at a time, so the text is built inside the sliced walk and no
	--> frame pays for joining a large profile's text at the end.
	chunks: { string },
	size: number,
	--> The keys down to the value being checked; `depth` of them are current.
	path: { string | number },
	depth: number,
	open: { [any]: boolean },
	root: string,
	--> Values left before the next `pause` call.
	untilPause: number,
	pause: (() -> ())?,
	--> A buffer was seen during the walk.
	hasBuffer: boolean,
	--> Whether the text is built: a profile too large to snapshot is only measured and checked.
	text: boolean,
}

const Encode = {}

--> How many values are checked between two calls of `pause`.
Encode.PAUSE_EVERY = 512

const ESCAPES: { [string]: string } = {
	['"'] = '\\"',
	["\\"] = "\\\\",
	["\b"] = "\\b",
	["\f"] = "\\f",
	["\n"] = "\\n",
	["\r"] = "\\r",
	["\t"] = "\\t",
}

-- Parts joined into one chunk at a time (see State.chunks).
const CHUNK = 4096

-- The wrapper Roblox stores a buffer in, around its base64 text.
const BUFFER_WRAPPER = #'{"m":null,"t":"buffer","base64":""}'

const function escape(char: string): string
	return ESCAPES[char] or string.format("\\u%04x", string.byte(char))
end

const function encodeString(value: string): string
	if string.find(value, '[%c"\\]') == nil then
		return '"' .. value .. '"'
	end
	return '"' .. string.gsub(value, '[%c"\\]', escape) .. '"'
end

const function encodeNumber(value: number): string
	if value == math.floor(value) and value > -2 ^ 53 and value < 2 ^ 53 then
		return string.format("%d", value)
	end
	-- The shortest text that reads back as the same number. The formats are spelled out: building one
	-- per try cost more than the try.
	local text = string.format("%.14g", value)
	if tonumber(text) == value then
		return text
	end
	text = string.format("%.15g", value)
	if tonumber(text) == value then
		return text
	end
	text = string.format("%.16g", value)
	if tonumber(text) == value then
		return text
	end
	return string.format("%.17g", value)
end

-- Throws "<path>: <reason>"; the path is built only here, on the way out.
const function refuse(state: State, reason: string): never
	local text = state.root
	for index = 1, state.depth do
		const key = state.path[index]
		text ..= if type(key) == "number" then `[{key}]` else `.{key}`
	end
	error(`{text}: {reason}`, 0)
end

-- The length of `value` as `encodeString` would write it, without building the text.
const function stringSize(value: string): number
	local extra = 0
	local position = 1
	while true do
		const found = string.find(value, '[%c"\\]', position)
		if found == nil then
			break
		end
		const byte = string.byte(value, found)
		-- A character with a short escape costs one more byte; any other control character is \uXXXX.
		extra += if byte == 8
				or byte == 9
				or byte == 10
				or byte == 12
				or byte == 13
				or byte == 34
				or byte == 92
			then 1
			else 5
		position = found + 1
	end
	return #value + 2 + extra
end

-- Adds one part of the text, and the bytes it costs, flushing a chunk when it is full. A check
-- asked for no text only counts the bytes.
const function put(state: State, part: string, length: number)
	state.size += length
	if not state.text then
		return
	end
	if state.count >= CHUNK then
		table.insert(state.chunks, table.concat(state.parts, "", 1, state.count))
		state.count = 0
	end
	state.count += 1
	state.parts[state.count] = part
end

const function walk(state: State, value: any)
	if state.pause then
		state.untilPause -= 1
		if state.untilPause <= 0 then
			state.untilPause = Encode.PAUSE_EVERY
			state.pause()
		end
	end
	const kind = type(value)
	if kind == "string" then
		if utf8.len(value) == nil then
			refuse(state, "string is not valid UTF-8")
		end
		if state.text then
			const text = encodeString(value)
			put(state, text, #text)
		else
			put(state, "", stringSize(value))
		end
	elseif kind == "number" then
		if value ~= value then
			refuse(state, "NaN cannot be stored")
		elseif value == math.huge or value == -math.huge then
			refuse(state, "infinity cannot be stored")
		end
		if state.text then
			const text = encodeNumber(value)
			put(state, text, #text)
		else
			put(state, "", #encodeNumber(value))
		end
	elseif kind == "boolean" then
		const text = if value then "true" else "false"
		put(state, text, #text)
	elseif kind == "table" then
		if state.open[value] then
			refuse(state, "table contains itself (a cycle)")
		end
		state.open[value] = true
		const depth = state.depth + 1
		state.depth = depth
		const length = #value
		local count = 0
		for _ in value do
			count += 1
		end
		if count == length then
			put(state, "[", 1)
			for index = 1, length do
				if index > 1 then
					put(state, ",", 0)
				end
				state.path[depth] = index
				walk(state, value[index])
			end
			put(state, "]", 1)
			-- The commas between items.
			state.size += if length == 0 then 0 else length - 1
		else
			put(state, "{", 1)
			local entries = 0
			for key, item in value do
				if type(key) ~= "string" then
					state.path[depth] = tostring(key)
					refuse(state, `{type(key)} key in a table that is not an array`)
				end
				state.path[depth] = key
				if utf8.len(key) == nil then
					state.depth = depth - 1
					refuse(state, "a key is not valid UTF-8")
				end
				if entries > 0 then
					put(state, ",", 0)
				end
				-- The key's quotes and the colon after it; the commas are counted below.
				if state.text then
					const name = encodeString(key)
					put(state, name, #name + 1)
				else
					put(state, "", stringSize(key) + 1)
				end
				put(state, ":", 0)
				walk(state, item)
				entries += 1
			end
			put(state, "}", 1)
			-- The commas between entries.
			state.size += if entries == 0 then 0 else entries - 1
		end
		state.depth = depth - 1
		state.open[value] = nil
	elseif typeof(value) == "buffer" then
		-- The text carries the bytes; the size counts the base64 form Roblox stores.
		const size = BUFFER_WRAPPER + 4 * math.ceil(buffer.len(value) / 3)
		if state.text then
			put(state, "buffer:" .. buffer.tostring(value), size)
		else
			put(state, "", size)
		end
		state.hasBuffer = true
	else
		refuse(state, `{typeof(value)} cannot be stored`)
	end
end

Encode.walk = walk

return Encode
