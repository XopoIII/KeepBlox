--!strict
--- The stored record: ProfileStore's shape, so ProfileStore can read our keys and we can read its keys.
---
---     {
---       Data = {...},
---       MetaData = {
---         ProfileCreateTime, SessionLoadCount, LastUpdate,        -- os.time() seconds
---         ActiveSession = {PlaceId, JobId, GUID} | nil,
---         ForceLoadSession = {PlaceId, JobId} | nil,
---         MetaTags = {},
---         KeepBlox = { lease, owner, ... },                       -- ours, and only ours
---       },
---       GlobalUpdates = {lastIndex, {{index, message}, ...}, {{id, at}, ...}?, {{id, at}, ...}?},
---                                                         -- sent ids, then ids refused as full: Once
---       RobloxMetaData = {}, UserIds = {}, WasOverwritten = false,
---     }
---
--- Our state lives under `MetaData.KeepBlox`, but for the ids of recently sent messages, which a key
--- holding only messages keeps in `GlobalUpdates[3]` (see Messages). `lease` goes up by one on every write
--- the owner makes, and `owner` is the GUID of the session that bumps it. A newcomer that sees the same
--- lease for long enough knows the owner is dead, without reading anyone's clock.

export type Session = { number | string } -- {PlaceId, JobId, GUID?}

export type Identity = {
	placeId: number,
	jobId: string,
	guid: string,
}

export type Kind = "profile" | "missing" | "messagesOnly" | "foreign"

const Record = {}

--> What a stored value is. Anything that is neither missing nor a ProfileStore-shaped record is
--> foreign: the library quarantines it instead of overwriting it.
function Record.classify(value: any): Kind
	if value == nil then
		return "missing"
	elseif type(value) ~= "table" then
		return "foreign"
	elseif type(value.Data) == "table" and type(value.MetaData) == "table" and type(value.GlobalUpdates) == "table" then
		return "profile"
	elseif value.Data == nil and value.MetaData == nil and type(value.GlobalUpdates) == "table" then
		return "messagesOnly"
	end
	return "foreign"
end

-- Deeper than this, a table is taken for a cycle, and copied the careful way (`copyShared`).
const MAX_DEPTH = 200

-- A buffer's own copy.
const function copyBuffer(value: buffer): buffer
	const result = buffer.create(buffer.len(value))
	buffer.copy(result, 0, value)
	return result
end

-- `value` copied deeply, fast: a shallow clone in one engine call, then only the tables and buffers
-- inside are copied in turn (a profile is mostly scalars under a few tables). Throws past MAX_DEPTH.
const function copyFast(value: { [any]: any }, depth: number): { [any]: any }
	if depth > MAX_DEPTH then
		error("KeepBlox: too deep to copy", 0)
	end
	const result: { [any]: any } = table.clone(value)
	if getmetatable(result) ~= nil then
		setmetatable(result :: any, nil)
	end
	for key, item in result do
		const kind = type(item)
		if kind == "table" then
			result[key] = copyFast(item, depth + 1)
		elseif kind == "buffer" then
			result[key] = copyBuffer(item)
		end
	end
	return result
end

-- `value` copied deeply, remembering every table: one met again (shared, or a cycle) is the same copy,
-- so a cycle stays a cycle, for the check to refuse or the repair to break.
const function copyShared(value: { [any]: any }, copies: { [any]: any }): { [any]: any }
	const seen = copies[value]
	if seen ~= nil then
		return seen
	end
	const result: { [any]: any } = table.clone(value)
	copies[value] = result
	if getmetatable(result) ~= nil then
		setmetatable(result :: any, nil)
	end
	for key, item in result do
		const kind = type(item)
		if kind == "table" then
			result[key] = copyShared(item, copies)
		elseif kind == "buffer" then
			const made = copies[item] or copyBuffer(item)
			copies[item] = made
			result[key] = made
		end
	end
	return result
end

--> A deep copy; stored tables are never shared with the game's live data. Data that contains itself is
--> copied with the same loop, not recursed into forever.
function Record.copy(value: any): any
	const kind = type(value)
	if kind == "buffer" then
		return copyBuffer(value)
	elseif kind ~= "table" then
		return value
	end
	const ok, result = pcall(copyFast, value, 1)
	return if ok then result else copyShared(value, {})
end

--> A deep copy, and for every table and buffer in it the one it was copied from, so a change that
--> does not land can be put back into the very tables the game holds (see Undo).
function Record.snapshot(value: any): (any, { [any]: any })
	const kind = type(value)
	if kind == "buffer" then
		const copy = copyBuffer(value)
		return copy, { [copy] = value }
	elseif kind ~= "table" then
		return value, {}
	end
	const copies: { [any]: any } = {}
	const copy = copyShared(value, copies)
	const sources: { [any]: any } = {}
	for original, made in copies do
		sources[made] = original
	end
	return copy, sources
end

