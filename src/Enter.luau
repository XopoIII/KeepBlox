--!strict
--- The second half of a load: from the key just claimed to the live session the game holds.
---
--- A trade the key's last server did not finish is settled first (see Trade); otherwise a server that
--- died may have left newer play in MemoryStore, which is stored at once (see Recover). Then the data
--- is unpacked, migrated and filled from the template, and the session is made and listed.
---
--- Nothing here lets go of the key: a load that fails here, or throws, is undone by its caller (see
--- Open), which holds the claim.
const Apart = require("./Apart")
const Codec = require("./Codec")
const Config = require("./Config")
const Datatype = require("./Datatype")
const Import = require("./Import")
const Inbox = require("./Inbox")
const Lock = require("./Lock")
const Messages = require("./Messages")
const Migrate = require("./Migrate")
const Opening = require("./Opening")
const Profile = require("./Profile")
const Record = require("./Record")
const Recover = require("./Recover")
const Report = require("./Report")
const Serial = require("./Serial")
const Session = require("./Session")
const Shards = require("./Shards")
const Signal = require("./Signal")
const Snapshots = require("./Snapshots")
const Trade = require("./Trade")
const Types = require("./Types")
const Upkeep = require("./Upkeep")
const Validate = require("./Validate")

export type Failure = "timeout" | "closing" | "newerSchema" | "migration" | "schema" | "sharded" | "shard"

--> `message` is for `store.onError`, once the key has been given back.
export type Result = { ok: true, session: Session.Session } | { ok: false, reason: Failure, message: string? }

--> What a load needs from its store.
export type State = {
	name: string,
	template: { [any]: any },
	--> The template as a new profile is stored: at the plan's `write` version (see Migrate).
	storedTemplate: { [any]: any },
	--> Fill missing keys from the template on load (a template store; off for the ProfileStore shim).
	reconcile: boolean,
	--> The store allows named idempotent edits (`features.idempotency`).
	idempotency: boolean,
	plan: Migrate.Plan,
	config: Config.Config,
	--> The store's context. Its services can change once (Studio without access switches to memory).
	base: Session.Context,
	sessions: { [string]: Session.Session },
	--> The keys being loaded (see Opening).
	opening: { [string]: Opening.Opening },
	onError: Signal.Signal<string, string, Report.ErrorKind>,
	closing: () -> boolean,
	--> Runs before the first load: the Studio access check.
	prepare: () -> (),
	--> Where missing keys take their data from, when moving from another library.
	importer: Import.Importer?,
	--> This server's MemoryStore beat landed last time (see Lease).
	beating: () -> boolean,
}

const Enter = {}

-- A stable spread of renewal times over the interval, from the key alone.
const function offset(key: string): number
	local hash = 0
	for index = 1, #key do
		hash = (hash * 31 + string.byte(key, index)) % 1000
	end
	return hash / 1000
end

