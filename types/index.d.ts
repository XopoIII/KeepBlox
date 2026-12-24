// roblox-ts declarations for KeepBlox. They follow src/ exactly; tests/unit/Typings.luau fails when a
// method of Store or Profile is missing here.

declare namespace KeepBlox {
	type EndReason = "released" | "handedOver" | "lost" | "shutdown";

	/** What a problem `onError` reports is about: one word of a fixed list, never a key or an id. */
	type ErrorKind =
		| "save"
		| "refused"
		| "repair"
		| "load"
		| "migration"
		| "release"
		| "snapshot"
		| "wipe"
		| "quarantine"
		| "leaderboard"
		| "receipt"
		| "message"
		| "import"
		| "studio"
		| "schedule"
		| "tally";

	type LoadFailure =
		| "cancelled"
		| "closing"
		| "timeout"
		| "foreign"
		| "outbid"
		| "inUse"
		| "legacyLocked"
		| "open"
		| "newerSchema"
		| "migration"
		| "schema"
		| "sharded"
		| "shard";

	interface Connection {
		readonly connected: boolean;
		disconnect(): void;
	}

	interface Signal<T extends unknown[]> {
		connect(listener: (...args: T) => void): Connection;
	}

	type AccessorPath = string | Array<string | number>;

	/** Typed, schema-checked access to an open profile's data. Path writes change Data in place. */
	interface Accessor<T extends object = Record<string, unknown>> {
		/** A copy of the whole data, typed as the store's data shape. */
		read(): T;
		/** A copy of the value at a path (a dot string or a list of keys), or nil when absent. */
		get(path?: AccessorPath): unknown;
		/** Validates and coerces a value (clamping or rejecting per the schema) and writes it; raises on refusal. */
		set(path: AccessorPath, value: unknown): void;
		/** Calls `change` with a copy of the value at `path`, then writes its result. */
		update(path: AccessorPath, change: (value: any) => any): void;
		/** Server-only: hears changes made through this accessor to a path or its children. */
		observe(path: AccessorPath | undefined, listener: (value: unknown, old: unknown) => void): Connection;
		/** Alias of `observe`. */
		onChanged(path: AccessorPath | undefined, listener: (value: unknown, old: unknown) => void): Connection;
	}

	type SaveOutcome = "stored" | "refused" | "failed" | "lost" | "handOver";

	interface Profile<T extends object> {
		Data: T;
		LastSavedData: T;
		UserIds: number[];
		RobloxMetaData: Record<string, unknown>;
		readonly key: string;
		readonly loadCount: number;
		readonly createdAt: number;
		readonly lastSavedAt: number;
		readonly onSaving: Signal<[final: boolean, reason?: EndReason]>;
		readonly onSaved: Signal<[saved: T]>;
		/** Fires after every save attempt, successful or not. */
		readonly onSaveAnswered: Signal<[stored: boolean, outcome: SaveOutcome, final: boolean]>;
		readonly onEnded: Signal<[reason: EndReason]>;
		isActive(): boolean;
		save(force?: boolean): boolean;
		release(): void;
		accessor(): Accessor<T>;
		onMessage(handler: (message: unknown, processed: () => void) => void): void;
		addUserId(userId: number): void;
		removeUserId(userId: number): void;
	}

	type LoadResult<T extends object> = { ok: true; profile: Profile<T> } | { ok: false; reason: LoadFailure };

	interface LoadOptions {
		cancel?: () => boolean;
		steal?: boolean;
		quiet?: boolean;
	}

	interface Version {
		version: string;
		at: number;
		deleted: boolean;
	}

	interface VersionQuery {
		from?: number;
		to?: number;
		newestFirst?: boolean;
		limit?: number;
	}

	/** What a `reportLosses` edit or restore took away. */
	interface Losses {
		/** Top-level fields the change removed or changed. */
		fields: string[];
		/** Purchase ids taken back, when the caller has them (a restore). */
		receipts?: string[];
	}

	interface RestoreOptions {
		reportLosses?: boolean;
	}

