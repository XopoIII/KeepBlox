--!strict
--- One take over a quantity's parts: a named take checks every part for its id before selling, so a
--- retry never sells from another part while the part that recorded the id still has it.
const Part = require("./QuantityParts/Part")
const Shapes = require("./QuantityParts/Shapes")

type Declaration = Shapes.Declaration
type PartState = Shapes.Part
type TakeOptions = Shapes.TakeOptions
type TakeResult = Shapes.TakeResult

export type WithPart = (index: number, transform: (part: PartState?) -> (PartState?, any)) -> (boolean, any)

const QuantityTake = {}

function QuantityTake.run(
	declaration: Declaration,
	parts: number,
	withPart: WithPart,
	now: number,
	count: number,
	options: TakeOptions?
): TakeResult
	const id = options and options.id
	if id and parts > 1 then
		for index = 1, parts do
			local seen = false
			const ok = withPart(index, function(part: PartState?): (PartState?, any)
				if part ~= nil and Part.seen(part, id) then
					seen = true
				end
				return nil, nil
			end)
			if not ok then
				return { ok = false, reason = "failed" }
			elseif seen then
				return { ok = true, took = { part = index }, applied = false }
			end
		end
	end
	const start = if id or parts == 1 then 1 else math.random(1, parts)
	local exists = false
	local open = false
	for offset = 0, parts - 1 do
		const index = ((start + offset - 1) % parts) + 1
		const ok, answer = withPart(index, function(part: PartState?): (PartState?, TakeResult?)
			if part == nil then
				return nil, nil
			end
			exists = true
			if part.closed then
				return nil, nil
			end
			open = true
			Part.prune(part, now)
			if id and Part.seen(part, id) then
				return nil, { ok = true, took = { part = index }, applied = false }
			end
			if part.free < count then
				return nil, nil
			end
			part.free -= count
			part.sold += count
			if id then
				Part.note(part, id, now, declaration.history)
			end
			return part, { ok = true, took = { part = index }, applied = true }
		end)
		if not ok then
			return { ok = false, reason = "failed" }
		elseif answer ~= nil then
			return answer :: TakeResult
		end
	end
	if not exists then
		return { ok = false, reason = "missing" }
	elseif not open then
		return { ok = false, reason = "closed" }
	end
	return { ok = false, reason = "short" }
end

return QuantityTake
