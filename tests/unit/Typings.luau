--!strict
--- The roblox-ts declarations (types/index.d.ts) keep up with the Luau API (ProfileStore#12: its
--- TypeScript types went stale). Every field of Store, Profile, Tally and the module itself must be declared.
const Spec = require("../Spec")
const fs = require("@lune/fs")

const DECLARATIONS = fs.readFile("types/index.d.ts")

-- The field names of the Luau type `name` in `path`.
const function fields(path: string, name: string): { string }
	const source = fs.readFile(path)
	-- With or without type parameters: `Store<T = any> = { ... }`.
	const body = assert(
		string.match(source, `\nexport type {name} = (%b\{\})`)
			or string.match(source, `\nexport type {name}%b<> = (%b\{\})`),
		`no type {name} in {path}`
	)
	const found = {}
	for line in string.gmatch(body, "[^\n]+") do
		const field = string.match(line, "^\tread ([%a_][%w_]*):") or string.match(line, "^\t([%a_][%w_]*):")
		if field then
			table.insert(found, field)
		end
	end
	return found
end

-- The names `KeepBlox.x = ...` in src/init.luau, and its functions.
const function exported(): { string }
	const found = {}
	for name in string.gmatch(fs.readFile("src/init.luau"), "\nKeepBlox%.([%a_]+) =") do
		table.insert(found, name)
	end
	for name in string.gmatch(fs.readFile("src/init.luau"), "\nfunction KeepBlox%.([%a_]+)%(") do
		table.insert(found, name)
	end
	return found
end

-- The names of a module table's functions and assignments: `function Name.fn(` and `Name.key =`.
const function members(path: string, name: string): { string }
	const source = fs.readFile(path)
	const found = {}
	for member in string.gmatch(source, `\nfunction {name}%.([%a_]+)%(`) do
		table.insert(found, member)
	end
	for member in string.gmatch(source, `\n{name}%.([%a_]+) =`) do
		table.insert(found, member)
	end
	return found
end

const function check(names: { string }, where: string)
	Spec.truthy(#names > 0, `found the fields of {where}`)
	for _, name in names do
		Spec.truthy(
			string.find(DECLARATIONS, `\n\t\t{name}[?(:]`) ~= nil
				or string.find(DECLARATIONS, `\n\t\treadonly {name}[?:]`) ~= nil
				or string.find(DECLARATIONS, `\n\t{name}[<(:]`) ~= nil
				or string.find(DECLARATIONS, `\n\treadonly {name}:`) ~= nil,
			`{where}.{name} is declared in types/index.d.ts`
		)
	end
end

Spec.test("Typings: every Store and Profile field, and every export, is declared for roblox-ts", function()
	check(fields("src/StoreTypes.luau", "Store"), "Store")
	check(fields("src/Profile.luau", "Profile"), "Profile")
	check(fields("src/Config.luau", "Config"), "Config")
	check(fields("src/Tally.luau", "Tally"), "Tally")
	check(fields("src/QuantityParts/Shapes.luau", "Quantity"), "Quantity")
	check(exported(), "KeepBlox")
end)

Spec.test("Typings: every Schema builder and importer is declared for roblox-ts", function()
	-- The schema builders live across Schema.luau, SchemaExtras.luau and SchemaCore-style wrappers.
	const schema = {}
	for _, path in { "src/Schema.luau", "src/SchemaExtras.luau" } do
		for _, name in members(path, "Schema") do
			table.insert(schema, name)
		end
		for _, name in members(path, "SchemaExtras") do
			table.insert(schema, name)
		end
	end
	for _, alias in { "number", "string", "boolean", "buffer", "enum", "record", "array", "map", "optional", "any" } do
		table.insert(schema, alias)
	end
	check(schema, "Schema")
	check(members("src/Importers.luau", "Importers"), "Importers")
end)

-- The words of a union of string literals, in order: `"a" | "b"`, across lines.
const function words(union: string): { string }
	const found = {}
	for word in string.gmatch(union, '"([%a]+)"') do
		table.insert(found, word)
	end
	return found
end

Spec.test("Typings: the kinds onError fires are the same list in Luau and for roblox-ts", function()
	const luau = assert(string.match(fs.readFile("src/Report.luau"), "\nexport type ErrorKind =(.-)\n\n"))
	const declared = assert(string.match(DECLARATIONS, "\n\ttype ErrorKind =(.-);"))
	const kinds = words(luau)
	Spec.equal(#kinds, 16)
	Spec.equal(words(declared), kinds)
	-- The listener of each store, the shared one, the schedule and the tally is told the kind, by that type.
	Spec.equal(select(2, string.gsub(DECLARATIONS, "kind: ErrorKind%]>", "")), 4)
end)

return nil
