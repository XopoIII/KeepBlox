--!strict
--- A store: the profiles of one data store, their renewals, shutdown and offline helpers.
const Boards = require("./Boards")
const Codec = require("./Codec")
const Config = require("./Config")
const Datatype = require("./Datatype")
const Edit = require("./Edit")
const Features = require("./Features")
const Metrics = require("./Metrics")
const Migrate = require("./Migrate")
const Offline = require("./Offline")
const Open = require("./Open")
const Opening = require("./Opening")
const Profile = require("./Profile")
const Quantity = require("./Quantity")
const Receipts = require("./Receipts")
const Record = require("./Record")
const Report = require("./Report")
const Schema = require("./Schema")
const Send = require("./Send")
const Services = require("./Services")
const Session = require("./Session")
const Shards = require("./Shards")
const Signal = require("./Signal")
const StoreTypes = require("./StoreTypes")
const Studio = require("./Studio")
const Trade = require("./Trade")
const Tx = require("./Tx")
const Upkeep = require("./Upkeep")
const Validate = require("./Validate")
const Versions = require("./Versions")
const WipeGuard = require("./WipeGuard")
export type Options = StoreTypes.Options
export type LoadOptions = StoreTypes.LoadOptions
export type LoadResult<T = any> = StoreTypes.LoadResult<T>
export type LoadFailure = StoreTypes.LoadFailure
export type RestoreOptions = StoreTypes.RestoreOptions
export type OfflineLoadResult = StoreTypes.OfflineLoadResult
export type OfflineEraseResult = StoreTypes.OfflineEraseResult
export type Store<T = any> = StoreTypes.Store<T>

