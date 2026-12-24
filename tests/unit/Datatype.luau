--!strict
--- Packed Roblox datatypes: tag/buffer wire shapes, schema datatype nodes, store opt-in, refusal by a
--- server without the codec, and edit/accessor/version paths.
const Datatype = require("@keepblox/Datatype")
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const World = require("@fakes/World")

const S = KeepBlox.schema
const ROTATED = Datatype.make("CFrame", {
	X = 1,
	Y = 2,
	Z = 3,
	R00 = 0,
	R01 = -1,
	R02 = 0,
	R10 = 1,
	R11 = 0,
	R12 = 0,
	R20 = 0,
	R21 = 0,
	R22 = 1,
})
const IDENTITY = Datatype.make("CFrame", {
	X = 4,
	Y = 5,
	Z = 6,
	R00 = 1,
	R01 = 0,
	R02 = 0,
	R10 = 0,
	R11 = 1,
	R12 = 0,
	R20 = 0,
	R21 = 0,
	R22 = 1,
})
const MATERIAL = Datatype.make("EnumItem", { EnumTypeName = "Material", Name = "Plastic" })

const function near(actual: any, expected: any, label: string, epsilon: number?)
	const tolerance = epsilon or 1e-4
	Spec.truthy(math.abs(actual - expected) <= tolerance, `{label}: expected {expected}, got {actual}`)
end

const SCHEMA = S.record({
	pos = S.vector3(),
	dir = S.vector2(),
	color = S.color3(),
	panel = S.udim2(),
	range = S.numberRange(),
	at = S.datetime(),
	exact = S.cframe({ precision = "exact" }),
	approx = S.cframe(),
	axis = S.cframe({ precision = "axis" }),
	mat = S.enumItem("Material", { default = MATERIAL }),
	count = S.number({ default = 0 }),
})

Spec.test("Datatype codec: each kind round-trips through its tagged buffer with the documented size", function()
	const vector2 = Datatype.make("Vector2", { X = 1.5, Y = -2.5 })
	const packed2 = Datatype.encode("Vector2", vector2)
	Spec.equal(buffer.len(packed2), 9)
	Spec.equal(Datatype.kind(Datatype.decode(packed2)), "Vector2")
	const back2 = Datatype.decode(packed2)
	Spec.equal({ back2.X, back2.Y }, { 1.5, -2.5 })

	const vector3 = Datatype.make("Vector3", { X = 1, Y = 2, Z = 3 })
	const packed3 = Datatype.encode("Vector3", vector3)
	Spec.equal(buffer.len(packed3), 13)
	Spec.equal({ Datatype.decode(packed3).X, Datatype.decode(packed3).Y, Datatype.decode(packed3).Z }, { 1, 2, 3 })

	const packedColor = Datatype.encode("Color3", Datatype.make("Color3", { R = 0.25, G = 0.5, B = 0.75 }))
	Spec.equal(buffer.len(packedColor), 13)
	const color = Datatype.decode(packedColor)
	near(color.R, 0.25, "R")
	near(color.B, 0.75, "B")

	const packedPanel =
		Datatype.encode("UDim2", Datatype.make("UDim2", { XScale = 0.5, XOffset = 10, YScale = 0.25, YOffset = -5 }))
	Spec.equal(buffer.len(packedPanel), 17)
	const panel = Datatype.decode(packedPanel)
	near(panel.XScale, 0.5, "XScale")
	Spec.equal(panel.XOffset, 10)
	Spec.equal(panel.YOffset, -5)

	const packedRange = Datatype.encode("NumberRange", Datatype.make("NumberRange", { Min = 2, Max = 5 }))
	Spec.equal(buffer.len(packedRange), 9)
	Spec.equal({ Datatype.decode(packedRange).Min, Datatype.decode(packedRange).Max }, { 2, 5 })

	const packedDate =
		Datatype.encode("DateTime", Datatype.make("DateTime", { UnixTimestampMillis = 1_800_000_000_123 }))
	Spec.equal(buffer.len(packedDate), 9)
	Spec.equal(Datatype.decode(packedDate).UnixTimestampMillis, 1_800_000_000_123)

	const exact = Datatype.encode("CFrame", ROTATED, "exact")
	Spec.equal(buffer.len(exact), 49)
	const exactBack = Datatype.decode(exact)
	Spec.equal({ exactBack.X, exactBack.Y, exactBack.Z, exactBack.R01, exactBack.R10 }, { 1, 2, 3, -1, 1 })

	const quaternion = Datatype.encode("CFrame", ROTATED)
	Spec.equal(buffer.len(quaternion), 29)
	const quaternionBack = Datatype.decode(quaternion)
	near(quaternionBack.X, 1, "quaternion X")
	near(quaternionBack.R00, 0, "quaternion R00")
	near(quaternionBack.R01, -1, "quaternion R01")
	near(quaternionBack.R10, 1, "quaternion R10")

	const axis = Datatype.encode("CFrame", IDENTITY, "axis")
	Spec.equal(buffer.len(axis), 13)
	const axisBack = Datatype.decode(axis)
	Spec.equal({ axisBack.X, axisBack.Y, axisBack.Z, axisBack.R00 }, { 4, 5, 6, 1 })

	const packedMaterial = Datatype.encode("EnumItem", MATERIAL)
	const material = Datatype.decode(packedMaterial)
	Spec.equal(
		{ Datatype.kind(material), Datatype.enumName(material), material.Name },
		{ "EnumItem", "Material", "Plastic" }
	)

	Spec.equal(Datatype.decode(buffer.fromstring("x")), nil, "an unknown tag is not a datatype")
	Spec.equal(Datatype.kind({ __kbDatatype = "Nope" }), nil)
end)

