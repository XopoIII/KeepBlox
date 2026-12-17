--!strict
--- The pieces of a quantity's parts: the declaration check, the stock split, and the hold and take
--- lists every writer prunes the same way.
const Shapes = require("./Shapes")

type Declaration = Shapes.Declaration
type Hold = Shapes.Hold
type Part = Shapes.Part

const Part = {}

--> Refuses a declaration that could not be opened or would oversell.
function Part.check(declaration: Declaration): ()
	assert(type(declaration) == "table", "KeepBlox: a quantity needs a declaration")
	assert(
		type(declaration.parts) == "number" and declaration.parts == math.floor(declaration.parts),
		"KeepBlox: quantity parts must be an integer"
	)
	assert(declaration.parts >= 1 and declaration.parts <= 64, "KeepBlox: quantity parts must be 1 to 64")
	assert(declaration.mode == "Final" or declaration.mode == "Open", "KeepBlox: quantity mode is Final or Open")
	if declaration.mode == "Final" then
		assert(
			type(declaration.stock) == "number"
				and declaration.stock == math.floor(declaration.stock)
				and declaration.stock >= 0,
			"KeepBlox: a Final quantity needs a whole stock"
		)
	else
		assert(declaration.stock == nil, "KeepBlox: an Open quantity leaves stock out")
	end
	if declaration.history ~= nil then
		assert(
			type(declaration.history) == "number"
				and declaration.history == math.floor(declaration.history)
				and declaration.history > 0,
			"KeepBlox: a quantity's history must be a whole number above 0"
		)
	end
end

--> The stock split over `parts`, the first parts taking the remainder.
function Part.shares(stock: number, parts: number): { number }
	const out = {}
	const base = math.floor(stock / parts)
	local left = stock - base * parts
	for index = 1, parts do
		out[index] = base + (if index <= left then 1 else 0)
	end
	return out
end

--> Returns expired holds' units to free stock; true when a hold expired.
function Part.prune(part: Part, now: number): boolean
	local kept = {}
	local changed = false
	for _, hold in part.holds do
		if hold.expires <= now then
			part.free += hold.count
			changed = true
		else
			table.insert(kept, hold)
		end
	end
	if changed then
		part.holds = kept
	end
	return changed
end

--> Units held by holds that have not expired.
function Part.holdsOf(part: Part, now: number): number
	local held = 0
	for _, hold in part.holds do
		if hold.expires > now then
			held += hold.count
		end
	end
	return held
end

--> Units in holds that have expired: free, though `prune` has not returned them yet.
function Part.expiredOf(part: Part, now: number): number
	local expired = 0
	for _, hold in part.holds do
		if hold.expires <= now then
			expired += hold.count
		end
	end
	return expired
end

--> A hold by id, and its index in the part's list.
function Part.findHold(part: Part, id: string): (Hold?, number?)
	for index, hold in part.holds do
		if hold.id == id then
			return hold, index
		end
	end
	return nil, nil
end

--> Records a named take, keeping the newest `limit` ids when one is set.
function Part.note(part: Part, id: string, at: number, limit: number?)
	table.insert(part.takes, { id = id, at = at })
	while limit ~= nil and #part.takes > limit do
		table.remove(part.takes, 1)
	end
end

--> Whether a take with `id` is in the part's list.
function Part.seen(part: Part, id: string): boolean
	for _, take in part.takes do
		if take.id == id then
			return true
		end
	end
	return false
end

return Part
