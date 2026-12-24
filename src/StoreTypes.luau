--!strict
--- The public shapes of a store: what `KeepBlox.store` takes, and what it answers.
const Boards = require("./Boards")
const Codec = require("./Codec")
const Config = require("./Config")
const Edit = require("./Edit")
const Features = require("./Features")
const Import = require("./Import")
const Metrics = require("./Metrics")
const Migrate = require("./Migrate")
const Offline = require("./Offline")
const Open = require("./Open")
const Profile = require("./Profile")
const Quantity = require("./Quantity")
const Receipts = require("./Receipts")
const Report = require("./Report")
const Schema = require("./Schema")
const Send = require("./Send")
const Services = require("./Services")
const Shards = require("./Shards")
const Signal = require("./Signal")
const Trade = require("./Trade")
const Versions = require("./Versions")

export type Options = {
	--> The data a new profile starts with. Give this or `schema`, not both.
	template: { [any]: any }?,
	--> The shape of the data (see Schema). New profiles start from its defaults.
	schema: Schema.Node?,
	--> The schema version the data is at now; default: the highest migration.
	version: number?,
	--> Migrations `[n]`, each taking the data from version n - 1 to n (see Migrate): a function, or
	--> `{ up, down }`.
	migrations: { read [number]: Migrate.Migration }?,
	--> The version data is stored at; default: `version`. Below it, the release can be rolled back: the
	--> data is stored turned down to this version, which the release before reads (see Migrate).
	writeVersion: number?,
	--> The engine services; the real ones by default. Tests pass fakes.
	services: Services.Services?,
	--> Overrides for `Config.DEFAULT`.
	config: Config.Overrides?,
	--> Keep profiles in memory, never in a live data store: `true`, or the name of a scratch set. In
	--> Studio without API access, or in a place never published, this happens on its own (see Studio).
	mock: (boolean | string)?,
	--> Fill keys the stored data lacks from the template, deeply, on every load. Default true.
	reconcile: boolean?,
	--> What a save that removes a top-level key or collapses the data does: "warn" (default) reports it
	--> through `onError` and saves; "block" keeps the last good data and answers the save false; false
	--> turns the check off. `profile:save(true)` forces a blocked save through (see WipeGuard).
	wipeGuard: ("warn" | "block" | false)?,
	--> Opt-in features that write extra metadata into the stored record. Off by default, so a rollout
	--> shared with ProfileStore servers stays safe: they may drop what they do not know.
	features: Features.Features?,
	--> What Studio play tests do with data (live servers ignore it):
	--> - "live" (default): the real store when API access is on, memory when it is off;
	--> - "memory": always memory, nothing live is read or written;
	--> - "copy": each profile starts as a copy of its live data (read once, never written), then lives in
	-->   memory. For testing against real profiles without touching them.
	studio: ("live" | "memory" | "copy")?,
	--> Where a key's data comes from on its first load, when moving from another library (see Import
	--> and `KeepBlox.importers`).
	import: Import.Importer?,
	--> Leaderboards: a number read from each profile's data, mirrored to an ordered data store and read
	--> back with `store:leaderboard` (see Boards).
	leaderboards: { [string]: Boards.Board }?,
	leaderboardOptions: Boards.Options?,
	--> Store profiles over `above` bytes compressed (see Codec). Off by default: ProfileStore cannot
	--> read a compressed profile.
	compress: Codec.Options?,
	--> Split profiles over `above` bytes across shard keys (see Shards). Off by default: only
	--> servers with the same option can read them.
	shard: Shards.Options?,
	--> Pack fields declared as Roblox datatypes in the schema into tagged buffers (see Datatype).
	--> `true` packs each field separately; `"compact"` also groups arrays/sets of one datatype into
	--> one buffer (newer readers only). Off by default: reading them needs a server with this option.
	datatypes: (boolean | "compact")?,
	--> Limited stocks sold from every server without overselling (see Quantity).
	quantities: { [string]: Quantity.Declaration }?,
}

export type LoadOptions = Open.LoadOptions
export type LoadResult<T = any> = Open.LoadResult<T>
export type LoadFailure = Open.Failure
export type RestoreOptions = Versions.RestoreOptions
export type MetricsSnapshot = Metrics.Snapshot
export type OfflineLoadResult = Offline.LoadResult
export type OfflineEraseResult = Offline.EraseResult

