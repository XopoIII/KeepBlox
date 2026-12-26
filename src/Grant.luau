--!strict
--- Whether a purchase grant can be stored as the grant wrote it.
---
--- A grant changes `profile.Data` and returns; a save then validates and may repair a bad value in a
--- copy (see Repair). A grant must not be reported granted if that repair changed what it wrote: the
--- player would be charged for a reward that was left out, or for a field that was dropped with all
--- the balance it held. Repair records the paths it changed, and this module asks whether the value
--- at each such path is the same before and after the grant. A path the grant did not change (an
--- older unrelated bad value) may be repaired without touching the reward.
const Datatype = require("./Datatype")
const Repair = require("./Repair")
const Schema = require("./Schema")
const Types = require("./Types")
const Validate = require("./Validate")

export type Guard = {
	--> Data as it was before the grant this call made; nil when retrying a grant from an earlier call.
	before: any?,
	--> Any repair is unsafe: an earlier pending grant is in the data and its reward is not known here.
	strict: boolean?,
	--> Set when a repair, validation or schema check would change or reject the grant; the caller
	--> rolls the grant back instead of reporting the purchase granted.
	broken: string?,
}

const Grant = {}

type Touch = Repair.Touch

-- Value at a path, or nil when the path does not exist.
const function at(value: any, path: { any }): any
	local current = value
	for _, key in path do
		if type(current) ~= "table" then
			return nil
		end
		current = current[key]
	end
	return current
end

-- Deep equality that also holds for NaN, buffers and cyclic tables.
const function same(a: any, b: any, seen: { [any]: { [any]: boolean } }): boolean
	const kind = type(a)
	if kind ~= type(b) then
		return false
	elseif kind == "number" then
		return a == b or (a ~= a and b ~= b)
	elseif kind == "table" then
		if rawequal(a, b) then
			return true
		end
		local row = seen[a]
		if row ~= nil and row[b] == true then
			return true
		end
		if row == nil then
			row = {}
			seen[a] = row
		end
		row[b] = true
		for key, item in a do
			if not same(item, b[key], seen) then
				return false
			end
		end
		for key in b do
			if a[key] == nil then
				return false
			end
		end
		return true
	elseif kind == "buffer" then
		const length = buffer.len(a)
		if length ~= buffer.len(b) then
			return false
		end
		for index = 0, length - 1 do
			if buffer.readu8(a, index) ~= buffer.readu8(b, index) then
				return false
			end
		end
		return true
	end
	return a == b
end

-- The message of the first repair that changed a value the grant changed, or nil when every repair
-- was of data the grant left as it was.
const function touched(before: any, after: any, touches: { Touch }): string?
	for _, touch in touches do
		if not same(at(before, touch.path), at(after, touch.path), {}) then
			return touch.message
		end
	end
	return nil
end

--> Whether a repair may be stored without losing the grant. When it may not, `grant.broken` is set to
--> the repair that would change the grant's data and false is returned.
function Grant.checkRepair(grant: Guard, fixes: { string }, touches: { Touch }, after: any): boolean
	local block: string? = nil
	if grant.strict or grant.before == nil then
		block = fixes[1]
	else
		block = touched(grant.before, after, touches)
	end
	if block ~= nil then
		grant.broken = block
		return false
	end
	return true
end

-- Whether `data` could be stored as it is (no repair). Used only to tell a grant's own breakage from
-- a defect the profile already had.
const function storableAsIs(context: Types.Context, data: any, elevated: boolean): boolean
	const schema = context.plan.schema
	const stored = if context.datatypes and schema
		then Datatype.pack(schema, data, context.datatypes == "compact")
		else data
	if Validate.check(stored, "Data", if elevated then math.huge else nil, nil, false) == nil then
		return false
	end
	return schema == nil or Schema.check(schema, data) == nil
end

-- Whether `receipts` holds an id the store is not known to hold yet.
function Grant.anyNew(session: Types.Session, receipts: { string }): boolean
	for _, id in receipts do
		if not session.storedReceipts[id] then
			return true
		end
	end
	return false
end

--> Marks `grant` broken when it made data that could previously be stored unstorable (a bad value, a
--> broken schema, or size). A defect the profile already had is left for the normal refusal path.
function Grant.unstorable(
	grant: Guard?,
	context: Types.Context,
	encoded: Validate.Encoded?,
	problem: string?,
	elevated: boolean
)
	if grant == nil or encoded ~= nil or grant.broken ~= nil or grant.before == nil then
		return
	end
	if storableAsIs(context, grant.before, elevated) then
		grant.broken = problem or "the data cannot be stored"
	end
end

return Grant
