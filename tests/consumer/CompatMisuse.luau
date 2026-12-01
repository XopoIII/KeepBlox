--!strict
--- Misuse of the ProfileStore compatibility module that must NOT type-check, under either solver:
--- proof that the checks of `Compat.luau` read the shim's real types rather than passing on `any`.
--- `scripts/type-check.sh` expects exactly one error on each line marked `-- error`, and no other.
--- A line marked `-- error (new solver)` is one only the new solver refuses.
const ProfileStore = require("@keepblox/Compat/ProfileStore")

const store = ProfileStore.New("Players", { coins = 0 })
const profile = store:StartSessionAsync("u_1")
if profile then
	const count: string = profile.Data.coins -- error
	profile:Release() -- error
	print(count)
end
const name: number = store.Name -- error
print(name)
print(ProfileStore.Nope) -- error
