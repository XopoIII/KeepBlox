--!strict
--- `store:quantity`: a limited stock sold across parts without overselling.
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const function setup(declaration: any, seed: number?): (World.World, KeepBlox.Store)
	const world = World.new(seed or 41)
	const server = world:server({ name = "A", players = 1 })
	return world,
		KeepBlox.store("Profiles", {
			template = { coins = 0 },
			quantities = { Tickets = declaration },
			services = server.services,
		})
end

Spec.test("Quantity: a Final stock sells from both parts and never oversells", function()
	const world, store = setup({ parts = 2, mode = "Final", stock = 10 })
	Sim.run(world.scheduler, "A", function()
		const tickets = store:quantity("Tickets")
		Spec.equal((tickets:open()), true)
		local sold = 0
		for _ = 1, 10 do
			const result = tickets:take(1)
			if result.ok then
				sold += 1
			end
		end
		Spec.equal(sold, 10)
		Spec.equal(tickets:take(1), { ok = false, reason = "short" })
		Spec.equal(tickets:total(), { sold = 10, free = 0, held = 0 })
	end, 120)
end)

Spec.test("Quantity: a hold reserves units, and Confirm turns it into a sale", function()
	const world, store = setup({ parts = 2, mode = "Final", stock = 10 })
	Sim.run(world.scheduler, "A", function()
		const tickets = store:quantity("Tickets")
		Spec.equal((tickets:open()), true)
		const ok, hold = tickets:hold(3, 300)
		Spec.equal(ok, true)
		Spec.equal(tickets:total(), { sold = 0, free = 7, held = 3 })
		Spec.equal((tickets:confirm(hold :: any)), true)
		Spec.equal(tickets:total(), { sold = 3, free = 7, held = 0 })
	end, 120)
end)

Spec.test("Quantity: an expired hold returns its units, and Release does it at once", function()
	const world, store = setup({ parts = 2, mode = "Final", stock = 10 })
	Sim.run(world.scheduler, "A", function()
		const tickets = store:quantity("Tickets")
		Spec.equal((tickets:open()), true)
		const heldOk = tickets:hold(2, 2)
		Spec.equal(heldOk, true)
		world.scheduler:wait(3)
		Spec.equal(tickets:total(), { sold = 0, free = 10, held = 0 })
		const took = tickets:take(2)
		if took.ok then
			Spec.equal(took.applied, true)
		else
			error("take did not land", 0)
		end
		const releasedOk, released = tickets:hold(2, 300)
		Spec.equal(releasedOk, true)
		Spec.equal((tickets:release(released :: any)), true)
		Spec.equal(tickets:total(), { sold = 2, free = 8, held = 0 })
	end, 120)
end)

Spec.test("Quantity: an expired hold returns its units to the part that held them", function()
	const world, store = setup({ parts = 1, mode = "Final", stock = 10 })
	Sim.run(world.scheduler, "A", function()
		const tickets = store:quantity("Tickets")
		Spec.equal((tickets:open()), true)
		Spec.equal((tickets:hold(10, 1)), true)
		world.scheduler:wait(2)
		Spec.equal(tickets:total(), { sold = 0, free = 10, held = 0 })
		const took = tickets:take(10)
		if took.ok then
			Spec.equal(took.applied, true)
		else
			error("take did not land", 0)
		end
	end, 120)
end)

Spec.test("Quantity: Deposit fills an Open pot", function()
	const world, store = setup({ parts = 1, mode = "Open" })
	Sim.run(world.scheduler, "A", function()
		const tickets = store:quantity("Tickets")
		Spec.equal((tickets:open()), true)
		Spec.equal(tickets:take(1), { ok = false, reason = "short" })
		Spec.equal((tickets:deposit(5)), true)
		Spec.equal(tickets:take(5), { ok = true, took = { part = 1 }, applied = true })
		Spec.equal(tickets:total(), { sold = 5, free = 0, held = 0 })
	end, 120)
end)

Spec.test("Quantity: a named take applies once", function()
	const world, store = setup({ parts = 1, mode = "Final", stock = 5 })
	Sim.run(world.scheduler, "A", function()
		const tickets = store:quantity("Tickets")
		Spec.equal((tickets:open()), true)
		Spec.equal(tickets:take(1, { id = "buy:1" }), { ok = true, took = { part = 1 }, applied = true })
		Spec.equal(tickets:take(1, { id = "buy:1" }), { ok = true, took = { part = 1 }, applied = false })
		Spec.equal(tickets:total(), { sold = 1, free = 4, held = 0 })
	end, 120)
end)

Spec.test("Quantity: a named take retried after it emptied a part does not sell again", function()
	const world, store = setup({ parts = 2, mode = "Final", stock = 10 })
	Sim.run(world.scheduler, "A", function()
		const tickets = store:quantity("Tickets")
		Spec.equal((tickets:open()), true)
		Spec.equal(tickets:take(5, { id = "big" }), { ok = true, took = { part = 1 }, applied = true })
		Spec.equal(tickets:take(5, { id = "big" }), { ok = true, took = { part = 1 }, applied = false })
		Spec.equal(tickets:total(), { sold = 5, free = 5, held = 0 })
	end, 120)
end)

Spec.test("Quantity: Close refuses further takes", function()
	const world, store = setup({ parts = 1, mode = "Final", stock = 5 })
	Sim.run(world.scheduler, "A", function()
		const tickets = store:quantity("Tickets")
		Spec.equal((tickets:open()), true)
		Spec.equal((tickets:close()), true)
		Spec.equal(tickets:take(1), { ok = false, reason = "closed" })
	end, 120)
end)

Spec.test("Quantity: a take or hold before Open answers missing", function()
	const world, store = setup({ parts = 1, mode = "Final", stock = 5 })
	Sim.run(world.scheduler, "A", function()
		const tickets = store:quantity("Tickets")
		Spec.equal(tickets:take(1), { ok = false, reason = "missing" })
		Spec.equal({ tickets:hold(1, 300) }, { false, "missing" })
	end, 60)
end)

Spec.test("Quantity: a name the store did not declare is refused", function()
	const world, store = setup({ parts = 1, mode = "Final", stock = 5 })
	Sim.run(world.scheduler, "A", function()
		Spec.throws(function()
			store:quantity("Nope")
		end, 'no quantity "Nope"')
	end, 60)
end)

return nil
