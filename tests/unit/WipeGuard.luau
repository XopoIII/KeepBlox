--!strict
--- The wipe guard: a save that removes a top-level key or collapses in size is reported ("warn",
--- the default) or held ("block", opt-in), never stored silently. `profile:save(true)` and an explicit
--- `store:edit` force a deliberate wipe through.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const TEMPLATE = { coins = 0, inventory = { sword = 1 } }

const function stored(world: World.World): any
	return (world.backend:latest("Profiles/global", "u_1") :: any).value
end

const function setup(wipeGuard: any?): (World.World, KeepBlox.Store, { string })
	const world = World.new(11)
	const server = world:server({ name = "A", players = 1 })
	const store = KeepBlox.store("Profiles", {
		template = TEMPLATE,
		services = server.services,
		wipeGuard = wipeGuard,
	})
	const errors: { string } = {}
	store.onError:connect(function(key: string, message: string, kind: KeepBlox.ErrorKind)
		table.insert(errors, `{key}: {message} [{kind}]`)
	end)
	return world, store, errors
end

Spec.test("WipeGuard: a missing top-level key is reported, and 'warn' still saves", function()
	const world, store, errors = setup()
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.coins = 5
		Spec.equal(loaded.profile:save(), true, "the baseline save")
		loaded.profile.Data.inventory = nil
		Spec.equal(loaded.profile:save(), true, "warn lets the save through")
		Spec.equal(stored(world).Data.inventory, nil, "the wiped data is stored")
		loaded.profile:release()
	end, 30)
	Spec.equal(#errors, 1, "one wipe report")
	Spec.truthy(string.find(errors[1], "[wipe]") ~= nil, errors[1])
	Spec.truthy(string.find(errors[1], "inventory") ~= nil, errors[1])
end)

Spec.test("WipeGuard: 'block' holds the write, reports once, and 'save(true)' forces it", function()
	const world, store, errors = setup("block")
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.coins = 5
		Spec.equal(loaded.profile:save(), true, "the baseline save")
		loaded.profile.Data.inventory = nil
		Spec.equal(loaded.profile:save(), false, "the wipe is held")
		Spec.equal(stored(world).Data.inventory.sword, 1, "the last good data stays")
		Spec.equal(loaded.profile:save(), false, "still held")
		Spec.equal(#errors, 1, "one report per trip, not per save")
		Spec.equal(loaded.profile:save(true), true, "a forced save lands")
		Spec.equal(stored(world).Data.inventory, nil, "the forced wipe is stored")
		loaded.profile:release()
	end, 30)
end)

Spec.test("WipeGuard: a size collapse is a wipe even when every key is present", function()
	const world, store, errors = setup("block")
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.log = string.rep("x", 4000)
		Spec.equal(loaded.profile:save(), true, "the large baseline save")
		loaded.profile.Data.log = ""
		Spec.equal(loaded.profile:save(), false, "the collapse is held")
		Spec.equal(#stored(world).Data.log, 4000, "the large value stays")
		Spec.equal(loaded.profile:save(true), true, "forced")
		Spec.equal(stored(world).Data.log, "", "the forced collapse is stored")
	end, 30)
	Spec.equal(#errors, 1)
	Spec.truthy(string.find(errors[1], "serialized size collapsed") ~= nil, errors[1])
end)

Spec.test("WipeGuard: an ordinary change is not a wipe", function()
	const world, store, errors = setup("block")
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.coins = 5
		Spec.equal(loaded.profile:save(), true)
		loaded.profile.Data.coins = 6
		Spec.equal(loaded.profile:save(), true, "a coin change is not a wipe")
		loaded.profile:release()
	end, 30)
	Spec.equal(errors, {})
end)

Spec.test("WipeGuard: a release under 'block' keeps the last good data and still ends", function()
	const world, store, errors = setup("block")
	local reason = "still open"
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.onEnded:connect(function(why: string)
			reason = why
		end)
		loaded.profile.Data.coins = 5
		Spec.equal(loaded.profile:save(), true, "the baseline save")
		loaded.profile.Data.inventory = nil
		loaded.profile:release()
	end, 30)
	Spec.equal(reason, "released", "the session ends")
	Spec.equal(stored(world).Data.inventory.sword, 1, "the wiped data was not stored")
	Spec.equal(#errors, 1, "the release reports the wipe")
end)

Spec.test("WipeGuard: store:edit forces a deliberate wipe through 'block'", function()
	const world, store = setup("block")
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.coins = 5
		Spec.equal(loaded.profile:save(), true, "the baseline save")
		const edited = store:edit("u_1", function(data: any)
			data.inventory = nil
		end)
		assert(edited.ok, "an explicit edit is not held")
		Spec.equal(stored(world).Data.inventory, nil, "the edit stored its wipe")
		loaded.profile:release()
	end, 30)
end)

Spec.test("WipeGuard: false turns the check off", function()
	const world, store, errors = setup(false)
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data.coins = 5
		Spec.equal(loaded.profile:save(), true)
		loaded.profile.Data.inventory = nil
		Spec.equal(loaded.profile:save(), true, "the check is off")
		loaded.profile:release()
	end, 30)
	Spec.equal(errors, {})
end)

Spec.test("WipeGuard: a rolled-back write is not a wipe", function()
	const world = World.new(12)
	const server = world:server({ name = "A", players = 1 })
	const store = KeepBlox.store("Profiles", {
		template = { coins = 0, inventory = { sword = 1 }, settings = { music = true } },
		services = server.services,
		version = 2,
		writeVersion = 1,
		migrations = {
			[1] = function() end,
			[2] = {
				up = function(data: any)
					data.settings = { music = true }
				end,
				down = function(data: any)
					data.settings = nil
				end,
			},
		},
	})
	const errors: { string } = {}
	store.onError:connect(function(key: string, message: string, kind: KeepBlox.ErrorKind)
		table.insert(errors, `{key}: {message} [{kind}]`)
	end)
	Sim.run(world.scheduler, "A", function()
		const loaded = store:load("u_1")
		assert(loaded.ok, "loaded")
		Spec.equal(loaded.profile.Data.settings, { music = true }, "the migration added the key")
		Spec.equal(loaded.profile:save(), true, "the turned-down save lands")
		Spec.equal(stored(world).Data.settings, nil, "it is stored at the older version")
		loaded.profile:release()
	end, 30)
	Spec.equal(errors, {}, "a writer-version turn-down is not a wipe")
end)

return nil