Spec.test("Datatype schema nodes: defaults, checks, assignment and option validation", function()
	const defaults = S.default(SCHEMA)
	Spec.equal(Datatype.kind(defaults.pos), "Vector3")
	Spec.equal(Datatype.kind(defaults.approx), "CFrame")
	Spec.equal(Datatype.enumName(defaults.mat), "Material")
	Spec.equal(S.check(SCHEMA, defaults), nil)

	const withValue = S.default(SCHEMA)
	withValue.pos = Datatype.make("Vector3", { X = 1, Y = 1, Z = 1 })
	Spec.equal(S.check(SCHEMA, withValue), nil)
	withValue.pos = "not a vector"
	Spec.equal(S.check(SCHEMA, withValue), "Data.pos: expected Vector3, got string")
	withValue.pos = buffer.create(13)
	Spec.equal(S.check(SCHEMA, withValue), "Data.pos: expected Vector3, got buffer")
	withValue.pos = Datatype.make("Vector3", { X = 1, Y = 1, Z = 1 })
	withValue.mat = Datatype.make("EnumItem", { EnumTypeName = "PartType", Name = "Ball" })
	Spec.equal(S.check(SCHEMA, withValue), "Data.mat: expected an EnumItem of Material, got PartType")
	withValue.mat = MATERIAL
	Spec.equal(S.check(SCHEMA, withValue), nil)

	const posNode = (SCHEMA.fields :: any).pos
	const coerced = S.assign(posNode, Datatype.make("Vector3", { X = 2, Y = 3, Z = 4 }), "Data.pos")
	Spec.equal(Datatype.kind(coerced), "Vector3")
	Spec.equal(coerced.X, 2)
	const refused, message = S.assign(posNode, "bad", "Data.pos")
	Spec.equal(refused, nil)
	Spec.equal(message, "Data.pos: expected Vector3, got string")
	Spec.throws(function()
		S.cframe({ precision = "fast" })
	end, "CFrame precision")
	Spec.throws(function()
		KeepBlox.store("P", {
			template = { coins = 0 },
			datatypes = true :: any,
			services = World.new(1):server({ name = "A" }).services,
		})
	end, "datatypes needs a schema")
end)

