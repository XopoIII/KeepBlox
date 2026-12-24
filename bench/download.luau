--!strict
--- Downloads the rival libraries the benchmarks run, each at an exact pin, into `bench/rivals/<name>`
--- (not part of the repository). ProfileStore is not here: it is vendored in tests/reference as the
--- fixed baseline.
---
---     luneblox run bench/download
---
--- Every pin is the latest stable release on the day it was set (2026-09-29), checked with
--- `gh release view`; a library with no releases is pinned to the head of its default branch. A patch
--- replaces exactly one occurrence of its text and fails loudly when that text is gone, so a patch that
--- stopped applying never produces numbers for a configuration nobody chose.
const fs = require("@lune/fs")
const net = require("@lune/net")
const process = require("@lune/process")
const roblox = require("@lune/roblox")

type Release = {
	--> "owner/repo" on GitHub.
	repo: string,
	--> The release tag.
	tag: string,
	--> The `.rbxm` asset to unpack into `bench/rivals/<name>/init.luau`.
	asset: string,
}

type Rival = {
	--> "owner/repo" on GitHub.
	repo: string,
	--> A tag or a commit.
	ref: string,
	--> What the report calls this version.
	version: string,
	--> The folders to keep from the archive, each as a module named by the key.
	modules: { [string]: string },
	--> A released model instead of a source archive: only the root ModuleScript's name matters.
	release: Release?,
	patch: ((directory: string) -> ())?,
}

const ROOT = "bench/rivals"

--> Replaces the one occurrence of `find` in a downloaded file (see the header).
const function replace(path: string, find: string, with: string)
	const contents = fs.readFile(path)
	const first, last = string.find(contents, find, 1, true)
	assert(first and last, `{path} no longer contains {find}`)
	assert(string.find(contents, find, last + 1, true) == nil, `{path} contains {find} more than once`)
	fs.writeFile(path, string.sub(contents, 1, first - 1) .. with .. string.sub(contents, last + 1))
end

const RIVALS: { [string]: Rival } = {
	--> Stable and no longer supported; no releases, so the head of master (2024-10-13).
	ProfileService = {
		repo = "MadStudioRoblox/ProfileService",
		ref = "d736800444eda6bf75b18397f77dfb2c8f31f60f",
		version = "master d736800 (2024-10-13)",
		modules = { ProfileService = "ProfileService.lua" },
	},
	--> The last release (2021); the library is not maintained.
	DataStore2 = {
		repo = "Kampfkarren/Roblox",
		ref = "ds2-1.4.0",
		version = "1.4.0",
		modules = { DataStore2 = "DataStore2" },
	},
	Lapis = {
		repo = "nezuo/lapis",
		ref = "v0.3.3",
		version = "0.3.3",
		modules = { Lapis = "src" },
	},
	--> Lapis's dependency, at the version its wally.toml names.
	Promise = {
		repo = "evaera/roblox-lua-promise",
		ref = "v4.0.0",
		version = "4.0.0",
		modules = { Promise = "lib" },
	},
	--> 2.0.0 is a prerelease; 1.2.2 is the latest stable. `target/roblox` is what its package ships.
	DocumentService = {
		repo = "anthony0br/DocumentService",
		ref = "v1.2.2",
		version = "1.2.2",
		modules = { DocumentService = "target/roblox" },
	},
	--> One ModuleScript, no releases and no package manager, so the head of main at the day it was added
	--> (2026-11-30). Apache-2.0, kept as it is: the benchmark measures the version the author published.
	Carry = {
		repo = "YarikSuperpro/Carry",
		ref = "1501a2915ee6cc45cff554a8ee3ad1da210fb70f",
		version = "main 1501a29 (2026-11-30)",
		modules = { Carry = "Carry.luau" },
	},
	--> Last stable release (2025-07-08) and the latest version Wally serves. Its `main` says 0.6.1
	--> but never published a tag or package, so the released tree is what games actually get.
	Lyra = {
		repo = "paradoxum-games/lyra",
		ref = "v0.6.0",
		version = "0.6.0",
		modules = { Lyra = "src" },
	},
	--> Wally serves osyrisrblx/t 3.1.1 from the head of master; its wally.toml says 3.1.1.
	--> Together with the existing Promise pin above, these are the siblings Lyra's requires expect.
	t = {
		repo = "osyrisrblx/t",
		ref = "1dbfccc182d5870cca5266dd6f3d81618f69fc29",
		version = "3.1.1",
		modules = { t = "lib" },
	},
	--> Latest stable release (2026-12-03) and latest on Wally. Its ProfileStore fork is in src/.
	Scribe = {
		repo = "ericplane/Scribe",
		ref = "v2.9.0",
		version = "2.9.0",
		modules = { Scribe = "src" },
	},
	--> Latest release (2026-12-02) ships only a `.rbxm`; the repository's source tree omits the
	--> bundled ProfileStore, Signal and Remote libraries. Unpack the model that games actually install.
	Strata = {
		repo = "soggybird0/Strata",
		ref = "Release-v2",
		version = "2.0.0 (Release-v2)",
		modules = {},
		release = { repo = "soggybird0/Strata", tag = "Release-v2", asset = "Strata.2.0.0.rbxm" },
	},
}

