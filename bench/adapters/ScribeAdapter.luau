--!strict
--- Scribe (downloaded, unmodified) behind the simulator's `Adapter` shape, used as its docs say:
--- one shared bundle over its bundled ProfileStore fork, `WaitForData` on join, writes through the
--- typed accessor tree, and the player's leave as the session end. Scribe's keys are
--- `ProfileKeyPrefix .. UserId`, so the scenarios' `u_1` keys line up with `ProfileKeyPrefix = "u_"`.
---
--- Scribe's storage is its patched ProfileStore 1.0.3 fork, so the stored record is ProfileStore's
--- shape and the default ledger format reads it. The adapter turns the simulator's direct table
--- change into a Scribe container `Set`, as game code uses the accessor tree.
const Adapter = require("@sim/Adapter")
const Rival = require("./Rival")
const RobloxEnv = require("@sim/RobloxEnv")

const STORE = "PlayerData"
const STORE_HANDLE = `{STORE}/global`
--> Read before any simulated thread: Lune's fs yields to its own scheduler (see RobloxEnv).
const SCRIBE_TREE = Rival.tree("Scribe")

const TRANSPORT = {
	Name = "BenchmarkTransport",
	SendToClient = function() end,
	SendToServer = function() end,
	ListenServer = function() end,
	ListenClient = function() end,
}

const function userIdOf(key: string): number
	const digits = string.match(key, "(%d+)")
	assert(digits, `ScribeAdapter: key {key} names no user id`)
	return tonumber(digits) :: number
end

const function copy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	const out = {}
	for k, v in value do
		out[k] = copy(v)
	end
	return out
end

const function equal(a: any, b: any): boolean
	if a == b then
		return true
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end
	for k, v in a do
		if not equal(v, b[k]) then
			return false
		end
	end
	for k in b do
		if a[k] == nil then
			return false
		end
	end
	return true
end

const ScribeAdapter: Adapter.Adapter = {
	name = "Scribe",
	store = STORE_HANDLE,
	boot = function(env: RobloxEnv.Env): Adapter.Library
		const mounted = env:mount(SCRIBE_TREE)
		const Scribe = env.globals.require(mounted)
		const bundle = Scribe({
			Template = { p = {} },
			ProfileStoreIndex = STORE,
			ProfileKeyPrefix = "u_",
			Mode = "Live",
			Transport = TRANSPORT,
			OwnReceipts = false,
			Banner = false,
			DevMode = false,
			LogLevel = "Fatal",
		})
		const Data = bundle.Server
		const sessions: { [string]: Rival.Live } = {}
		Rival.ackWrites(env, STORE_HANDLE, Adapter.PROFILE_STORE, sessions)

		return {
			open = function(key: string, hooks: Adapter.Hooks): Adapter.Session?
				const userId = userIdOf(key)
				const player = env.players.join(userId)
				local opened = false
				local ended = false
				local kicked = false
				const function finish()
					if not ended then
						ended = true
						if opened then
							hooks.ended()
						end
					end
				end
				rawset(player, "Kick", function(_: any, _message: string?)
					kicked = true
					finish()
				end)
				Data.SessionEnded:Connect(function(endedPlayer: any, _reason: string?)
					if endedPlayer == player then
						finish()
					end
				end)

				const accessor = Data.WaitForData(player, 120)
				if not accessor then
					env.players.leave(player)
					return nil
				end
				if hooks.cancelled() then
					env.players.leave(player)
					const clock = env.server.services.clock
					const deadline = clock.now() + 60
					while Data.GetState(player) == "Ready" and clock.now() < deadline do
						clock.wait(0.1)
					end
					return nil
				end
				opened = true
				local shadow: any = { p = copy(accessor.p.Get() or {}) }
				sessions[key] = {
					hooks = hooks,
					live = function(): boolean
						return opened and not ended
					end,
				}
				return {
					data = shadow,
					isActive = function(): boolean
						return not kicked and not ended and Data.GetState(player) == "Ready"
					end,
					write = function(change: (data: any) -> ())
						const next = copy(shadow)
						change(next)
						if not equal(shadow.p, next.p) then
							accessor.p.Set(copy(next.p))
						end
						for field, value in shadow do
							if field ~= "p" and next[field] == nil then
								accessor.Child(field).Set(nil)
							elseif field ~= "p" and not equal(value, next[field]) then
								accessor.Child(field).Set(copy(next[field]))
							end
						end
						for field, value in next do
							if field ~= "p" and shadow[field] == nil then
								accessor.Child(field).Set(copy(value))
							end
						end
						shadow = next
					end,
					release = function()
						env.players.leave(player)
						const clock = env.server.services.clock
						const deadline = clock.now() + 120
						while Data.GetState(player) == "Ready" and clock.now() < deadline do
							clock.wait(0.1)
						end
						sessions[key] = nil
						finish()
					end,
				}
			end,
		}
	end,
}

return ScribeAdapter
