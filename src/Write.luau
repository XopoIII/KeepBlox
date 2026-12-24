--!strict
--- One write of a session: the snapshot, its checks, the last good snapshot it falls back to, and the
--- lock-guarded call (see Session, which runs writes one at a time).
---
--- A write reports what it did, not only whether the call was made:
--- - "stored": the store holds the data as of this call (unchanged data included);
--- - "refused": the data could not be stored, so the store holds older data (or the last good
---   snapshot this write stored instead); `save()` says false for it;
--- - "failed": the call failed, and may or may not have landed;
--- - "lost": the key is owned elsewhere; the session must end;
--- - "handOver": the data was stored, and another server asked for the key.
---
--- The data is checked before every write. Data that cannot be stored is not written; the lease is
--- still renewed and the last good save stays. So one bad value never blocks the session, its
--- hand-over or its release (the "poison" scenario), and the error names the value's path.
const Call = require("./Call")
const Codec = require("./Codec")
const Lock = require("./Lock")
const Migrate = require("./Migrate")
const Once = require("./Once")
const Record = require("./Record")
const Repair = require("./Repair")
const Schema = require("./Schema")
const Shards = require("./Shards")
const Snapshots = require("./Snapshots")
const Types = require("./Types")
const Validate = require("./Validate")
const WipeGuard = require("./WipeGuard")

export type Context = Types.Context
export type Session = Types.Session

export type Result = "stored" | "refused" | "failed" | "lost" | "handOver"

const Write = {}