Spec.test("Datatypes store: saves buffers, reloads real values, edits and reads versions; no-opt-in refuses", function()
	const world = World.new(9)
	const serverA = world:server({ name = "A", players = 1 })
	const serverB = world:server({ name = "B", players = 1 })
	const a = KeepBlox.store("Profiles", { schema = SCHEMA, datatypes = true, services = serverA.services })
	const b = KeepBlox.store("Profiles", { schema = SCHEMA, datatypes = true, services = serverB.services })
	Spec.throws(function()
		KeepBlox.store("Profiles", { schema = SCHEMA, services = world:server({ name = "C" }).services })
	end, "declares Roblox datatypes")
	Sim.run(world.scheduler, "A", function()
		const loaded = a:load("u_1")
		assert(loaded.ok, "loaded")
		const access = loaded.profile:accessor()
		access:set("pos", Datatype.make("Vector3", { X = 1, Y = 2, Z = 3 }))
		access:set("dir", Datatype.make("Vector2", { X = 0.5, Y = -0.5 }))
		access:set("color", Datatype.make("Color3", { R = 1, G = 0.5, B = 0 }))
		access:set("panel", Datatype.make("UDim2", { XScale = 0.25, XOffset = 10, YScale = 0.75, YOffset = -2 }))
		access:set("range", Datatype.make("NumberRange", { Min = 1, Max = 9 }))
		access:set("at", Datatype.make("DateTime", { UnixTimestampMillis = 1_800_000_000_123 }))
		access:set("exact", ROTATED)
		access:set("approx", ROTATED)
		access:set("axis", IDENTITY)
		access:set("count", 4)
		Spec.equal(loaded.profile:save(), true)
		loaded.profile:release()
	end, 120)
	const record = (world.backend:latest("Profiles/global", "u_1") :: any).value
	Spec.equal(typeof(record.Data.pos), "buffer")
	Spec.equal(buffer.len(record.Data.pos), 13)
	Spec.equal(buffer.len(record.Data.exact), 49)
	Spec.equal(buffer.len(record.Data.approx), 29)
	Spec.equal(record.Data.count, 4)
	Sim.run(world.scheduler, "B", function()
		const loaded = b:load("u_1")
		assert(loaded.ok, `loaded on B ({(loaded :: any).reason})`)
		const data = loaded.profile:accessor():read()
		Spec.equal({ data.pos.X, data.pos.Y, data.pos.Z }, { 1, 2, 3 })
		Spec.equal({ data.dir.X, data.dir.Y }, { 0.5, -0.5 })
		near(data.color.G, 0.5, "color G")
		near(data.panel.XScale, 0.25, "panel XScale")
		Spec.equal({ data.range.Min, data.range.Max }, { 1, 9 })
		Spec.equal(data.at.UnixTimestampMillis, 1_800_000_000_123)
		near(data.approx.R01, -1, "approx R01")
		Spec.equal({ data.axis.X, data.axis.R00 }, { 4, 1 })
		Spec.equal({ Datatype.enumName(data.mat), data.mat.Name }, { "Material", "Plastic" })
		loaded.profile:release()
	end, world.scheduler.now + 120)

	-- Editing datatype fields works and stores packed buffers again; readVersion returns live values.
	Sim.run(world.scheduler, "B", function()
		const edited = b:edit("u_1", function(data: any)
			data.pos = Datatype.make("Vector3", { X = 7, Y = 8, Z = 9 })
			data.count += 1
		end)
		Spec.equal(edited.ok, true)
		Spec.equal((edited :: any).data.pos.X, 7)
		Spec.equal((edited :: any).data.count, 5)
		const versions = b:versions("u_1")
		const version = b:readVersion("u_1", versions[#versions].version)
		Spec.equal(Datatype.kind(version.pos), "Vector3")
		Spec.equal(Datatype.kind(version.approx), "CFrame")
	end, world.scheduler.now + 160)
	const stored = (world.backend:latest("Profiles/global", "u_1") :: any).value.Data
	Spec.equal(typeof(stored.pos), "buffer")
	Spec.equal(stored.count, 5)
	Sim.run(world.scheduler, "A", function()
		const loaded = a:load("u_1")
		assert(loaded.ok, `reloaded on A ({(loaded :: any).reason})`)
		Spec.equal(loaded.profile.Data.pos.X, 7)
		Spec.equal(loaded.profile.Data.count, 5)
		loaded.profile:release()
	end, world.scheduler.now + 160)
end)

Spec.test("Datatypes: a migration adopts old plain tables once and then stores buffers", function()
	const world = World.new(10)
	const server = world:server({ name = "A", players = 1 })
	const legacySchema = S.record({ pos = S.vector3(), coins = S.number({ default = 0 }) })
	const store = KeepBlox.store("Profiles", {
		schema = legacySchema,
		datatypes = true,
		version = 1,
		migrations = {
			[1] = function(data: any)
				if type(data.pos) == "table" then
					data.pos = Datatype.make("Vector3", { X = data.pos.X, Y = data.pos.Y, Z = data.pos.Z })
				end
			end,
		},
		services = server.services,
	})
	Sim.run(world.scheduler, "A", function()
		server.services.dataStores:GetDataStore("Profiles"):SetAsync("u_1", {
			Data = { pos = { X = 1, Y = 2, Z = 3 }, coins = 5 },
			MetaData = { SessionLoadCount = 0 },
			GlobalUpdates = { 0, {} },
		})
		const loaded = store:load("u_1")
		assert(loaded.ok, `loaded ({(loaded :: any).reason})`)
		Spec.equal(Datatype.kind(loaded.profile.Data.pos), "Vector3")
		Spec.equal({ loaded.profile.Data.pos.X, loaded.profile.Data.pos.Z }, { 1, 3 })
		Spec.equal(loaded.profile:save(), true)
		loaded.profile:release()
	end, 120)
	const record = (world.backend:latest("Profiles/global", "u_1") :: any).value
	Spec.equal(typeof(record.Data.pos), "buffer")
	Sim.run(world.scheduler, "A", function()
		const again = store:load("u_1")
		assert(again.ok, "loaded again")
		Spec.equal(again.profile.Data.pos.Y, 2)
		Spec.equal(again.profile.Data.coins, 5)
		again.profile:release()
	end, world.scheduler.now + 120)
end)

return nil