	/** `purchasesSince`: purchase ids granted after the version, which the restored data no longer holds. */
	type Restored =
		| { ok: true; purchasesSince: string[]; losses?: Losses }
		| { ok: false; reason: "inUse" | "notAProfile" | "noVersion" | "failed" | "sharded" };
	type OfflineLoadResult =
		| { ok: true; data: T; loadCount: number; lastSavedAt: number }
		| {
				ok: false;
				reason: "none" | "foreign" | "sharded" | "shard" | "timeout" | "closing" | "newerSchema" | "migration" | "schema" | "failed";
				message?: string;
		  };
	type OfflineEraseResult =
		| { ok: true }
		| {
				ok: false;
				reason: LoadFailure | "inUse" | "failed";
				message?: string;
		  };
	type Sent = { ok: true } | { ok: false; reason: "full" | "foreign" | "failed" };
	type EditResult<T> =
		| { ok: true; data: T; applied?: boolean; losses?: Losses }
		| { ok: false; reason: LoadFailure | "error" | "refused" | "failed"; message?: string };

	interface EditOptions {
		cancel?: () => boolean;
		reportLosses?: boolean;
		/** Names this logical edit, so a retry applies it once; requires `features.idempotency`. */
		id?: string;
	}
	type TradeResult =
		| { ok: true; applied?: boolean }
		| { ok: false; reason: "notHere" | "error" | "refused" | "lost" | "failed"; message?: string };

	interface TradeOptions {
		/** Names the transaction, so a retry with the same id does not apply it twice. */
		id?: string;
	}

	interface Receipt {
		PlayerId: number;
		PurchaseId: string;
		ProductId: number;
	}

	type ReceiptDecision = "PurchaseGranted" | "NotProcessedYet";

	interface ReceiptOptions<T extends object> {
		keyFor: (userId: number) => string;
		products: Record<number, (profile: Profile<T>, receipt: Receipt) => void>;
		history?: number;
	}

	interface LeaderboardEntry {
		key: string;
		value: number;
	}

	interface MetricsPercentiles {
		count: number;
		window: number;
		p50?: number;
		p90?: number;
		p99?: number;
		max?: number;
	}

	interface MetricsHealth {
		state: "healthy" | "degraded" | "outage";
		recentServiceErrors: number;
		windowSeconds: number;
	}

	interface MetricsBudget {
		dataStore: Record<string, number>;
		memoryStore: { available: boolean; values?: Record<string, number> };
	}

	/** Counters, bounded duration percentiles, profile sizes, service health and budgets. */
	interface MetricsSnapshot {
		loads: { total: number; ok: number; failed: number; byReason: Record<string, number> };
		saves: { total: number; stored: number; refused: number; failed: number; lost: number; handOver: number };
		releases: { total: number; released: number; lost: number; failed: number };
		errors: Partial<Record<ErrorKind, number>>;
		durations: { load: MetricsPercentiles; save: MetricsPercentiles; release: MetricsPercentiles };
		profiles: { open: number; lastSize: number; maxSize: number };
		health: MetricsHealth;
		budget: MetricsBudget;
	}

	interface Store<T extends object> {
		readonly name: string;
		readonly onError: Signal<[key: string, message: string, kind: ErrorKind]>;
		load(key: string, options?: LoadOptions): LoadResult<T>;
		profiles(): Record<string, Profile<T>>;
		message(key: string, message: object): Sent;
		versions(key: string, query?: VersionQuery): Version[];
		readVersion(key: string, version: string): T | undefined;
		restore(key: string, version: string, options?: RestoreOptions): Restored;
		receipts(options: ReceiptOptions<T>): (receipt: Receipt) => ReceiptDecision;
		edit(key: string, edit: (data: T) => void, options?: EditOptions): EditResult<T>;
		close(): void;
		trade(keyA: string, keyB: string, change: (dataA: T, dataB: T) => void, options?: TradeOptions): TradeResult;
		tx(keys: string[], change: (...data: T[]) => void, options?: TradeOptions): TradeResult;
		quantity(name: string): Quantity;
		leaderboard(name: string, query?: LeaderboardQuery): LeaderboardEntry[];
		/** The entry nearest above `value` (the lowest value higher than it), or undefined. */
		leaderboardAbove(name: string, value: number, query?: LeaderboardQuery): LeaderboardEntry | undefined;
		/** The current period of a leaderboard with a period, by this server's clock. */
		leaderboardPeriod(name: string): number | undefined;
		metrics(): MetricsSnapshot;
		loadOffline(key: string): OfflineLoadResult<T>;
		export(key: string): OfflineLoadResult<T>;
		updateOffline(key: string, change: (data: T) => void, options?: EditOptions): EditResult<T>;
		erase(key: string): OfflineEraseResult;
	}

	interface LeaderboardQuery {
		count?: number;
		ascending?: boolean;
		/** Which period of a leaderboard with a period; the current one by default. */
		period?: number;
	}

