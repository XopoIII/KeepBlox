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
const Profile = require("./Profile")
const Types = require("./Types")
const Write = require("./Write")

export type Context = Types.Context
export type Session = Types.Session
export type Pending = Types.Pending

const Session = {}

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

--> Saves now (renewing the lease). Returns whether the store holds the data as of this call. An
--> `automatic` save (a renewal) may leave changed data for later, to keep a large profile inside the
--> key's write throughput.
function Session.save(context: Context, session: Session, automatic: boolean?): boolean
	if not session.active then
		return false
	end
	if automatic == true then
		const outcome = session.serial:run(Write.run, context, session, false, true)
		recorded(context, session, outcome)
		return outcome == "stored"
	end
	const joined = session.pending
	if joined then
		table.insert(joined.waiters, coroutine.running())
		return coroutine.yield()
	end
	const pending: Pending = { done = false, stored = false, waiters = {} }
	session.pending = pending
	-- All of it runs in the lane's own thread (see Serial), so a caller the game cancels while it
	-- waits takes neither the shared save nor the answers of those who joined it with it.
	return session.serial:run(function(): boolean
		-- The snapshot is taken from here on: a later call must queue a save of its own.
		if session.pending == pending then
			session.pending = nil
		end
		const ok, outcome = pcall(Write.run, context, session, false, false)
		if ok then
			recorded(context, session, outcome)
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

--> Ends the session with a final save, retrying while the store fails until the write lands, the key
--> turns out to be owned elsewhere, or shutdown runs out of time. Data the store refuses does not
--> hold the release: the data is frozen, so it cannot become storable, and the last good save stays.
function Session.release(context: Context, session: Session, reason: Profile.EndReason)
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
		const outcome = session.serial:run(Write.run, context, session, true, false)
		if outcome == "lost" then
			Session.finish(context, session, "lost")
			return
		elseif outcome == "stored" or outcome == "refused" then
			Session.finish(context, session, reason)
			return
		end
		clock.wait(delay)
		delay = math.min(delay * 2, config.backoffMax)
	end
end

return Session
