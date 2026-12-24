--!strict
--- Strata 2.0.0 (the released `.rbxm`, unpacked unmodified) behind the simulator's `Adapter`
--- shape, used as its docs say: one Strata store, automatic player sessions, `loadVault` on join,
--- writes through the node, and the player's leave as the session end. Strata keeps `ProfileStore`
--- underneath, in ProfileStore's record shape, and its keys are `keyPrefix .. UserId`.
const Adapter = require("@sim/Adapter")
const Rival = require("./Rival")
const RobloxEnv = require("@sim/RobloxEnv")

const STORE = "PlayerData"
const STORE_HANDLE = `{STORE}/global`
--> Read before any simulated thread: Lune's fs yields to its own scheduler (see RobloxEnv).
const STRATA_TREE = Rival.tree("Strata")

const function userIdOf(key: string): number
	const digits = string.match(key, "(%d+)")
	assert(digits, `StrataAdapter: key {key} names no user id`)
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

const StrataAdapter: Adapter.Adapter = {
	name = "Strata",
	store = STORE_HANDLE,
	boot = function(env: RobloxEnv.Env): Adapter.Library
		const mounted = env:mount(STRATA_TREE)
		const Strata = env.globals.require(mounted)
		const opened = Strata({
			storeName = STORE,
			keyPrefix = "u_",
			template = { p = {} },
			mock = false,
		})
		const server = opened.server
		const sessions: { [string]: Rival.Live } = {}
		Rival.ackWrites(env, STORE_HANDLE, Adapter.PROFILE_STORE, sessions)

		return {
			open = function(key: string, hooks: Adapter.Hooks): Adapter.Session?
				const userId = userIdOf(key)
				const player = env.players.join(userId)
				local active = false
				local ended = false
				local kicked = false
				const function finish()
					if not ended then
						ended = true
						if active then
							hooks.ended()
						end
					end
				end
				rawset(player, "Kick", function(_: any, _message: string?)
					kicked = true
					finish()
				end)
				server.onSessionEnd:connect(function(endedKey: string, _endedPlayer: any)
					if endedKey == key then
						finish()
					end
				end)

				const vault = server:loadVault(player)
				if not vault then
					env.players.leave(player)
					return nil
				end
				if hooks.cancelled() then
					env.players.leave(player)
					const clock = env.server.services.clock
					const deadline = clock.now() + 120
					while server:isLoaded(player) and clock.now() < deadline do
						clock.wait(0.1)
					end
					return nil
				end
				active = true
				local shadow: any = { p = copy(vault.p.get() or {}) }
				sessions[key] = {
					hooks = hooks,
					live = function(): boolean
						return active and not ended
					end,
				}
				return {
					data = shadow,
					isActive = function(): boolean
						return not kicked and not ended and server:isLoaded(player)
					end,
					write = function(change: (data: any) -> ())
						const next = copy(shadow)
						change(next)
						if not equal(shadow.p, next.p) then
							vault.p.set(copy(next.p))
						end
						for field, value in shadow do
							if field ~= "p" and next[field] == nil then
								vault.child(field).set(nil)
							elseif field ~= "p" and not equal(value, next[field]) then
								vault.child(field).set(copy(next[field]))
							end
						end
						for field, value in next do
							if field ~= "p" and shadow[field] == nil then
								vault.child(field).set(copy(value))
							end
						end
						shadow = next
					end,
					release = function()
						env.players.leave(player)
						const clock = env.server.services.clock
						const deadline = clock.now() + 120
						while server:isLoaded(player) and clock.now() < deadline do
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

return StrataAdapter
