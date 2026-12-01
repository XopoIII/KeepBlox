--!strict
--- Putting data back after a change that did not land, into the tables the game already holds.
---
---     local before = Undo.take(profile.Data)
---     -- ... change profile.Data, then fail ...
---     Undo.restore(profile.Data, before)
---
--- `Undo.take` copies the data and remembers the table or buffer each copy came from. `Undo.restore`
--- writes the copy back into those very tables, recursively, and reattaches them where the change
--- replaced them. A game holding `local inv = profile.Data.inv` keeps the same table, so writes to it
--- still reach the profile after a failed edit or trade (see Edit, Trade).
---
--- A table frozen since the copy was taken cannot have changed: the release freezes `Data`, and a
--- failed change does not run after it. It is left as it is.
const Record = require("./Record")

export type Snapshot = { value: any, sources: { [any]: any } }

const Undo = {}

--> A copy of `value`, and the original of every table and buffer in it.
function Undo.take(value: any): Snapshot
	const copy, sources = Record.snapshot(value)
	return { value = copy, sources = sources }
end

-- Puts `target` back to `source` (a copy), writing into the original of each copied table and buffer.
const function restore(
	target: { [any]: any },
	source: { [any]: any },
	sources: { [any]: any },
	seen: { [any]: boolean }
)
	if table.isfrozen(target) or seen[source] then
		return
	end
	seen[source] = true
	for key in target do
		if source[key] == nil then
			target[key] = nil
		end
	end
	for key, value in source do
		const kind = type(value)
		if kind == "table" then
			const restored = if sources[value] ~= nil then sources[value] else value
			target[key] = restored
			restore(restored, value, sources, seen)
		elseif kind == "buffer" then
			local restored = value
			if sources[value] ~= nil then
				restored = sources[value]
				buffer.copy(restored, 0, value)
			end
			target[key] = restored
		else
			target[key] = value
		end
	end
end

--> Puts `target` back, in place, to what `snapshot` copied.
function Undo.restore(target: any, snapshot: Snapshot)
	if type(target) == "table" and type(snapshot.value) == "table" then
		restore(target, snapshot.value, snapshot.sources, {})
	end
end

return Undo