	/** A leaderboard that starts again empty every `length` seconds, counted from the Unix time `origin`. */
	interface PeriodLeaderboard<T> {
		read: (data: T, period: number) => number | undefined;
		period: { length: number; origin?: number };
	}

	interface Importer {
		readonly name: string;
	}

	interface ImporterOptions {
		store?: string;
		scope?: string;
		key?: (key: string) => string;
		convert?: (data: unknown) => object;
		lockSeconds?: number;
		/** The schema version the old data is already at; migrations start there instead of 0. */
		fromVersion?: (value: any) => number | undefined;
	}

	/** A step up, or a step up and back down (for a release that can be rolled back). */
	type Migration = ((data: any) => unknown) | { up: (data: any) => unknown; down: (data: any) => unknown };

	interface QuantityDeclaration {
		parts: number;
		mode: "Final" | "Open";
		stock?: number;
		closed?: boolean;
		/** How many take ids each part remembers. Omit to keep every id; 100 keeps the newest 100 only. */
		history?: number;
	}

	type QuantityFailure = "missing" | "closed" | "short" | "expired" | "failed";

	interface HoldHandle {
		id: string;
		part: number;
		count: number;
	}

	interface QuantityTotal {
		sold: number;
		free: number;
		held: number;
	}

	type TakeResult =
		| { ok: true; took: { part: number }; applied: boolean }
		| { ok: false; reason: QuantityFailure };

	interface Quantity {
		readonly name: string;
		open(): LuaTuple<[boolean, QuantityFailure | undefined]>;
		take(count: number, options?: { id?: string }): TakeResult;
		hold(count: number, seconds: number): LuaTuple<[boolean, HoldHandle | QuantityFailure]>;
		confirm(hold: HoldHandle, options?: { id?: string }): LuaTuple<[boolean, QuantityFailure | undefined]>;
		release(hold: HoldHandle): LuaTuple<[boolean, QuantityFailure | undefined]>;
		deposit(count: number): LuaTuple<[boolean, QuantityFailure | undefined]>;
		close(): LuaTuple<[boolean, QuantityFailure | undefined]>;
		total(): LuaTuple<[QuantityTotal | undefined, QuantityFailure | undefined]>;
	}

	interface StoreOptions<T extends object> {
		template?: T;
		schema?: SchemaNode;
		version?: number;
		migrations?: Record<number, Migration>;
		/** The version data is stored at; below `version`, the release can be rolled back. */
		writeVersion?: number;
		config?: ConfigOverrides;
		mock?: boolean | string;
		reconcile?: boolean;
		/** What a save that looks like a wipe does: "warn" (default), "block", or false to turn it off. */
		wipeGuard?: "warn" | "block" | false;
		/** Opt-in features that write extra record metadata; off by default for ProfileStore rollouts. */
		features?: { idempotency?: boolean };
		studio?: "live" | "memory" | "copy";
		import?: Importer;
		leaderboards?: Record<string, ((data: T) => number | undefined) | PeriodLeaderboard<T>>;
		leaderboardOptions?: { interval?: number; cache?: number };
		/** Compress profiles over `above` bytes; `level` is Zstandard 1-22 (default 9). */
		compress?: { above: number; level?: number };
		shard?: { above: number };
		/**
		 * Pack schema-declared Roblox datatypes into tagged buffers; needs a schema.
		 * `"compact"` also groups arrays/sets of one datatype into one buffer (newer readers only).
		 */
		datatypes?: boolean | "compact";
		quantities?: Record<string, QuantityDeclaration>;
	}

	interface SharedOptions<T extends object> {
		template?: T;
		schema?: SchemaNode;
		mock?: boolean | string;
		config?: ConfigOverrides;
	}

	type SharedResult<T> = { ok: true; data: T } | { ok: false; reason: "error" | "refused" | "foreign" | "locked" | "failed"; message?: string };

	interface SharedStore<T extends object> {
		readonly name: string;
		/** Studio cannot reach live data, so the documents are kept in memory: once, with the key "" and the kind "studio". */
		readonly onError: Signal<[key: string, message: string, kind: ErrorKind]>;
		read(key: string): SharedResult<T>;
		update(key: string, change: (data: T) => void): SharedResult<T>;
		watch(key: string, handler: (data: T) => void): { Disconnect(): void };
	}

	/** A job of a schedule: when it is due, in whole Unix seconds, and its data. */
	interface Job<D = unknown> {
		due: number;
		data: D;
	}