--> One write, inside the session's serial lane. `automatic` (a renewal) may leave changed data for
--> later, to keep a large profile inside the key's write throughput.
function Write.run(
	context: Context,
	session: Session,
	release: boolean,
	automatic: boolean,
	once: { id: string, at: number }?,
	force: boolean?
): Result
	if not session.active then
		return "refused"
	end
	const clock = context.services.clock
	const profile = session.profile
	if not release then
		profile.onSaving:fire(false, nil)
	end
	-- Copy at once (fast), then check the copy in slices, so a large profile never stalls a frame.
	local snapshot = Record.copy(profile.Data)
	-- A snapshot from before this one is older than what this write stores; one a beat takes during
	-- the write is newer, and stays (see the end). The two references below keep that distinction.
	const goodAtStart = session.good
	-- Taken at the same moment as the snapshot: the effects of these messages are in it.
	local consumed = session.inbox:processed()
	local receipts = table.clone(session.receipts)
	local newReceipt = false
	for _, id in receipts do
		if not session.storedReceipts[id] then
			newReceipt = true
		end
	end
	-- What is stored: the snapshot, or in a release that can be rolled back, the snapshot turned back to
	-- the version it stores (see Migrate), checked against the schema first.
	const plan = context.plan
	const schema = plan.schema
	local storable, turned = snapshot, nil :: string?
	if plan.write < plan.version then
		turned = if schema then Schema.check(schema, snapshot) else nil
		if turned == nil then
			storable, turned = Migrate.store(plan, Record.copy(snapshot))
		end
	end
	-- A large store's check allows the full size and compares large unchanged data without text.
	const elevated = context.compress ~= nil or context.shard ~= nil
	const wantText = elevated or session.storedSize <= Snapshots.WALK_LIMIT
	local encoded: Validate.Encoded?, problem: string? =
		Validate.check(storable, "Data", if elevated then math.huge else nil, Validate.slicer(clock), wantText)
	local repairing = false
	if turned then
		encoded, problem = nil, turned
	elseif encoded == nil then
		-- One bad value must not cost the play around it: a repaired copy is stored instead (see Repair).
		const repaired = Record.copy(storable)
		const fixes = Repair.run(repaired, "Data")
		const again = if #fixes > 0
			then Validate.check(repaired, "Data", if elevated then math.huge else nil, Validate.slicer(clock), wantText)
			else nil
		if again then
			const note = `stored with a repair: {fixes[1]}{if #fixes > 1 then ` (and {#fixes - 1} more)` else ""}`
			if note ~= session.lastProblem then
				session.lastProblem = note
				context.report(session.key, note, "repair")
			end
			if storable == snapshot then
				snapshot = repaired
			end
			storable, encoded, problem, repairing = repaired, again, nil, true
		end
	end
	-- Whether this write stores something new: texts compare texts, large profiles compare copies.
	local changed = session.uncertain
	if encoded and not changed then
		const text = encoded.text
		if text ~= nil then
			changed = text ~= session.storedText
		else
			changed = session.storedCopy == nil
				or not Record.equal(storable, session.storedCopy, Validate.slicer(clock))
		end
	end
	if encoded and schema and plan.write == plan.version and changed then
		-- Only changed data is checked against the schema; unchanged data passed already.
		const broken = Schema.check(schema, snapshot)
		if broken then
			encoded, problem = nil, broken
		end
	end
	-- A save that removed a top-level key, or collapsed in size, may be a game bug rather than a
	-- player spending everything. The check is shallow on purpose; see WipeGuard.
	local wipe: string? = nil
	if encoded and changed and context.wipeGuard ~= false and plan.write == plan.version then
		wipe = WipeGuard.check(profile.LastSavedData, snapshot, encoded.size, session.storedSize, schema)
	end
	if wipe then
		if session.wipeProblem ~= wipe then
			session.wipeProblem = wipe
			context.report(session.key, `a save looks like a wipe: {wipe}`, "wipe")
		end
	else
		session.wipeProblem = nil
	end
	const blocked = wipe ~= nil and context.wipeGuard == "block" and force ~= true
	local forgetting: { string }? = nil
	if next(session.forgetOnce) ~= nil then
		forgetting = {}
		for id in session.forgetOnce do
			table.insert(forgetting, id)
		end
		table.sort(forgetting)
	end
	local data: any = nil
	local fellBack = false
	local usedGood: Types.Good? = nil
	if encoded == nil then
		if problem ~= session.lastProblem then
			session.lastProblem = problem
			context.report(session.key, `not saved: {problem}`, "refused")
		end
		-- The last snapshot that could be stored is newer than the store's copy: that is stored instead,
		-- with the messages and receipts that were in it (see Lease). It is checked against the schema
		-- here too: a snapshot from an older build, or one taken before the game broke a rule, is not
		-- stored over the data the store holds.
		const good = session.good
		const broken = if schema and good then Schema.check(schema, good.play) else nil
		local wiped = false
		if good and broken == nil and context.wipeGuard == "block" and force ~= true and plan.write == plan.version then
			wiped = WipeGuard.check(profile.LastSavedData, good.play, good.size, session.storedSize, schema) ~= nil
		end
		if good and broken == nil and not wiped and good.text ~= session.storedText then
			snapshot, consumed, receipts, data = good.play, good.consumed, good.receipts, good.data
			encoded = { text = good.text, size = good.size, hasBuffer = good.hasBuffer } :: Validate.Encoded
			changed = encoded.text == nil or encoded.text ~= session.storedText
			fellBack, usedGood = true, good
		end
	elseif (changed or next(consumed) ~= nil or newReceipt or once ~= nil) and not blocked then
		if not repairing then
			session.lastProblem = nil
		end
		-- A large profile writes less often, to stay inside the key's write throughput. Processed
		-- messages do not wait: their removal must be written with their effect. An idempotent edit's
		-- id is written too, even when the edit left the data as it was.
		const spacing = encoded.size * 60 / context.config.writeBytesPerMinute
		const urgent = next(consumed) ~= nil
			or newReceipt
			or once ~= nil
			or forgetting ~= nil
			or session.uncertain
			or session.clearJournal
		if not automatic or urgent or clock.now() - session.lastDataWrite >= spacing then
			local failed = false
			data, problem, failed = Shards.pack(context, session.key, storable, encoded, context.compress)
			if failed then
				session.lastWrite = clock.now()
				context.report(session.key, `save failed: {problem}`, "save")
				Snapshots.forget(session)
				return "failed"
			end
			if problem and problem ~= session.lastProblem then
				session.lastProblem = problem
				context.report(session.key, `not saved: {problem}`, "refused")
			end
		end
	end
	const payload: Lock.Payload = {
		data = data,
		userIds = table.clone(profile.UserIds),
		robloxMetaData = Record.copy(profile.RobloxMetaData),
		release = release,
		owed = if release then session.owed else nil,
		consumed = if data ~= nil then consumed else nil,
		receipts = if data ~= nil then receipts else nil,
		once = if data ~= nil then once else nil,
		forgetOnce = if data ~= nil then forgetting else nil,
		schemaVersion = if data ~= nil then plan.write else nil,
		memory = context.beating ~= nil and context.beating(),
		snap = session.snapSeq,
		stamp = Once.stamp(),
		-- A settled trade's journal goes only with data that matches memory (see Trade).
		journal = if session.clearJournal and (data ~= nil or (encoded ~= nil and not changed)) then false else nil,
	}
	local outcome: Lock.Save? = nil
	const ok, err = Call.update(
		clock,
		context.config.callTimeout,
		context.dataStore,
		session.key,
		function(value: any): any
			const record, result = Lock.save(value, context.identity, session.loadCount, payload, clock.time())
			outcome = result
			return record
		end
	)
	-- A call that failed may still have landed, and Roblox counts it against the key either way.
	session.lastWrite = clock.now()
	if not ok then
		context.report(session.key, `save failed: {err}`, "save")
		-- A failed write may still have landed: what the store holds is no longer what we thought.
		Snapshots.forget(session)
		return "failed"
	end
	const result = outcome :: Lock.Save
	if result.kind == "lost" then
		return "lost"
	end
	if forgetting ~= nil and data ~= nil and result.kind == "saved" then
		for _, id in forgetting do
			session.forgetOnce[id] = nil
		end
	end
	if payload.journal == false then
		session.clearJournal = false
	end
	if data ~= nil and encoded then
		Snapshots.stored(context, session, encoded, data, storable)
		session.lastDataWrite = clock.now()
	end
	if data ~= nil then
		session.inbox:removed(consumed)
		for _, id in receipts do
			session.storedReceipts[id] = true
		end
	end
	session.inbox:receive(result.messages)
	-- What the store holds now, uncompressed: the snapshot just written, or what already was.
	const saved = if data ~= nil
		then snapshot
		elseif Codec.packed(result.record.Data) or Shards.marker(result.record.Data) then profile.LastSavedData
		else result.record.Data
	profile.LastSavedData = Record.copy(saved)
	const handed = not release and result.handOver
	const stored = (data ~= nil and not fellBack)
		or (data == nil and encoded ~= nil and not changed and next(consumed) == nil and not newReceipt)
	const accepted = not blocked and (release or handed or stored)
	if accepted then
		profile.onSaved:fire(Record.copy(saved))
	end
	if context.stored then
		context.stored(session.key, saved, release)
	end
	-- A snapshot from before this write is not newer than what it stored; one a beat took during the
	-- write is, and stays. A write that finds the data already stored clears it too: the game went back
	-- to the stored data, so a snapshot of the play in between must not come back through a fallback.
	local stale: Types.Good? = nil
	if data ~= nil then
		stale = if fellBack then usedGood else goodAtStart
	elseif encoded ~= nil and not changed then
		stale = goodAtStart
	end
	if stale ~= nil and session.good == stale then
		session.good = nil
	end
	if release then
		-- The record's release landed, with the last good data even when this one was refused. A wipe
		-- held by the guard is not the data the game asked to store, so its answer is false.
		return if blocked then "refused" else "stored"
	elseif handed then
		return "handOver"
	end
	return if stored then "stored" else "refused"
end

return Write
