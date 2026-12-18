--!strict
--- Developer product purchases, granted once and never lost (guarantee 9).
---
---     MarketplaceService.ProcessReceipt = KeepBlox.processReceipt(store, {
---         keyFor = function(userId) return `u_{userId}` end,
---         products = {
---             [12345] = function(profile, receipt) profile.Data.coins += 100 end,
---         },
---     })
---
--- The product's grant changes the profile's data, and the receipt's id joins the list in
--- `MetaData.KeepBlox.receipts`. Both are taken in the same snapshot and stored by the same write.
--- Only once a save holding the id has succeeded is the purchase reported granted. Until then Roblox
--- keeps asking, and a repeat call waits for that save instead of granting again. If the session ends
--- before the save lands, the grant is lost together with the id, and the next session grants it
--- anew: the player gets the product exactly once.
---
--- A grant changes `profile.Data` and must return without yielding. One that yields is stopped at its
--- first yield, its changes are rolled back, the purchase answers `NotProcessedYet`, and `onError`
--- reports why.
const Profile = require("./Profile")
const Services = require("./Services")
const Session = require("./Session")
const Undo = require("./Undo")

export type Decision = "PurchaseGranted" | "NotProcessedYet"

export type Receipt = { PlayerId: number, PurchaseId: string, ProductId: number, [string]: any }

export type Options = {
	--> The profile key of a player.
	keyFor: (userId: number) -> string,
	--> What each product gives: change `profile.Data` and return without yielding. A grant that
	--> yields is stopped, rolled back and answered `NotProcessedYet`.
	products: { [number]: (profile: Profile.Profile, receipt: Receipt) -> () },
	--> How many receipt ids a profile remembers; Roblox never retries a very old purchase. Default 100.
	history: number?,
}

export type Internals = {
	context: () -> Session.Context,
	sessions: { [string]: Session.Session },
}

const DEFAULT_HISTORY = 100
const NOT_YIELD = "a purchase grant must not yield"

-- Runs `grant` in its own thread and tells whether it finished without yielding. A grant that yields
-- is cancelled here, so its continuation can never change the data after the caller rolled it back.
const function runGrant(
	clock: Services.Clock,
	profile: Profile.Profile,
	grant: (Profile.Profile, Receipt) -> (),
	receipt: Receipt
): (boolean, any)
	local finished = false
	local failed = false
	local problem: any = nil
	const thread = coroutine.create(function()
		const ok, reason = pcall(grant, profile, receipt)
		if not ok then
			failed = true
			problem = reason
		end
		finished = true
	end)
	clock.spawn(thread)
	if not finished then
		clock.cancel(thread)
		return false, NOT_YIELD
	end
	if failed then
		return false, problem
	end
	return true, nil
end

const Receipts = {}

--> A ProcessReceipt callback that answers with a decision's name.
function Receipts.handler(internals: Internals, options: Options): (receipt: Receipt) -> Decision
	assert(type(options.keyFor) == "function", "KeepBlox: receipts need keyFor(userId)")
	assert(type(options.products) == "table", "KeepBlox: receipts need a products table")
	const history = options.history or DEFAULT_HISTORY

	return function(receipt: Receipt): Decision
		const session = internals.sessions[options.keyFor(receipt.PlayerId)]
		if session == nil or not session.active or session.releasing then
			return "NotProcessedYet"
		end
		if session.granting then
			error(`{NOT_YIELD} (it called another receipt handler)`, 0)
		end
		-- The grant, its id and the save are one step in the session's lane: no edit or trade can
		-- undo a grant that happens while their call is in flight.
		return session.serial:run(function(): Decision
			if not session.active or session.releasing then
				return "NotProcessedYet"
			end
			const id = receipt.PurchaseId
			if session.storedReceipts[id] then
				return "PurchaseGranted"
			end
			if not table.find(session.receipts, id) then
				const grant = options.products[receipt.ProductId]
				if grant == nil then
					internals.context().report(session.key, `no grant for product {receipt.ProductId}`, "receipt")
					return "NotProcessedYet"
				end
				const before = Undo.take(session.profile.Data)
				session.granting = true
				const ok, problem = runGrant(session.context.services.clock, session.profile, grant, receipt)
				session.granting = false
				if not ok then
					Undo.restore(session.profile.Data, before)
					internals
						.context()
						.report(session.key, `the grant for product {receipt.ProductId} failed: {problem}`, "receipt")
					return "NotProcessedYet"
				end
				-- The id joins the list right after the grant, with no yield between: one snapshot holds both.
				table.insert(session.receipts, id)
				while #session.receipts > history do
					const oldest = table.remove(session.receipts, 1)
					session.storedReceipts[oldest :: string] = nil
				end
			end
			Session.write(session.context, session, nil, nil)
			return if session.storedReceipts[id] then "PurchaseGranted" else "NotProcessedYet"
		end)
	end
end

return Receipts
