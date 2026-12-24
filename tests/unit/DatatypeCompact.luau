--!strict
--- Compact datatypes (`datatypes = "compact"`): arrays/sets of one datatype are stored as one
--- grouped buffer, while old per-field packed records stay readable and new readers stay compatible.
const Datatype = require("@keepblox/Datatype")
const KeepBlox = require("@keepblox")
const Sim = require("./Sim")
const Spec = require("../Spec")
const Validate = require("@keepblox/Validate")
const World = require("@fakes/World")

const S = KeepBlox.schema
const LIST = S.array(S.vector3(), { max = 10 })
const FRAMES = S.array(S.cframe(), { max = 10 })
const FLAGS = S.set(S.color3())
const MATERIALS = S.array(S.enumItem("Material"), { max = 10 })
const SCHEMA = S.record({ list = LIST, frames = FRAMES, flags = FLAGS, materials = MATERIALS, pos = S.vector3() })

const function vector(i: number): any
	return Datatype.make("Vector3", { X = i, Y = i * 2, Z = i * 3 })
end

const function sample(): any
	const materials = {}
	for _, name in { "Plastic", "Neon", "ForceField", "Wood", "Metal" } do
		table.insert(materials, Datatype.make("EnumItem", { EnumTypeName = "Material", Name = name }))
	end
	return {
		list = { vector(1), vector(2), vector(3), vector(4), vector(5) },
		frames = {
			Datatype.make(
				"CFrame",
				{ X = 1, Y = 0, Z = 0, R00 = 1, R01 = 0, R02 = 0, R10 = 0, R11 = 1, R12 = 0, R20 = 0, R21 = 0, R22 = 1 }
			),
			Datatype.make(
				"CFrame",
				{ X = 2, Y = 0, Z = 0, R00 = 1, R01 = 0, R02 = 0, R10 = 0, R11 = 1, R12 = 0, R20 = 0, R21 = 0, R22 = 1 }
			),
			Datatype.make(
				"CFrame",
				{ X = 3, Y = 0, Z = 0, R00 = 1, R01 = 0, R02 = 0, R10 = 0, R11 = 1, R12 = 0, R20 = 0, R21 = 0, R22 = 1 }
			),
			Datatype.make(
				"CFrame",
				{ X = 4, Y = 0, Z = 0, R00 = 1, R01 = 0, R02 = 0, R10 = 0, R11 = 1, R12 = 0, R20 = 0, R21 = 0, R22 = 1 }
			),
		},
		flags = {
			Datatype.make("Color3", { R = 1, G = 0, B = 0 }),
			Datatype.make("Color3", { R = 0, G = 1, B = 0 }),
			Datatype.make("Color3", { R = 0, G = 0, B = 1 }),
			Datatype.make("Color3", { R = 1, G = 1, B = 0 }),
		},
		materials = materials,
		pos = vector(9),
	}
end

const function bufferLength(value: any): number
	const checked = Validate.check(value, "Data", math.huge)
	assert(checked, "sample is storable")
	return checked.size
end

Spec.test("Datatypes compact: arrays, sets and EnumItem groups round-trip and shrink stored bytes", function()
	const data = sample()
	const old = Datatype.pack(SCHEMA, data)
	const compact = Datatype.pack(SCHEMA, data, true)
	Spec.equal(typeof(compact.list), "buffer")
	Spec.equal(buffer.len(compact.list), 8 + 5 * 12, "header + raw Vector3 payloads without tags")
	Spec.equal(typeof(compact.frames), "buffer")
	Spec.equal(buffer.len(compact.frames), 8 + 4 * 28, "quaternion CFrame payloads")
	Spec.equal(typeof(compact.flags), "buffer")
	Spec.equal(typeof(compact.materials), "buffer")
	Spec.equal(typeof(compact.pos), "buffer", "single fields keep their tagged buffer")
	Spec.equal(buffer.len(compact.pos), 13)
	Spec.truthy(bufferLength(compact.list) < bufferLength(old.list), "the group pays the wrapper once")

	const unpacked = Datatype.unpack(SCHEMA, compact)
	Spec.equal(Datatype.kind(unpacked.list[5]), "Vector3")
	Spec.equal({ unpacked.list[5].X, unpacked.list[5].Z }, { 5, 15 })
	Spec.equal(Datatype.kind(unpacked.frames[4]), "CFrame")
	Spec.equal(unpacked.frames[4].X, 4)
	Spec.equal(unpacked.flags[4].G, 1)
	Spec.equal(Datatype.enumName(unpacked.materials[5]), "Material")
	Spec.equal(unpacked.materials[5].Name, "Metal")
	Spec.equal(unpacked.pos.X, 9)
	-- Old per-field packed arrays still unpack through the same reader.
	const oldBack = Datatype.unpack(SCHEMA, old)
	Spec.equal(oldBack.list[3].Y, 6)
	Spec.equal(oldBack.materials[1].Name, "Plastic")
end)

