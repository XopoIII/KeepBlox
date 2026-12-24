--!strict
--- Reading Lyra's storage (see Importers.Lyra):
--- - the record lives in DataStore `lyra/records/<name>` under the user id key, as
---   `{ appliedMigrations, file, orphanedFiles }`;
--- - a direct file holds `data`; a large file holds `{ shard = <id>, count = <n> }` and its chunks
---   are in `lyra/shards/<name>` under `<id>-<index>`, each a JSON-encoded buffer of JSON text;
--- - the file data is a transaction envelope `{ committedData, txId?, txPatch? }`; a non-nil
---   `txId` is resolved through the marker in `lyra/tx/<name>`: absent means committed (the JSON
---   patch applies), present (`false`) means in progress or rolled back (committedData stands);
--- - Lyra's lock is a MemoryStore HashMap entry in `lyra/locks/<name>`; while it is there the old
---   library owns the key.
const Record = require("./Record")
const Services = require("./Services")

export type Bundle = {
	__lyra: true,
	locked: boolean,
	invalid: boolean,
	data: any,
}

const ImportLyra = {}

const function bundle(locked: boolean, data: any): Bundle
	return { __lyra = true, locked = locked, invalid = data == nil, data = data }
end

-- JSON pointer decoding: ~1 -> "/", ~0 -> "~".
const function parsePointer(path: string): { string }
	if path == "" then
		return {}
	end
	if string.sub(path, 1, 1) ~= "/" then
		error("invalid JSON pointer", 0)
	end
	const segments = string.split(string.sub(path, 2), "/")
	for index, segment in segments do
		segments[index] = string.gsub(string.gsub(segment, "~1", "/"), "~0", "~")
	end
	return segments
end

const function isArray(value: any): boolean
	if type(value) ~= "table" then
		return false
	end
	local count, sum = 0, 0
	for key in value do
		if type(key) ~= "number" or key % 1 ~= 0 or key < 1 then
			return false
		end
		count += 1
		sum += key
	end
	return count == 0 or sum == count * (count + 1) / 2
end

const function arrayIndex(key: string, length: number): number
	if key == "-" then
		return length + 1
	end
	local number = tonumber(key)
	if number == nil or number < 0 or number % 1 ~= 0 or tostring(number) ~= key then
		error(`invalid array index '{key}'`, 0)
	end
	return number + 1
end

