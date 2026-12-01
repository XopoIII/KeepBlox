--!strict
--- A game's use of the ProfileStore compatibility module, type-checked under both solvers and never
--- run. The shim's methods, signals and data shape complete as the native API's do; `Data` comes from
--- the template given to `New`.
const ProfileStore = require("@keepblox/Compat/ProfileStore")

const TEMPLATE = { coins = 0, settings = { music = true } }
const PlayerStore = ProfileStore.New("Players", TEMPLATE)

const profile = PlayerStore:StartSessionAsync("u_1", {
	Cancel = function(): boolean
		return false
	end,
})
if profile then
	const coins: number = profile.Data.coins
	const music: boolean = profile.Data.settings.music
	profile.Data.coins += 1
	profile:AddUserId(1)
	profile:RemoveUserId(1)
	const active: boolean = profile:IsActive()
	profile:Reconcile()
	profile:Save()
	profile.OnSave:Connect(function()
		print(coins, music, active)
	end)
	profile.OnLastSave:Connect(function(reason: string?)
		print(reason)
	end)
	profile.OnSessionEnd:Connect(function()
		print("ended")
	end)
	profile.OnAfterSave:Connect(function(data: any)
		print(data)
	end)
	profile:MessageHandler(function(message: any, processed: () -> ())
		print(message)
		processed()
	end)
	profile:EndSession()
end

const view = PlayerStore:GetAsync("u_1")
if view then
	view:SetAsync()
end

print(PlayerStore.Name, PlayerStore.Mock.Name)
print(PlayerStore.Mock:RemoveAsync("u_1"))
print(PlayerStore:MessageAsync("u_1", { grant = 1 }))
print(PlayerStore:VersionQuery("u_1"):NextAsync())
ProfileStore.OnError:Connect(function(message: string, storeName: string, key: string)
	print(message, storeName, key)
end)
ProfileStore.SetConstant("SESSION_STEAL", 40)
print(ProfileStore.IsClosing, ProfileStore.IsCriticalState, ProfileStore.DataStoreState)
print(ProfileStore.withServices)