	interface ScheduleOptions {
		/** Seconds a server holds a job it took before another may take it. Default 120. */
		claim?: number;
		/** Seconds a job is kept past its due time while no sweep finishes it. Default a day. */
		keep?: number;
		mock?: boolean | string;
		config?: ConfigOverrides;
	}

	type ScheduleResult<D> = { ok: true; job?: Job<D> } | { ok: false; reason: "error" | "refused" | "foreign" | "failed"; message?: string };

	/** What a sweep's handler answers: undefined when done, a job to keep it for later, false to leave it. */
	type Handled<D> = Job<D> | false | undefined;

	interface SweepOptions {
		/** Due keys one sweep reads at most. Default 50, at most 100. */
		limit?: number;
		/** Standard writes left in the server's budget below which the sweep stops. Default 20. */
		reserve?: number;
	}

	interface Swept {
		done: number;
		kept: number;
		left: number;
		failed: number;
		dropped: number;
		busy: number;
		early: number;
	}

	interface Schedule<D = unknown> {
		readonly name: string;
		/** A job stored but not indexed, or a handler that threw (kind "schedule"); Studio in memory (kind "studio"). */
		readonly onError: Signal<[key: string, message: string, kind: ErrorKind]>;
		read(key: string): ScheduleResult<D>;
		update(key: string, change: (job: Job<D> | undefined) => Job<D> | undefined): ScheduleResult<D>;
		put(key: string, due: number, data: D): ScheduleResult<D>;
		remove(key: string): ScheduleResult<D>;
		sweep(handler: (key: string, job: Job<D>) => Handled<D>, options?: SweepOptions): Swept;
	}

	interface TallyOptions {
		/** Seconds between a server's batches, and between its reads of the keys watched. Default 60. */
		interval?: number;
		/** Keys a count is spread over. Default 8. Fixed for the tally's name. */
		shards?: number;
		/** Seconds a shard keeps the entry of a server that stopped writing there. Default a day. */
		remember?: number;
		/** Standard requests left in the server's budget below which a turn waits. Default 10. */
		reserve?: number;
		mock?: boolean | string;
		config?: ConfigOverrides;
	}

	type TallyResult = { ok: true; total: number } | { ok: false; reason: "foreign" | "failed"; message?: string };

	interface Tally {
		readonly name: string;
		/** A batch not written, a watched key not read, a shard holding something else (kind "tally"); Studio in memory (kind "studio"). */
		readonly onError: Signal<[key: string, message: string, kind: ErrorKind]>;
		/** Counted here at once, written with this server's next batch. Never yields. */
		add(key: string, amount: number): void;
		/** Every server's count as last read, with this server's adds since. Never yields. */
		total(key: string): number;
		read(key: string): TallyResult;
		flush(): boolean;
		watch(key: string, handler: (total: number) => void): { Disconnect(): void };
	}

	interface Defaults {
		renew: number;
		death: number;
		profileStoreSteal: number;
		profileStoreDead: number;
		loadTimeout: number;
		callTimeout: number;
		backoffMin: number;
		backoffMax: number;
		writeBytesPerMinute: number;
		writeSpacing: number;
		shutdownDeadline: number;
		heartbeat: number;
		renewFallback: number;
		noBeatSteal: number;
		snapshotBytes: number;
		snapshotTtl: number;
	}

	/** The settings as Luau names them: `Config` is every setting, `ConfigOverrides` any of them. */
	type Config = Defaults;
	type ConfigOverrides = Partial<Defaults>;

	interface SchemaNode {
		readonly kind: string;
	}

	interface SchemaOptions {
		default?: unknown;
		min?: number;
		max?: number;
		integer?: boolean;
		maxLength?: number;
		/** `"clamp"` bounds strings and numbers at write time; `"reject"` (default) refuses them. */
		policy?: "reject" | "clamp";
		/** Shortcut for `policy: "clamp"`. */
		clamp?: boolean;
		maxKeys?: number;
		maxKeyLength?: number;
		maxItems?: number;
		ttl?: number;
		precision?: "axis" | "quaternion" | "exact";
	}

