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
