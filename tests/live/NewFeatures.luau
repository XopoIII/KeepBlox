--!strict
--- Live checks of the features added after 0.10.4: multi-key transactions and limited stocks, on the
--- real DataStore.
const Env = require("./Env")

const NewFeatures = {}

function NewFeatures.tx()
	const store = Env.server("A").open()
	const a = store:load("tx_a")
	const b = store:load("tx_b")
	const c = store:load("tx_c")
	if not Env.check("tx: three keys load", a.ok and b.ok and c.ok, Env.encode({ a, b, c })) then
		return
	end
	a.profile.Data.coins = 300
	a.profile:save()
	const first = store:tx({ "tx_a", "tx_b", "tx_c" }, function(x: any, y: any, z: any)
		x.coins -= 100
		y.coins += 60
		z.coins += 40
	end)
	Env.check(
		"tx: all three changed",
		first.ok == true and a.profile.Data.coins == 200 and b.profile.Data.coins == 60 and c.profile.Data.coins == 40,
		Env.encode(first)
	)
	const id = `tx:{Env.run}`
	const named = store:tx({ "tx_a", "tx_b", "tx_c" }, function(x: any, y: any, z: any)
		x.coins -= 10
		y.coins += 5
		z.coins += 5
	end, { id = id })
	const again = store:tx({ "tx_a", "tx_b", "tx_c" }, function(x: any, y: any, z: any)
		x.coins -= 10
		y.coins += 5
		z.coins += 5
	end, { id = id })
	Env.check(
		"tx: a named transaction applies once",
		named.ok == true and named.applied == true and again.ok == true and again.applied == false,
		Env.encode({ named, again })
	)
	Env.check(
		"tx: the named transaction moved the data once",
		a.profile.Data.coins == 190 and b.profile.Data.coins == 65 and c.profile.Data.coins == 45
	)
	a.profile:release()
	b.profile:release()
	c.profile:release()
	const other = Env.server("B").open()
	const ra = other:load("tx_a")
	const rb = other:load("tx_b")
	const rc = other:load("tx_c")
	if Env.check("tx: all three reload", ra.ok == true and rb.ok == true and rc.ok == true) then
		Env.check(
			"tx: the reload keeps every leg",
			ra.profile.Data.coins == 190 and rb.profile.Data.coins == 65 and rc.profile.Data.coins == 45
		)
		ra.profile:release()
		rb.profile:release()
		rc.profile:release()
	end
end

function NewFeatures.quantity()
	const store = Env.server("A").open(nil, {
		quantities = {
			Tickets = { parts = 2, mode = "Final", stock = 10 },
			Named = { parts = 1, mode = "Final", stock = 5 },
			Pot = { parts = 1, mode = "Open" },
		},
	})
	const tickets = store:quantity("Tickets")
	Env.check("quantity: opens", tickets:open())
	local sold = 0
	for _ = 1, 10 do
		if tickets:take(1).ok then
			sold += 1
		end
	end
	Env.check("quantity: ten of ten sold", sold == 10)
	Env.check("quantity: an eleventh is short", tickets:take(1).reason == "short")
	Env.check("quantity: total is ten sold", tickets:total().sold == 10 and tickets:total().free == 0)
	const named = store:quantity("Named")
	Env.check("quantity: Named opens", named:open())
	const one = named:take(1, { id = `buy:{Env.run}` })
	const two = named:take(1, { id = `buy:{Env.run}` })
	Env.check(
		"quantity: a named take applies once",
		one.ok == true and one.applied == true and two.ok == true and two.applied == false,
		Env.encode({ one, two })
	)
	Env.check("quantity: Named sold one", named:total().sold == 1)
	const held, hold = named:hold(2, 30)
	Env.check("quantity: holds two", held and named:total().held == 2)
	Env.check("quantity: confirms the hold", named:confirm(hold) and named:total().sold == 3)
	const pot = store:quantity("Pot")
	Env.check("quantity: Pot opens", pot:open())
	Env.check("quantity: deposit fills the pot", pot:deposit(5) and pot:take(5).ok and pot:total().sold == 5)
	Env.check("quantity: close", tickets:close())
	Env.check("quantity: a closed take is refused", tickets:take(1).reason == "closed")
end

return NewFeatures