--> `T` is the shape of the profiles' data: `Store` alone is a store of `any`.
export type Store<T = any> = {
	name: string,
	--> Fires `(key, message, kind)` for every problem worth logging: failed calls, refused data, quarantine.
	--> `kind` is one word of a fixed list, never a key or an id (see Report); a listener may take two.
	onError: Signal.Signal<string, string, Report.ErrorKind>,
	load: (self: Store<T>, key: string, options: LoadOptions?) -> LoadResult<T>,
	--> The open profiles, by key.
	profiles: (self: Store<T>) -> { [string]: Profile.Profile<T> },
	--> Queues an offline message for `key`, open or not (see Send).
	message: (self: Store<T>, key: string, message: { [any]: any }) -> Send.Result,
	--> Past versions of a key, newest last unless asked otherwise (see Versions).
	versions: (self: Store<T>, key: string, query: Versions.Query?) -> { Versions.Version },
	--> The data a key held at a version, or nil.
	readVersion: (self: Store<T>, key: string, version: string) -> any,
	--> Makes a version's data current. Refuses while any server holds the key.
	restore: (self: Store<T>, key: string, version: string, options: Versions.RestoreOptions?) -> Versions.Restored,
	--> A ProcessReceipt callback for this store, answering with a decision's name (see Receipts).
	receipts: (self: Store<T>, options: Receipts.Options) -> (receipt: Receipts.Receipt) -> Receipts.Decision,
	--> Edits a key, open here or nobody's, without kicking anyone (see Edit). "inUse" when a live server
	--> holds it: send a message instead.
	edit: (self: Store<T>, key: string, edit: (data: T) -> (), options: Edit.Options?) -> Edit.Result,
	--> Releases every open profile in parallel, as a server shutdown does, and refuses new loads.
	--> Yields until done or `shutdownDeadline` passes. For tests, and for closing a store early.
	close: (self: Store<T>) -> (),
	--> One change to two profiles open on this server, landing in both or neither (see Trade).
	trade: (
		self: Store<T>,
		keyA: string,
		keyB: string,
		change: (dataA: T, dataB: T) -> (),
		options: Trade.Options?
	) -> Trade.Result,
	--> One change to several profiles open on this server, landing in all or in none (see Tx).
	tx: (self: Store<T>, keys: { string }, change: (...any) -> (), options: Trade.Options?) -> Trade.Result,
	--> A declared limited stock, sold from every server without overselling (see Quantity).
	quantity: (self: Store<T>, name: string) -> Quantity.Quantity,
	--> The top of a leaderboard, `{key, value}` entries, highest first unless asked otherwise.
	leaderboard: (self: Store<T>, name: string, query: Boards.Query?) -> { Boards.Entry },
	--> The entry nearest above `value` on a leaderboard (the lowest value higher than it), or nil.
	leaderboardAbove: (self: Store<T>, name: string, value: number, query: Boards.Query?) -> Boards.Entry?,
	--> The current period of a leaderboard with a period, by this server's clock; nil without one.
	leaderboardPeriod: (self: Store<T>, name: string) -> number?,
	--> Counters, duration percentiles over a bounded window, service health and request budgets.
	metrics: (self: Store<T>) -> Metrics.Snapshot,
	--> Reads a stored profile without a session or Player (Open Cloud tasks). Returns a copy.
	loadOffline: (self: Store<T>, key: string) -> Offline.LoadResult,
	--> Exports a stored profile's data as a copy, like `loadOffline` (Open Cloud tasks).
	export: (self: Store<T>, key: string) -> Offline.LoadResult,
	--> Updates a stored profile through the quiet lock/compare-and-set, like `edit` (Open Cloud).
	updateOffline: (
		self: Store<T>,
		key: string,
		change: (data: T) -> (),
		options: Edit.Options?
	) -> Edit.Result,
	--> Erases a stored key through the lock; refuses with "inUse" while a server holds it.
	erase: (self: Store<T>, key: string) -> Offline.EraseResult,
}

return {}
