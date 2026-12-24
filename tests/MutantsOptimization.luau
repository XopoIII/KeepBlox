--!strict
--- Mutants of the optimization pass: compression levels, adaptive and parallel shard reads, compact
--- datatype groups, lazy trade journal clearing and durable unnamed trade commits.
return {
	{
		file = "src/Codec.luau",
		from = "and value.level <= 22",
		to = "and true",
		breaks = "compress.level outside 1-22 is refused",
	},
	{
		file = "src/Codec.luau",
		from = "const DEFAULT_LEVEL = 9",
		to = "const DEFAULT_LEVEL = 3",
		breaks = "compression defaults to level 9",
	},
	{
		file = "src/Codec.luau",
		from = "options.level or DEFAULT_LEVEL",
		to = "DEFAULT_LEVEL",
		breaks = "compress.level is passed to Zstandard",
	},
	{
		file = "src/Datatype.luau",
		from = 'if compact and item ~= nil and item.kind == "datatype" and #value >= GROUP_MIN then',
		to = "if false then",
		breaks = "compact datatypes group arrays/sets into one buffer",
	},
	{
		file = "src/Datatype.luau",
		from = "#value >= GROUP_MIN",
		to = "#value >= 1",
		breaks = "small arrays stay per-field",
	},
	{
		file = "src/Datatype.luau",
		from = 'if typeof(value) == "buffer" and item ~= nil and item.kind == "datatype" then',
		to = "if false then",
		breaks = "compact groups decode on load",
	},
	{
		file = "src/DatatypeGroups.luau",
		from = "if buffer.readu8(value, index - 1) ~= byte then",
		to = "if false then",
		breaks = "a compact group needs its magic bytes",
	},
	{
		file = "src/DatatypeGroups.luau",
		from = "if offset ~= buffer.len(value) then",
		to = "if false then",
		breaks = "a compact group with trailing bytes is refused",
	},
	{
		file = "src/DatatypeGroups.luau",
		from = "total += buffer.len(bytes) - 1",
		to = "total += buffer.len(bytes)",
		breaks = "a compact group buffer is exactly its header and raw payloads",
	},
	{
		file = "src/ShardChunks.luau",
		from = "if measured.size <= Validate.LIMIT - MARGIN then",
		to = "if true then",
		breaks = "shard slices are sized so their wrappers fit a key",
	},
	{
		file = "src/ShardChunks.luau",
		from = "if following < 0x80 or following >= 0xC0 then",
		to = "if true then",
		breaks = "shard slices end on a UTF-8 boundary",
	},
	{
		file = "src/ShardReads.luau",
		from = "\tfor index = 1, total do\n\t\tclock.spawn(function()\n\t\t\tconst ok, problem = pcall(worker, index)\n\t\t\tif not ok then\n\t\t\t\tslots[index] = { ok = false, value = nil, err = tostring(problem) }\n\t\t\tend\n\t\t\tcompleted += 1\n\t\t\tif completed == total then\n\t\t\t\twake()\n\t\t\tend\n\t\tend)\n\tend",
		to = "\tfor index = 1, total do\n\t\tconst ok, problem = pcall(worker, index)\n\t\tif not ok then\n\t\t\tslots[index] = { ok = false, value = nil, err = tostring(problem) }\n\t\tend\n\t\tcompleted += 1\n\t\tif completed == total then\n\t\t\twake()\n\t\tend\n\tend",
		breaks = "shard reads run in parallel",
	},
	{
		file = "src/ShardReads.luau",
		from = "values[index] = slot.value",
		to = "values[total - index + 1] = slot.value",
		breaks = "shards are joined in index order",
	},
	{
		file = "src/ShardReads.luau",
		from = "\t\t\tif clock.now() + delay >= deadline then\n\t\t\t\tslot.timedOut = true\n\t\t\t\tslot.err = failure",
		to = "\t\t\tif clock.now() + delay >= deadline then\n\t\t\t\tslot.timedOut = true\n\t\t\t\tslot.err = nil",
		breaks = "a failed shard's timeout report keeps its error",
	},
	{
		file = "src/ShardReads.luau",
		from = "\twhile completed < total do\n\t\tif isClosing() then",
		to = "\twhile completed < total do\n\t\tif false then",
		breaks = "a shard read stops when the server closes",
	},
	{
		file = "src/TxWork.luau",
		from = "\t\tfor _, session in sessions do\n\t\t\tsession.clearJournal = true\n\t\tend",
		to = "\t\tfor _, session in sessions do\n\t\t\tsession.clearJournal = false\n\t\tend",
		breaks = "a committed trade's journal is cleared by the next write",
	},
	{
		file = "src/TxWork.luau",
		from = 'outcome = if all then TxRecord.commitUnnamed(context, storeName, id, recordKeys) else "aborted"',
		to = 'outcome = if all then "done" else "aborted"',
		breaks = "an unnamed trade records its commit for crash recovery",
	},
	{
		file = "src/TxRecord.luau",
		from = '\t\tconst ok = Call.run(clock, context.config.callTimeout, store.SetAsync, store, id, value)\n\t\tif ok then\n\t\t\treturn "done"\n\t\tend',
		to = '\t\tCall.run(clock, context.config.callTimeout, store.SetAsync, store, id, value)\n\t\treturn "done"',
		breaks = "an unnamed commit whose answer is lost is retried",
	},
}
