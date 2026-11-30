--!strict
--- What a claim does to the server that holds a key: asks it to hand over, keeps a value that is not a
--- profile out of the way, and builds the mode a steal on the beat's word uses.
const Lock = require("./Lock")
const Session = require("./Session")

const Asking = {}

--> Asks the owner to hand the key over, in the message ProfileStore sends: a live KeepBlox owner closes
--> within a second of it. A ProfileService-era session has no GUID to message, so polling does the work.
function Asking.owner(context: Session.Context, owner: Lock.Owner)
	const guid = owner.session[3]
	if type(guid) ~= "string" then
		return
	end
	context.services.clock.spawn(function()
		pcall(function()
			context.services.messaging:PublishAsync(`PS_{guid}`, { LoadCount = owner.loadCount, EndSession = true })
		end)
	end)
end

--> Copies a stored value that is not a profile aside, untouched, and says so: a load of it fails as
--> "foreign" rather than overwriting data this library does not understand.
function Asking.quarantine(context: Session.Context, storeName: string, key: string, value: any)
	context.report(
		key,
		"the stored value is not a profile; it was copied to quarantine and left untouched",
		"quarantine"
	)
	pcall(function()
		const aside = context.services.dataStores:GetDataStore(`{storeName}__quarantine`)
		aside:SetAsync(key, { value = value, at = context.services.clock.time(), jobId = context.identity.jobId })
	end)
end

--> `mode` for a steal on the word of the owner's beat: it lands only while the record vouches for the
--> beat (see Lock).
function Asking.onBeat(mode: Lock.Mode?): Lock.Mode
	const beat: Lock.Mode = if mode then table.clone(mode) else {}
	beat.byBeat = true
	return beat
end

return Asking
