--!strict
--- Carry behind the simulator's `Adapter` shape, used the way its README and DevForum post say: the
--- game owns its data and registers one opcode for it, and Carry runs the session from the engine's
--- player list (`PlayerAdded`, `PlayerRemoving`, `BindToClose`).
---
--- So the adapter does what a game does: it joins a Player of the key's user id, and leaves it to
--- release. What Carry stores is that data as JSON inside one opcode chunk of its buffer; the adapter
--- reads it back with the same opcode. Carry ends a session by kicking the player, so the kick is where
--- `ended` is fired from.
---
--- Carry keeps no lock in the stored value: the owner is the `JobId` in the version's metadata, with
--- `Set` its write time. The ledger reads it from the metadata (see `Adapter.Format.lock`), so the
--- foreign-write check still applies.
const Adapter = require("@sim/Adapter")
const Codec = require("@fakes/Codec")
const Rival = require("./Rival")
const RobloxEnv = require("@sim/RobloxEnv")
const fs = require("@lune/fs")

const SOURCE = "bench/rivals/Carry/init.luau"
const STORE = "PlayerData"
const NAME = `{STORE}/global`
const OPCODE = 1
const STEP = 0.1
const OPEN_TIMEOUT = 90
const RELEASE_TIMEOUT = 30

const CODEC = Codec.new()

--> A key's user id: the number in it, as the scenarios name players (`u_1`). Carry keys a record by
--> `tostring(UserId)`, so this is also the data store key.
const function userIdOf(key: string): number
	const digits = string.match(key, "(%d+)")
	assert(digits, `CarryAdapter: key {key} names no user id`)
	return tonumber(digits) :: number
end

--> The data a stored Carry value holds, or nil.
const function decode(value: any): Adapter.Data?
	if typeof(value) ~= "buffer" or buffer.len(value) < 5 then
		return nil
	end
	const header = buffer.readu32(value, 0)
	if bit32.band(header, 0xFF) ~= OPCODE then
		return nil
	end
	const size = bit32.rshift(header, 8)
	if size < 2 or size + 4 > buffer.len(value) then
		return nil
	end
	const data = CODEC.decode(buffer.readstring(value, 4, size))
	if type(data) == "table" and type(data.p) == "table" then
		return data
	end
	return nil
end

const FORMAT: Adapter.Format = {
	data = decode,
	--> Carry's owner, from the metadata its update returns. It has no load count (its order is the
	--> record's `Set`), so only the foreign-write check applies.
	lock = function(_: any, metadata: { [string]: any }?): Adapter.Lock
		const job = if type(metadata) == "table" then metadata.JobId else nil
		return { job = if type(job) == "string" then job else nil }
	end,
	--> The data live at a key the adapter renamed: Carry stores `tostring(UserId)`.
	current = function(world: any, key: string): Adapter.Data?
		const latest = world.backend:latest(NAME, tostring(userIdOf(key)))
		return if latest and not latest.deleted then decode(latest.value) else nil
	end,
}

type Live = {
	--> The game's data, which Carry serializes and the adapter's opcode restores.
	data: any,
	loaded: boolean,
	--> Carry told the player to go (the session was handed over or could not open).
	kicked: boolean,
	ended: boolean,
}

--> Read at load time: Lune's file functions yield, and a simulated thread may not (see RobloxEnv).
const SOURCE_TEXT: string? = if fs.isFile(SOURCE) then fs.readFile(SOURCE) else nil

