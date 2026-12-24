--!strict
--- A game's use of KeepBlox's public API, type-checked under both of Luau's type solvers and never run.
---
--- Games are checked with whichever solver their project uses, and the old one drops every property
--- written with a `read` or `write` modifier: a game on it could not see `profile.onSaving`,
--- `profile.loadCount` or `store.onError` ("Key not found"). `scripts/type-check.sh` checks this file
--- with the old solver too, so a public type that only the new solver reads fails the gate.
const KeepBlox = require("@keepblox")

-- A list that mixes steps and `{ up, down }` pairs is annotated: the old solver takes a list literal's
-- element type from its first element otherwise.
const MIGRATIONS: { KeepBlox.Migration } = {
	function(data: any)
		data.coins = data.coins or 0
	end,
	{
		up = function(data: any)
			data.items = data.items or {}
		end,
		down = function(data: any)
			data.items = nil
		end,
	},
}

const store: KeepBlox.Store = KeepBlox.store("Profiles", {
	template = { coins = 0, items = {} },
	migrations = MIGRATIONS,
	writeVersion = 1,
	import = KeepBlox.importers.custom({
		name = "Old",
		fetch = function(services: any, key: string): (any, any)
			return services.dataStores:GetDataStore("Old"):GetAsync(key, false)
		end,
		read = function(value: any, _info: any, _now: number): any
			return if value == nil then { kind = "none" } else { kind = "data", data = value }
		end,
	}),
	config = { loadTimeout = 60 },
	studio = "copy",
})

const name: string = store.name
store.onError:connect(function(key: string, message: string)
	print(name, key, message)
end)
-- The kind, a game's to count without parsing the message.
const counts: { [KeepBlox.ErrorKind]: number } = {}
store.onError:connect(function(_key: string, _message: string, kind: KeepBlox.ErrorKind)
	counts[kind] = (counts[kind] or 0) + 1
	if kind == "save" or kind == "leaderboard" or kind == "receipt" then
		warn(kind)
	end
end)

const result: KeepBlox.LoadResult = store:load("u_1", {
	cancel = function(): boolean
		return false
	end,
})
if result.ok then
	const profile: KeepBlox.Profile = result.profile
	const key: string = profile.key
	const loads: number = profile.loadCount
	const created: number = profile.createdAt
	const lastSaved: number = profile.lastSavedAt
	profile:addUserId(1)
	profile.onSaving:connect(function(final: boolean, reason: string?)
		profile.Data.coins += if final then 0 else 1
		print(key, loads, created, lastSaved, reason)
	end)
	profile.onSaved:connect(function(stored: any)
		print(stored.coins)
	end)
	profile.onEnded:connect(function(reason: string)
		print(reason)
	end)
	const saved: boolean = profile:save()
	print(saved, profile:isActive())
	profile:release()
else
	print(result.reason)
end

-- The documented shape: leave early on a failure, and the profile is there after it.
const function early(key: string): KeepBlox.Profile?
	const loaded = store:load(key)
	if not loaded.ok then
		const why: KeepBlox.LoadFailure = loaded.reason
		print(`could not load ({loaded.reason})`, why)
		return nil
	end
	const profile = loaded.profile
	return profile
end
-- The same with the result annotated, and with every option type named.
const function annotated(key: string, options: KeepBlox.LoadOptions): KeepBlox.Profile?
	const loaded: KeepBlox.LoadResult = store:load(key, options)
	if not loaded.ok then
		warn(`could not load ({loaded.reason})`)
		return nil
	end
	loaded.profile.onEnded:connect(function(reason: KeepBlox.EndReason)
		print(reason)
	end)
	return loaded.profile
end
print(early, annotated)

const open: { [string]: KeepBlox.Profile } = store:profiles()
print(open)

const decide = KeepBlox.processReceipt(store, {
	keyFor = function(userId: number): string
		return `u_{userId}`
	end,
	products = {
		[1] = function(profile: KeepBlox.Profile, _receipt: any)
			profile.Data.coins += 100
		end,
	},
})
print(decide)