-- How many tables are compared between two calls of `pause`.
const PAUSE_EVERY = 512

--> Whether two stored values are equal, without building anything: a large profile's new copy is
--> compared against the one the store holds, so an unchanged profile costs no text. `pause`, if given,
--> is called every few hundred tables, so a comparison of a large profile is spread over frames.
function Record.equal(a: any, b: any, pause: (() -> ())?): boolean
	local remaining = PAUSE_EVERY
	const function same(x: any, y: any): boolean
		const kind = type(x)
		if kind ~= type(y) then
			return false
		elseif kind == "table" then
			for key, item in x do
				if not same(item, y[key]) then
					return false
				end
			end
			for key in y do
				if x[key] == nil then
					return false
				end
			end
			remaining -= 1
			if remaining <= 0 then
				remaining = PAUSE_EVERY
				if pause then
					pause()
				end
			end
			return true
		elseif kind == "buffer" then
			const length = buffer.len(x)
			if length ~= buffer.len(y) then
				return false
			end
			for index = 0, length - 1 do
				if buffer.readu8(x, index) ~= buffer.readu8(y, index) then
					return false
				end
			end
			return true
		end
		return x == y
	end
	return same(a, b)
end

--> Fills string keys missing from `target` with copies from `template`, recursively into tables both
--> hold (ProfileStore's Reconcile). Existing values are never replaced, and array items are left alone.
function Record.reconcile(target: { [any]: any }, template: { [any]: any })
	for key, value in template do
		if type(key) == "string" then
			const current = target[key]
			if current == nil then
				target[key] = Record.copy(value)
			elseif type(current) == "table" and type(value) == "table" and not table.isfrozen(current) then
				Record.reconcile(current, value)
			end
		end
	end
end

--> A new record for a key that holds nothing (or only messages), not yet owned by anyone.
function Record.fresh(template: { [any]: any }, now: number, messages: any?): any
	return {
		Data = Record.copy(template),
		MetaData = {
			ProfileCreateTime = now,
			SessionLoadCount = 0,
			ActiveSession = nil,
			ForceLoadSession = nil,
			LastUpdate = now,
			MetaTags = {},
			KeepBlox = { lease = 0 },
		},
		GlobalUpdates = messages or { 0, {} },
		RobloxMetaData = {},
		UserIds = {},
		WasOverwritten = false,
	}
end

--> Whether a session tag names this server, as ProfileStore decides it: by PlaceId and JobId.
function Record.isHere(tag: any, identity: Identity): boolean
	return type(tag) == "table" and tag[1] == identity.placeId and tag[2] == identity.jobId
end

--> Our namespaced state in a record's MetaData, created if absent (a ProfileStore record has none).
function Record.ours(meta: any): {
	lease: number,
	owner: string?,
	receipts: { string }?,
	schemaVersion: number?,
	importedFrom: string?,
	--> An open trade (see Trade): its id and this profile's data from before it.
	trade: { id: string, before: any }?,
	--> The owner beats in MemoryStore (see Lease).
	memory: boolean?,
	--> The owner's latest MemoryStore snapshot number when this data was stored (see Lease).
	snap: number?,
	--> The last restore of this key (see Versions): the version it brought back, and when.
	restored: { from: string, at: number }?,
	--> A dead owner's last beat nobody could store yet, and the load count it was noted at (see Owed).
	owed: { j: string, c: number, q: number, at: number }?,
	--> A shared document's recently applied update ids, `{id, at}` (see Once).
	applied: { any }?,
	--> A shared document's update ids refused by a retry, `{id, at, {reason, message}}` (see Shared).
	refused: { any }?,
	--> Idempotent edits this record has applied, `{id, at}` (see Edit).
	once: { any }?,
	--> The stamp and load count of the newest lock-guarded write (see Once): `{loadCount, stamp}`.
	fence: { number }?,
	--> The session a claim took the key from, kept until this load's first save, so a claim tried
	--> again after it landed unanswered finds it (see Lock).
	from: { j: string, c: number, q: number }?,
}
	local state = meta.KeepBlox
	if type(state) ~= "table" then
		state = { lease = 0 }
		meta.KeepBlox = state
	end
	if type(state.lease) ~= "number" then
		state.lease = 0
	end
	return state
end

--> The purchase receipt ids a record holds, oldest first (see Receipts).
function Record.receipts(meta: any): { string }
	const ours = if type(meta) == "table" then meta.KeepBlox else nil
	const list = if type(ours) == "table" then ours.receipts else nil
	return if type(list) == "table" then table.clone(list) else {}
end

--> The idempotent edit ids a record holds, `{id, at}` entries (see Edit).
function Record.once(meta: any): { any }
	const ours = if type(meta) == "table" then meta.KeepBlox else nil
	const list = if type(ours) == "table" then ours.once else nil
	return if type(list) == "table" then table.clone(list) else {}
end

return Record
