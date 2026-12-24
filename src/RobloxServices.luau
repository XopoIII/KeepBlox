--!strict
--- The real `Services` bundle, over the engine's services.
---
--- Nothing here runs at require time: `game` is touched only inside `build()`, so the module can be
--- required (and type-checked) anywhere. The adapter translates the seam's plain arguments into the
--- engine's option Instances and passes everything else straight through.
const Identity = require("./Identity")
const Services = require("./Services")

const RobloxServices = {}

-- One session identity for every store this process opens. A Studio session has no `game.JobId`,
-- so one is minted and kept: a heartbeat must be written under a key, and every store of this
-- session must name the same one.
local sessionJobId: string? = nil
const function sessionIdentity(): string
	const real = game.JobId
	if real ~= "" then
		return real
	end
	const held = sessionJobId
	if held ~= nil then
		return held
	end
	const minted = Identity.job("", function(): string
		return game:GetService("HttpService"):GenerateGUID(false)
	end)
	sessionJobId = minted
	return minted
end

const function wrapStore(store: DataStore): Services.DataStore
	const wrapped = {}

	function wrapped.GetAsync(_: Services.DataStore, key: string, useCache: boolean?): (any, Services.KeyInfo?)
		const options = Instance.new("DataStoreGetOptions")
		options.UseCache = useCache ~= false
		local value, info = store:GetAsync(key, options)
		return value, info :: any
	end

	function wrapped.SetAsync(
		_: Services.DataStore,
		key: string,
		value: any,
		userIds: { number }?,
		metadata: { [string]: any }?
	): string
		local options: DataStoreSetOptions? = nil
		if metadata then
			const built = Instance.new("DataStoreSetOptions")
			built:SetMetadata(metadata)
			options = built
		end
		return store:SetAsync(key, value, userIds or {}, options)
	end

	function wrapped.UpdateAsync(
		_: Services.DataStore,
		key: string,
		transform: Services.Transform
	): (any, Services.KeyInfo?)
		-- The engine's DataStoreKeyInfo already has the seam's shape; only the Luau type differs.
		local value, info = store:UpdateAsync(key, transform :: any)
		return value, info :: any
	end

	function wrapped.RemoveAsync(_: Services.DataStore, key: string): (any, Services.KeyInfo?)
		local value, info = store:RemoveAsync(key)
		return value, info :: any
	end

	function wrapped.ListVersionsAsync(
		_: Services.DataStore,
		key: string,
		ascending: boolean?,
		minDate: number?,
		maxDate: number?,
		pageSize: number?
	): Services.VersionPages
		const direction = if ascending == false then Enum.SortDirection.Descending else Enum.SortDirection.Ascending
		const pages = store:ListVersionsAsync(key, direction, minDate or 0, maxDate or 0, pageSize or 0)
		return pages :: any
	end

	function wrapped.GetVersionAsync(_: Services.DataStore, key: string, version: string): (any, Services.KeyInfo?)
		local value, info = store:GetVersionAsync(key, version)
		return value, info :: any
	end

	return wrapped :: Services.DataStore
end

--> The bundle for this server. Call it once, from a server script, when the library starts.
function RobloxServices.build(): Services.Services
	const dataStoreService = game:GetService("DataStoreService")
	const messagingService = game:GetService("MessagingService")

	const dataStores = {}
	function dataStores.GetDataStore(_: Services.DataStoreService, name: string, scope: string?): Services.DataStore
		return wrapStore(dataStoreService:GetDataStore(name, scope))
	end
	function dataStores.GetOrderedDataStore(
		_: Services.DataStoreService,
		name: string,
		scope: string?
	): Services.OrderedDataStore
		-- An OrderedDataStore already has the seam's shape, pages included: `{key, value}` entries.
		return dataStoreService:GetOrderedDataStore(name, scope) :: any
	end
	function dataStores.GetRequestBudgetForRequestType(
		_: Services.DataStoreService,
		requestType: Services.RequestType
	): number
		return dataStoreService:GetRequestBudgetForRequestType((Enum.DataStoreRequestType :: any)[requestType])
	end

	const messaging = {}
	function messaging.PublishAsync(_: Services.Messaging, topic: string, message: any)
		messagingService:PublishAsync(topic, message)
	end
	function messaging.SubscribeAsync(
		_: Services.Messaging,
		topic: string,
		callback: (Services.Message) -> ()
	): Services.Connection
		return messagingService:SubscribeAsync(topic, callback) :: any
	end

	const clock: Services.Clock = {
		now = os.clock,
		time = function(): number
			return os.time()
		end,
		wait = function(dt: number?): number
			return task.wait(dt)
		end,
		spawn = function(target: thread | (...any) -> (), ...: any)
			task.spawn(target :: any, ...)
		end,
		cancel = function(target: thread)
			task.cancel(target)
		end,
	}

	const httpService = game:GetService("HttpService")
	const encodingService = game:GetService("EncodingService") :: any
	const zstd = (Enum :: any).CompressionAlgorithm.Zstd
	const codec: Services.Codec = {
		encode = function(value: any): string
			return httpService:JSONEncode(value)
		end,
		decode = function(text: string): any
			return httpService:JSONDecode(text)
		end,
		compress = function(text: string, level: number?): buffer
			return encodingService:CompressBuffer(buffer.fromstring(text), zstd, level or 9)
		end,
		decompress = function(packed: buffer): string
			return buffer.tostring(encodingService:DecompressBuffer(packed, zstd))
		end,
	}

	return {
		codec = codec,
		-- MemoryStoreSortedMap already has the seam's shape (its transform's sort key is not used).
		memory = game:GetService("MemoryStoreService") :: any,
		dataStores = dataStores :: Services.DataStoreService,
		messaging = messaging :: Services.Messaging,
		clock = clock,
		placeId = game.PlaceId,
		jobId = sessionIdentity(),
		isStudio = game:GetService("RunService"):IsStudio(),
		bindToClose = function(callback: () -> ())
			game:BindToClose(function(_: Enum.CloseReason)
				callback()
			end)
		end,
		guid = function(): string
			return game:GetService("HttpService"):GenerateGUID(false)
		end,
	}
end

return RobloxServices
