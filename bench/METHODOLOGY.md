## Methodology

**One simulator for every library.** Each library runs unmodified, one copy per virtual server, in
`tests/sim/RobloxEnv`: `game`, `task`, `require`, the DataStore, MemoryStore and MessagingService are fakes
that copy the documented engine behaviour (each fake cites its Roblox doc page), and what the live check
measured where the docs are silent (`tests/live`). Time is virtual and every service
call is a yield point; the seed decides the interleaving, so any run replays exactly from its seed. The
rival libraries are downloaded at exact pins by `bench/download.luau`; ProfileStore and Suphi's DataStore
Module (which ships only as a Roblox asset) are vendored in `tests/reference`. The *No library* row
(`bench/adapters/BareAdapter.luau`) is what the Roblox guides teach: `GetAsync` on join, `SetAsync` on
leave and every 60 s, and everyone saved on BindToClose, with no lock.

**One way to use each library.** Each adapter (`tests/sim/*Adapter.luau`, `bench/adapters/`) uses its
library the way its own documentation tells a game to: load on join, release on leave, kick when the
session ends. An adapter translates, it never adds behaviour. Libraries with no "saved, with this data"
signal are acknowledged at the service boundary: a write the library made commits while its session is
live, and the data that write stored counts as acknowledged (it is exactly what the store holds). Carry
runs its session from the engine's player list, so its adapter joins a Player for the key and leaves it
to release, as a game does. Lyra freezes its data and takes writes as update callbacks, so its adapter
uses that write path; Scribe and Strata write through their typed accessors. Scribe's custom transport
and `OwnReceipts = false` keep the benchmark to storage, and Strata is the released `.rbxm` unpacked
from `Release-v2`. Lyra's `BindToClose` calls `closeAsync()` and Scribe and Strata manage shutdown
themselves, as their documentation says.

**Measured separately.** A library under *Measured separately* is not one games can install and adopt
today: Carry is one ModuleScript with no release or package, and Strata is a released `.rbxm` typed
replication layer over ProfileStore (its storage figures are ProfileStore's). Both are measured with
the same adapters, scenarios and seeds anyway, because a claim about size and speed is answered with
numbers rather than an opinion.

### Sharded failure and cleanup checks

`bench/LargeShards.luau` adds four KeepBlox cases on the 6 MiB random payload: a partial shard write
(shard 2 fails after shard 1 landed), a failed manifest commit after shards landed, a crash right after
a committed save, and a shrink back below the shard threshold. Each is checked on a second server:
the previous or new committed data loads byte for byte, the main key is left or committed as required,
and unreferenced or old-generation shards are left in place as documented (never treated as data,
kept for versions/restore).

**Large profiles.** `luneblox run bench/Large` writes one 6 MiB string of random printable ASCII
(which does not compress below the limit) and one 6 MiB repeated string through each library, releases
the session, loads it on a second server, and compares the string byte for byte. KeepBlox runs with
`compress = { above = 100_000 }` and, in a second row, with `shard = { above = 3_000_000 }` as well;
the others use their default configuration. *Bytes written* is the JSON size of every data store value
the first server committed, including shards and retries.

**The scenarios** (`tests/sim/Scenarios.luau`, and `tests/sim/Beatless.luau` for the ones with no
MemoryStore at all): a player leaves and rejoins elsewhere (`rejoin`), arrives on another server before
the old one noticed (`handoff`), their server crashes (`crash`), their server is cut off from
MessagingService (`partitioned`), three servers want the same key (`thirdRequester`), 50 players on a
closing server (`shutdown`), the data store fails for minutes (`outage`), the data store is still down
when a shutdown runs out of time (`stranded`), the game writes a value the store cannot hold (`poison`),
and everything at once for many players (`soup`).

**The columns.**
- *Violations*: breaches the ledger (`tests/sim/Ledger.luau`) saw. `ack-lost`: a save the library
  acknowledged was later missing. `foreign-write`: a server changed the data while another held the lock.
  `load-count-backwards`: the session counter went back. For a library that keeps no lock in the stored
  value (DataStore2, the game with no library, and Lyra whose lock is in MemoryStore), only `ack-lost`
  applies. A library that keeps the lock in the version's metadata instead of the value (Carry) is read
  there, so `foreign-write` applies to it too. Scribe and Strata keep ProfileStore's record, lock and
  load count.
- *Progress lost*: the most steps of play a reload did not have. It is measured only on loads that
  succeed, so read it with *player locked out*: a library whose lock outlives a crashed server (for
  10 or 30 minutes) loses nothing on paper because the player cannot load at all.
- *Stale owner*: how long a server kept a session active after another server had opened the same key.
  Trades and purchases made meanwhile are made on a copy that will be overwritten.
- *Slowest open* and *failed opens*: how long a player waits for their data, and how many never get it.
  An open whose player had already left is neither: it is not counted.
- *Library errors*: errors the library threw into the game's threads.
- *Requests per player-hour*: data store requests, by the budget they draw on, over an hour of play.
  Each server's budget refills at 60 + 40 per player a minute for reads and for writes; a new server
  starts with a burst (about 600 with one player), and nothing caps what it saves up (both measured
  live). Above that, the experience as a whole may make 300 + 40 x players reads and 300 + 20 x players
  writes a minute, shared by every server; a request over it fails. Every request the game makes draws
  on both, so a library that spends less leaves more to the game.
- *MemoryStore units*: request units per player-hour against MemoryStore's own quota (1000 + 120 per
  user a minute, experience-wide). KeepBlox's heartbeat and Suphi's lock live there.

**Trades.** `luneblox run bench/Trades` measures KeepBlox's own transaction shapes through the same
simulated world and latency: 100 two-player transfers with `store:trade`, `store:tx` and two sequential
`profile:save()` calls, mean over seeds 1-5. It is an applied benchmark, not a cross-library contract:
Lyra's `tx` (patch markers over loaded sessions) and Scribe's Exchange (inventory escrow) differ in API
and guarantees, so wrapping them into one trade would measure the wrapper. Durability of `store:trade`
and `store:tx` is proven by `tests/unit/Trade.luau` (every crash point, random failures, lost answers).

**Reproducibility.** Each scenario and benchmark run builds a fresh `World` with its own seeded
scheduler, fake services and backend; rival modules are required into a fresh `RobloxEnv` per server, so
no library state survives from one run or one library row to the next. `bench/Report` over a fixed seed
count and `bench/Large`/`bench/Trades` therefore produce the same metrics when repeated, in any order;
only the date heading changes, and `bench/Run` notes the one real-time-sensitive measurement (frame
yields). `bench/download` is the only networked step and is run by hand before `Report`, not in CI.

**What is not compared.** CPU time: the engine serializes values natively in Roblox, and in the
simulator it does not, so a library's own CPU cost cannot be separated fairly. KeepBlox's own frame cost
is in `bench/Run.luau`.
