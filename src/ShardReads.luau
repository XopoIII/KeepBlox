--!strict
--- Reads a sharded profile's chunks together, one request per shard in its own thread, so opening a
--- 6 MiB profile waits for the slowest shard instead of the sum of all of them. Each shard keeps the
--- single-shard retry/backoff and deadline rules; the caller gets values in index order, or the same
--- load failures as sequential reads (closing, timeout, a failed read).
const Call = require("./Call")
const Services = require("./Services")

type Slot = {
	ok: boolean,
	value: any,
	err: string?,
	timedOut: boolean?,
	closing: boolean?,
}

export type Values = { any }

const ShardReads = {}

--> Fetches chunks `1..manifest.n` from `store`; each key comes from `keyOf(index)`. Returns the
--> values in order, or nil with a load reason ("closing" or "timeout") and a message.
function ShardReads.fetch(
	context: any,
	store: Services.DataStore,
	manifest: any,
	keyOf: (number) -> string
): (Values?, string?, string?)
	const clock = context.services.clock
	const config = context.config
	const deadline = context.deadline or (clock.now() + config.loadTimeout)
	const closing: (() -> boolean)? = context.closing
	const total = manifest.n
	const slots: { Slot } = {}
	local completed = 0
	local abandoned = false
	local waiter = coroutine.running()
	local waiting = false
	local woken = false

	const function isClosing(): boolean
		if closing == nil then
			return false
		end
		return closing()
	end

	const function wake()
		if woken then
			return
		end
		woken = true
		if waiting then
			clock.spawn(waiter)
		end
	end

	const function worker(index: number)
		const slot: Slot = { ok = false, value = nil }
		slots[index] = slot
		const skey = keyOf(index)
		local delay = config.backoffMin
		while true do
			if abandoned then
				slot.err = "abandoned"
				break
			end
			if isClosing() then
				slot.closing = true
				slot.err = "closing"
				break
			end
			const remaining = deadline - clock.now()
			if remaining <= 1e-6 then
				slot.timedOut = true
				break
			end
			const ok, result, err =
				Call.run(clock, math.min(config.callTimeout, remaining), store.GetAsync, store, skey, false)
			if ok then
				slot.ok = true
				slot.value = result
				break
			end
			-- A failed call returns its error as the second value (`result`), or `err` when the
			-- function returned fewer values; keep the message for the timeout report.
			const failure = if result ~= nil then tostring(result) else tostring(err)
			if abandoned then
				slot.err = "abandoned"
				break
			end
			if clock.now() + delay >= deadline then
				slot.timedOut = true
				slot.err = failure
				break
			end
			if isClosing() then
				slot.closing = true
				slot.err = "closing"
				break
			end
			slot.err = failure
			clock.wait(delay)
			delay = math.min(delay * 2, config.backoffMax)
		end
	end

	for index = 1, total do
		clock.spawn(function()
			const ok, problem = pcall(worker, index)
			if not ok then
				slots[index] = { ok = false, value = nil, err = tostring(problem) }
			end
			completed += 1
			if completed == total then
				wake()
			end
		end)
	end

	while completed < total do
		if isClosing() then
			abandoned = true
			break
		end
		const remaining = deadline - clock.now()
		if remaining <= 1e-6 then
			abandoned = true
			break
		end
		woken = false
		waiting = true
		clock.wait(math.min(remaining, 0.1))
		waiting = false
	end

	if completed < total then
		abandoned = true
		local first: number? = nil
		for index = 1, total do
			const slot = slots[index]
			if slot ~= nil and not slot.ok then
				first = index
				break
			end
		end
		if isClosing() then
			return nil, "closing", "the server is closing while the profile's shards are read"
		end
		if first ~= nil then
			const slot = slots[first]
			if slot ~= nil and slot.err ~= nil and slot.err ~= "abandoned" and slot.err ~= "closing" then
				return nil, "timeout", `shard {first} of {total} could not be read: {slot.err}`
			end
		end
		local missing: number? = nil
		for index = 1, total do
			if slots[index] == nil then
				missing = index
				break
			end
		end
		const where = first or missing or 1
		return nil, "timeout", `shard {where} of {total} could not be read before the deadline`
	end

	const values: Values = table.create(total) :: any
	for index = 1, total do
		const slot = slots[index]
		if slot == nil then
			return nil, "timeout", `shard {index} of {total} could not be read before the deadline`
		end
		if slot.closing then
			return nil, "closing", "the server is closing while the profile's shards are read"
		end
		if slot.timedOut then
			const message = if slot.err ~= nil
					and slot.err ~= "abandoned"
					and slot.err ~= "closing"
				then `shard {index} of {total} could not be read: {slot.err}`
				else `shard {index} of {total} could not be read before the deadline`
			return nil, "timeout", message
		end
		if not slot.ok then
			return nil, "timeout", `shard {index} of {total} could not be read: {slot.err or "failed"}`
		end
		values[index] = slot.value
	end
	return values, nil, nil
end

return ShardReads