-- The options built apart from the call, and the callback set where the engine reads it.
const RECEIPTS: KeepBlox.ReceiptOptions = {
	keyFor = function(userId: number): string
		return `u_{userId}`
	end,
	products = {
		[2] = function(profile: KeepBlox.Profile, receipt: KeepBlox.Receipt)
			profile.Data.coins += receipt.ProductId
		end,
	},
	history = 50,
}
game:GetService("MarketplaceService").ProcessReceipt = KeepBlox.processReceipt(store, RECEIPTS)
const named: (KeepBlox.Receipt) -> KeepBlox.ReceiptDecision = store:receipts(RECEIPTS)
const granted: Enum.ProductPurchaseDecision =
	KeepBlox.processReceipt(store, RECEIPTS)({ PlayerId = 1, PurchaseId = "p", ProductId = 2 })
print(named, granted)

-- A store's options built apart from the call.
const SETTINGS: KeepBlox.ConfigOverrides = { loadTimeout = 60, renew = 120 }
const OPTIONS: KeepBlox.StoreOptions = { template = { coins = 0 }, config = SETTINGS, studio = "memory" }
print(KeepBlox.store("Other", OPTIONS))

const outcome = KeepBlox.migrate({ version = 2, migrations = MIGRATIONS }, {}, 0)
const turned = KeepBlox.migrateDown({ version = 2, migrations = MIGRATIONS }, { coins = 0, items = {} }, 1)
print(turned)
print(outcome)

const SHARED: KeepBlox.SharedOptions = { template = {}, config = { callTimeout = 10 } }
const shared: KeepBlox.SharedStore = KeepBlox.shared("Guilds", SHARED)
const sharedName: string = shared.name
shared.onError:connect(function(_key: string, _message: string, kind: KeepBlox.ErrorKind)
	print(kind)
end)
print(sharedName)

-- A schedule: a job put, changed and swept, its handler answering each of its three ways.
const SCHEDULE: KeepBlox.ScheduleOptions = { claim = 60, keep = 3600 }
const reminders: KeepBlox.Schedule = KeepBlox.schedule("Reminders", SCHEDULE)
const put = reminders:put("u_1", os.time() + 60, { crop = "pumpkin" })
if put.ok and put.job then
	const due: number = put.job.due
	print(due)
end
reminders:update("u_1", function(job: KeepBlox.Job?): KeepBlox.Job?
	return if job then { due = job.due + 60, data = job.data } else nil
end)
const swept: KeepBlox.Swept = reminders:sweep(function(_key: string, job: KeepBlox.Job): KeepBlox.Handled
	if job.data == nil then
		return false
	elseif job.due > os.time() then
		return { due = job.due, data = job.data }
	end
	return nil
end, { limit = 10, reserve = 30 })
reminders.onError:connect(function(_key: string, _message: string, kind: KeepBlox.ErrorKind)
	print(kind)
end)
print(swept.done, swept.kept, swept.left, swept.failed, swept.dropped, swept.busy, swept.early)

-- A tally: added to, watched, read and flushed.
const TALLY: KeepBlox.TallyOptions = { interval = 30, shards = 4, remember = 3600, reserve = 20 }
const gives: KeepBlox.Tally = KeepBlox.tally("Gives", TALLY)
gives:add("harvest", 1)
const shown: number = gives:total("harvest")
const watching = gives:watch("harvest", function(total: number)
	print(total)
end)
watching:Disconnect()
const counted: KeepBlox.TallyResult = gives:read("harvest")
if counted.ok then
	print(counted.total + shown)
end
const flushed: boolean = gives:flush()
gives.onError:connect(function(_key: string, _message: string, kind: KeepBlox.ErrorKind)
	print(kind, flushed)
end)