	interface Schema {
		number(options?: SchemaOptions): SchemaNode;
		string(options?: SchemaOptions): SchemaNode;
		boolean(options?: SchemaOptions): SchemaNode;
		buffer(options?: SchemaOptions): SchemaNode;
		enum(values: string[], options?: SchemaOptions): SchemaNode;
		record(fields: Record<string, SchemaNode>, options?: SchemaOptions): SchemaNode;
		array(item: SchemaNode, options?: SchemaOptions): SchemaNode;
		map(item: SchemaNode, options?: SchemaOptions): SchemaNode;
		flags(names: string[], options?: SchemaOptions): SchemaNode;
		set(item: SchemaNode, options?: SchemaOptions): SchemaNode;
		big(options?: SchemaOptions): SchemaNode;
		timed(item: SchemaNode, options?: SchemaOptions): SchemaNode;
		derived(item: SchemaNode, compute: (data: unknown) => unknown): SchemaNode;
		/** Another name for `derived`. */
		computed(item: SchemaNode, compute: (data: unknown) => unknown): SchemaNode;
		/** Session-only field: read and written through the accessor, never stored. */
		transient(item: SchemaNode): SchemaNode;
		/** Porting aid from Strata: KeepBlox is server-only, so every field is private already. */
		private(item: SchemaNode): SchemaNode;
		vector2(options?: SchemaOptions): SchemaNode;
		vector3(options?: SchemaOptions): SchemaNode;
		color3(options?: SchemaOptions): SchemaNode;
		udim2(options?: SchemaOptions): SchemaNode;
		numberRange(options?: SchemaOptions): SchemaNode;
		datetime(options?: SchemaOptions): SchemaNode;
		cframe(options?: SchemaOptions): SchemaNode;
		enumItem(enumType: string | Enum, options?: SchemaOptions): SchemaNode;
		optional(item: SchemaNode): SchemaNode;
		any(options?: SchemaOptions): SchemaNode;
		check(node: SchemaNode, value: unknown, root?: string): string | undefined;
		assign(node: SchemaNode, value: unknown, label?: string): LuaTuple<[unknown, string | undefined]>;
		default(node: SchemaNode): unknown;
		reconcile(node: SchemaNode, value: unknown): unknown;
		timedActive(node: SchemaNode, value: unknown, now: number): unknown;
	}

	interface Importers {
		DocumentService(options: ImporterOptions): Importer;
		Lapis(options: ImporterOptions): Importer;
		DataKeep(options: ImporterOptions): Importer;
		Suphi(options: ImporterOptions & { decode?: (value: unknown, metadata: Record<string, unknown>) => unknown }): Importer;
		DataStore2(
			options: ImporterOptions & {
				name: string;
				userId: (key: string) => number | undefined;
				method?: "OrderedBackups" | "Standard";
			},
		): Importer;
		/** Lyra's `lyra/records`, shards, `tx` markers and MemoryStore lock; `store` is Lyra's store name. */
		Lyra(options: ImporterOptions & { store: string }): Importer;
		custom(importer: {
			name: string;
			read: (value: unknown, keyInfo: DataStoreKeyInfo | undefined, now: number) => unknown;
			fetch?: (services: unknown, key: string) => LuaTuple<[unknown, DataStoreKeyInfo | undefined]>;
		}): Importer;
	}
}

interface KeepBlox {
	store<T extends object>(name: string, options: KeepBlox.StoreOptions<T>): KeepBlox.Store<T>;
	access<T extends object>(store: KeepBlox.Store<T>, key: string): KeepBlox.Accessor<T> | undefined;
	shared<T extends object>(name: string, options: KeepBlox.SharedOptions<T>): KeepBlox.SharedStore<T>;
	schedule<D = unknown>(name: string, options?: KeepBlox.ScheduleOptions): KeepBlox.Schedule<D>;
	tally(name: string, options?: KeepBlox.TallyOptions): KeepBlox.Tally;
	readonly defaults: KeepBlox.Defaults;
	readonly schema: KeepBlox.Schema;
	readonly importers: KeepBlox.Importers;
	migrate(
		options: { schema?: KeepBlox.SchemaNode; version?: number; migrations?: Record<number, KeepBlox.Migration> },
		data: unknown,
		from: number,
	): { ok: true; data: unknown; changed: boolean } | { ok: false; reason: "newerSchema" | "migration" | "schema"; message: string };
	migrateDown(
		options: { schema?: KeepBlox.SchemaNode; version?: number; migrations?: Record<number, KeepBlox.Migration> },
		data: unknown,
		to: number,
	): { ok: true; data: unknown } | { ok: false; message: string };
	processReceipt<T extends object>(
		store: KeepBlox.Store<T>,
		options: KeepBlox.ReceiptOptions<T>,
	): (receipt: ReceiptInfo) => Enum.ProductPurchaseDecision;
}

declare const KeepBlox: KeepBlox;
export = KeepBlox;
