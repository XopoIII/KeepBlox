--!strict
--- One transaction run inside its lanes: the callback in caller order, its checks, the commit
--- record, and the profile writes with their journals.
const Call = require("./Call")
const Datatype = require("./Datatype")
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

export type Result = { ok: true, applied: boolean? } | { ok: false, reason: Failure, message: string? }

const TxWork = {}

-- Sessions a trade's write found lost: ended once the trade is over (ending freezes the data, which
-- the trade may still have to put back).
const lostHere: { [Session.Session]: boolean } = setmetatable({}, { __mode = "k" }) :: any

-- `data` as the data store stores it: a copy, at the plan's `write` version (see Migrate).
const function stored(context: Session.Context, data: any): (any, string?)
	const value, problem = Migrate.store(context.plan, Record.copy(data))
	if value ~= nil and problem == nil and context.datatypes and context.plan.schema then
		return Datatype.pack(context.plan.schema, value, context.datatypes == "compact"), nil
	end
	return value, problem
end

-- One lock-guarded write of `session`'s record, inside its lane (the caller holds it). Returns
-- "ok", "failed" (the call failed, and may or may not have landed) or "lost" (owned elsewhere).
const function write(
	context: Session.Context,
	session: Session.Session,
	data: any?,
	journal: any
): "ok" | "failed" | "lost"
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
	if not ok then
		return "failed"
	end
	if lost then
		lostHere[session] = true
		return "lost"
	end
	if data ~= nil then
		const encoded = Validate.check(data, "Data")
		if encoded then
			Snapshots.stored(context, session, encoded, data, session.profile.Data)
			-- The trade holds the lane, so no beat ran over it; a snapshot from before is older.
			session.good = nil
		end
	end
	return "ok"
end

-- Whether a stored record names the same keys as `keys`, in any order.
const function sameKeys(recorded: any, keys: { string }): boolean
	if type(recorded) ~= "table" or #recorded ~= #keys then
		return false
	end
	const seen: { [string]: boolean } = {}
	for _, key in recorded do
		if type(key) ~= "string" or seen[key] then
			return false
		end
		seen[key] = true
	end
	for _, key in keys do
		if not seen[key] then
			return false
		end
	end
	return true
end

-- What an existing trade record with `id` means for a call over `keys` (see the public docs).
const function existing(value: any, keys: { string }): Result
	if type(value) ~= "table" then
		return { ok = false, reason = "failed", message = "the transaction record could not be read" }
	end
	if value.state == "done" then
		if not sameKeys(value.keys, keys) then
			return { ok = false, reason = "failed", message = "the id names another transaction" }
		end
		return { ok = true, applied = false }
	elseif value.state == "aborted" then
		return { ok = false, reason = "failed", message = "the transaction was aborted" }
	end
	return { ok = false, reason = "failed", message = "the transaction is still open" }
end

--> Runs `change` over `sessions` (in caller order) with one transaction, inside every lane.
function TxWork.run(
	storeName: string,
	sessions: { Session.Session },
	change: (...any) -> (),
	givenId: string?,
	recordKeys: { string }
): Result
	for _, session in sessions do
		if not (session.active and not session.releasing) then
			return { ok = false, reason = "lost" }
		end
	end
	const context = sessions[1].context
	const clock = context.services.clock
	const store = TxRecord.store(context, storeName)
	if givenId ~= nil then
		const read, value = Call.run(clock, context.config.callTimeout, store.GetAsync, store, givenId)
		if not read then
			return { ok = false, reason = "failed", message = "the transaction record could not be read" }
		end
		if value ~= nil then
			return existing(value, recordKeys)
		end
	end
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
		const checked = if context.datatypes and context.plan.schema
			then Datatype.pack(context.plan.schema, after, context.datatypes == "compact")
			else after
		local _, refusal = Validate.check(checked, label)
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
	if givenId ~= nil then
		local claimed = false
		local found: any? = nil
		const opened = Call.update(clock, context.config.callTimeout, store, id, function(value: any): any
			claimed, found = false, nil
			if value == nil then
				claimed = true
				return { state = "open", keys = recordKeys, at = clock.time() }
			end
			found = value
			return nil
		end)
		if not opened then
			undo()
			return { ok = false, reason = "failed", message = "the transaction record could not be written" }
		end
		if not claimed then
			undo()
			return existing(found, recordKeys)
		end
	end
	-- A write that failed may still have landed ("a failed write does not always guarantee that the
	-- backend write did not occur"), so a side counts as touched once its write was tried.
	local all = true
	local attempted = 0
	for index, session in sessions do
		if all then
			attempted = index
			all = write(session.context, session, storeds[index], { id = id, before = kepts[index] }) == "ok"
		end
	end
	local outcome: string? = nil
	if givenId == nil then
		outcome = if all then TxRecord.commitUnnamed(context, storeName, id, recordKeys) else "aborted"
	else
		outcome = TxRecord.settle(context, storeName, id, if all then "done" else "aborted", true)
	end
	if outcome == nil then
		-- The server is closing and the outcome is still unknown (a "done" may have landed and failed to
		-- answer). Nothing is undone and the journals stay: each profile settles it when it next loads,
		-- all from the same record, so all reach the same outcome.
		return { ok = false, reason = "failed", message = "the transaction settles when the profiles next load" }
	end
	if outcome == "done" then
		-- Committed: the journals are cleared by each profile's next write or release, saving two
		-- writes per committed trade. A crash before then is harmless: a done record keeps the data
		-- and the next load settles the leftover journal (see Tx.recover).
		for _, session in sessions do
			session.clearJournal = true
		end
		return if givenId ~= nil then { ok = true, applied = true } else { ok = true }
	end
	undo()
	if outcome == "aborted" then
		-- Nothing may keep the change: put back what was written, journals cleared.
		for index, session in sessions do
			if index <= attempted then
				if write(session.context, session, kepts[index], false) ~= "ok" then
					session.clearJournal = true
				end
			end
		end
	end
	return {
		ok = false,
		reason = if all then "failed" else "lost",
		message = "the transaction was not committed",
	}
end

--> Ends sessions a trade write found lost, once the trade is over.
function TxWork.finishLost(sessions: { Session.Session })
	for _, session in sessions do
		if lostHere[session] then
			lostHere[session] = nil
			Session.finish(session.context, session, "lost")
		end
	end
end

return TxWork
