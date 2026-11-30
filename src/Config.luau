--!strict
--- The numbers the protocol runs on. Each one is measured against the harness scenarios
--- (tests/scenario/) and the ProfileStore baseline (tests/reference/BASELINE.md). A store can override
--- them for its own profiles, and the harness does, to explore them.

export type Config = {
	--> Seconds between an owner's writes. Every write renews the lease and saves the data if it
	--> changed. What a crash can lose meanwhile is covered by the MemoryStore snapshot in each beat (see
	--> Lease), so this sets the data store cost (300 s: about 13 reads and 13 writes per player-hour),
	--> not the loss. A profile no snapshot covers is written at `renewFallback`.
	renew: number,
	--> Seconds a newcomer waits on a lease that does not move before it takes the key from a
	--> KeepBlox owner it believes dead. Used only when the owner's MemoryStore beat cannot be read.
	--> Must stay well above `renew`.
	death: number,
	--> Seconds after its first hand-over request that a newcomer takes a key from a ProfileStore owner,
	--> as ProfileStore itself does (its SESSION_STEAL).
	profileStoreSteal: number,
	--> A ProfileStore owner's LastUpdate this many seconds old means it is dead (its ASSUME_DEAD).
	profileStoreDead: number,
	--> Seconds a load may take in all before it fails with "timeout".
	loadTimeout: number,
	--> Seconds a single data store call may take before it counts as failed.
	callTimeout: number,
	--> Retry delays for a hand-over poll or a failed call: from `backoffMin`, doubling up to
	--> `backoffMax`.
	backoffMin: number,
	backoffMax: number,
	--> Bytes of data one key may write a minute; a larger profile saves less often (Roblox allows 4 MB).
	writeBytesPerMinute: number,
	--> Seconds a session leaves between its writes to its key, when the write can wait. Roblox takes one
	--> write to a key about every 6 seconds and queues the rest, and a full queue drops requests.
	writeSpacing: number,
	--> Seconds BindToClose waits for releases before it gives up (Roblox allows 30).
	shutdownDeadline: number,
	--> Seconds between an owner's MemoryStore beats (see Lease).
	heartbeat: number,
	--> Seconds between writes of a profile no MemoryStore snapshot covers (too large, holding buffers,
	--> or MemoryStore down): then this, not `renew`, is the most play a crash can lose.
	renewFallback: number,
	--> Seconds a newcomer waits, with no beat from the owner, on a lease that does not move before it takes
	--> the key. An owner without a beat writes at `renewFallback` (see Lease), so this must outlast that
	--> write and the longest a call can take, or a slow owner is taken for a dead one; `Config.resolve`
	--> keeps it above the fallback.
	noBeatSteal: number,
	--> Bytes a profile's snapshot in MemoryStore may take at every beat: its whole data up to this size,
	--> or for a larger profile its edits since it was stored (see Snapshots). The experience's MemoryStore
	--> holds about 1.2 KB per player in all.
	snapshotBytes: number,
	--> Seconds a server's snapshots outlive its last beat: how late after a crash a player can come back
	--> and still get them.
	snapshotTtl: number,
}

--> A store's `config` option: any of the settings, each optional. The `never` indexer makes any other
--> name a type error under the new solver (the old one accepts it, and `Config.resolve` refuses it
--> when the store opens).
export type Overrides = {
	renew: number?,
	death: number?,
	profileStoreSteal: number?,
	profileStoreDead: number?,
	loadTimeout: number?,
	callTimeout: number?,
	backoffMin: number?,
	backoffMax: number?,
	writeBytesPerMinute: number?,
	writeSpacing: number?,
	shutdownDeadline: number?,
	heartbeat: number?,
	renewFallback: number?,
	noBeatSteal: number?,
	snapshotBytes: number?,
	snapshotTtl: number?,
	[string]: never,
}

const Config = {}

Config.DEFAULT = table.freeze({
	renew = 300,
	death = 605,
	profileStoreSteal = 40,
	profileStoreDead = 630,
	loadTimeout = 120,
	callTimeout = 20,
	backoffMin = 1,
	backoffMax = 5,
	writeBytesPerMinute = 3 * 1024 * 1024,
	writeSpacing = 6,
	shutdownDeadline = 25,
	heartbeat = 4,
	renewFallback = 30,
	noBeatSteal = 60,
	snapshotBytes = 1000,
	snapshotTtl = 900,
} :: Config)

--> The defaults with `overrides` applied. Refuses a death time that could mistake a slow owner for a
--> dead one.
function Config.resolve(overrides: Overrides?): Config
	const config: Config = table.clone(Config.DEFAULT) :: any
	if overrides then
		for key, value in overrides :: { [string]: any } do
			assert((Config.DEFAULT :: any)[key] ~= nil, `KeepBlox: unknown setting "{key}"`)
			assert(type(value) == "number" and value > 0, `KeepBlox: setting "{key}" must be a positive number`)
			const target: any = config
			target[key] = value
		end
	end
	assert(config.death >= 2 * config.renew, "KeepBlox: death must be at least twice renew")
	assert(config.backoffMin <= config.backoffMax, "KeepBlox: backoffMin must not exceed backoffMax")
	-- A renewal the spacing held off longer could let a live owner's lease look dead.
	assert(config.writeSpacing <= config.renew, "KeepBlox: writeSpacing must not exceed renew")
	-- A fallback slower than the renewal itself would be no fallback.
	config.renewFallback = math.min(config.renewFallback, config.renew)
	-- A steal with no beat must outlast the owner's fallback write, or a live owner is taken for a dead
	-- one; a store that slows its fallback gets the longer wait without asking for it.
	config.noBeatSteal =
		math.min(math.max(config.noBeatSteal, config.renewFallback + 2 * config.heartbeat), config.death)
	return config
end

return Config