const Store = {}
function Store.new(name: string, options: Options): Store
	assert(type(name) == "string" and #name > 0, "KeepBlox: a store needs a name")
	assert(type(options) == "table", "KeepBlox: a store needs options")
	assert(
		(options.template == nil) ~= (options.schema == nil),
		"KeepBlox: a store needs a template or a schema, and not both"
	)
	const plan = Migrate.plan(options.schema, options.version, options.migrations, options.writeVersion)
	const datatypeOption = options.datatypes
	assert(
		datatypeOption == nil or datatypeOption == false or datatypeOption == true or datatypeOption == "compact",
		'KeepBlox: datatypes is true, false or "compact"'
	)
	const datatypes = datatypeOption == true or datatypeOption == "compact"
	const compactDatatypes = datatypeOption == "compact"
	if datatypes then
		assert(options.schema, "KeepBlox: datatypes needs a schema")
	elseif options.schema ~= nil and Datatype.uses(options.schema) then
		error('KeepBlox: this schema declares Roblox datatypes; open the store with datatypes = true or "compact"', 2)
	end
	const template = if options.schema then Schema.default(options.schema) else Record.copy(options.template)
	const checkedTemplate = if datatypes then Datatype.pack(plan.schema, template, compactDatatypes) else template
	assert(
		type(template) == "table" and Validate.check(checkedTemplate, "template"),
		"KeepBlox: the template must be storable"
	)
	const wipeGuard = WipeGuard.policy(options.wipeGuard)
	const migratedTemplate = Migrate.template(plan, template, Record.copy)
	const storedTemplate = if datatypes
		then Datatype.pack(plan.schema, migratedTemplate, compactDatatypes)
		else migratedTemplate
	const config = Config.resolve(options.config)
	const studio = options.studio or "live"
	assert(
		studio == "live" or studio == "memory" or studio == "copy",
		`KeepBlox: studio is "live", "memory" or "copy", not "{studio}"`
	)
	const origin = options.services or require("./RobloxServices").build()
	const onError: Signal.Signal<string, string, Report.ErrorKind> = Signal.new(origin.clock.spawn)
	const metrics = Metrics.new(origin.clock)
	const function report(key: string, message: string, kind: Report.ErrorKind)
		metrics:error(kind)
		onError:fire(key, message, kind)
	end
	-- Studio may put the store in memory: at once (an unpublished place), or after the read its first
	-- load makes (no API access). Either is reported on that first load, once someone listens.
	const chosen = Studio.choose(origin, name, options.mock, studio, report)
	const services = chosen.services
	const sessions: { [string]: Session.Session } = {}
	const opening: { [string]: Opening.Opening } = {}
	const ended: { [string]: number } = {}
	local closing = false
	const base: Session.Context = {
		storeName = name,
		services = services,
		config = config,
		dataStore = chosen.dataStore,
		identity = { placeId = services.placeId, jobId = services.jobId, guid = "" },
		plan = plan,
		wipeGuard = wipeGuard,
		report = report,
		closing = function(): boolean
			return closing
		end,
		metrics = metrics,
		forget = function(session: Session.Session)
			ended[session.key] = session.loadCount
			if sessions[session.key] == session then
				sessions[session.key] = nil
			end
		end,
	}
	if datatypes then
		base.datatypes = if compactDatatypes then "compact" else true
	end
	if options.shard then
		const shard = Shards.options(options.shard)
		assert(services.codec, "KeepBlox: these services cannot shard")
		base.shard = shard
	end
	if options.compress then
		assert(services.codec, "KeepBlox: these services cannot compress")
		base.compress = Codec.options(options.compress)
	end
	const boards = if options.leaderboards
		then Boards.new(function(): Services.Services
			return base.services
		end, name, options.leaderboards, options.leaderboardOptions, base.report, config.callTimeout)
		else nil
	if boards then
		base.stored = function(key: string, data: any, final: boolean)
			boards:stored(key, data, final)
		end
	end

	const internals: Upkeep.Internals = {
		context = function(): Session.Context
			return base
		end,
		sessions = sessions,
		opening = opening,
		ended = ended,
		closing = function(): boolean
			return closing
		end,
	}
	const beating = { ok = false, sentAt = -math.huge }
	base.beating = function(): boolean
		return beating.ok
	end
	const beatOnce, checkBeat = Upkeep.beat(internals, beating)
	Upkeep.renew(internals, checkBeat)
	const closeAll = Upkeep.shutdown(internals, function()
		closing = true
	end)

	const state: Open.State = {
		name = name,
		template = template,
		storedTemplate = storedTemplate,
		reconcile = options.reconcile ~= false,
		idempotency = Features.idempotency(Features.check(options.features)),
		plan = plan,
		config = config,
		base = base,
		sessions = sessions,
		opening = opening,
		onError = onError,
		closing = function(): boolean
			return closing
		end,
		prepare = Studio.guard(chosen, name, report, function()
			base.services = chosen.services
			base.dataStore = chosen.dataStore
		end),
		importer = options.import,
		beating = function(): boolean
			-- A load before the first beat landed beats first: its record must say the server beats.
			if not beating.ok then
				beatOnce()
			end
			return beating.ok
		end,
	}
	const quantities: { [string]: Quantity.Quantity } = {}

	return {
		name = name,
		onError = onError,
		load = function(_: Store, key: string, loadOptions: LoadOptions?): LoadResult
			const started = origin.clock.now()
			const result = Open.load(state, key, loadOptions)
			metrics:observe("load", if result.ok then "ok" else (result :: any).reason, origin.clock.now() - started)
			return result
		end,
		message = function(_: Store, key: string, message: { [any]: any }): Send.Result
			return Send.message(internals, key, message)
		end,
		versions = function(_: Store, key: string, query: Versions.Query?): { Versions.Version }
			return Versions.list(base, key, query)
		end,
		readVersion = function(_: Store, key: string, version: string): any
			return Versions.read(base, key, version)
		end,
		restore = function(
			_: Store,
			key: string,
			version: string,
			restoreOptions: Versions.RestoreOptions?
		): Versions.Restored
			return Versions.restore(base, key, version, restoreOptions)
		end,
		receipts = function(_: Store, receiptOptions: Receipts.Options): (Receipts.Receipt) -> Receipts.Decision
			return Receipts.handler(internals, receiptOptions)
		end,
		close = function(_: Store)
			closeAll()
		end,
		trade = function(
			_: Store,
			keyA: string,
			keyB: string,
			change: (dataA: any, dataB: any) -> (),
			tradeOptions: Trade.Options?
		): Trade.Result
			return Trade.run(name, sessions, keyA, keyB, change, tradeOptions)
		end,
		tx = function(_: Store, keys: { string }, change: (...any) -> (), txOptions: Trade.Options?): Trade.Result
			return Tx.run(name, sessions, keys, change, txOptions)
		end,
		quantity = function(_: Store, quantityName: string): Quantity.Quantity
			const declaration = options.quantities and options.quantities[quantityName]
			assert(declaration, `KeepBlox: this store has no quantity "{quantityName}"`)
			const cached = quantities[quantityName]
			if cached then
				return cached
			end
			const made = Quantity.new(name, quantityName, declaration, function()
				return base.services
			end, function()
				return base.config
			end)
			quantities[quantityName] = made
			return made
		end,
		leaderboard = function(_: Store, boardName: string, query: Boards.Query?): { Boards.Entry }
			assert(boards, "KeepBlox: this store has no leaderboards")
			return boards:top(boardName, query)
		end,
		leaderboardAbove = function(_: Store, boardName: string, value: number, query: Boards.Query?): Boards.Entry?
			assert(boards, "KeepBlox: this store has no leaderboards")
			return boards:above(boardName, value, query)
		end,
		leaderboardPeriod = function(_: Store, boardName: string): number?
			assert(boards, "KeepBlox: this store has no leaderboards")
			return boards:period(boardName)
		end,
		edit = function(_: Store, key: string, edit: (data: any) -> (), editOptions: Edit.Options?): Edit.Result
			return Edit.run(state, key, edit, editOptions)
		end,
		loadOffline = function(_: Store, key: string): Offline.LoadResult
			return Offline.load(state, key)
		end,
		export = function(_: Store, key: string): Offline.LoadResult
			return Offline.load(state, key)
		end,
		updateOffline = function(
			_: Store,
			key: string,
			change: (data: any) -> (),
			editOptions: Edit.Options?
		): Edit.Result
			return Edit.run(state, key, change, editOptions)
		end,
		erase = function(_: Store, key: string): Offline.EraseResult
			return Offline.erase(state, key)
		end,
		profiles = function(_: Store): { [string]: Profile.Profile }
			const open = {}
			for key, session in sessions do
				open[key] = session.profile
			end
			return open
		end,
		metrics = function(_: Store): Metrics.Snapshot
			local open = 0
			for _ in sessions do
				open += 1
			end
			return metrics:snapshot(base.services, open)
		end,
	}
end

return Store
