--!strict
--- The ProfileStore API as a game sees it: the compatibility module, its stores and its profiles, so a
--- game that requires the shim gets completions and type checking.
---
--- `T` is the shape of a profile's data. `ProfileStore.New(name, TEMPLATE)` infers it from the
--- template, as the native API does; a game that gives no template reads `Data` as `any`, as it would
--- with ProfileStore itself.
---
--- These types describe the shim, not ProfileStore: where KeepBlox deliberately differs (a foreign
--- value is quarantined, `KeyInfo` is nil, `MessageHandler` works on active profiles only), the
--- comments and the shim say so.
const Services = require("../Services")

export type Connection = {
	Disconnect: (self: Connection) -> (),
}

export type Signal = {
	Connect: (self: Signal, listener: (...any) -> ()) -> Connection,
	Fire: (self: Signal, ...any) -> (),
}

--> A profile with a session (`StartSessionAsync`), or one read without one (`GetAsync`). On a view
--> profile `Session` is nil, `SetAsync` stores the data, and `MessageHandler` errors.
export type Profile<T = any> = {
	Data: T,
	LastSavedData: T,
	FirstSessionTime: number,
	SessionLoadCount: number,
	Session: { PlaceId: number, JobId: string }?,
	RobloxMetaData: { [string]: any },
	UserIds: { number },
	--> Always nil in the shim: it keeps no key info (see Compat/ProfileStore).
	KeyInfo: any,
	OnSave: Signal,
	OnLastSave: Signal,
	OnSessionEnd: Signal,
	OnAfterSave: Signal,
	IsActive: (self: Profile<T>) -> boolean,
	Reconcile: (self: Profile<T>) -> (),
	EndSession: (self: Profile<T>) -> (),
	Save: (self: Profile<T>) -> (),
	AddUserId: (self: Profile<T>, userId: number) -> (),
	RemoveUserId: (self: Profile<T>, userId: number) -> (),
	SetAsync: (self: Profile<T>) -> (),
	MessageHandler: (self: Profile<T>, handler: (message: any, processed: () -> ()) -> ()) -> (),
}

--> What `StartSessionAsync` takes.
export type StartOptions = {
	Steal: boolean?,
	Cancel: (() -> boolean)?,
}

--> One key's version history: each `NextAsync` is one profile, in the direction asked for.
export type VersionQuery<T = any> = {
	NextAsync: (self: VersionQuery<T>) -> Profile<T>?,
}

export type Store<T = any> = {
	Name: string,
	--> The same store over in-memory data (ProfileStore's `Mock`).
	Mock: Store<T>,
	StartSessionAsync: (self: Store<T>, key: string, params: StartOptions?) -> Profile<T>?,
	GetAsync: (self: Store<T>, key: string, version: string?) -> Profile<T>?,
	RemoveAsync: (self: Store<T>, key: string) -> boolean,
	MessageAsync: (self: Store<T>, key: string, message: { [any]: any }) -> boolean,
	VersionQuery: (
		self: Store<T>,
		key: string,
		direction: any?,
		minDate: any?,
		maxDate: any?
	) -> VersionQuery<T>,
}

--> The module itself, as `require` returns it.
export type Module = {
	IsClosing: boolean,
	IsCriticalState: boolean,
	DataStoreState: string,
	OnError: Signal,
	OnOverwrite: Signal,
	OnCriticalToggle: Signal,
	New: <T>(storeName: string, template: T?) -> Store<T>,
	SetConstant: (name: string, value: number) -> (),
	--> A fresh module over `services` (tests, or a custom engine).
	withServices: (services: Services.Services) -> Module,
}

-- Types only: a module must still return one value.
return {}
