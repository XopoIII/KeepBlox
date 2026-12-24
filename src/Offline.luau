--!strict
--- Offline access for Open Cloud tasks and tools: read a stored profile without a Player or session,
--- export its data, and erase a key through the lock. Update offline is `store:edit` (a compare-and-set
--- through the quiet claim); versions and restore are already offline-safe.
const Call = require("./Call")
const Codec = require("./Codec")
const Datatype = require("./Datatype")
const Migrate = require("./Migrate")
const Open = require("./Open")
const Record = require("./Record")
const Session = require("./Session")
const Shards = require("./Shards")

export type LoadFailure =
	| "none"
	| "foreign"
	| "sharded"
	| "shard"
	| "timeout"
	| "closing"
	| "newerSchema"
	| "migration"
	| "schema"
	| "failed"

export type LoadResult =
	{ ok: true, data: any, loadCount: number, lastSavedAt: number }
	| { ok: false, reason: LoadFailure, message: string? }

export type EraseResult = { ok: true } | { ok: false, reason: Open.Failure | "inUse" | "failed", message: string? }

const Offline = {}

--> Reads `key` without claiming it or opening a session. The data is decoded, unpacked, migrated,
--> reconciled and returned as a copy; a missing key is `"none"`.
function Offline.load(state: Open.State, key: string): LoadResult
	assert(type(key) == "string" and #key > 0 and #key <= 50, "KeepBlox: a key is 1-50 characters")
	const context = table.clone(state.base)
	const clock = context.services.clock
	const config = context.config
	const deadline = clock.now() + config.loadTimeout
	context.deadline = deadline
	local record: any = nil
	local delay = config.backoffMin
	while true do
		const ok, value, err =
			Call.run(clock, config.callTimeout, context.dataStore.GetAsync, context.dataStore, key, false)
		if ok then
			record = value
			break
		end
		context.report(key, `offline read failed: {err}`, "load")
		if clock.now() + delay >= deadline or context.closing() then
			return { ok = false, reason = "failed", message = tostring(err) }
		end
		clock.wait(delay)
		delay = math.min(delay * 2, config.backoffMax)
	end
	const kind = Record.classify(record)
	if kind == "missing" or kind == "messagesOnly" then
		return { ok = false, reason = "none" }
	elseif kind ~= "profile" then
		return { ok = false, reason = "foreign" }
	end
	const raw, shardFailure, shardMessage = Shards.read(context, key, record.Data)
	if shardFailure then
		return { ok = false, reason = shardFailure :: LoadFailure, message = shardMessage }
	end
	local data: any = nil
	const decoded, codecProblem = pcall(Codec.unpack, context.services.codec, raw)
	if not decoded then
		return { ok = false, reason = "failed", message = tostring(codecProblem) }
	end
	data = codecProblem
	if context.datatypes and context.plan.schema then
		data = Datatype.unpack(context.plan.schema, data)
	end
	const migrated = Migrate.run(context.plan, data, Migrate.stored(record))
	if not migrated.ok then
		context.report(key, migrated.message, "migration")
		return { ok = false, reason = migrated.reason :: LoadFailure, message = migrated.message }
	end
	data = migrated.data
	if state.reconcile and context.plan.schema == nil then
		Record.reconcile(data, state.template)
	end
	return {
		ok = true,
		data = Record.copy(data),
		loadCount = record.MetaData.SessionLoadCount or 0,
		lastSavedAt = record.MetaData.LastUpdate or 0,
	}
end

--> Erases `key`: refuses while any server holds the profile (`"inUse"`), otherwise takes the quiet
--> lock, removes the key and ends the session without writing anything back.
function Offline.erase(state: Open.State, key: string): EraseResult
	assert(type(key) == "string" and #key > 0 and #key <= 50, "KeepBlox: a key is 1-50 characters")
	const loaded = Open.load(state, key, { quiet = true })
	if not loaded.ok then
		const mapped: any = if loaded.reason == "open" then "inUse" else loaded.reason
		return { ok = false, reason = mapped }
	end
	const session = state.sessions[key]
	if session == nil then
		return { ok = false, reason = "failed", message = "the erased key has no session to let go" }
	end
	const context = session.context
	const clock = context.services.clock
	const config = context.config
	const ok, err = Call.run(clock, config.callTimeout, context.dataStore.RemoveAsync, context.dataStore, key)
	if not ok then
		context.report(key, `erase failed: {err}`, "release")
		Session.release(context, session, "released")
		return { ok = false, reason = "failed", message = tostring(err) }
	end
	Session.finish(context, session, "released")
	return { ok = true }
end

return Offline
