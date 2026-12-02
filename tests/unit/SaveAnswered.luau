--!strict
--- `profile.onSaveAnswered`: what every save attempt did, successful or not.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const TEMPLATE = { coins = 0 }

const function setup(): (World.World, KeepBlox.Store)
	const world = World.new(1)
	const server = world:server({ name = "A", players = 1 })
	return world, KeepBlox.store("Profiles", { template = TEMPLATE, services = server.services })
end

Spec.test("SaveAnswered: a manual save fires true and 'stored', and onSaved fires too", function()
	const world, store = setup()
	const seen = {}
	local saved = 0
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		const answered = loaded.profile.onSaveAnswered:connect(
			function(stored: boolean, outcome: string, final: boolean)
				table.insert(seen, { stored, outcome, final })
			end
		)
		loaded.profile.onSaved:connect(function()
			saved += 1
		end)
		loaded.profile.Data.coins = 1
		Spec.equal(loaded.profile:save(), true)
		world.scheduler:wait(1)
		answered:disconnect()
	end, 60)
	Spec.equal(seen, { { true, "stored", false } })
	Spec.equal(saved, 1)
end)

Spec.test("SaveAnswered: a failed write fires false and 'failed', and onSaved stays silent", function()
	const world, store = setup()
	const seen = {}
	local saved = 0
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		world.faults:add({ op = "UpdateAsync", key = "u_1", error = "503: down" })
		const answered = loaded.profile.onSaveAnswered:connect(
			function(stored: boolean, outcome: string, final: boolean)
				table.insert(seen, { stored, outcome, final })
			end
		)
		loaded.profile.onSaved:connect(function()
			saved += 1
		end)
		loaded.profile.Data.coins = 1
		Spec.equal(loaded.profile:save(), false)
		world.scheduler:wait(1)
		answered:disconnect()
	end, 60)
	Spec.equal(seen, { { false, "failed", false } })
	Spec.equal(saved, 0)
end)

Spec.test("SaveAnswered: a release fires with final true", function()
	const world, store = setup()
	const seen = {}
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		const answered = loaded.profile.onSaveAnswered:connect(
			function(stored: boolean, outcome: string, final: boolean)
				table.insert(seen, { stored, outcome, final })
			end
		)
		loaded.profile.Data.coins = 1
		loaded.profile:release()
		world.scheduler:wait(1)
		answered:disconnect()
	end, 60)
	Spec.equal(seen, { { true, "stored", true } })
end)

return nil
