--!strict
--- Transactions: one change to several profiles that lands in all or in none, even if the server dies
--- midway. `store:trade` is the two-key form.
---
---     const result = store:tx({ keyA, keyB, keyC }, function(dataA, dataB, dataC) ... end)
---
--- Every profile must be open on this server. A record in "<store>__trades" is the commit point; each
--- profile is saved with a journal of the change and its data from before, then the record goes from
--- open to done. All lanes are held in key order. A profile loaded with a journal settles it first:
--- open is aborted, done keeps the data, aborted puts the data from before back. A failure puts every
--- profile back in place.
const Call = require("./Call")
const Lock = require("./Lock")
const Migrate = require("./Migrate")
const Once = require("./Once")
const Record = require("./Record")
const Schema = require("./Schema")
const Session = require("./Session")
const Snapshots = require("./Snapshots")
const TxRecord = require("./TxRecord")
const Undo = require("./Undo")
const Validate = require("./Validate")

export type Failure = "notHere" | "error" | "refused" | "lost" | "failed"

export type Options = { id: string? }

export type Result = { ok: true, applied: boolean? } | { ok: false, reason: Failure, message: string? }

const Tx = {}

-- One lock-guarded write of `session`'s record, inside its lane (the caller holds it).
-- Sessions a trade's write found lost: ended once the trade is over (ending freezes the data, which the
-- trade may still have to put back).
const lostHere: { [Session.Session]: boolean } = setmetatable({}, { __mode = "k" }) :: any

-- `data` and a journal's `before` are as stored (see `stored`), and go with the version they are at, so
-- no migration runs on them twice.
const function write(context: Session.Context, session: Session.Session, data: any?, journal: any): boolean
	const payload: Lock.Payload = {
		data = data,
		release = false,
		journal = journal,
		snap = session.snapSeq,
		schemaVersion = if data ~= nil then context.plan.write else nil,
		stamp = Once.stamp(),
	}
	local lost = false
	const ok = Call.update(
		context.services.clock,
		context.config.callTimeout,
		context.dataStore,
		session.key,
		function(value: any): any
			const record, result =
				Lock.save(value, context.identity, session.loadCount, payload, context.services.clock.time())
			lost = result.kind == "lost"
			return record
		end
	)
	if ok and lost then
		lostHere[session] = true
	end
	if ok and not lost and data ~= nil then
		const encoded = Validate.check(data, "Data")
		if encoded then
			Snapshots.stored(context, session, encoded, data)
			-- The trade holds the lane, so no beat ran over it; a snapshot from before is older.
			session.good = nil
		end
	end
	return ok and not lost
end

-- `data` as the data store stores it: a copy, at the plan's `write` version (see Migrate).
const function stored(context: Session.Context, data: any): (any, string?)
	return Migrate.store(context.plan, Record.copy(data))
end

