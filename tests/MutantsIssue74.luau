--!strict
--- Mutants for issue 74: a purchase grant that yields is stopped, cancelled, refused with a clear
--- error and rolled back before the lane lets anything else run.
return {
	{
		file = "src/Receipts.luau",
		from = "\tclock.spawn(thread)\n\tif not finished then\n\t\tclock.cancel(thread)\n\t\treturn false, NOT_YIELD\n\tend",
		to = "\tclock.spawn(thread)\n\tif false then\n\t\tclock.cancel(thread)\n\t\treturn false, NOT_YIELD\n\tend",
		breaks = "a grant that yields is stopped and answered NotProcessedYet",
	},
	{
		file = "src/Receipts.luau",
		from = "\t\tclock.cancel(thread)\n\t\treturn false, NOT_YIELD",
		to = "\t\treturn false, NOT_YIELD",
		breaks = "a yielded grant's thread is cancelled, so it cannot change data later",
	},
	{
		file = "src/Receipts.luau",
		from = "\t\t\t\tsession.granting = true\n",
		to = "\t\t\t\tsession.granting = false\n",
		breaks = "a grant that calls save, release, edit or trade is refused before it queues work",
	},
	{
		file = "src/Receipts.luau",
		from = "\t\tif session.granting then\n\t\t\terror(`{NOT_YIELD} (it called another receipt handler)`, 0)\n\t\tend",
		to = "\t\tif false then\n\t\t\terror(`{NOT_YIELD} (it called another receipt handler)`, 0)\n\t\tend",
		breaks = "a grant cannot call another receipt handler",
	},
	{
		file = "src/Session.luau",
		from = 'function Session.save(context: Context, session: Session, automatic: boolean?, force: boolean?): boolean\n\tif session.granting then\n\t\terror("a purchase grant must not yield (it called profile:save())", 0)\n\tend',
		to = 'function Session.save(context: Context, session: Session, automatic: boolean?, force: boolean?): boolean\n\tif false then\n\t\terror("a purchase grant must not yield (it called profile:save())", 0)\n\tend',
		breaks = "profile:save() inside a grant fails clearly instead of queuing a save",
	},
	{
		file = "src/Session.luau",
		from = 'function Session.release(context: Context, session: Session, reason: Profile.EndReason)\n\tif session.granting then\n\t\terror("a purchase grant must not yield (it called profile:release())", 0)\n\tend',
		to = 'function Session.release(context: Context, session: Session, reason: Profile.EndReason)\n\tif false then\n\t\terror("a purchase grant must not yield (it called profile:release())", 0)\n\tend',
		breaks = "profile:release() inside a grant leaves the session alive and unfrozen",
	},
	{
		file = "src/Session.luau",
		from = '\tif session.granting then\n\t\terror("a purchase grant must not yield (it called store:edit())", 0)\n\tend',
		to = '\tif false then\n\t\terror("a purchase grant must not yield (it called store:edit())", 0)\n\tend',
		breaks = "store:edit() inside a grant fails clearly instead of queuing an edit",
	},
	{
		file = "src/Tx.luau",
		from = '\tfor _, session in ordered do\n\t\tif session.granting then\n\t\t\terror("a purchase grant must not yield (it called store:trade() or store:tx())", 0)\n\t\tend\n\tend',
		to = '\tfor _, session in ordered do\n\t\tif false then\n\t\t\terror("a purchase grant must not yield (it called store:trade() or store:tx())", 0)\n\t\tend\n\tend',
		breaks = "store:trade() inside a grant fails clearly instead of queuing a transaction",
	},
	{
		file = "src/Receipts.luau",
		from = 'type(history) == "number" and history >= 1 and history % 1 == 0',
		to = "true",
		breaks = "receipt history must be a positive integer",
	},
	{
		file = "src/Grant.luau",
		from = "if not same(at(before, touch.path), at(after, touch.path), {}) then",
		to = "if false then",
		breaks = "a repair that changes what a purchase grant wrote rolls the grant back",
	},
}
