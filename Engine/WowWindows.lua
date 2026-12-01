--[[
	WowWindows: the game reads the bag badges and the item tooltip need, added to the wow object
	(Engine/Wow.lua). Like the rest of Wow, every wrapper checks the API exists, calls it under
	pcall and answers false / nil when the client cannot say.

	  IsTradeWindowOpen()                 true while a vendor, bank or auction house window is open
	  OnTradeWindowChange(owner, fn|nil)  fn(isOpen) when that changes; nil removes the owner's fn,
	                                      and with no owner left the events are dropped
	  TooltipBagSlot(tooltip)             { bag, slot, itemId, count } when the tooltip shows a bag
	                                      slot's item; nil elsewhere (paper doll, merchant, links)
	  HideSellPriceLine(owner, fn|nil)    the client's "Sell Price:" tooltip line is left out while
	                                      some owner's fn(tooltip) answers true; false when the
	                                      client has no line pre-call
	  CanAuctionSlot(bag, slot, itemId, isBound)  whether the AH takes the item in a bag slot
	  CanDisenchant()                     true when the character knows a disenchant spell
	  DisenchantItemFacts(itemId, link?)  { classId, quality?, itemLevel? } for Engine/Disenchant;
	                                      nil when the client has no class for the item

	While some owner listens, the window state comes from the open and close events (and the
	interaction manager's, which newer clients send instead), seeded from the frames shown when
	tracking starts and again after every loading screen, where a close event can be lost. With
	nobody listening it is read from the frames.

	A tooltip shows a bag slot's item only on proof: the client's tooltip data getter
	(tooltip.processingInfo, which a built tooltip keeps) is GetBagItem, its arguments naming
	the slot; or, on a client without tooltip data, the owner's bag and slot ids hold the very
	item the tooltip's link shows (a secret link proves nothing). A paper doll slot or a merchant button
	has no bag id and a parent with the default id 0, so the owner's ids alone prove nothing.
]]
local _, ns = ...

local Methods = ns.Wow.Methods

local WINDOWS_OWNER = 'wowTradeWindows'
-- Event -> window and whether it opened.
local WINDOW_EVENTS = {
	MERCHANT_SHOW = { 'merchant', true },
	MERCHANT_CLOSED = { 'merchant', false },
	BANKFRAME_OPENED = { 'bank', true },
	BANKFRAME_CLOSED = { 'bank', false },
	AUCTION_HOUSE_SHOW = { 'auctionHouse', true },
	AUCTION_HOUSE_CLOSED = { 'auctionHouse', false },
}
local RESEED_EVENT = 'PLAYER_ENTERING_WORLD'
local BAG_ITEM_GETTER = 'GetBagItem'
local INTERACTION_EVENTS = {
	PLAYER_INTERACTION_MANAGER_FRAME_SHOW = true,
	PLAYER_INTERACTION_MANAGER_FRAME_HIDE = false,
}
-- Enum.PlayerInteractionType names -> window; the numbers stand in on a client without the enum.
local INTERACTION_WINDOWS = { Merchant = 'merchant', Banker = 'bank', Auctioneer = 'auctionHouse' }
local INTERACTION_FALLBACK = { [5] = 'merchant', [8] = 'bank', [21] = 'auctionHouse' }
-- The frames that say a window is open when tracking starts.
local WINDOW_FRAMES = { merchant = 'MerchantFrame', bank = 'BankFrame', auctionHouse = 'AuctionHouseFrame' }

-- Helpers live at the bottom of the file; declared here so they stay local.
local startWindowTracking, stopWindowTracking, shownWindows, setWindowOpen, interactionWindow, isAnyWindowOpen
local isFrameShown, notifyWindowChange, reseedWindows, bagSlotFromGetter, bagSlotFromOwner, ownerBagAndSlot
local tooltipItemId, bagSlotHolding, auctionHouseAnswer, instantClassOf, itemQualityOf, itemLevelOf

--- True while a vendor, bank or auction house window is open.
function Methods:IsTradeWindowOpen()
	return isAnyWindowOpen(self.openWindows or shownWindows(self.env))
end

--- Calls fn(isOpen) whenever IsTradeWindowOpen changes; nil removes the owner's fn.
function Methods:OnTradeWindowChange(owner, fn)
	if owner == nil then
		error('Wow:OnTradeWindowChange: owner is required', 2)
	end
	if fn ~= nil then
		startWindowTracking(self)
	end
	if not self.openWindows then
		return
	end
	self.windowListeners[owner] = fn
	if next(self.windowListeners) == nil then
		stopWindowTracking(self)
	end
end

--- The bag slot whose item a tooltip shows, on proof (see the header). Reads only (the
--- tooltip's data, GetBagID / GetID / the parent's GetID), never calls the owner's scripts.
--- @return table|nil { bag, slot, itemId, count }
function Methods:TooltipBagSlot(tooltip)
	if type(tooltip) ~= 'table' then
		return nil
	end
	local info = tooltip.processingInfo
	if type(info) == 'table' and info.getterName ~= nil then
		return bagSlotFromGetter(self, info)
	end
	return bagSlotFromOwner(self, tooltip)
end

--- Leaves the client's "Sell Price:" line out of a tooltip while some owner's fn(tooltip)
--- answers true. The pre-call is installed once; a removed fn is simply not asked.
--- @return boolean installed false when the client has no line pre-call
function Methods:HideSellPriceLine(owner, fn)
	self.sellLineFilters = self.sellLineFilters or {}
	self.sellLineFilters[owner] = fn
	if self.sellLineHook == nil then
		local env = self.env
		local processor = env.TooltipDataProcessor
		local lineTypes = env.Enum and env.Enum.TooltipDataLineType
		local sellPrice = lineTypes and lineTypes.SellPrice
		if not (processor and processor.AddLinePreCall and sellPrice) then
			self.sellLineHook = false
		else
			-- Runs inside the client's tooltip code: nothing may escape it.
			local isOk = pcall(processor.AddLinePreCall, sellPrice, function(tooltip)
				for _, filter in pairs(self.sellLineFilters) do
					local isCalled, shouldHide = pcall(filter, tooltip)
					if isCalled and shouldHide == true then
						return true
					end
				end
				return nil
			end)
			self.sellLineHook = isOk
		end
	end
	return self.sellLineHook
end

--- Whether the AH takes the item in a bag slot. While the AH is open, the client's own check
--- (IsSellItemValid, probe 61); while it is closed, or when the check fails or cannot run, the
--- binding: an item the client calls bound is refused.
--- @return boolean
function Methods:CanAuctionSlot(bag, slot, itemId, isBound)
	local isTakenByBinding = isBound ~= true
	local openWindows = self.openWindows or shownWindows(self.env)
	if not openWindows.auctionHouse then
		return isTakenByBinding
	end
	local answer = auctionHouseAnswer(self, bag, slot, itemId)
	if answer == nil then
		return isTakenByBinding
	end
	return answer
end

--- True when the character knows a disenchant spell (C_SpellBook.ContainsAnyDisenchantSpell);
--- false when the client cannot say.
--- @return boolean
function Methods:CanDisenchant()
	local spellBook = self.env.C_SpellBook
	local contains = spellBook and spellBook.ContainsAnyDisenchantSpell
	if not contains then
		return false
	end
	local ok, isKnown = pcall(contains)
	return ok and isKnown == true
end

--- What Engine/Disenchant needs of an item: its class (instant info, no cache needed), its
--- quality (the item info, or the bag slot's when the caller knows it) and its effective item
--- level (from the link when given, so an item with a scaled level reads its own).
--- @param itemId number
--- @param link string|nil the item's link
--- @param quality number|nil the bag slot's quality
--- @return table|nil { classId, quality?, itemLevel? }
function Methods:DisenchantItemFacts(itemId, link, quality)
	if type(itemId) ~= 'number' then
		return nil
	end
	local env = self.env
	local classId = instantClassOf(env, itemId)
	if classId == nil then
		return nil
	end
	return {
		classId = classId,
		quality = type(quality) == 'number' and quality or itemQualityOf(env, itemId),
		itemLevel = itemLevelOf(env, type(link) == 'string' and link or itemId),
	}
end

-- Helpers ---------------------------------------------------------------------------------

function startWindowTracking(wow)
	if wow.openWindows then
		return
	end
	wow.openWindows = shownWindows(wow.env)
	wow.windowListeners = {}
	for event, change in pairs(WINDOW_EVENTS) do
		wow:OnEvent(event, function()
			setWindowOpen(wow, change[1], change[2])
		end, WINDOWS_OWNER)
	end
	for event, isOpen in pairs(INTERACTION_EVENTS) do
		wow:OnEvent(event, function(_, interactionType)
			local window = interactionWindow(wow.env, interactionType)
			if window then
				setWindowOpen(wow, window, isOpen)
			end
		end, WINDOWS_OWNER)
	end
	wow:OnEvent(RESEED_EVENT, function()
		reseedWindows(wow)
	end, WINDOWS_OWNER)
end

function stopWindowTracking(wow)
	for event in pairs(WINDOW_EVENTS) do
		wow:OffEvent(event, WINDOWS_OWNER)
	end
	for event in pairs(INTERACTION_EVENTS) do
		wow:OffEvent(event, WINDOWS_OWNER)
	end
	wow:OffEvent(RESEED_EVENT, WINDOWS_OWNER)
	wow.openWindows = nil
	wow.windowListeners = nil
end

function shownWindows(env)
	local windows = {}
	for window, frameName in pairs(WINDOW_FRAMES) do
		windows[window] = isFrameShown(env[frameName])
	end
	return windows
end

function setWindowOpen(wow, window, isOpen)
	local wasOpen = isAnyWindowOpen(wow.openWindows)
	wow.openWindows[window] = isOpen
	notifyWindowChange(wow, wasOpen)
end

-- After a loading screen the frames say again which windows are open.
function reseedWindows(wow)
	if not wow.openWindows then
		return
	end
	local wasOpen = isAnyWindowOpen(wow.openWindows)
	wow.openWindows = shownWindows(wow.env)
	notifyWindowChange(wow, wasOpen)
end

function notifyWindowChange(wow, wasOpen)
	local isNowOpen = isAnyWindowOpen(wow.openWindows)
	if wasOpen == isNowOpen then
		return
	end
	for owner, listener in pairs(wow.windowListeners) do
		local isOk, err = pcall(listener, isNowOpen)
		if not isOk and wow.onError then
			wow.onError('window change ' .. tostring(owner), err)
		end
	end
end

function interactionWindow(env, interactionType)
	local types = env.Enum and env.Enum.PlayerInteractionType
	if type(types) ~= 'table' or types.Merchant == nil then
		return INTERACTION_FALLBACK[interactionType]
	end
	for name, window in pairs(INTERACTION_WINDOWS) do
		if types[name] == interactionType then
			return window
		end
	end
	return nil
end

function isAnyWindowOpen(openWindows)
	for _, isOpen in pairs(openWindows) do
		if isOpen then
			return true
		end
	end
	return false
end

function bagSlotFromGetter(wow, info)
	if info.getterName ~= BAG_ITEM_GETTER or type(info.getterArgs) ~= 'table' then
		return nil
	end
	return bagSlotHolding(wow, info.getterArgs[1], info.getterArgs[2], nil)
end

function bagSlotFromOwner(wow, tooltip)
	local itemId = tooltipItemId(wow.env, tooltip)
	if not itemId or not tooltip.GetOwner then
		return nil
	end
	local isOk, owner = pcall(tooltip.GetOwner, tooltip)
	if not isOk or type(owner) ~= 'table' then
		return nil
	end
	local bag, slot = ownerBagAndSlot(owner)
	return bagSlotHolding(wow, bag, slot, itemId)
end

function ownerBagAndSlot(owner)
	local slot = owner.GetID and owner:GetID()
	local bag = owner.GetBagID and owner:GetBagID()
	if bag == nil and owner.GetParent then
		local parent = owner:GetParent()
		bag = type(parent) == 'table' and parent.GetID and parent:GetID() or nil
	end
	return bag, slot
end

-- The tooltip's item id from its link; nil when it shows none or the link is a secret value.
function tooltipItemId(env, tooltip)
	if not tooltip.GetItem then
		return nil
	end
	local isOk, _, link = pcall(tooltip.GetItem, tooltip)
	if not isOk or link == nil then
		return nil
	end
	local isSecretValue = env.issecretvalue
	if isSecretValue ~= nil and isSecretValue(link) == true then
		return nil
	end
	if type(link) ~= 'string' then
		return nil
	end
	return tonumber(link:match('item:(%d+)'))
end

-- The slot as { bag, slot, itemId, count } when it holds an item (itemId, when given, that one).
function bagSlotHolding(wow, bag, slot, itemId)
	if type(bag) ~= 'number' or type(slot) ~= 'number' then
		return nil
	end
	local item = wow:ContainerItem(bag, slot)
	if not item or not item.itemId or (itemId ~= nil and item.itemId ~= itemId) then
		return nil
	end
	return { bag = bag, slot = slot, itemId = item.itemId, count = item.count }
end

-- IsSellItemValid for the slot: true or false, or nil when the client cannot answer (no AH
-- API, the item moved, or the call failed).
function auctionHouseAnswer(wow, bag, slot, itemId)
	local api, itemLocation = wow:AuctionHouseApi(), wow.env.ItemLocation
	if not api or type(api.IsSellItemValid) ~= 'function' then
		return nil
	end
	if type(itemLocation) ~= 'table' or not itemLocation.CreateFromBagAndSlot then
		return nil
	end
	if not bagSlotHolding(wow, bag, slot, itemId) then
		return nil
	end
	local isLocated, location = pcall(itemLocation.CreateFromBagAndSlot, itemLocation, bag, slot)
	if not isLocated or type(location) ~= 'table' then
		return nil
	end
	local isAnswered, isValid = pcall(api.IsSellItemValid, location, false)
	if not isAnswered then
		return nil
	end
	return isValid == true
end

function isFrameShown(frame)
	if type(frame) ~= 'table' or not frame.IsShown then
		return false
	end
	local isOk, isShown = pcall(frame.IsShown, frame)
	return isOk and isShown == true
end

-- An item's class from the instant item info (the 6th return), nil when the client has none.
function instantClassOf(env, itemId)
	local getInstant = (env.C_Item and env.C_Item.GetItemInfoInstant) or env.GetItemInfoInstant
	if not getInstant then
		return nil
	end
	local ok, _, _, _, _, _, classId = pcall(getInstant, itemId)
	return ok and type(classId) == 'number' and classId or nil
end

-- An item's quality from the item info (the 3rd return), nil while the client has not cached it.
function itemQualityOf(env, itemId)
	local getItemInfo = (env.C_Item and env.C_Item.GetItemInfo) or env.GetItemInfo
	if not getItemInfo then
		return nil
	end
	local ok, _, _, quality = pcall(getItemInfo, itemId)
	return ok and type(quality) == 'number' and quality or nil
end

-- An item's effective level (C_Item.GetDetailedItemLevelInfo's first return) for an id or link.
function itemLevelOf(env, item)
	local getLevel = (env.C_Item and env.C_Item.GetDetailedItemLevelInfo) or env.GetDetailedItemLevelInfo
	if not getLevel then
		return nil
	end
	local ok, itemLevel = pcall(getLevel, item)
	return ok and type(itemLevel) == 'number' and itemLevel or nil
end