--> Makes the session of `key`, which `taken` claimed for `context`, and lists it in the store. A
--> failure leaves the key claimed and nothing listed.
function Enter.session(
	state: State,
	context: Session.Context,
	key: string,
	taken: Lock.Taken,
	listener: Upkeep.Listener
): Result
	const services = context.services
	const clock = services.clock
	const plan = state.plan
	local record = taken.record
	-- A server without sharding refuses a sharded profile before recovering a dead owner's beat or
	-- touching anything; a server with it reads the chunks after recovery, when they are still needed.
	if Shards.marker(record.Data) and context.shard == nil then
		return {
			ok = false,
			reason = "sharded",
			message = "this profile is sharded, and this store does not enable sharding",
		}
	end
	-- A trade its last server did not finish is settled before anything else (see Trade); otherwise a
	-- server that died may have left newer play in MemoryStore (see Recover).
	const journal = Record.ours(record.MetaData).trade
	if journal == nil then
		local unstored
		record, unstored = Recover.run(context, key, taken.loadCount, record, taken.previous)
		if unstored then
			-- Kept as claimed: undoing this load tries that beat again, against the data as stored.
			taken.record = Record.copy(record)
		else
			-- That beat is seen to: undoing this load has nothing of it left to store (see LetGo).
			taken.previous = nil
		end
	else
		-- A profile in a trade has no snapshot (see Lease): nothing of its last owner is left to store.
		taken.previous = nil
	end
	if Shards.marker(record.Data) then
		const loaded, shardFailure, shardMessage = Shards.read(context, key, record.Data)
		if shardFailure then
			return { ok = false, reason = shardFailure :: any, message = shardMessage }
		end
		record.Data = loaded
	end
	record.Data = Codec.unpack(services.codec, record.Data)
	if journal then
		const settled = Trade.recover(context, state.name, record)
		if settled == nil then
			return { ok = false, reason = "timeout" }
		end
		record.Data = settled
	end
	if context.datatypes and plan.schema then
		record.Data = Datatype.unpack(plan.schema, record.Data)
	end
	-- The data as stored, before any migration: a profile that did not change is not written again.
	const storedInput = if context.datatypes and plan.schema
		then Datatype.pack(plan.schema, record.Data, context.datatypes == "compact")
		else record.Data
	const stored = if journal then nil else Validate.check(storedInput, "Data", nil, Validate.slicer(clock))
	const migrated = Migrate.run(plan, record.Data, Migrate.stored(record))
	if not migrated.ok then
		-- Never hand out, or write back, data this server cannot make sense of.
		return { ok = false, reason = migrated.reason, message = migrated.message }
	end
	record.Data = migrated.data
	if state.reconcile and plan.schema == nil then
		Record.reconcile(record.Data, state.template)
	end
	local session: Session.Session
	const profile = Profile.new(key, taken.loadCount, taken.lastSavedAt, record, clock.spawn, {
		isActive = function(): boolean
			return session.active and not session.releasing
		end,
		save = function(force: boolean?): boolean
			return Session.save(context, session, false, force)
		end,
		release = function()
			-- In a thread the library owns: a caller cancelled between two tries of the final write
			-- must not stop the retries (see Apart).
			Apart.run(clock, function(problem: any)
				state.onError:fire(key, `a release failed after its caller was cancelled: {problem}`, "release")
			end, Session.release, context, session, "released")
		end,
		handle = function(handler: Inbox.Handler)
			session.inbox:handle(handler)
		end,
	}, plan.schema, context.datatypes)
	-- Migrated data is written at the first renewal, with its new schema version.
	const encoded = if migrated.changed then nil else stored
	session = {
		key = key,
		loadCount = taken.loadCount,
		profile = profile,
		context = context,
		active = true,
		releasing = false,
		granting = false,
		uncertain = false,
		storedText = if encoded then encoded.text else "",
		storedCopy = nil,
		storedSize = if encoded then encoded.size else 0,
		lastDataWrite = clock.now(),
		-- The claim just wrote the key.
		lastWrite = clock.now(),
		nextRenew = clock.now() + state.config.renew * (1 + offset(key)),
		serial = Serial.new(clock, function(problem: any)
			state.onError:fire(key, `a write failed after its caller was cancelled: {problem}`, "save")
		end),
		lastProblem = nil :: string?,
		wipeProblem = nil :: string?,
		inbox = Inbox.new(clock, function()
			session.saveSoon = true
		end, function(message: string)
			state.onError:fire(key, message, "message")
		end),
		saveSoon = false,
		saveNow = false,
		receipts = Record.receipts(record.MetaData),
		storedReceipts = {},
		storedOnce = {},
		forgetOnce = {},
		releaseForce = false,
		listener = listener,
		pending = nil :: Session.Pending?,
		clearJournal = journal ~= nil,
		owed = nil :: Lock.Previous?,
		snapSeq = 0,
		snapText = "",
		snapshotted = false,
		trading = false,
		good = nil :: Types.Good?,
		base = nil :: Types.Base?,
	}
	if encoded then
		if context.metrics then
			context.metrics:size(encoded.size)
		end
		Snapshots.stored(context, session, encoded, record.Data, record.Data)
	end
	listener.session = session
	session.inbox:receive(Messages.list(record))
	for _, id in session.receipts do
		session.storedReceipts[id] = true
	end
	for _, entry in Record.once(record.MetaData) do
		if type(entry) == "table" and type(entry[1]) == "string" then
			session.storedOnce[entry[1]] = true
		end
	end
	state.sessions[key] = session
	context.deadline = nil -- the session lives on in this context; the load's deadline does not
	return { ok = true, session = session }
end

return Enter
