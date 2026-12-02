--!strict
--- A quantity: a stock of units split over parts, sold from every server without overselling.
---
---     local tickets = store:quantity("Tickets")
---     tickets:open()
---     local ok, took = tickets:take(1, { id = "buy:" .. purchaseId })
---
--- Each part is one key of "<store>__quantity_<name>", changed by one UpdateAsync. A take draws from
--- one part; declare enough parts that each holds the largest take the game allows. A hold reserves
--- units for a buyer until it is confirmed (a sale) or released (units back), or its time runs out.
--- The stock lives beside the profiles, so a ProfileStore server never sees it and cannot drop it.
const Call = require("./Call")
const ConfigModule = require("./Config")
const Part = require("./QuantityParts/Part")
const ServicesModule = require("./Services")
const Shapes = require("./QuantityParts/Shapes")

type Config = ConfigModule.Config
type DataStore = ServicesModule.DataStore
type Services = ServicesModule.Services
type PartState = Shapes.Part

export type Mode = Shapes.Mode
export type Declaration = Shapes.Declaration
export type Failure = Shapes.Failure
export type TakeOptions = Shapes.TakeOptions
export type Took = Shapes.Took
export type TakeResult = Shapes.TakeResult
export type HoldHandle = Shapes.HoldHandle
export type Total = Shapes.Total
export type Quantity = Shapes.Quantity

const Quantity = {}

