--!strict
--- Trades: one change to two profiles that lands in both or in neither, even if the server dies midway.
---
---     const result = store:trade(`u_{a.UserId}`, `u_{b.UserId}`, function(dataA, dataB)
---         dataA.coins -= 100; dataB.coins += 100
---         table.insert(dataB.pets, table.remove(dataA.pets, index))
---     end)
---
--- Both profiles must be open on this server (players trade with players they can see). The work is
--- `Tx.run` with two keys: a record in "<store>__trades" is the commit point, both profiles carry a
--- journal, and either both changes land or neither does. See Tx for the mechanics.
const Session = require("./Session")
const Tx = require("./Tx")

export type Failure = Tx.Failure
export type Options = Tx.Options
export type Result = Tx.Result

const Trade = {}

--> Trades between two profiles open on this server.
function Trade.run(
	storeName: string,
	sessions: { [string]: Session.Session },
	keyA: string,
	keyB: string,
	change: (dataA: any, dataB: any) -> (),
	options: Options?
): Result
	return Tx.run(storeName, sessions, { keyA, keyB }, function(dataA: any, dataB: any)
		change(dataA, dataB)
	end, options)
end

--> Settles a trade left open in a record just claimed (its server died midway).
function Trade.recover(context: Session.Context, storeName: string, record: any): any?
	return Tx.recover(context, storeName, record)
end

return Trade
