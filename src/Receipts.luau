--!strict
--- Developer product purchases, granted once within the remembered receipt history and never lost
--- to a crash or a failed save.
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
--- anew. The list keeps the last `history` ids (100 by default): an id evicted after more than that
--- many newer receipts is outside the once guarantee, because Roblox can retry a purchase later.
---
--- A grant changes `profile.Data` and must return without yielding. One that yields is stopped at its
--- first yield, its changes are rolled back, the purchase answers `NotProcessedYet`, and `onError`
--- reports why. A grant whose result cannot be stored as written (a repair would change or drop what
--- it wrote, or the schema refuses it) is rolled back the same way, so a purchase is never reported
--- granted with its reward repaired away.
const Grant = require("./Grant")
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
	--> How many receipt ids a profile remembers. Default 100. Roblox can retry an old purchase, so an
	--> id evicted after more than this many newer receipts is granted again. Must be a positive integer.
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
	const history = if options.history == nil then DEFAULT_HISTORY else options.history
	assert(
		type(history) == "number" and history >= 1 and history % 1 == 0,
		"KeepBlox: receipts history must be a positive integer"
	)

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
			const pending = table.find(session.receipts, id) ~= nil
			local protect: Grant.Guard? = nil
			local before: Undo.Snapshot? = nil
			local removed: { { id: string, stored: boolean } }? = nil
			if not pending then
				const apply = options.products[receipt.ProductId]
				if apply == nil then
					internals.context().report(session.key, `no grant for product {receipt.ProductId}`, "receipt")
					return "NotProcessedYet"
				end
				-- An earlier grant still waiting for its save has a reward whose paths are not known here:
				-- any repair now is unsafe and holds the write until the data is clean again.
				local priorPending = false
				for _, other in session.receipts do
					if not session.storedReceipts[other] then
						priorPending = true
						break
					end
				end
				before = Undo.take(session.profile.Data)
				session.granting = true
				const ok, problem = runGrant(session.context.services.clock, session.profile, apply, receipt)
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
				const dropped: { { id: string, stored: boolean } } = {}
				while #session.receipts > history do
					const oldest = table.remove(session.receipts, 1) :: string
					table.insert(dropped, { id = oldest, stored = session.storedReceipts[oldest] == true })
					session.storedReceipts[oldest] = nil
				end
				removed = dropped
				protect = { before = before.value, strict = priorPending, broken = nil } :: Grant.Guard
			else
				protect = { before = nil, strict = true, broken = nil } :: Grant.Guard
			end
			Session.write(session.context, session, nil, nil, protect)
			if protect ~= nil and protect.broken ~= nil then
				const snapshot = before
				const evicted = removed
				if snapshot ~= nil and evicted ~= nil then
					-- The reward could not be stored as granted: put the profile and receipt history
					-- back so a retry runs the grant again, instead of confirming a loss.
					Undo.restore(session.profile.Data, snapshot)
					session.storedReceipts[id] = nil
					for index = #session.receipts, 1, -1 do
						if session.receipts[index] == id then
							table.remove(session.receipts, index)
							break
						end
					end
					for index = #evicted, 1, -1 do
						const one = evicted[index]
						table.insert(session.receipts, 1, one.id)
						if one.stored then
							session.storedReceipts[one.id] = true
						end
					end
					internals.context().report(
						session.key,
						`the grant for product {receipt.ProductId} was rolled back: {protect.broken}`,
						"receipt"
					)
				else
					internals.context().report(
						session.key,
						`the grant for product {receipt.ProductId} could not be stored: {protect.broken}`,
						"receipt"
					)
				end
				return "NotProcessedYet"
			end
			return if session.storedReceipts[id] then "PurchaseGranted" else "NotProcessedYet"
		end)
	end
end

return Receipts