function Quantity.new(
	storeName: string,
	name: string,
	declaration: Declaration,
	getServices: () -> Services,
	getConfig: () -> Config
): Quantity
	Part.check(declaration)
	const parts = declaration.parts
	const function key(index: number): string
		return `part:{index}`
	end
	const function dataStore(services: Services): DataStore
		return services.dataStores:GetDataStore(`{storeName}__quantity_{name}`)
	end
	const function withPart<T>(index: number, transform: (part: PartState?) -> (PartState?, T?)): (boolean, T?)
		const services = getServices()
		const config = getConfig()
		local answer: T? = nil
		const ok = Call.update(
			services.clock,
			config.callTimeout,
			dataStore(services),
			key(index),
			function(value: any): any
				const part: PartState? = if type(value) == "table" and type(value.free) == "number" then value else nil
				const out, result = transform(part)
				answer = result
				return out
			end
		)
		return ok, answer
	end
	const self: Quantity = {
		name = name,
		open = function(_: Quantity): (boolean, Failure?)
			const services = getServices()
			const config = getConfig()
			const store = dataStore(services)
			const split = Part.shares(if declaration.mode == "Final" then declaration.stock or 0 else 0, parts)
			for index = 1, parts do
				const ok = Call.update(services.clock, config.callTimeout, store, key(index), function(value: any): any
					if type(value) == "table" then
						return nil
					end
					return { free = split[index], sold = 0, holds = {}, takes = {} }
				end)
				if not ok then
					return false, "failed"
				end
			end
			return true, nil
		end,
		take = function(_: Quantity, count: number, options: TakeOptions?): TakeResult
			assert(
				type(count) == "number" and count == math.floor(count) and count > 0,
				"KeepBlox: take needs a whole count above 0"
			)
			if declaration.closed then
				return { ok = false, reason = "closed" }
			end
			const services = getServices()
			const now = services.clock.time()
			-- A named take scans in order, so a retry meets the part that recorded its id.
			const start = if (options and options.id) or parts == 1 then 1 else math.random(1, parts)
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
					const id = options and options.id
					if id and Part.seen(part, id) then
						return nil, { ok = true, took = { part = index }, applied = false }
					end
					if part.free < count then
						return nil, nil
					end
					part.free -= count
					part.sold += count
					if id then
						Part.note(part, id, now)
					end
					return part, { ok = true, took = { part = index }, applied = true }
				end)
				if not ok then
					return { ok = false, reason = "failed" }
				elseif answer ~= nil then
					return answer
				end
			end
			if not exists then
				return { ok = false, reason = "missing" }
			elseif not open then
				return { ok = false, reason = "closed" }
			end
			return { ok = false, reason = "short" }
		end,
		hold = function(_: Quantity, count: number, seconds: number): (boolean, HoldHandle | Failure)
			assert(
				type(count) == "number" and count == math.floor(count) and count > 0,
				"KeepBlox: hold needs a whole count above 0"
			)
			assert(type(seconds) == "number" and seconds > 0, "KeepBlox: hold needs a positive number of seconds")
			if declaration.closed then
				return false, "closed"
			end
			const services = getServices()
			const now = services.clock.time()
			const start = if parts == 1 then 1 else math.random(1, parts)
			local exists = false
			local open = false
			for offset = 0, parts - 1 do
				const index = ((start + offset - 1) % parts) + 1
				const ok, answer = withPart(index, function(part: PartState?): (PartState?, (HoldHandle | Failure)?)
					if part == nil then
						return nil, nil
					end
					exists = true
					if part.closed then
						return nil, nil
					end
					open = true
					Part.prune(part, now)
					if part.free < count then
						return nil, nil
					end
					part.free -= count
					const id = services.guid()
					table.insert(part.holds, { id = id, count = count, expires = now + seconds })
					return part, { id = id, part = index, count = count }
				end)
				if not ok then
					return false, "failed"
				elseif answer ~= nil then
					return true, answer :: HoldHandle
				end
			end
			if not exists then
				return false, "missing"
			elseif not open then
				return false, "closed"
			end
			return false, "short"
		end,
		confirm = function(_: Quantity, hold: HoldHandle, options: TakeOptions?): (boolean, Failure?)
			const services = getServices()
			const now = services.clock.time()
			const ok, answer = withPart(hold.part, function(part: PartState?): (PartState?, Failure?)
				if part == nil or part.closed then
					return nil, "missing"
				end
				Part.prune(part, now)
				const id = options and options.id
				if id and Part.seen(part, id) then
					return nil, nil
				end
				const found, index = Part.findHold(part, hold.id)
				if found == nil or index == nil then
					return nil, "expired"
				end
				table.remove(part.holds, index)
				part.sold += found.count
				if id then
					Part.note(part, id, now)
				end
				return part, nil
			end)
			if not ok then
				return false, "failed"
			end
			return answer == nil, answer
		end,
		release = function(_: Quantity, hold: HoldHandle): (boolean, Failure?)
			const services = getServices()
			const now = services.clock.time()
			const ok, answer = withPart(hold.part, function(part: PartState?): (PartState?, Failure?)
				if part == nil or part.closed then
					return nil, "missing"
				end
				Part.prune(part, now)
				const found, index = Part.findHold(part, hold.id)
				if found == nil or index == nil then
					return nil, "expired"
				end
				table.remove(part.holds, index)
				part.free += found.count
				return part, nil
			end)
			if not ok then
				return false, "failed"
			end
			return answer == nil, answer
		end,
		deposit = function(_: Quantity, count: number): (boolean, Failure?)
			assert(
				type(count) == "number" and count == math.floor(count) and count > 0,
				"KeepBlox: deposit needs a whole count above 0"
			)
			if declaration.mode ~= "Open" or declaration.closed then
				return false, "closed"
			end
			const ok = withPart(1, function(part: PartState?): (PartState?, Failure?)
				if part == nil or part.closed then
					return nil, "missing"
				end
				part.free += count
				return part, nil
			end)
			return ok, if ok then nil else "failed"
		end,
		close = function(_: Quantity): (boolean, Failure?)
			const services = getServices()
			const config = getConfig()
			const store = dataStore(services)
			for index = 1, parts do
				const ok = Call.update(services.clock, config.callTimeout, store, key(index), function(value: any): any
					if type(value) ~= "table" then
						return nil
					end
					value.closed = true
					return value
				end)
				if not ok then
					return false, "failed"
				end
			end
			return true, nil
		end,
		total = function(_: Quantity): (Total?, Failure?)
			const services = getServices()
			const config = getConfig()
			const store = dataStore(services)
			const now = services.clock.time()
			local sold, free, held = 0, 0, 0
			for index = 1, parts do
				const ok, value = Call.run(services.clock, config.callTimeout, store.GetAsync, store, key(index))
				if not ok then
					return nil, "failed"
				end
				if type(value) == "table" and type(value.free) == "number" then
					sold += value.sold or 0
					free += value.free + Part.expiredOf(value, now)
					held += Part.holdsOf(value, now)
				end
			end
			return { sold = sold, free = free, held = held }, nil
		end,
	}
	return self
end

return Quantity
