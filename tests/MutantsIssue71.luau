--!strict
--- Mutants for issue 71: trade order, failed-write memory, forgotten edit ids, wipe guard snapshots
--- and options, saved force, and take history.
return {
	{
		file = "src/Tx.luau",
		from = "return TxWork.run(storeName, ordered, change, givenId, recordKeys)",
		to = "return TxWork.run(storeName, locks, change, givenId, recordKeys)",
		breaks = "a trade passes the callback data in caller order, not key order",
	},
	{
		file = "src/Snapshots.luau",
		from = "function Snapshots.forget(session: Types.Session)\n\tsession.uncertain = true",
		to = "function Snapshots.forget(session: Types.Session)\n\tsession.uncertain = false",
		breaks = "a failed write makes the next save write again",
	},
	{
		file = "src/Lock.luau",
		from = "\tif payload.forgetOnce ~= nil then\n\t\tRecord.ours(meta).once = Once.forget(Record.ours(meta).once, payload.forgetOnce)\n\tend",
		to = "\tif false then\n\t\tRecord.ours(meta).once = Once.forget(Record.ours(meta).once, payload.forgetOnce)\n\tend",
		breaks = "a rolled-back idempotent edit forgets its stored id",
	},
	{
		file = "src/Snapshots.luau",
		from = '\t\tif\n\t\t\tcontext.wipeGuard == "block"\n\t\t\tand context.plan.write == context.plan.version',
		to = "\t\tif\n\t\t\tfalse\n\t\t\tand context.plan.write == context.plan.version",
		breaks = "a held wipe is not carried in MemoryStore snapshots",
	},
	{
		file = "src/Session.luau",
		from = "\tif joined then\n\t\tif force == true then\n\t\t\tjoined.force = true\n\t\tend",
		to = "\tif joined then\n\t\tif false then\n\t\t\tjoined.force = true\n\t\tend",
		breaks = "a forced save joining a queued save keeps its force",
	},
	{
		file = "src/WipeGuard.luau",
		from = 'if type(key) == "string" and data[key] == nil and not optional[key] then',
		to = 'if type(key) == "string" and data[key] == nil then',
		breaks = "clearing an optional schema field is not a wipe",
	},
	{
		file = "src/Write.luau",
		from = "\tif accepted then\n\t\tprofile.onSaved:fire(Record.copy(saved))\n\tend",
		to = "\tif true then\n\t\tprofile.onSaved:fire(Record.copy(saved))\n\tend",
		breaks = "onSaved stays silent for a refused or held save",
	},
	{
		file = "src/QuantityTake.luau",
		from = "if id and parts > 1 then",
		to = "if false then",
		breaks = "a named take checks every part for its id before selling",
	},
	{
		file = "src/QuantityParts/Part.luau",
		from = "while limit ~= nil and #part.takes > limit do",
		to = "while #part.takes > 100 do",
		breaks = "take ids are kept unless history asks for a limit",
	},
	{
		file = "src/MockServices.luau",
		from = '\t\tor string.find(message, "access to APIs", 1, true) ~= nil\n',
		to = "",
		breaks = "Studio recognizes the current no-API-access refusal",
	},
}
