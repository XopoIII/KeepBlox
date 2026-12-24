--!strict
--- What one beat carries of a store's open profiles (see Lease): a snapshot of each whose data changed
--- since it was last stored.
---
--- A snapshot up to `snapshotBytes` holds the whole data (`d`). A larger profile's holds only the edits
--- from the data as last stored (`p`, see Delta), with that data's fingerprint (`b`): the whole of it would
--- not fit, since an experience's MemoryStore holds about 1 KB per player, while its edits between two
--- writes usually do. Whole snapshots stay in the entry's `s` and edits go in `x`, which a KeepBlox before
--- 0.5 does not read, so an older server taking over never mistakes edits for data.
const Codec = require("./Codec")
const Delta = require("./Delta")
const Migrate = require("./Migrate")
const Record = require("./Record")
const Repair = require("./Repair")
const Schema = require("./Schema")
const Types = require("./Types")
const Validate = require("./Validate")
const WipeGuard = require("./WipeGuard")

export type Snapshot = {
	c: number,
	q: number,
	v: number,
	d: any,
	b: string?,
	p: { Delta.Edit }?,
	rc: { string },
	m: { number },
	--> The size the snapshot's value takes in the beat's entry, in bytes (a save's own encoding).
	z: number?,
}

--> One beat's snapshots: whole ones (`whole`) and edits (`edits`), by key; which sessions are covered, by
--> a snapshot or because the store already holds their data; and the bytes they take.
export type Taken = {
	whole: { [string]: Snapshot },
	edits: { [string]: Snapshot },
	covered: { [Types.Session]: boolean },
}

-- Profiles stored larger than this are not walked at every beat: they are written at `renewFallback`.
const WALK_LIMIT = 128 * 1024

const Snapshots = {}

--> The size past which a profile is not walked at every beat, and its saves are compared by copy.
Snapshots.WALK_LIMIT = WALK_LIMIT

--> Notes that the store now holds `data` (as stored: at the plan's `write` version, maybe packed), whose
--> encoding is `encoded`. `plain`, when given, is the same data before compression or sharding. A copy
--> of it is kept to make snapshot edits against, when it is small enough.
function Snapshots.stored(
	context: Types.Context,
	session: Types.Session,
	encoded: Validate.Encoded,
	data: any,
	plain: any?
)
	const text = encoded.text
	session.uncertain = false
	session.storedText = text
	session.storedSize = encoded.size
	--> No text means a profile too large to snapshot: its next save is compared against this copy.
	session.storedCopy = if text == nil then plain or data else nil
	session.base = if text ~= nil
			and encoded.size <= WALK_LIMIT
			and data ~= nil
		then {
			text = text,
			data = Record.copy(if plain ~= nil then plain else Codec.unpack(context.services.codec, data)),
			print = nil,
		}
		else nil
end

--> The store may no longer hold what was last stored: a failed write may have landed. The next save
--> must store the data again even when its text matches the last known one (see Write).
function Snapshots.forget(session: Types.Session)
	session.uncertain = true
end

-- The data as last stored, with its fingerprint; nil when there is none to make edits against.
const function base(session: Types.Session): Types.Base?
	const known = session.base
	if known == nil or known.text ~= session.storedText then
		return nil
	end
	known.print = known.print or Delta.fingerprint(known.data)
	return known
end

-- The data as it would be stored now, with its encoding (nil when it cannot be stored), and the play as
-- the game has it: copies, taken at once, since the check lets frames pass.
const function storable(context: Types.Context, session: Types.Session, pause: () -> ()): (any, Validate.Encoded?, any)
	const play = Record.copy(session.profile.Data)
	-- Stored as the data store would store it, at the version this server writes (see Migrate), so a
	-- server of the release before can take it over too.
	local data: any = play
	if context.plan.write < context.plan.version then
		data = Migrate.store(context.plan, Record.copy(play))
	end
	if data == nil then
		return nil, nil, play
	end
	local encoded = Validate.check(data, "Data", nil, pause)
	if encoded == nil then
		-- Stored repaired, as a save would store it (see Repair).
		if #Repair.run(data, "Data") > 0 then
			encoded = Validate.check(data, "Data", nil, pause)
		end
	end
	return data, encoded, play
end

--> The snapshots of `sessions` for one beat. `final`: the last beat of a closing server, whose
--> releases did not land; it may take up to `share` bytes for one profile.
function Snapshots.take(
	context: Types.Context,
	sessions: { [string]: Types.Session },
	share: number,
	final: boolean?
): Taken
	const cap = if final then share else context.config.snapshotBytes
	const taken: Taken = { whole = {}, edits = {}, covered = {} }
	const pause = Validate.slicer(context.services.clock)
	local total = 0
	-- Listed first: a session may open while a frame passes.
	const listed: { { key: string, session: Types.Session } } = {}
	for key, session in sessions do
		table.insert(listed, { key = key, session = session })
	end
	for _, item in listed do
		const key, session = item.key, item.session
		pause()
		if
			not session.active
			or (session.releasing and not final)
			or session.trading
			or session.storedSize > WALK_LIMIT
			or context.datatypes == true
			or context.datatypes == "compact"
		then
			continue
		end
		-- A beat is a snapshot too: a game whose play lives outside `Data` writes it in `onSaving`. A release
		-- already had its own, final one.
		if not session.releasing then
			session.profile.onSaving:fire(false, nil)
		end
		const data, encoded, play = storable(context, session, pause)
		if encoded == nil or encoded.hasBuffer then
			continue
		end
		const text = encoded.text
		if text == nil then
			continue -- too large to snapshot, and so compared by copy instead
		elseif text == session.storedText then
			-- The store already holds this play: a snapshot from before it is not newer than it, and
			-- must not come back through a save's fallback (see Write).
			session.good = nil
			taken.covered[session] = true
			continue
		end
		if
			context.wipeGuard == "block"
			and context.plan.write == context.plan.version
			and WipeGuard.check(
					session.profile.LastSavedData,
					data,
					encoded.size,
					session.storedSize,
					context.plan.schema
				)
				~= nil
		then
			-- A save would hold this wipe. A beat must not carry it to MemoryStore, nor keep it as the
			-- last good snapshot a refused write may fall back to.
			continue
		end
		if context.plan.schema then
			-- The schema is a rule a save enforces (see Session), so a beat carries only data that
			-- passes it too: otherwise a refused save would store the very data it refused.
			const broken = Schema.check(context.plan.schema, play)
			if broken then
				continue
			end
		end
		local size, edits, from = encoded.size, nil :: { Delta.Edit }?, nil :: string?
		if size > cap then
			const against = base(session)
			if against == nil then
				continue
			end
			edits = Delta.diff(against.data, data)
			const packed = Validate.check(edits, "Data", cap)
			if packed == nil then
				continue
			end
			size, from = packed.size, against.print :: string
		end
		if total + size > share then
			continue
		end
		if text ~= session.snapText then
			session.snapSeq += 1
			session.snapText = text
		end
		const processed = session.inbox:processed()
		const consumed = {}
		for index in processed do
			table.insert(consumed, index)
		end
		session.good = {
			text = text,
			size = encoded.size,
			hasBuffer = encoded.hasBuffer,
			data = data,
			play = play,
			consumed = table.clone(processed),
			receipts = table.clone(session.receipts),
		}
		const snapshot: Snapshot = {
			c = session.loadCount,
			q = session.snapSeq,
			v = context.plan.write,
			d = if edits then nil else Record.copy(data),
			b = from,
			p = if edits then Record.copy(edits) else nil,
			rc = table.clone(session.receipts),
			m = consumed,
			z = size,
		}
		if edits then
			taken.edits[key] = snapshot
		else
			taken.whole[key] = snapshot
		end
		total += size
		taken.covered[session] = true
	end
	return taken
end

--> The data a snapshot carries, made on `stored` (the record's data as claimed); nil when it holds
--> edits made against other data than `stored`.
function Snapshots.data(snapshot: Snapshot, stored: any): any
	const edits = snapshot.p
	if edits == nil then
		return snapshot.d
	elseif type(edits) ~= "table" or snapshot.b ~= Delta.fingerprint(stored) then
		return nil
	end
	return Delta.apply(Record.copy(stored), edits)
end

return Snapshots