Spec.test("Datatypes compact: a malformed group is left alone and small arrays stay per field", function()
	const data = sample()
	const compact = Datatype.pack(SCHEMA, data, true)
	const truncated = buffer.create(buffer.len(compact.list) - 1)
	buffer.copy(truncated, 0, compact.list, 0, buffer.len(truncated))
	Spec.equal(Datatype.unpack(LIST, truncated), truncated, "a bad group is not guessed at")
	Spec.truthy(
		S.check(
			SCHEMA,
			{ list = truncated, frames = data.frames, flags = data.flags, materials = data.materials, pos = data.pos }
		) ~= nil
	)
	const wrongMagic = buffer.create(buffer.len(compact.list))
	buffer.copy(wrongMagic, 0, compact.list)
	buffer.writeu8(wrongMagic, 0, 0)
	Spec.equal(Datatype.unpack(LIST, wrongMagic), wrongMagic, "a wrong magic is left for the schema check")
	const trailing = buffer.create(buffer.len(compact.list) + 1)
	buffer.copy(trailing, 0, compact.list)
	Spec.equal(Datatype.unpack(LIST, trailing), trailing, "trailing bytes are refused, not dropped")
	const framesOnly =
		Datatype.pack(SCHEMA, { list = {}, frames = data.frames, flags = {}, materials = {}, pos = data.pos }, true)
	Spec.equal(
		Datatype.unpack(LIST, framesOnly.frames),
		framesOnly.frames,
		"a group of another datatype does not decode"
	)
	const small = { list = { vector(1), vector(2), vector(3) } }
	const packedSmall =
		Datatype.pack(SCHEMA, { list = small.list, frames = {}, flags = {}, materials = {}, pos = vector(1) }, true)
	Spec.equal(type(packedSmall.list), "table", "below the group threshold elements stay per field")
	Spec.equal(Datatype.kind(Datatype.unpack(SCHEMA, packedSmall).list[2]), "Vector3")
	const badOption = "compactx" :: any
	Spec.throws(function()
		KeepBlox.store("P", {
			schema = SCHEMA,
			datatypes = badOption,
			services = World.new(1):server({ name = "A" }).services,
		})
	end, 'datatypes is true, false or "compact"')
end)

Spec.test("Datatypes compact: stores round-trip, edit, versions, offline load and read old packed records", function()
	const world = World.new(11)
	const serverA = world:server({ name = "A", players = 1 })
	const serverB = world:server({ name = "B", players = 1 })
	const oldStore = KeepBlox.store("Profiles", { schema = SCHEMA, datatypes = true, services = serverA.services })
	const compactStore =
		KeepBlox.store("Profiles", { schema = SCHEMA, datatypes = "compact", services = serverB.services })
	Sim.run(world.scheduler, "A", function()
		const loaded = oldStore:load("u_1")
		assert(loaded.ok, "loaded")
		loaded.profile.Data = sample()
		Spec.equal(loaded.profile:save(), true)
		loaded.profile:release()
	end, 120)
	const oldRecord = (world.backend:latest("Profiles/global", "u_1") :: any).value
	Spec.equal(typeof(oldRecord.Data.list), "table", "the old format packs each element")
	Sim.run(world.scheduler, "B", function()
		const loaded = compactStore:load("u_1")
		assert(loaded.ok, `new reader loads old packed data ({(loaded :: any).reason})`)
		Spec.equal(Datatype.kind(loaded.profile.Data.list[5]), "Vector3")
		loaded.profile:accessor():set("list", { vector(1), vector(2), vector(3), vector(4), vector(5), vector(6) })
		Spec.equal(loaded.profile:save(), true)
		loaded.profile:release()
	end, 200)
	const compactRecord = (world.backend:latest("Profiles/global", "u_1") :: any).value
	Spec.equal(typeof(compactRecord.Data.list), "buffer")
	Spec.equal(buffer.len(compactRecord.Data.list), 8 + 6 * 12)
	Sim.run(world.scheduler, "B", function()
		const edited = compactStore:edit("u_1", function(data: any)
			data.list = { vector(10), vector(20), vector(30), vector(40) }
			data.pos = vector(7)
		end)
		Spec.equal(edited.ok, true)
		const versions = compactStore:versions("u_1")
		local found = false
		for _, entry in versions do
			const data = compactStore:readVersion("u_1", entry.version)
			if type(data) == "table" and type(data.list) == "table" and data.list[4] ~= nil then
				found = found or data.list[4].X == 40
			end
		end
		Spec.equal(found, true, "a version holds the compact edit")
		const offline = compactStore:loadOffline("u_1")
		Spec.equal(offline.ok, true)
		Spec.equal(Datatype.kind((offline :: any).data.list[4]), "Vector3")
		Spec.equal((offline :: any).data.list[4].Z, 120)
	end, world.scheduler.now + 200)
end)

return nil