-- The whole change, with every lane held.
const function inLanes(
	storeName: string,
	sessions: { Session.Session },
	change: (...any) -> (),
	givenId: string?
): Result
	for _, session in sessions do
		if not (session.active and not session.releasing) then
			return { ok = false, reason = "lost" }
		end
	end
	const context = sessions[1].context
	const datas, undos = {}, {}
	for index, session in sessions do
		const data = session.profile.Data
		datas[index], undos[index] = data, Undo.take(data)
	end
	const function undo()
		for index, session in sessions do
			Undo.restore(session.profile.Data, undos[index])
		end
	end
	const ok, problem = pcall(change, table.unpack(datas))
	if not ok then
		undo()
		return { ok = false, reason = "error", message = tostring(problem) }
	end
	const afters, storeds, kepts = {}, {}, {}
	for index, session in sessions do
		const after = Record.copy(session.profile.Data)
		afters[index] = after
		const label = if #sessions == 2 then (if index == 1 then "dataA" else "dataB") else `data{index}`
		local _, refusal = Validate.check(after, label)
		if refusal == nil and context.plan.schema then
			refusal = Schema.check(context.plan.schema, after)
		end
		if refusal then
			undo()
			return { ok = false, reason = "refused", message = refusal }
		end
	end
	for index = 1, #sessions do
		const storedAfter, refusedAfter = stored(context, afters[index])
		const storedBefore, refusedBefore = stored(context, undos[index].value)
		const refused = refusedAfter or refusedBefore
		if refused then
			undo()
			return { ok = false, reason = "refused", message = refused }
		end
		storeds[index], kepts[index] = storedAfter, storedBefore
	end
	const id = givenId or context.services.guid()
	const trades = TxRecord.store(context, storeName)
	const keys = {}
	for _, session in sessions do
		table.insert(keys, session.key)
	end
	const opened = Call.update(context.services.clock, context.config.callTimeout, trades, id, function(value: any): any
		return if value == nil then { state = "open", keys = keys, at = context.services.clock.time() } else nil
	end)
	if not opened then
		undo()
		return { ok = false, reason = "failed", message = "the transaction record could not be written" }
	end
	-- A write that failed may still have landed ("a failed write does not always guarantee that the
	-- backend write did not occur"), so a side counts as touched once its write was tried.
	local all = true
	local attempted = 0
	for index, session in sessions do
		if all then
			attempted = index
			all = write(session.context, session, storeds[index], { id = id, before = kepts[index] })
		end
	end
	const outcome = TxRecord.settle(context, storeName, id, if all then "done" else "aborted", true)
	if outcome == nil then
		-- The server is closing and the outcome is still unknown (a "done" may have landed and failed to
		-- answer). Nothing is undone and the journals stay: each profile settles it when it next loads,
		-- all from the same record, so all reach the same outcome.
		return { ok = false, reason = "failed", message = "the transaction settles when the profiles next load" }
	end
	if outcome == "done" then
		-- Committed: the journals go with the next writes if not now.
		for _, session in sessions do
			if not write(session.context, session, nil, false) then
				session.clearJournal = true
			end
		end
		return if givenId ~= nil then { ok = true, applied = true } else { ok = true }
	end
	undo()
	if outcome == "aborted" then
		-- Nothing may keep the change: put back what was written, journals cleared.
		for index, session in sessions do
			if index <= attempted and not write(session.context, session, kepts[index], false) then
				session.clearJournal = true
			end
		end
	end
	return {
		ok = false,
		reason = if all then "failed" else "lost",
		message = "the transaction was not committed",
	}
end

-- Runs `fn` with every session's lane held, in key order, so two transactions never wait on each other.
const function runLanes(sessions: { Session.Session }, index: number, fn: () -> Result): Result
	if index > #sessions then
		return fn()
	end
	return sessions[index].serial:run(function(): Result
		return runLanes(sessions, index + 1, fn)
	end)
end

--> One change to `keys` profiles open on this server, landing in all or in none (see the header).
function Tx.run(
	storeName: string,
	sessions: { [string]: Session.Session },
	keys: { string },
	change: (...any) -> (),
	options: Options?
): Result
	assert(type(change) == "function", "KeepBlox: tx needs a function")
	assert(#keys >= 2, "KeepBlox: a transaction needs at least two keys")
	local givenId: string? = nil
	if options and options.id ~= nil then
		assert(
			type(options.id) == "string" and #options.id > 0,
			"KeepBlox: a transaction id must be a non-empty string"
		)
		givenId = options.id
	end
	const seen: { [string]: boolean } = {}
	const ordered: { Session.Session } = {}
	for _, key in keys do
		if seen[key] then
			error("KeepBlox: a transaction needs different keys", 2)
		end
		seen[key] = true
		const session = sessions[key]
		if session == nil or not session.active then
			return { ok = false, reason = "notHere" }
		end
		table.insert(ordered, session)
	end
	table.sort(ordered, function(a: Session.Session, b: Session.Session): boolean
		return a.key < b.key
	end)
	if givenId ~= nil then
		const context = ordered[1].context
		const store = TxRecord.store(context, storeName)
		const read, value = Call.run(context.services.clock, context.config.callTimeout, store.GetAsync, store, givenId)
		if not read then
			return { ok = false, reason = "failed", message = "the transaction record could not be read" }
		elseif type(value) == "table" then
			if value.state == "done" then
				const recorded = value.keys
				if type(recorded) == "table" then
					local same = #recorded == #keys
					for index, key in keys do
						if not same or recorded[index] ~= key then
							same = false
							break
						end
					end
					if not same then
						return { ok = false, reason = "failed", message = "the id names another transaction" }
					end
				end
				return { ok = true, applied = false }
			elseif value.state == "aborted" then
				return { ok = false, reason = "failed", message = "the transaction was aborted" }
			end
			return { ok = false, reason = "failed", message = "the transaction is still open" }
		end
	end
	for _, session in ordered do
		session.trading = true
	end
	const ok, result = pcall(function(): Result
		return runLanes(ordered, 1, function(): Result
			return inLanes(storeName, ordered, change, givenId)
		end)
	end)
	for _, session in ordered do
		session.trading = false
	end
	if not ok then
		error(result, 0)
	end
	for _, session in ordered do
		if lostHere[session] then
			lostHere[session] = nil
			Session.finish(session.context, session, "lost")
		end
	end
	return result
end

--> Settles a trade left open in a record just claimed (its server died midway). Returns the data the
--> profile continues from, or nil when the outcome could not be learnt yet.
function Tx.recover(context: Session.Context, storeName: string, record: any): any?
	const journal = Record.ours(record.MetaData).trade
	if journal == nil then
		return record.Data
	end
	const outcome = TxRecord.settle(context, storeName, journal.id, "aborted", false)
	if outcome == nil then
		return nil
	end
	return if outcome == "done" then record.Data else journal.before
end

return Tx
