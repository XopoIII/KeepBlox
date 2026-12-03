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

-- A table with an array part and a string key: a shape no data store holds, and no repair makes one.
const function mixed(): any
	const shape: any = { 1 }
	shape.x = 2
	return shape
end

Spec.test("SaveAnswered: a save the store refuses fires false and 'refused'", function()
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
		loaded.profile.Data.bad = mixed()
		Spec.equal(loaded.profile:save(), false, "a refused save says so")
		-- The refusal does not end the session: fix the shape and save the same profile.
		loaded.profile.Data.bad = nil
		loaded.profile.Data.coins = 4
		Spec.equal(loaded.profile:save(), true, "the fixed data is stored")
		world.scheduler:wait(1)
		answered:disconnect()
	end, 60)
	Spec.equal(seen, { { false, "refused", false }, { true, "stored", false } })
end)

Spec.test("SaveAnswered: a save after another server took the key fires false and 'lost'", function()
	const world = World.new(6)
	const a = KeepBlox.store("Profiles", { template = TEMPLATE, services = world:server({ name = "A" }).services })
	const b = KeepBlox.store("Profiles", { template = TEMPLATE, services = world:server({ name = "B" }).services })
	const eraser = world:server({ name = "C" }).services.dataStores:GetDataStore("Profiles")
	const seen = {}
	local reason = "still open"
	Sim.run(world.scheduler, "A", function()
		const old = a:load("u_1")
		assert(old.ok, "A loaded")
		old.profile.onSaveAnswered:connect(function(stored: boolean, outcome: string, final: boolean)
			table.insert(seen, { stored, outcome, final })
		end)
		old.profile.onEnded:connect(function(why: string)
			reason = why
		end)
		-- The key is removed and claimed afresh elsewhere, so the old session must not write it.
		eraser:RemoveAsync("u_1")
		const fresh = b:load("u_1")
		assert(fresh.ok, "B loaded")
		fresh.profile.Data.coins = 3
		fresh.profile:save()
		old.profile.Data.coins = 50
		Spec.equal(old.profile:save(), false, "a lost save says so")
		world.scheduler:wait(1)
	end, 30)
	Spec.equal(seen, { { false, "lost", false } })
	Spec.equal(reason, "lost")
end)

Spec.test("SaveAnswered: a save under a hand-over request fires true and 'handOver'", function()
	const world = World.new(7)
	const a = KeepBlox.store("Profiles", { template = TEMPLATE, services = world:server({ name = "A" }).services })
	const editor = world:server({ name = "C" }).services.dataStores:GetDataStore("Profiles")
	local handOver: any = nil
	local activeAfter = true
	Sim.run(world.scheduler, "A", function()
		const loaded = a:load("u_1")
		assert(loaded.ok, "A loaded")
		const profile = loaded.profile
		profile.onSaveAnswered:connect(function(stored: boolean, outcome: string, final: boolean)
			if outcome == "handOver" then
				handOver = { stored, outcome, final }
			end
		end)
		-- Another server asks for the key while A cannot hear the message: the request is in the
		-- record, and A's next save stores its data and learns of the hand-over in its answer.
		editor:UpdateAsync("u_1", function(record: any): any
			record.MetaData.ForceLoadSession = { 1, "job-B" }
			return record
		end)
		profile.Data.coins = 1
		Spec.equal(profile:save(), true, "a save that stores under a hand-over is stored")
		world.scheduler:wait(5)
		activeAfter = profile:isActive()
	end, 30)
	Spec.equal(handOver, { true, "handOver", false })
	Spec.equal(activeAfter, false, "the session hands over after the answer")
end)

return nil
