--!strict
--- The shapes a store and its sessions share (see Session, which holds the behaviour).
const Codec = require("./Codec")
const Config = require("./Config")
const Inbox = require("./Inbox")
const Metrics = require("./Metrics")
const Migrate = require("./Migrate")
const Profile = require("./Profile")
const Record = require("./Record")
const Report = require("./Report")
const Serial = require("./Serial")
const Services = require("./Services")
const Shards = require("./Shards")

export type Context = {
	--> The store's name (its data store).
	storeName: string,
	services: Services.Services,
	config: Config.Config,
	dataStore: Services.DataStore,
	identity: Record.Identity,
	--> Reports a problem with a key; the store turns it into its `onError` signal.
	report: Report.Report,
	--> True once the server began shutting down.
	closing: () -> boolean,
	--> The schema and migrations the data follows.
	plan: Migrate.Plan,
	--> What a save that looks like a wipe does: report it, hold it, or neither (see WipeGuard).
	wipeGuard: "warn" | "block" | false,
	--> Called once when a session ends, so the store can forget it.
	forget: (session: Session) -> (),
	--> Called after each save stored the data (`final` on the release): the leaderboards' mirror.
	stored: ((key: string, data: any, final: boolean) -> ())?,
	--> Large profiles are stored compressed (see Codec).
	compress: Codec.Options?,
	--> Profiles over `above` bytes are split across shard keys (see Shards).
	shard: Shards.Options?,
	--> Pack schema-declared Roblox datatype fields into buffers (see Datatype). Needs a schema.
	datatypes: (boolean | "compact")?,
	--> Counters, durations, health and budget snapshot for `store:metrics()`.
	metrics: Metrics.Metrics?,
	--> This server's MemoryStore beat is landing (see Lease); every write tells newcomers so.
	beating: (() -> boolean)?,
	--> A load's: the time (`clock.now()`) it must answer by, one deadline for all its steps (see Open).
	deadline: number?,
}

export type Session = {
	key: string,
	loadCount: number,
	profile: Profile.Profile,
	--> The context this session writes with: the store's, with this session's own identity.
	context: Context,
	active: boolean,
	--> True from the moment a release begins: the data is frozen then, so the final save holds every
	--> change the game made.
	releasing: boolean,
	--> True while a purchase grant runs: a grant that yields is stopped and answered `NotProcessedYet`.
	granting: boolean,
	--> What the session last stored is known; false after a failed write, which may have landed, so
	--> the next write stores the data again (see Write, Snapshots).
	uncertain: boolean,
	--> The canonical text of the data as last stored, when it is small enough to snapshot.
	storedText: string?,
	--> The data as last stored, when it is too large to snapshot: compared without a text instead.
	storedCopy: any?,
	storedSize: number,
	lastDataWrite: number,
	--> When this server last wrote the session's key (`clock.now()`): the session's own writes, its claim
	--> and a message sent from here. A write that can wait leaves `writeSpacing` after it (see Upkeep).
	lastWrite: number,
	nextRenew: number,
	serial: Serial.Serial,
	--> The last validation problem reported, so it is not reported on every renewal.
	lastProblem: string?,
	--> The wipe message already reported, so a held save does not report it on every beat.
	wipeProblem: string?,
	--> The incoming messages and their handlers.
	inbox: Inbox.Inbox,
	--> Save at the next tick the key's write spacing allows, not at the next renewal: a message was
	--> processed, someone sent one, or the beat is back.
	saveSoon: boolean,
	--> Save at the next tick, spacing or not: the beat's trust ran out, and the record must stop vouching
	--> for it before a newcomer could judge the beat dead (see Upkeep.beat).
	saveNow: boolean,
	--> Purchase receipt ids granted into the data, the ones not yet stored included (see Receipts).
	receipts: { string },
	--> The receipt ids the store is known to hold.
	storedReceipts: { [string]: boolean },
	--> The idempotent edit ids the stored record is known to hold (see Edit).
	storedOnce: { [string]: boolean },
	--> Ids of edits whose write failed and was rolled back: the next stored write removes them from
	--> the record, so a retry can apply the edit again.
	forgetOnce: { [string]: boolean },
	--> Force the release's final save through a wipe guard that would hold it (see Edit).
	releaseForce: boolean,
	--> The hand-over subscription, set up before the claim; `done` once the session ended.
	listener: { session: Session?, connection: Services.Connection?, done: boolean },
	--> A manual save waiting in the lane that has not taken its snapshot yet. Later calls join it:
	--> its snapshot will hold their changes, so a game calling `save` in a loop makes one write, not
	--> a queue of them.
	pending: Pending?,
	--> The record holds a settled trade's journal: the next write that stores this data clears it.
	clearJournal: boolean,
	--> The dead owner this session's key was taken from, whose last beat could not be stored: noted
	--> in the record by the release of a session nobody played on (see Open, Owed).
	owed: { jobId: string, loadCount: number, snap: number }?,
	--> Snapshots of the data in this server's MemoryStore entry (see Lease): the number of the latest,
	--> and its text. A write records the number, so a snapshot newer than the stored data is known.
	snapSeq: number,
	snapText: string,
	--> The last beat carried a snapshot of this session: it may write at `renew`, not `renewFallback`.
	snapshotted: boolean,
	--> A trade holds this session's data: no snapshot may catch it half-changed.
	trading: boolean,
	--> The latest snapshot that could be stored, with what went with it: what a write stores when the
	--> data in memory can no longer be (see Lease).
	good: Good?, --> A copy of the data as last stored, and its fingerprint once needed: what a snapshot's edits are
	--> made against (see Snapshots). Nil for a profile too large to walk at every beat.
	base: Base?,
}

export type Base = { text: string, data: any, print: string? }

export type Pending = { done: boolean, stored: boolean, force: boolean, waiters: { thread } }

--> The last snapshot that could be stored: `data` as stored (at the plan's `write` version), `play` as
--> the game has it (at its `version`; the same table when the two are one).
export type Good = {
	text: string,
	size: number,
	hasBuffer: boolean,
	data: any,
	play: any,
	consumed: { [number]: boolean },
	receipts: { string },
}

-- Types only: a module must still return one value.
return {}
