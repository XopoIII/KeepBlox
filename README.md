<div align="center">
  <img src="https://raw.githubusercontent.com/XopoIII/KeepBlox/main/docs/src/assets/logo.png" alt="KeepBlox logo" width="160">

# KeepBlox

**Player data for Roblox that loses nothing, fails loudly, and never stalls a frame with its own work.**

[![License](https://img.shields.io/github/license/XopoIII/KeepBlox?style=flat-square&color=%232f9e62)](LICENSE)
[![Release](https://img.shields.io/github/v/release/XopoIII/KeepBlox?style=flat-square&color=%232f9e62)](https://github.com/XopoIII/KeepBlox/releases/latest)
[![Docs](https://img.shields.io/badge/docs-xopoiii.github.io-2f9e62?style=flat-square)](https://xopoiii.github.io/KeepBlox/)

[Documentation](https://xopoiii.github.io/KeepBlox/) ·
[Installation](https://xopoiii.github.io/KeepBlox/getting-started/installation/) ·
[Changelog](CHANGELOG.md)

</div>

KeepBlox keeps session-locked player profiles on DataStore. It reads and writes the same records as
ProfileStore and speaks its lock protocol, so a game can switch by changing one `require`, run old and
new servers side by side during the rollout, and switch back.

> **Status: 0.14.1.** Everything below is proven in the simulator, against ProfileStore, Scribe, Lyra,
> ProfileService, DocumentService, Lapis, DataStore2, Suphi's DataStore Module and a game with no
> library. It is also checked on Roblox's real DataStore, MessagingService and MemoryStore in a private
> test experience (`tests/live`), overload included. It runs in one live public game (Grabby Pit) since
> early October 2026. That is one game and a short time: try it in a test place first.

## Why KeepBlox

### What it promises

Each promise is a spec, and the simulation checks the data invariants after every write, across many
virtual servers and random fault schedules:

- An acknowledged save is never lost, and only one server can write a profile at a time.
- A hand-over request never ends the wrong session, a load that gives up never leaves its server holding
  the key, and a live server whose MemoryStore hangs is never taken for dead.
- A crash loses about one 4 s heartbeat of play: each beat carries a snapshot the next server takes.
- A dead server's keys are taken even when MemoryStore is down: at once when its record is already old,
  and otherwise within `noBeatSteal` (60 s) of a lease that does not move.
- A failed load never writes; data that is not a profile is quarantined, never overwritten.
- A server that loses the session freezes its copy at once, so trades and purchases stop on stale data.
- One bad value (NaN, bad UTF-8, a cycle) never costs the play around it: it is repaired in what is
  stored and reported with its path. What cannot be repaired (over 4 MB, a mixed table, an array with
  holes, number keys: shapes Roblox would silently cut or rename) is refused, and the last good snapshot
  is stored instead.
- A save that looks like a wipe (a top-level key gone, or a profile over 1 KB losing more than 60% of
  its stored size) is reported; with `wipeGuard = "block"` it is held and the last good data stays,
  until the game forces it with `profile:save(true)`.
- Offline messages are consumed exactly once; purchases are granted once within the remembered
  receipt history and never lost to a crash or a failed save.
- Shutdown releases every profile within the deadline; no call retries forever, and a load answers within
  `loadTimeout` in all.
- Under overload the budget goes to saves first: a load waits for the server's budget instead of polling
  it, so the saves that hand players over are not throttled.
- Saving is spread across frames and respects the DataStore request budget: a 1 MB profile's save costs
  at most about 4.2 ms in any one frame.
- A release can be rolled back without locking out a player who played on it (`writeVersion`).

The checker is checked too: 272 small slips in the code that keeps these promises each make the suite
fail (`tests/Mutate.luau`), and the save check is fuzzed against the store's encoding.

### What it gives you

- Offline and admin edits that never kick a player (`store:edit`), and offline messages (`store:message`).
- Trades between two profiles that land in both or in neither (`store:trade`), and the same transaction
  over several profiles (`store:tx`), each optionally named so a retry applies once.
- Shared documents for guilds and clans, updated atomically from any server (`KeepBlox.shared`).
- Jobs due at a time, kept in a data store and run by whichever server sweeps first, with no
  MemoryStore quota to outgrow (`KeepBlox.schedule`).
- Counts every server adds to, summed across the game in batches over sharded keys, each batch
  counted once (`KeepBlox.tally`).
- Leaderboards mirrored to ordered data stores (`leaderboards`).
- Limited stocks sold from every server without overselling (`quantities`), with holds and an
  idempotent take.
- A schema with numbered, testable migrations; deep defaults for template stores. Schema builders for
  flags, sets, big numbers, timed, derived/computed and transient session fields, private (porting aid)
  fields, map key limits, and packed Roblox datatypes (`datatypes = true`, or `"compact"` groups
  arrays/sets of one datatype into one buffer); a typed accessor (`profile:accessor()`) whose path
  writes clamp or reject per field and refuse invalid UTF-8 at once.
- Save outcomes: `onSaveAnswered` says whether every save landed, and why not, with the release's final
  save marked. `store:metrics()` adds counters, bounded duration percentiles, profile sizes, service
  health and DataStore/MemoryStore budget snapshots for dashboards and alerts.
- Idempotent edits by id (`features = { idempotency = true }`), applied once even when a retry lands
  late or two calls with the same id race.
- Releases you can roll back: migrations with a way back (`{ up, down }`) and `writeVersion`, so the
  release before reads everything, renames included. Lapis and DocumentService's `backwardsCompatible`
  covers only changes old code can read as they are.
- Profile-less offline access for Open Cloud tasks: `store:loadOffline`, `export`, `updateOffline` and
  `erase` use the same lock/CAS rules as live servers, while `versions` and `restore` work as before.
- Importer for Lyra's `lyra/records`, shards and transaction markers, honouring its MemoryStore lock;
  Scribe records load natively, with a
  [migration guide](https://xopoiii.github.io/KeepBlox/guides/migrating-from-scribe/) for its `_Scribe`
  ledger and packed buffers.
- Purchases through `KeepBlox.processReceipt`, and version history with a safe restore that can name
  the purchases and top-level fields it takes back (`reportLosses`). Optional compression (Zstandard
  level 1-22, default 9) and opt-in sharding with parallel shard reads for large profiles, and Studio
  modes that never touch live data.
- Types for Luau (`--!strict` throughout) and roblox-ts (`types/index.d.ts`).

## Performance

Every library runs unmodified in the same simulator: the same fakes of DataStore, MemoryStore,
MessagingService and the engine, the same players, faults and seeds (worst case over 20 seeds).

| Library | Violations | A crash loses (steps of play) | Slowest open (s) | Failed opens | Requests per player-hour |
|---|---|---|---|---|---|
| **KeepBlox** | **0** | **4** | 9.3 | **0** | 13.1 + 13.1 |
| ProfileStore | 0 | 287 | 46.6 | 20 | 13.6 + 13.6 |
| Scribe | 0 | 287 | 46.5 | 20 | 14.0 + 14.0 |
| Lyra | 0 | 287 (player locked out: 8 of 40 rejoins) | 62.6 | 75 | 1.0 + 12.9 |
| ProfileService | 0 | 29 | 65.8 | 27 | 122 + 122 |
| DocumentService | 0 | 0 (player locked out: 20 of 40 rejoins) | 15.9 | 389 | 25.9 + 25.9 |
| Lapis | 0 | 0 (player locked out: 20 of 40 rejoins) | 11.9 | 394 | 14 + 14 |
| DataStore2 | 61 | 287 | 8.8 | 0 | 0 + 1 |
| Suphi's DataStore Module | 1 | 0 (player locked out: 20 of 40 rejoins) | 0.5 | 355 | 1 + 120 |
| No library (GetAsync / SetAsync, as the Roblox guides teach) | 63 | 51 | 0.2 | 0 | 1 + 60.7 |

Requests are data store reads + writes. KeepBlox also spends 45.2 MemoryStore units per player-hour on
its server heartbeat, which is how a dead server is known within seconds and how a crash loses only
one beat of play. Scribe and Strata run on ProfileStore's records, so their storage numbers track
ProfileStore's; Lyra keeps its lock in MemoryStore (123.4 units) and shards profiles over 4 MiB,
which KeepBlox now offers opt-in through `shard = { above = n }` (6.4 MiB in 4 writes and a 0.3 s open
for a 6 MiB random profile, against Lyra's 6.8 MiB in 3 writes and 0.5 s; see
[`bench/Large.md`](bench/Large.md), including the partial-write, failed-manifest, crash and shrink
checks). The full tables, every scenario, large profiles and the methodology are in
[`bench/Benchmarks.md`](bench/Benchmarks.md); [`bench/Trades.md`](bench/Trades.md) records transaction
cost (5 requests per transfer, 2 reads and 3 writes, for the durable `store:trade`/`store:tx` against 4
for two non-atomic saves), and [`bench/Datatypes.md`](bench/Datatypes.md) the packed datatype sizes
(compact arrays beat plain tables: 200 Vector3 values 5,004 B -> 3,247 B, CFrames 19,404 B -> 7,515 B).
`luneblox run bench/Report 20` makes the main tables.

## Where it comes from

KeepBlox is built to take over from the libraries games already use.

From ProfileStore or ProfileService, change one line; the keys and their format stay as they are:

```lua
local ProfileStore = require(path.to.KeepBlox.Compat.ProfileStore)
```

The shim is typed: the store, the profile and its signals complete in Studio, and the template given
to `New` types `profile.Data`.

From DocumentService, Lapis, DataKeep, DataStore2, Suphi's DataStore Module or Lyra, point a store at
the old data: each key moves on its first load, and the old data is only read.

```lua
local store = KeepBlox.store("Profiles", {
	template = { coins = 0 },
	import = KeepBlox.importers.DocumentService({ store = "PlayerData" }),
})
```

Scribe's profiles are ProfileStore records too and load as they are; the
[migration guide](https://xopoiii.github.io/KeepBlox/guides/migrating-from-scribe/) covers its `_Scribe`
ledger, packed datatypes and version numbers. `bench/ImportCheck` proves each importer against the
real library.

## Install

- **Wally:** `KeepBlox = "xopoiii/keepblox@0.14.1"` under `[server-dependencies]`.
- **pesde:** `pesde add xopoiii/keepblox -t roblox_server -a KeepBlox`.
- **Studio:** `KeepBlox.rbxm` from the [latest release](https://github.com/XopoIII/KeepBlox/releases/latest).

More in [Installation](https://xopoiii.github.io/KeepBlox/getting-started/installation/).

## Contributing

```sh
rokit install          # the pinned toolchain
lefthook install       # the gates, before every commit
sh scripts/run-tests.sh
luneblox run tests/Mutate --yes   # mutation adequacy: every slip must fail the suite (about 16 min)
luneblox run bench/download && luneblox run bench/Report 20   # the benchmarks
luneblox run tests/live/Serve    # the live check, only in the test experience (tests/live/README.md)
npm ci --prefix docs && npm run build --prefix docs          # the documentation site
```

Tests run on [LuneBlox](https://github.com/XopoIII/LuneBlox), which runs the Luau version and fast flags
Roblox runs.

## License

MIT. See [LICENSE](LICENSE). Vendored reference code in `tests/reference/` keeps its own license.
