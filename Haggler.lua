--[[
	Haggler.lua: the bootstrap, loaded last. It opens the saved data (and the scan history,
	HagglerArchiveDB, and the merchant record in it) once the game has loaded it, starts the
	host and registers /hag (plain /hag opens the Haggler window). It also defines
	Haggler_OpenWindow, the Concord button's launcher. Init.lua made the shared services, and
	the features registered their modules with ns.host before this runs.
]]
local addonName, ns = ...

-- Said at load, and by the launcher, when the saved data is from a newer Haggler.
local NEWER_SAVED_DATA_LINE = 'Saved data is from a newer Haggler. Update the add-on. Nothing was changed.'

-- Helpers live at the bottom of the file; declared here so they stay local.
local onAddonLoaded, printLines

ns.wow:OnEvent('ADDON_LOADED', function(_, loadedName)
	if loadedName ~= addonName then
		return
	end
	ns.wow:OffEvent('ADDON_LOADED')
	onAddonLoaded()
end)

-- The Concord button's launcher (## X-Concord-Launcher in Haggler.toc). Core calls it from a
-- click or press; it opens the window on the last tab and never toggles it closed. It takes no
-- keyboard focus, so the chat box keeps it. With the window turned off it says so in chat,
-- as the Open Haggler button does. When the host never started (newer saved data) it repeats
-- that line instead. Haggler needs no Core for it: without Core nothing calls it.
function Haggler_OpenWindow()
	if not ns.host.IsStarted() then
		ns.wow:Print(NEWER_SAVED_DATA_LINE)
		return
	end
	if ns.Options then
		ns.Options.openWindow()
	end
end

-- Helpers ---------------------------------------------------------------------------------

function onAddonLoaded()
	HagglerDB = HagglerDB or {}
	HagglerCharDB = HagglerCharDB or {}
	local store = ns.Store.open(HagglerDB, HagglerCharDB, { now = ns.wow:Now() })
	if not store then
		ns.wow:Print(NEWER_SAVED_DATA_LINE)
		return
	end
	ns.store = store
	-- Anything but a table (a hand edit, a broken file) holds no history worth keeping.
	if type(HagglerArchiveDB) ~= 'table' then
		HagglerArchiveDB = {}
	end
	-- A refused archive is left untouched and nothing is archived (ns.archiveDb stays nil).
	local archiveDb = ns.ScanArchive.open(HagglerArchiveDB)
	if archiveDb then
		ns.archiveDb = archiveDb
	else
		-- Non-tables were replaced above, so the one refusal left is a newer schema.
		ns.wow:Print("Haggler's scan history is from a newer Haggler. Update the add-on. It is kept as it is.")
	end
	-- The merchant record has its own schema and cap, apart from the scan history's. A newer
	-- record, or a newer whole file, is left untouched (ns.vendorDb stays nil).
	local vendorDb, vendorReason = ns.VendorStore.open(HagglerArchiveDB)
	ns.vendorDb = vendorDb
	-- A newer whole file was reported above; only a newer merchant record alone needs a line.
	if vendorReason == 'newer schema' then
		ns.wow:Print("Haggler's merchant record is from a newer Haggler. Update the add-on. It is kept as it is.")
	end
	ns.host.Start(store:Settings())
	ns.wow:RegisterSlash(function(text)
		-- A plain /hag opens and closes the window; with the window off it lists the commands.
		local isPlain = (text or ''):match('^%s*$') ~= nil
		if isPlain and ns.window and ns.host.IsEnabled('window') then
			ns.window:Toggle()
			return
		end
		printLines(ns.host.RunCommand(text))
	end)
end

function printLines(lines)
	for _, line in ipairs(lines) do
		ns.wow:Print(line)
	end
end
