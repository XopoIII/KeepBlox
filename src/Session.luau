--!strict
--- One open session: its writes (renewals, saves, the release), one at a time.
---
--- Every write goes through `Lock.save`, so it lands only while this session still owns the key. A
--- write that finds the key owned elsewhere ends the session at once: it is marked lost, its data
--- is frozen, and the game is told. That is how a lost session stops trades on a stale copy
--- (guarantee 6).
---
--- The write pipeline itself lives in Write; this module runs it in the session's lane and turns its
--- result into the session's ending. A save the store refused answers false (the last good save
--- stays), while a release still ends: the data is frozen, and the store holds the last good copy.
const Grant = require("./Grant")
const Profile = require("./Profile")
const Types = require("./Types")
const Undo = require("./Undo")
const Write = require("./Write")

export type Context = Types.Context
export type Session = Types.Session
export type Pending = Types.Pending

const Session = {}

const function noted(context: Context, operation: string, outcome: string, started: number)
	const metrics = context.metrics
	if metrics ~= nil then
		metrics:observe(operation, outcome, context.services.clock.now() - started)
	end
end

--> Ends `session` for `reason`: it stops writing, its data is frozen, and the game is told.
function Session.finish(context: Context, session: Session, reason: Profile.EndReason)
	if not session.active then
		return
	end
	session.active = false
	session.inbox:close()
	session.listener.done = true
	if session.listener.connection then
		session.listener.connection:Disconnect()
		session.listener.connection = nil
	end
	Profile.freeze(session.profile.Data)
	context.forget(session)
	session.profile.onEnded:fire(reason)
end

-- What a write that stored, or stored and asked to hand over, means to the session.
const function recorded(context: Context, session: Session, outcome: Write.Result)
	if outcome == "lost" then
		Session.finish(context, session, "lost")
	elseif outcome == "handOver" then
		-- Another server asked for the key: hand it over now, with a final save.
		context.services.clock.spawn(Session.release, context, session, "handedOver")
	end
end

-- Tells the game what one write did; `final` marks the release's save.
const function answered(session: Session, outcome: Write.Result, final: boolean): boolean
	const stored = outcome == "stored" or outcome == "handOver"
	session.profile.onSaveAnswered:fire(stored, outcome, final)
	return stored
end

--> Saves now (renewing the lease). Returns whether the store holds the data as of this call. An
--> `automatic` save (a renewal) may leave changed data for later, to keep a large profile inside the
--> key's write throughput.
function Session.save(context: Context, session: Session, automatic: boolean?, force: boolean?): boolean
	if session.granting then
		error("a purchase grant must not yield (it called profile:save())", 0)
	end
	const started = context.services.clock.now()
	if not session.active then
		noted(context, "save", "refused", started)
		return false
	end
	if automatic == true then
		const outcome = session.serial:run(Write.run, context, session, false, true, nil)
		recorded(context, session, outcome)
		answered(session, outcome, false)
		noted(context, "save", outcome, started)
		return outcome == "stored"
	end
	const joined = session.pending
	if joined then
		if force == true then
			joined.force = true
		end
		table.insert(joined.waiters, coroutine.running())
		return coroutine.yield()
	end
	const pending: Pending = { done = false, stored = false, force = force == true, waiters = {} }
	session.pending = pending
	-- All of it runs in the lane's own thread (see Serial), so a caller the game cancels while it
	-- waits takes neither the shared save nor the answers of those who joined it with it.
	return session.serial:run(function(): boolean
		-- The snapshot is taken from here on: a later call must queue a save of its own.
		if session.pending == pending then
			session.pending = nil
		end
		const ok, outcome = pcall(Write.run, context, session, false, false, nil, pending.force, nil)
		if ok then
			recorded(context, session, outcome)
			answered(session, outcome, false)
			noted(context, "save", outcome, started)
		else
			answered(session, "failed", false)
			noted(context, "save", "failed", started)
		end
		pending.done = true
		pending.stored = ok and (outcome == "stored" or outcome == "handOver")
		for _, waiter in pending.waiters do
			-- A waiter the game cancelled while it waited is gone for good: waking it only errors.
			if coroutine.status(waiter) ~= "dead" then
				context.services.clock.spawn(waiter, pending.stored)
			end
		end
		if not ok then
			error(outcome, 0)
		end
		return pending.stored
	end)
