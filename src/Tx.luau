--!strict
--- Transactions: one change to several profiles that lands in all or in none, even if the server dies
--- midway. `store:trade` is the two-key form.
---
---     const result = store:tx({ keyA, keyB, keyC }, function(dataA, dataB, dataC) ... end)
---
--- Every profile must be open on this server. A record in "<store>__trades" is the commit point; each
--- profile is saved with a journal of the change and its data from before, then the record goes from
--- open to done. All lanes are held in sorted key order. A profile loaded with a journal settles it
--- first: open is aborted, done keeps the data, aborted puts the data from before back. A failure puts
--- every profile back in place.
const Record = require("./Record")
const Session = require("./Session")
const TxRecord = require("./TxRecord")
const TxWork = require("./TxWork")

export type Failure = TxWork.Failure

export type Options = { id: string? }

export type Result = TxWork.Result

const Tx = {}

-- Runs `fn` with every session's lane held, in sorted key order, so two transactions never wait on
-- each other.
const function runLanes(locks: { Session.Session }, index: number, fn: () -> Result): Result
	if index > #locks then
		return fn()
	end
	return locks[index].serial:run(function(): Result
		return runLanes(locks, index + 1, fn)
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
	for _, session in ordered do
		if session.granting then
			error("a purchase grant must not yield (it called store:trade() or store:tx())", 0)
		end
	end
	-- Lanes are taken in key order; the callback sees the profiles in the order the caller named them.
	const locks = table.clone(ordered)
	table.sort(locks, function(a: Session.Session, b: Session.Session): boolean
		return a.key < b.key
	end)
	const recordKeys: { string } = {}
	for _, session in locks do
		table.insert(recordKeys, session.key)
	end
	for _, session in ordered do
		session.trading = true
	end
	const ok, result = pcall(function(): Result
		return runLanes(locks, 1, function(): Result
			return TxWork.run(storeName, ordered, change, givenId, recordKeys)
		end)
	end)
	for _, session in ordered do
		session.trading = false
	end
	if not ok then
		error(result, 0)
	end
	TxWork.finishLost(ordered)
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
