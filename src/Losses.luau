--!strict
--- What a change takes away: the top-level fields it removes or changes.
---
---     const losses = Losses.between(before, after)
---     -- { fields = { "coins", "items" } }
---
--- Only top-level string keys are walked; a field whose value differs deeply counts as a loss. The walk
--- is opt-in (`reportLosses` on an edit or a restore), because a large profile is compared in full.
export type Losses = {
	fields: { string },
	--> Purchase ids taken back, when the caller has them (a restore): see Versions.Restored.
	receipts: { string }?,
}

const Record = require("./Record")

const Losses = {}

--> The top-level string fields of `before` that `after` no longer holds, or holds with another value.
function Losses.fields(before: any, after: any): { string }
	const lost: { string } = {}
	if type(before) ~= "table" or type(after) ~= "table" then
		return lost
	end
	for key, value in before do
		if type(key) == "string" and (after[key] == nil or not Record.equal(value, after[key])) then
			table.insert(lost, key)
		end
	end
	table.sort(lost)
	return lost
end

--> A loss report for `before` changed into `after`; `receipts` when the caller knows the ids.
function Losses.between(before: any, after: any, receipts: { string }?): Losses
	const report: Losses = { fields = Losses.fields(before, after) }
	if receipts ~= nil then
		report.receipts = receipts
	end
	return report
end

return Losses
