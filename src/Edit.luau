--!strict
--- Editing a key from a support tool or an admin command, whether its player is online or not.
---
---     const result = store:edit(`u_{userId}`, function(data)
---         data.coins += 100
---     end)
---     if not result.ok and result.reason == "inUse" then
---         store:message(`u_{userId}`, { grant = 100 })  -- online elsewhere: let that server apply it
---     end
---
--- - A profile open on this server is edited in place and saved.
--- - A key nobody holds is claimed quietly (see `LoadOptions.quiet`: no live owner is asked to hand
---   over, so no player is kicked), edited, and released. Migrations and defaults run as on any load.
--- - A key a live server holds is left alone: "inUse". Send it a message instead.
---
--- The edit either lands whole or not at all. When `edit` throws, or its result cannot be stored (the
--- schema refuses it, or it is not storable), the data goes back to what it was and nothing is written.
const Datatype = require("./Datatype")
const Losses = require("./Losses")
const Open = require("./Open")
const Record = require("./Record")
const Schema = require("./Schema")
const Session = require("./Session")
const Undo = require("./Undo")
const Validate = require("./Validate")

export type Failure = Open.Failure | "error" | "refused" | "failed"

export type FailureResult = { ok: false, reason: Failure, message: string? }

--> `data` is a copy of what was stored. `message` explains "error", "refused" and "failed".
--> `losses` is present only when `Options.reportLosses` asks for it. `applied` is present only for an
--> idempotent edit: false when that id had already been stored.
export type Result = { ok: true, data: any, applied: boolean?, losses: Losses.Losses? } | FailureResult

export type Options = {
	--> Polled while the claim waits; true gives up.
	cancel: (() -> boolean)?,
	--> Compare the data before and after the edit, and name the top-level fields it removed or changed.
	--> Off by default: a large profile is walked in full.
	reportLosses: boolean?,
	--> An id that names this logical edit, so a retry applies it once. Requires the store's
	--> `features.idempotency`.
	id: string?,
}

const Edit = {}

const function limitOf(state: Open.State): number?
	return if state.base.compress ~= nil or state.base.shard ~= nil then math.huge else nil
end

const function stored(state: Open.State, data: any): any
	return if state.base.datatypes and state.plan.schema
		then Datatype.pack(state.plan.schema, data, state.base.datatypes == "compact")
		else data
end

-- Runs `edit` on `data`; on any problem restores it, in place, and says why.
const function apply(state: Open.State, data: any, edit: (data: any) -> ()): FailureResult?
	const before = Undo.take(data)
	const ok, problem = pcall(edit, data)
	if not ok then
		Undo.restore(data, before)
		return { ok = false, reason = "error", message = tostring(problem) }
	end
	local _, refusal = Validate.check(stored(state, data), "Data", limitOf(state))
	if refusal == nil and state.plan.schema then
		refusal = Schema.check(state.plan.schema, data)
	end
	if refusal then
		Undo.restore(data, before)
		return { ok = false, reason = "refused", message = refusal }
	end
	return nil
end

const function asProblem(result: FailureResult?): Session.EditProblem?
	if result == nil then
		return nil
	end
	local reason: "error" | "refused" | "failed" = "failed"
	if result.reason == "error" then
		reason = "error"
	elseif result.reason == "refused" then
		reason = "refused"
	end
	return { reason = reason, message = result.message }
end

const function lossesOf(before: any?, after: any): Losses.Losses?
	return if before then Losses.between(before, after) else nil
end

-- The edit on a profile this server already holds.
const function runLive(
	state: Open.State,
	live: Session.Session,
	edit: (data: any) -> (),
	options: Options,
	once: { id: string, at: number }?
): Result
	const profile = live.profile
	local before: any = nil
	const ok, applied, problem = Session.edit(live.context, live, once, function(): Session.EditProblem?
		if options.reportLosses then
			before = Record.copy(profile.Data)
		end
		return asProblem(apply(state, profile.Data, edit))
	end)
	if problem ~= nil then
		return { ok = false, reason = problem.reason, message = problem.message }
	elseif not ok then
		return { ok = false, reason = "failed", message = "the save was not stored" }
	end
	if options.reportLosses and before == nil then
		before = Record.copy(profile.Data)
	end
	const losses = lossesOf(before, profile.Data)
	if once ~= nil then
		return {
			ok = true,
			applied = applied,
			data = Record.copy(profile.Data),
			losses = losses,
		}
	end
	return { ok = true, data = Record.copy(profile.Data), losses = losses }
end

-- The edit on a key this server claims quietly, then releases.
const function runOffline(
	state: Open.State,
	key: string,
	edit: (data: any) -> (),
	options: Options,
	once: { id: string, at: number }?
): Result
	const loaded = Open.load(state, key, { quiet = true, cancel = options.cancel })
	if not loaded.ok then
		return { ok = false, reason = loaded.reason }
	end
	const profile = loaded.profile
	local before: any = nil
	if once ~= nil then
		const session = state.sessions[key]
		if session == nil then
			profile:release()
			return { ok = false, reason = "failed", message = "the loaded key has no session" }
		end
		const ok, applied, problem = Session.edit(session.context, session, once, function(): Session.EditProblem?
			if options.reportLosses then
				before = Record.copy(profile.Data)
			end
			return asProblem(apply(state, profile.Data, edit))
		end)
		profile:release()
		if problem ~= nil then
			return { ok = false, reason = problem.reason, message = problem.message }
		elseif not ok then
			return { ok = false, reason = "failed", message = "the save was not stored" }
		end
		if options.reportLosses and before == nil then
			before = Record.copy(profile.Data)
		end
		return {
			ok = true,
			applied = applied,
			data = Record.copy(profile.Data),
			losses = lossesOf(before, profile.Data),
		}
	end
	if options.reportLosses then
		before = Record.copy(profile.Data)
	end
	const problem = apply(state, profile.Data, edit)
	const data = Record.copy(profile.Data)
	const session = state.sessions[key]
	if problem == nil and session ~= nil then
		-- An explicit edit forces a deliberate wipe through, as on a live profile.
		session.releaseForce = true
	end
	profile:release()
	if problem then
		return problem
	end
	-- The release is the save: it must hold the edit (it does not when the key was lost meanwhile).
	const wanted = Validate.check(stored(state, data), "Data", limitOf(state))
	const saved = Validate.check(stored(state, profile.LastSavedData), "Data", limitOf(state))
	if wanted == nil or saved == nil or wanted.text ~= saved.text then
		return { ok = false, reason = "failed", message = "the release did not store the edit" }
	end
	return { ok = true, data = data, losses = lossesOf(before, data) }
end

function Edit.run(state: Open.State, key: string, edit: (data: any) -> (), options: Options?): Result
	assert(type(edit) == "function", "KeepBlox: edit needs a function")
	const given: Options = options or {}
	local once: { id: string, at: number }? = nil
	if given.id ~= nil then
		assert(type(given.id) == "string" and #given.id > 0, "KeepBlox: an edit id must be a non-empty string")
		assert(state.idempotency, "KeepBlox: edit needs features.idempotency for an id")
		once = { id = given.id, at = os.time() }
	end
	const live = state.sessions[key]
	if live and live.active and not live.releasing then
		return runLive(state, live, edit, given, once)
	end
	return runOffline(state, key, edit, given, once)
end

return Edit