end

-- A problem an idempotent edit's own function found; `reason` is "error", "refused" or "failed".
export type EditProblem = { reason: "error" | "refused" | "failed", message: string? }

--> One write inside the session's lane, with the write's outcome recorded and announced. Re-raises
--> a write that threw after announcing it failed.
function Session.write(
	context: Context,
	session: Session,
	once: { id: string, at: number }?,
	force: boolean?,
	grant: Grant.Guard?
): Write.Result
	const ok, outcome = pcall(Write.run, context, session, false, false, once, force, grant)
	if not ok then
		answered(session, "failed", false)
		error(outcome, 0)
	end
	recorded(context, session, outcome)
	answered(session, outcome, false)
	return outcome :: Write.Result
end

--> Runs `apply` and saves it, once per `once.id` when given, inside the session's lane. The undo
--> copy is taken inside the lane, so a change made while this waited (a purchase, a save) is not
--> wiped by an edit that fails. Returns whether it is stored, whether `apply` ran now, and the
--> problem when it did not.
function Session.edit(
	context: Context,
	session: Session,
	once: { id: string, at: number }?,
	apply: () -> EditProblem?
): (boolean, boolean, EditProblem?)
	if session.granting then
		error("a purchase grant must not yield (it called store:edit())", 0)
	end
	if not session.active then
		return false, false, { reason = "failed", message = "the session has ended" }
	end
	return session.serial:run(function(): (boolean, boolean, EditProblem?)
		if not session.active or session.releasing then
			return false, false, { reason = "failed", message = "the session has ended" }
		end
		if once ~= nil and session.storedOnce[once.id] then
			return true, false, nil
		end
		const before = Undo.take(session.profile.Data)
		const problem = apply()
		if problem ~= nil then
			Undo.restore(session.profile.Data, before)
			return false, false, problem
		end
		const ok, outcome = pcall(Session.write, context, session, once, true, nil)
		if not ok then
			if session.active and not session.releasing then
				Undo.restore(session.profile.Data, before)
				if once ~= nil then
					session.forgetOnce[once.id] = true
				end
			end
			error(outcome, 0)
		end
		if outcome == "stored" or outcome == "handOver" then
			if once ~= nil then
				session.storedOnce[once.id] = true
				session.forgetOnce[once.id] = nil
			end
			return true, true, nil
		end
		if session.active and not session.releasing then
			Undo.restore(session.profile.Data, before)
			if once ~= nil then
				session.forgetOnce[once.id] = true
			end
		end
		return false, true, { reason = "failed", message = "the save was not stored" }
	end)
end

--> Ends the session with a final save, retrying while the store fails until the write lands, the key
--> turns out to be owned elsewhere, or shutdown runs out of time. Data the store refuses does not
--> hold the release: the data is frozen, so it cannot become storable, and the last good save stays.
function Session.release(context: Context, session: Session, reason: Profile.EndReason)
	if session.granting then
		error("a purchase grant must not yield (it called profile:release())", 0)
	end
	const started = context.services.clock.now()
	const clock = context.services.clock
	const config = context.config
	if session.active and not session.releasing then
		-- From here the game sees the profile as ended: it gets one last chance to write, then the
		-- data freezes, so the final save holds every change the game made.
		session.releasing = true
		session.profile.onSaving:fire(true, reason)
		Profile.freeze(session.profile.Data)
	end
	local delay = config.backoffMin
	while session.active do
		const outcome = session.serial:run(Write.run, context, session, true, false, nil, session.releaseForce)
		answered(session, outcome, true)
		if outcome == "lost" then
			Session.finish(context, session, "lost")
			noted(context, "release", "lost", started)
			return
		elseif outcome == "stored" or outcome == "refused" then
			Session.finish(context, session, reason)
			noted(context, "release", "released", started)
			return
		end
		clock.wait(delay)
		delay = math.min(delay * 2, config.backoffMax)
	end
end

return Session