const function operation(doc: any, op: any): any
	if type(op) ~= "table" or type(op.op) ~= "string" or type(op.path) ~= "string" then
		error("invalid patch operation", 0)
	end
	const segments = parsePointer(op.path)
	if op.op == "remove" then
		if #segments == 0 then
			return nil
		end
	elseif op.op ~= "add" and op.op ~= "replace" then
		error(`unknown patch operation '{op.op}'`, 0)
	end
	if #segments == 0 then
		return Record.copy(op.value)
	end
	const key = segments[#segments]
	local parent = doc
	for index = 1, #segments - 1 do
		const segment = segments[index]
		if type(parent) ~= "table" then
			error("patch path through a non-table", 0)
		end
		local nextValue
		if isArray(parent) then
			const position = arrayIndex(segment, #parent)
			if position > #parent then
				error("patch path index out of bounds", 0)
			end
			nextValue = parent[position]
		else
			nextValue = parent[segment]
		end
		if type(nextValue) ~= "table" then
			error("patch path through a missing or non-table value", 0)
		end
		parent = nextValue
	end
	if type(parent) ~= "table" then
		error("patch target is not a table", 0)
	end
	if op.op == "remove" then
		if isArray(parent) then
			const position = arrayIndex(key, #parent)
			if position > #parent then
				error("remove index out of bounds", 0)
			end
			table.remove(parent, position)
		else
			if parent[key] == nil then
				error("remove of a missing key", 0)
			end
			parent[key] = nil
		end
	elseif isArray(parent) and (key == "-" or tonumber(key) ~= nil) then
		const position = arrayIndex(key, #parent)
		if op.op == "add" then
			if position > #parent + 1 then
				error("add index out of bounds", 0)
			end
			table.insert(parent, position, Record.copy(op.value))
		else
			if position > #parent then
				error("replace index out of bounds", 0)
			end
			parent[position] = Record.copy(op.value)
		end
	else
		if op.op == "replace" and parent[key] == nil then
			error("replace of a missing key", 0)
		end
		parent[key] = Record.copy(op.value)
	end
	return doc
end

const function patched(doc: any, patch: any): (boolean, any)
	if type(patch) ~= "table" then
		return false, nil
	end
	local current = Record.copy(doc)
	for _, op in patch do
		const ok, result = pcall(operation, current, op)
		if not ok then
			return false, nil
		end
		current = result
	end
	return true, current
end

--> Reads the file a record points at: direct or through shards. Nil when unreadable.
const function readFile(services: Services.Services, store: string, file: any): any
	if type(file) ~= "table" then
		return nil
	end
	if file.shard ~= nil then
		if type(file.shard) ~= "string" or type(file.count) ~= "number" or file.count < 1 then
			return nil
		end
		const codec = services.codec
		if codec == nil then
			return nil
		end
		const shardStore = services.dataStores:GetDataStore(`lyra/shards/{store}`)
		const parts = {}
		for index = 1, file.count do
			const shard = shardStore:GetAsync(`{file.shard}-{index}`, false)
			if type(shard) ~= "string" then
				return nil
			end
			parts[index] = shard
		end
		const decoded, packed = pcall(codec.decode, table.concat(parts))
		if not decoded or type(packed) ~= "buffer" then
			return nil
		end
		const parsed, value = pcall(codec.decode, buffer.tostring(packed))
		if not parsed then
			return nil
		end
		return value
	end
	return if file.data ~= nil then file.data else nil
end

--> The stored profile for `key`, or nil when Lyra has no record for it. Shapes a value this
--> reader cannot understand (missing shard, bad patch, truncated envelope) as `invalid`.
function ImportLyra.fetch(
	store: string,
	keyOf: (key: string) -> string
): (Services.Services, string) -> (any, Services.KeyInfo?)
	return function(services: Services.Services, key: string): (any, Services.KeyInfo?)
		const lyraKey = keyOf(key)
		const record, info = services.dataStores:GetDataStore(`lyra/records/{store}`):GetAsync(lyraKey, false)
		if record == nil then
			return nil, nil
		end
		local locked = false
		const memory: any = services.memory
		if memory ~= nil and type(memory.GetHashMap) == "function" then
			const getHashMap: any = memory.GetHashMap
			const locks: any = getHashMap(memory, `lyra/locks/{store}`)
			locked = locks:GetAsync(lyraKey) ~= nil
		end
		if type(record) ~= "table" or type(record.file) ~= "table" then
			return { __lyra = true, locked = locked, invalid = true, data = nil }, info
		end
		const envelope = readFile(services, store, record.file)
		if type(envelope) ~= "table" or envelope.committedData == nil then
			return bundle(locked, nil), info
		end
		local data = envelope.committedData
		const txId = envelope.txId
		if txId ~= nil then
			if type(txId) ~= "string" then
				return bundle(locked, nil), info
			end
			const marker = services.dataStores:GetDataStore(`lyra/tx/{store}`):GetAsync(txId, false)
			if marker == nil then
				const ok, value = patched(data, envelope.txPatch)
				if not ok then
					return bundle(locked, nil), info
				end
				data = value
			end
		end
		if type(data) ~= "table" then
			return bundle(locked, nil), info
		end
		return bundle(locked, data), info
	end
end

--> Understands a `fetch` bundle: locked while Lyra's MemoryStore entry is there (unless the load
--> steals, in which case `lockSeconds` is 0), invalid as unknown, otherwise the data.
function ImportLyra.read(value: any, info: Services.KeyInfo?, _now: number, lockSeconds: number): any
	if type(value) ~= "table" or value.__lyra ~= true then
		return { kind = "unknown" }
	end
	if value.locked and lockSeconds > 0 then
		return { kind = "locked" }
	end
	if value.invalid then
		return { kind = "unknown" }
	end
	const ids = if info then info:GetUserIds() else nil
	return { kind = "data", data = value.data, userIds = if ids and #ids > 0 then ids else nil }
end

return ImportLyra
