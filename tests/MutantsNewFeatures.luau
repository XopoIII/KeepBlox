--!strict
--- Mutants for the features added after 0.10.4: loss reports, save answers, named edits, multi-key
--- transactions and limited stocks. Each is a plausible slip the new specs must catch.
const MUTANTS: { { file: string, from: string, to: string, breaks: string } } = {
	{
		file = "src/Losses.luau",
		from = 'if type(key) == "string" and (after[key] == nil or not Record.equal(value, after[key])) then',
		to = 'if type(key) == "string" and after[key] == nil then',
		breaks = "a loss report names a field whose value changed",
	},
	{
		file = "src/Session.luau",
		from = 'const stored = outcome == "stored" or outcome == "handOver"',
		to = "const stored = true",
		breaks = "onSaveAnswered says false when the store does not hold the data",
	},
	{
		file = "src/Session.luau",
		from = "if once ~= nil and session.storedOnce[once.id] then",
		to = "if false then",
		breaks = "a stored id skips the edit on a retry",
	},
	{
		file = "src/Session.luau",
		from = 'if outcome == "stored" or outcome == "handOver" then\n\t\t\tif once ~= nil then\n\t\t\t\tsession.storedOnce[once.id] = true',
		to = "if true then\n\t\t\tif once ~= nil then\n\t\t\t\tsession.storedOnce[once.id] = true",
		breaks = "a failed save does not record the id",
	},
	{
		file = "src/Session.luau",
		from = "\t\tif session.active and not session.releasing then\n\t\t\tUndo.restore(session.profile.Data, before)\n\t\t\tif once ~= nil then\n\t\t\t\tsession.forgetOnce[once.id] = true\n\t\t\tend\n\t\tend\n\t\treturn false, true,",
		to = "\t\tif false then\n\t\t\tUndo.restore(session.profile.Data, before)\n\t\t\tif once ~= nil then\n\t\t\t\tsession.forgetOnce[once.id] = true\n\t\t\tend\n\t\tend\n\t\treturn false, true,",
		breaks = "a failed idempotent edit puts the data back",
	},
	{
		file = "src/Edit.luau",
		from = 'assert(state.idempotency, "KeepBlox: edit needs features.idempotency for an id")',
		to = 'assert(true, "KeepBlox: edit needs features.idempotency for an id")',
		breaks = "an id without features.idempotency is refused",
	},
	{
		file = "src/TxWork.luau",
		from = 'const outcome = TxRecord.settle(context, storeName, id, if all then "done" else "aborted", true)',
		to = 'const outcome = TxRecord.settle(context, storeName, id, "done", true)',
		breaks = "a transaction with a failed leg is aborted",
	},
	{
		file = "src/TxWork.luau",
		from = 'if index <= attempted then\n\t\t\t\tif write(session.context, session, kepts[index], false) ~= "ok" then',
		to = 'if index < attempted then\n\t\t\t\tif write(session.context, session, kepts[index], false) ~= "ok" then',
		breaks = "the last attempted leg is put back on abort",
	},
	{
		file = "src/TxWork.luau",
		from = 'if value.state == "done" then',
		to = "if false then",
		breaks = "a named transaction answers applied false when its id already committed",
	},
	{
		file = "src/QuantityTake.luau",
		from = "if part.free < count then\n\t\t\t\treturn nil, nil\n\t\t\tend\n\t\t\tpart.free -= count\n\t\t\tpart.sold += count",
		to = "part.free -= count\n\t\t\tpart.sold += count",
		breaks = "a take checks free stock before selling",
	},
	{
		file = "src/QuantityTake.luau",
		from = "if id and Part.seen(part, id) then\n\t\t\t\treturn nil, { ok = true, took = { part = index }, applied = false }\n\t\t\tend",
		to = "if false then\n\t\t\t\treturn nil, { ok = true, took = { part = index }, applied = false }\n\t\t\tend",
		breaks = "a named take answers applied false on a retry",
	},
	{
		file = "src/QuantityTake.luau",
		from = "if id then\n\t\t\t\tPart.note(part, id, now, declaration.history)\n\t\t\tend",
		to = "if false then\n\t\t\t\tPart.note(part, id, now, declaration.history)\n\t\t\tend",
		breaks = "a named take records its id",
	},
	{
		file = "src/Quantity.luau",
		from = "free += value.free + Part.expiredOf(value, now)",
		to = "free += value.free",
		breaks = "total counts an expired hold as free",
	},
	{
		file = "src/QuantityParts/Part.luau",
		from = "\t\t\tpart.free += hold.count",
		to = "\t\t\tpart.free += 0",
		breaks = "an expired hold returns its units",
	},
}

return MUTANTS
