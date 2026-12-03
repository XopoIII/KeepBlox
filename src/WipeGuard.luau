--!strict
--- A save that looks like a wipe: every top-level key the last stored data had is still there, and the
--- data did not collapse in size. The check is deliberately loud and shallow: it cannot tell a game
--- bug that cleared a profile from a player who sold everything, so the default only reports, and a
--- store opts into holding the save with `wipeGuard = "block"`.
---
--- The baseline is the data of the last successful save (`profile.LastSavedData`) and its stored size.
--- A blocked save renews the lease and leaves that data in place; `profile:save(true)` forces one
--- through. The first save of a session has the loaded data as its baseline, so a load that lost keys
--- before this release is not mistaken for a wipe.
export type Policy = "warn" | "block" | false

const WipeGuard = {}

--> What a store that does not name a policy gets. Flip to "block" once it has run quiet on real games.
WipeGuard.DEFAULT = "warn" :: Policy
--> The share of a profile's stored size it may lose before the check trips (above `MIN_SIZE` bytes).
WipeGuard.TRIP_RATIO = 0.6
--> A profile at or below this size is only checked for a missing top-level key: a small profile can
--> halve for an ordinary reason.
WipeGuard.MIN_SIZE = 1024

--> The policy a store asked for. Absent is `WipeGuard.DEFAULT`; `false` turns the check off.
function WipeGuard.policy(value: any): Policy
	if value == nil then
		return WipeGuard.DEFAULT
	elseif value == false then
		return false
	end
	assert(
		value == "warn" or value == "block",
		`KeepBlox: wipeGuard is "warn", "block" or false, not "{tostring(value)}"`
	)
	return value
end

--> Why `data` looks like a wipe against the last stored `saved` data and `storedSize`, or nil. Called
--> only when the store writes the live version: a turned-down version (`writeVersion`) has a different
--> shape and size, so it has no trustworthy baseline.
function WipeGuard.check(saved: any, data: any, size: number, storedSize: number): string?
	if type(saved) ~= "table" or type(data) ~= "table" then
		return nil
	end
	for key in saved do
		if type(key) == "string" and data[key] == nil then
			return `top-level key "{key}" vanished`
		end
	end
	if storedSize > WipeGuard.MIN_SIZE and size < storedSize * (1 - WipeGuard.TRIP_RATIO) then
		return `serialized size collapsed {storedSize} -> {size} bytes`
	end
	return nil
end

return WipeGuard