-- Copies a file or a folder, recursively.
const function copy(from: string, to: string)
	if fs.isDir(from) then
		fs.writeDir(to)
		for _, entry in fs.readDir(from) do
			copy(`{from}/{entry}`, `{to}/{entry}`)
		end
	else
		fs.writeFile(to, fs.readFile(from))
	end
end

const function remove(target: string)
	if fs.isDir(target) then
		fs.removeDir(target)
	elseif fs.isFile(target) then
		fs.removeFile(target)
	end
end

--> Writes the children of a Folder or ModuleScript as the tree RobloxEnv.tree reads: ModuleScripts
--> with children become directories with their own init, leaves become `<Name>.luau`.
const function writeTree(parent: any, directory: string)
	for _, child in parent:GetChildren() do
		if child.ClassName == "Folder" then
			fs.writeDir(`{directory}/{child.Name}`)
			writeTree(child, `{directory}/{child.Name}`)
		elseif child.ClassName == "ModuleScript" then
			if #child:GetChildren() > 0 then
				fs.writeDir(`{directory}/{child.Name}`)
				fs.writeFile(`{directory}/{child.Name}/init.luau`, child.Source)
				writeTree(child, `{directory}/{child.Name}`)
			else
				fs.writeFile(`{directory}/{child.Name}.luau`, child.Source)
			end
		end
	end
end

const function downloadRelease(name: string, release: Release, target: string)
	const url = `https://github.com/{release.repo}/releases/download/{release.tag}/{release.asset}`
	const response = net.request({ url = url })
	assert(response.ok, `{name}: HTTP {response.statusCode}`)
	const model = roblox.deserializeModel(response.body)
	local root: any = nil
	const function find(instance: any)
		if instance.ClassName == "ModuleScript" and instance.Name == name then
			root = instance
		end
		for _, child in instance:GetChildren() do
			find(child)
		end
	end
	for _, instance in model do
		find(instance)
	end
	assert(root ~= nil, `{name}: the release asset has no ModuleScript named {name}`)
	remove(target)
	fs.writeDir(target)
	fs.writeFile(`{target}/init.luau`, root.Source)
	writeTree(root, target)
end

const function download(name: string, rival: Rival)
	if rival.release then
		downloadRelease(name, rival.release :: Release, `{ROOT}/{name}`)
		print(`{name} {rival.version}`)
		return
	end
	const archive = `{ROOT}/{name}.tar.gz`
	const response = net.request({ url = `https://codeload.github.com/{rival.repo}/tar.gz/{rival.ref}` })
	assert(response.ok, `{name}: HTTP {response.statusCode}`)
	fs.writeFile(archive, response.body)
	const unpacked = `{ROOT}/.{name}`
	if fs.isDir(unpacked) then
		fs.removeDir(unpacked)
	end
	fs.writeDir(unpacked)
	const result = process.exec("tar", { "xzf", archive, "-C", unpacked, "--strip-components=1" })
	assert(result.ok, `{name}: tar failed: {result.stderr}`)
	for module, source in rival.modules do
		const target = `{ROOT}/{module}`
		remove(target)
		const from = `{unpacked}/{source}`
		if fs.isFile(from) then
			-- A single-file module becomes a folder with its init, so every rival mounts the same way.
			fs.writeDir(target)
			fs.writeFile(`{target}/init.luau`, fs.readFile(from))
		else
			copy(from, target)
		end
		if rival.patch then
			rival.patch(target)
		end
	end
	fs.removeDir(unpacked)
	fs.removeFile(archive)
	print(`{name} {rival.version}`)
end

fs.writeDir(ROOT)
const only = process.args[1]
const lines = {}
for name, rival in RIVALS do
	if only == nil or only == name then
		download(name, rival)
		table.insert(lines, `{name} = "{rival.version}"`)
	end
end
table.sort(lines)
fs.writeFile(`{ROOT}/VERSIONS`, table.concat(lines, "\n") .. "\n")

-- `replace` is for rivals that need a patch; none does yet.
const _ = replace
