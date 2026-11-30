--!strict
--- A profile no MemoryStore snapshot covers is written at `renewFallback`, not `renew`: that is the most
--- play a crash can lose (see Config). With MemoryStore down there is no beat to carry a snapshot, and
--- that is exactly when the fallback is what protects the session, so it must not wait on a beat.
const Config = require("@keepblox/Config")
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const FALLBACK = Config.DEFAULT.renewFallback
const STORE = "Profiles/global"

Spec.test("Upkeep: without MemoryStore a session writes at renewFallback, not renew", function()
	const world = World.new(1)
	const server = world:server({ name = "A", players = 1 })
	server.services.memory = nil
	const store = KeepBlox.store("Profiles", { template = { p = {} }, services = server.services })
	const writes: { number } = {}
	world.backend:observe(function(event)
		if event.store == STORE and event.key == "u_1" then
			table.insert(writes, world.scheduler.now)
		end
	end)
	local profile: any = nil
	Sim.run(world.scheduler, "A", function()
		const result = store:load("u_1")
		assert(result.ok, "loaded")
		profile = result.profile
	end, 10)
	Spec.truthy(profile ~= nil, "opened")
	world.scheduler:run(world.scheduler.now + FALLBACK + Config.DEFAULT.heartbeat + 2)
	Spec.truthy(#writes >= 2, `writes {#writes}`)
	-- The fallback is set at a beat tick, so the write follows the beat after the fallback has passed.
	const bound = FALLBACK + Config.DEFAULT.heartbeat + 2
	const gap = writes[#writes] - writes[1]
	Spec.truthy(gap <= bound, `the second write came {gap} s after the first`)
	Sim.run(world.scheduler, "A", function()
		profile:release()
	end, world.scheduler.now + 30)
end)

return nil
