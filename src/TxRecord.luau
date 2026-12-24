--!strict
--- The record that decides a transaction: one key in "<store>__trades", open until every profile has
--- written its change, then done (or aborted).
const Call = require("./Call")
const Services = require("./Services")
const Session = require("./Session")

export type Record = Services.DataStore

const TxRecord = {}

--> The data store that holds the transaction records of `storeName`.
function TxRecord.store(context: Session.Context, storeName: string): Record
	return context.services.dataStores:GetDataStore(`{storeName}__trades`)
end

--> Commits an unnamed trade (its id is a fresh GUID) without an open-record round trip: the record
--> is created as "done" in one write only at commit. A failed call may still have landed, so it is
--> tried again until it answers or the server closes; writing the same done record again is
--> harmless. Returns "done" or nil when the server closes before an answer.
function TxRecord.commitUnnamed(context: Session.Context, storeName: string, id: string, keys: { string }): string?
	const store = TxRecord.store(context, storeName)
	const clock = context.services.clock
	const value = { state = "done", keys = keys, at = clock.time() }
	local delay = context.config.backoffMin
	while true do
		const ok = Call.run(clock, context.config.callTimeout, store.SetAsync, store, id, value)
		if ok then
			return "done"
		end
		if context.closing() then
			return nil
		end
		clock.wait(delay)
		delay = math.min(delay * 2, context.config.backoffMax)
	end
end

--> Moves transaction `id` to `want` if it is still open (or missing, when aborting). Returns the
--> outcome that stands, or nil when the store could not be reached.
function TxRecord.decide(context: Session.Context, storeName: string, id: string, want: "done" | "aborted"): string?
	const store = TxRecord.store(context, storeName)
	local outcome: string? = nil
	const ok = Call.update(context.services.clock, context.config.callTimeout, store, id, function(value: any): any
		if type(value) ~= "table" then
			outcome = "aborted"
			return if want == "aborted" then { state = "aborted" } else nil
		end
		if value.state == "open" then
			value.state = want
		end
		outcome = value.state
		return value
	end)
	return if ok then outcome else nil
end

--> Retries `decide` until it answers, the server closes, or (not `patient`) the load's deadline passes.
function TxRecord.settle(
	context: Session.Context,
	storeName: string,
	id: string,
	want: "done" | "aborted",
	patient: boolean
): string?
	const clock = context.services.clock
	const deadline = context.deadline or clock.now() + context.config.loadTimeout
	local delay = context.config.backoffMin
	while true do
		const outcome = TxRecord.decide(context, storeName, id, want)
		if outcome or context.closing() or (not patient and clock.now() >= deadline) then
			return outcome
		end
		clock.wait(delay)
		delay = math.min(delay * 2, context.config.backoffMax)
	end
end

return TxRecord
