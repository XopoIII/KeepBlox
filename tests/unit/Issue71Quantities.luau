--!strict
--- Issue 71: named takes across parts, the take-id history option, and deposit answers.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const function setup(declaration: any, seed: number?): (World.World, KeepBlox.Store)
	const world = World.new(seed or 84)
	const server = world:server({ name = "A", players = 1 })
	const store = KeepBlox.store("Profiles", {
		template = { coins = 0 },
		quantities = { Tickets = declaration },
		services = server.services,
	})
	return world, store
end

Spec.test("Issue71: a retried named take finds its id on another part before selling", function()
	const world, store = setup({ parts = 2, mode = "Final", stock = 2 }, 84)
	Sim.run(world.scheduler, "A", function()
		const tickets = store:quantity("Tickets")
		Spec.equal((tickets:open()), true)
		local hold: any = nil
		local atFirst = false
		for _ = 1, 300 do
			if hold then
				tickets:release(hold)
			end
			const ok, made = tickets:hold(1, 300)
			assert(ok, "held a unit")
			hold = made
			if hold.part == 1 then
				atFirst = true
				break
			end
		end
		assert(atFirst, "a hold on part 1")
		Spec.equal(tickets:take(1, { id = "buyer" }), { ok = true, took = { part = 2 }, applied = true })
		Spec.equal((tickets:release(hold)), true)
		Spec.equal(tickets:take(1, { id = "buyer" }), { ok = true, took = { part = 2 }, applied = false })
		Spec.equal(tickets:total(), { sold = 1, free = 1, held = 0 })
	end, 240)
end)

Spec.test("Issue71: take ids are not forgotten after 100 more takes by default", function()
	const world, store = setup({ parts = 1, mode = "Final", stock = 500 }, 85)
	Sim.run(world.scheduler, "A", function()
		const tickets = store:quantity("Tickets")
		Spec.equal((tickets:open()), true)
		for buyer = 1, 101 do
			const result = tickets:take(1, { id = `buyer{buyer}` })
			assert(result.ok, `buyer {buyer} bought`)
		end
		Spec.equal(tickets:take(1, { id = "buyer1" }), { ok = true, took = { part = 1 }, applied = false })
		Spec.equal(tickets:total(), { sold = 101, free = 399, held = 0 })
	end, 300)
end)

Spec.test("Issue71: history limits the remembered take ids when asked", function()
	const world, store = setup({ parts = 1, mode = "Final", stock = 10, history = 2 }, 86)
	Sim.run(world.scheduler, "A", function()
		const tickets = store:quantity("Tickets")
		Spec.equal((tickets:open()), true)
		for _, id in { "a", "b", "c" } do
			Spec.equal(tickets:take(1, { id = id }), { ok = true, took = { part = 1 }, applied = true })
		end
		Spec.equal(
			tickets:take(1, { id = "c" }),
			{ ok = true, took = { part = 1 }, applied = false },
			"the newest id is kept"
		)
		Spec.equal(
			tickets:take(1, { id = "a" }),
			{ ok = true, took = { part = 1 }, applied = true },
			"the oldest id was evicted"
		)
		Spec.equal(
			tickets:take(1, { id = "a" }),
			{ ok = true, took = { part = 1 }, applied = false },
			"the new id is kept"
		)
		Spec.equal(tickets:total(), { sold = 4, free = 6, held = 0 })
	end, 200)
end)

Spec.test("Issue71: deposit answers false before open and after close", function()
	const world, store = setup({ parts = 1, mode = "Open" }, 87)
	Sim.run(world.scheduler, "A", function()
		const pot = store:quantity("Tickets")
		Spec.equal((pot:deposit(50)), false, "before open")
		Spec.equal((pot:open()), true)
		Spec.equal((pot:deposit(5)), true)
		Spec.equal((pot:close()), true)
		Spec.equal((pot:deposit(50)), false, "after close")
		Spec.equal(pot:total(), { sold = 0, free = 5, held = 0 })
	end, 120)
end)

return nil
