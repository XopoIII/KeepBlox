--!strict
--- The shapes of a quantity: what the store declares, what a caller sends and gets, and what a part
--- holds.
export type Mode = "Final" | "Open"

export type Declaration = {
	--> 1 to 64; more parts let more servers sell at once.
	parts: number,
	--> "Final": a fixed stock. "Open": a pot that Deposit adds to.
	mode: Mode,
	--> Final only, and required: the whole stock. Open leaves it out.
	stock: number?,
	--> Refuse Open and Take in this build (a closed quantity is not restocked; declare a new name).
	closed: boolean?,
	--> How many take ids each part remembers. Nil keeps every id; 100 keeps the newest 100 only.
	history: number?,
}

export type Failure = "missing" | "closed" | "short" | "expired" | "failed"

export type TakeOptions = { id: string? }

export type Took = { part: number }

export type TakeResult = { ok: true, took: Took, applied: boolean } | { ok: false, reason: Failure }

export type HoldHandle = { id: string, part: number, count: number }

export type Total = { sold: number, free: number, held: number }

export type Hold = { id: string, count: number, expires: number }
export type Take = { id: string, at: number }

export type Part = {
	free: number,
	sold: number,
	holds: { Hold },
	takes: { Take },
	closed: boolean?,
}

export type Quantity = {
	name: string,
	open: (self: Quantity) -> (boolean, Failure?),
	take: (self: Quantity, count: number, options: TakeOptions?) -> TakeResult,
	hold: (self: Quantity, count: number, seconds: number) -> (boolean, HoldHandle | Failure),
	confirm: (self: Quantity, hold: HoldHandle, options: TakeOptions?) -> (boolean, Failure?),
	release: (self: Quantity, hold: HoldHandle) -> (boolean, Failure?),
	deposit: (self: Quantity, count: number) -> (boolean, Failure?),
	close: (self: Quantity) -> (boolean, Failure?),
	total: (self: Quantity) -> (Total?, Failure?),
}

-- Types only: a module must still return one value.
return {}
