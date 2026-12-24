--!strict
--- Lyra (downloaded, unmodified, with Promise and t beside it as Wally lays them out) behind the
--- simulator's `Adapter` shape, used as its documentation says: `createPlayerStore`, `load` on join,
--- `update` for every write because Lyra freezes data, and `unload` on leave.
---
--- Lyra keeps its lock in MemoryStore, not in the stored record, so the ledger checks only
--- acknowledged progress for it; foreign-write and load-count checks need a lock in the value.
--- Its profile lives in `lyra/records/<name>`: the record holds a `file` whose `data` is the
--- transaction envelope `{ committedData = <profile> }`.
const Adapter = require("@sim/Adapter")
const Rival = require("./Rival")
const RobloxEnv = require("@sim/RobloxEnv")

const STORE = "PlayerData"
const RECORD_STORE = `lyra/records/{STORE}`
const RECORD_SCOPE = `{RECORD_STORE}/global`
--> Read before any simulated thread: Lune's fs yields to its own scheduler (see RobloxEnv).
const LYRA_TREE = Rival.tree("Lyra")
const PROMISE_TREE = Rival.tree("Promise")
const T_TREE = Rival.tree("t")

const function userIdOf(key: string): number
	const digits = string.match(key, "(%d+)")
	assert(digits, `LyraAdapter: key {key} names no user id`)
	return tonumber(digits) :: number
end

const function shallowCopy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	const out = {}
	for k, v in value do
		out[k] = if type(v) == "table" then shallowCopy(v) else v
	end
	return out
end

--> A record's profile data: `record.file.data.committedData`, or nil.
const function recordData(value: any): Adapter.Data?
	if type(value) ~= "table" then
		return nil
	end
	const file = value.file
	if type(file) ~= "table" or type(file.data) ~= "table" then
		return nil
	end
	const tx = file.data
	if type(tx.committedData) == "table" then
		return tx.committedData
	end
	return nil
end

const FORMAT: Adapter.Format = {
	data = recordData,
	--> Lyra's lock is in MemoryStore, so no stored lock exists for the other checks.
	lock = nil,
	--> Its keys are UserIds; scenarios name them `u_<id>`.
	current = function(world: any, key: string): Adapter.Data?
		const latest = world.backend:latest(RECORD_SCOPE, tostring(userIdOf(key)))
		if not latest or latest.deleted then
			return nil
		end
		return recordData(latest.value)
	end,
}

const LyraAdapter: Adapter.Adapter = {
	name = "Lyra",
	store = RECORD_SCOPE,
	format = FORMAT,
	boot = function(env: RobloxEnv.Env): Adapter.Library
		const packages = env:mount({
			name = "Packages",
			children = { LYRA_TREE, PROMISE_TREE, T_TREE },
		})
		const Lyra = env.globals.require(packages.Lyra)
		Lyra.setLogLevel("fatal")
		const store = Lyra.createPlayerStore({
			name = STORE,
			template = { p = {} },
			schema = function(data: any): (boolean, string?)
				if type(data) ~= "table" or type(data.p) ~= "table" then
					return false, "expected { p = {} }"
				end
				return true, nil
			end,
		})
		const sessions: { [string]: Rival.Live } = {}
		Rival.ackWrites(env, RECORD_SCOPE, FORMAT, sessions)
		env.globals.game:BindToClose(function()
			store:closeAsync()
		end)

		return {
			open = function(key: string, hooks: Adapter.Hooks): Adapter.Session?
				const userId = userIdOf(key)
				const player = env.players.join(userId)
				local opened = false
				local ended = false
				local kicked = false
				const sessionKey = tostring(userId)
				sessions[sessionKey] = {
					hooks = hooks,
					live = function(): boolean
						return opened and not ended and not kicked
					end,
				}
				rawset(player, "Kick", function(_: any, _message: string?)
					if kicked then
						return
					end
					kicked = true
					if opened and not ended then
						ended = true
						hooks.ended()
					end
				end)

				const loaded = pcall(function()
					store:loadAsync(player)
				end)
				if not loaded then
					sessions[sessionKey] = nil
					env.players.leave(player)
					return nil
				end
				if hooks.cancelled() then
					pcall(function()
						store:unloadAsync(player)
					end)
					env.players.leave(player)
					sessions[sessionKey] = nil
					return nil
				end
				const data = shallowCopy(store:getAsync(player))
				opened = true
				return {
					data = data,
					isActive = function(): boolean
						return not kicked and not ended
					end,
					write = function(change: (data: any) -> ())
						store:updateAsync(player, function(current: any): boolean
							change(current)
							return true
						end)
					end,
					release = function()
						const ok, unloadErr = pcall(function()
							store:unloadAsync(player)
						end)
						env.players.leave(player)
						sessions[sessionKey] = nil
						if not ended then
							ended = true
							hooks.ended()
						end
						-- Shutdown's `closeAsync` may already have unloaded this session; the simulator
						-- calls release when the player's thread wakes too, and Store says it is closed.
						if not ok and string.find(tostring(unloadErr), "Store is closed", 1, true) == nil then
							error(unloadErr, 0)
						end
					end,
				}
			end,
		}
	end,
}

return LyraAdapter