const CarryAdapter: Adapter.Adapter = {
	name = "Carry",
	store = NAME,
	format = FORMAT,
	boot = function(env: RobloxEnv.Env): Adapter.Library
		assert(SOURCE_TEXT, `{SOURCE} is missing: run \`luneblox run bench/download\` first`)
		const Carry = env:load(SOURCE_TEXT :: string, "Carry")
		const states: { [number]: Live } = {}
		const byPlayer: { [any]: Live } = {}
		const sessions: { [string]: Rival.Live } = {}
		const clock = env.server.services.clock

		const function liveOf(plr: any): Live?
			return byPlayer[plr] or states[plr.UserId]
		end

		-- What the game's data is stored as: one opcode chunk, `[opcode][size: 3 bytes][JSON]`, the
		-- header the module itself reads for an opcode it has no callback for (see its `LoadData`).
		const function write(plr: any, buff: buffer, start: number): (buffer, number)
			const live = liveOf(plr)
			const payload = CODEC.encode(if live and live.data then live.data else { p = {} })
			const need = start + 4 + #payload
			local out = buff
			if buffer.len(out) < need then
				local size = math.max(buffer.len(out), 16)
				while size < need do
					size *= 2
				end
				out = buffer.create(size)
				buffer.copy(out, 0, buff, 0, buffer.len(buff))
			end
			buffer.writeu32(out, start, bit32.bor(bit32.lshift(#payload, 8), OPCODE))
			buffer.writestring(out, start + 4, payload)
			return out, 4 + #payload
		end

		const function read(plr: any, data: buffer, start: number): number
			const size = bit32.rshift(buffer.readu32(data, start), 8)
			const live = liveOf(plr)
			if live and start + 4 + size <= buffer.len(data) then
				const parsed = CODEC.decode(buffer.readstring(data, start + 4, size))
				if type(parsed) == "table" and type(parsed.p) == "table" then
					live.data = parsed
				end
			end
			return 4 + size
		end

		-- A key Carry has no opcode for: a new profile, which starts from its template.
		const function default(plr: any)
			const live = liveOf(plr)
			if live and live.data == nil then
				live.data = { p = {} }
			end
		end

		-- The session is over on this server: nothing more will be written for this Player.
		const function cleanse(plr: any)
			const live = liveOf(plr)
			byPlayer[plr] = nil
			if live then
				const userId = plr.UserId
				if states[userId] == live then
					states[userId] = nil
				end
			end
		end

		Carry[2](OPCODE, write, read, default, cleanse)
		-- Fired after the data is loaded and the session is registered (see `PlayerAdded_func`).
		Carry[6](function(plr: any)
			const live = liveOf(plr)
			if live then
				live.loaded = true
			end
		end)
		Carry[1]()

		-- Saves are acknowledged at the service boundary: the write commits, the ledger decodes it.
		Rival.ackWrites(env, NAME, FORMAT, sessions)

		return {
			open = function(key: string, hooks: Adapter.Hooks): Adapter.Session?
				const userId = userIdOf(key)
				const live: Live = { data = nil, loaded = false, kicked = false, ended = false }
				states[userId] = live
				const player = env.players.join(userId)
				byPlayer[player] = live
				sessions[tostring(userId)] = {
					hooks = hooks,
					live = function(): boolean
						return not live.ended
					end,
				}
				-- Carry ends a session by kicking: a player it hands over to another server, or one whose
				-- session it could not open. The engine turns that into a leave; here the adapter reports it.
				rawset(player, "Kick", function(_: any, _message: string?)
					if live.ended then
						return
					end
					live.kicked = true
					live.ended = true
					hooks.ended()
				end)
				const deadline = clock.now() + OPEN_TIMEOUT
				while not live.loaded and not live.kicked and not hooks.cancelled() and clock.now() < deadline do
					clock.wait(STEP)
				end
				if live.loaded and not live.kicked then
					const data = live.data or { p = {} }
					live.data = data
					return {
						data = data,
						isActive = function(): boolean
							return not live.kicked and Carry[5][userId] == player
						end,
						release = function()
							env.players.leave(player)
							const stop = clock.now() + RELEASE_TIMEOUT
							while Carry[5][userId] == player and clock.now() < stop do
								clock.wait(STEP)
							end
							if not live.ended then
								live.ended = true
								hooks.ended()
							end
						end,
					}
				end
				env.players.leave(player)
				byPlayer[player] = nil
				sessions[tostring(userId)] = nil
				if states[userId] == live then
					states[userId] = nil
				end
				return nil
			end,
		}
	end,
}

return CarryAdapter