-- A game that types its data names the shape once, on the store; every profile of it carries the shape.
type PlayerData = { coins: number, items: { string } }
const typed: KeepBlox.Store<PlayerData> = KeepBlox.store("Typed", { template = { coins = 0, items = {} } })
const typedResult: KeepBlox.LoadResult<PlayerData> = typed:load("u_1")
if typedResult.ok then
	const typedProfile: KeepBlox.Profile<PlayerData> = typedResult.profile
	const coins: number = typedProfile.Data.coins
	const first: string? = typedProfile.Data.items[1]
	const stored: number = typedProfile.LastSavedData.coins
	const accessor: KeepBlox.Accessor<PlayerData> = typedProfile:accessor()
	const snapshot: PlayerData = accessor:read()
	print(snapshot.coins, accessor:get("coins"))
	accessor:set("coins", snapshot.coins + 1)
	accessor:update("coins", function(value: number): number
		return value + 1
	end)
	const watchingCoins = accessor:observe("coins", function(value: number, old: number)
		print(value, old)
	end)
	watchingCoins:disconnect()
	print(KeepBlox.access(typed, "u_1") == accessor)
	typedProfile.Data.coins += 1
	typedProfile.onSaved:connect(function(saved: PlayerData)
		print(saved.coins)
	end)
	-- A typed profile goes wherever a plain one is taken.
	const plain: KeepBlox.Profile = typedProfile
	print(coins, first, stored, plain)
end
-- The template's own type names the store, so the shape is written once.
const TYPED_TEMPLATE = { coins = 0, items = { "a" } }
const fromTemplate: KeepBlox.Store<typeof(TYPED_TEMPLATE)> =
	KeepBlox.store("FromTemplate", { template = TYPED_TEMPLATE })
const fromTemplateResult = fromTemplate:load("u_1")
if fromTemplateResult.ok then
	const templateCoins: number = fromTemplateResult.profile.Data.coins
	const templateItem: string = fromTemplateResult.profile.Data.items[1]
	print(templateCoins, templateItem)
end
-- The result not annotated, the documented early return, and the open profiles: all typed by the store.
const function typedCoins(key: string): number?
	const loaded = typed:load(key)
	if not loaded.ok then
		return nil
	end
	const coins: number = loaded.profile.Data.coins
	return coins
end
const typedOpen: { [string]: KeepBlox.Profile<PlayerData> } = typed:profiles()
typed:edit("u_1", function(data: PlayerData)
	data.coins += 1
end)
typed:trade("u_1", "u_2", function(a: PlayerData, b: PlayerData)
	a.coins, b.coins = b.coins, a.coins
end)
const metrics: KeepBlox.MetricsSnapshot = typed:metrics()
const health: "healthy" | "degraded" | "outage" = metrics.health.state
print(metrics.loads.total, metrics.saves.stored, metrics.durations.save.p99, health)
const offline: KeepBlox.OfflineLoadResult = typed:loadOffline("u_1")
if offline.ok then
	print(offline.data.coins, offline.loadCount, offline.lastSavedAt)
end
const erased: KeepBlox.OfflineEraseResult = typed:erase("u_1")
print(erased.ok)
-- A purchase handler may name the shape too.
const DT_SCHEMA = KeepBlox.schema.record({
	position = KeepBlox.schema.vector3(),
	view = KeepBlox.schema.cframe({ precision = "exact" }),
	material = KeepBlox.schema.enumItem("Material"),
	flags = KeepBlox.schema.flags({ "trade", "chat" }),
	boost = KeepBlox.schema.timed(KeepBlox.schema.number({ default = 0 })),
	doubled = KeepBlox.schema.derived(KeepBlox.schema.number(), function(data: any): number
		return data.position.X * 2
	end),
})
const datatypeStore: KeepBlox.Store = KeepBlox.store("Datatypes", { schema = DT_SCHEMA, datatypes = true })
const datatypeLoad = datatypeStore:load("u_1")
if datatypeLoad.ok then
	const data = datatypeLoad.profile:accessor():read()
	const position: Vector3 = data.position
	print(position, data.view, data.material)
end
const TYPED_RECEIPTS: KeepBlox.ReceiptOptions = {
	keyFor = function(userId: number): string
		return `u_{userId}`
	end,
	products = {
		[3] = function(profile: KeepBlox.Profile<PlayerData>, _receipt: KeepBlox.Receipt)
			profile.Data.coins += 10
		end,
	},
}
print(typed:receipts(TYPED_RECEIPTS))
-- A typed store goes wherever a plain one is taken.
const plainStore: KeepBlox.Store = typed
print(typedCoins, typedOpen, plainStore, KeepBlox.processReceipt(typed, RECEIPTS))

return nil
