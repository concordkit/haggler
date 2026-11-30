--[[
	WowWindows: the game reads the bag badges and the item tooltip need, added to the wow object
	(Engine/Wow.lua). Like the rest of Wow, every wrapper checks the API exists, calls it under
	pcall and answers false / nil when the client cannot say.

	  IsTradeWindowOpen()                 true while a vendor, bank or auction house window is open
	  OnTradeWindowChange(owner, fn|nil)  fn(isOpen) when that changes; nil removes the owner's fn,
	                                      and with no owner left the events are dropped
	  TooltipBagSlot(tooltip)             { bag, slot } of the bag slot a tooltip is anchored to,
	                                      when that slot holds an item; nil elsewhere
	  HideSellPriceLine(owner, fn|nil)    the client's "Sell Price:" tooltip line is left out while
	                                      some owner's fn(tooltip) answers true; false when the
	                                      client has no line pre-call
	  CanAuctionSlot(bag, slot, itemId, isBound)  whether the AH takes the item in a bag slot

	While some owner listens, the window state comes from the open and close events (and the
	interaction manager's, which newer clients send instead), seeded from the frames shown when
	tracking starts. With nobody listening it is read from the frames.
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
local INTERACTION_EVENTS = {
	PLAYER_INTERACTION_MANAGER_FRAME_SHOW = true,
	PLAYER_INTERACTION_MANAGER_FRAME_HIDE = false,
}
-- Enum.PlayerInteractionType names -> window; the numbers stand in on a client without the enum.
local INTERACTION_WINDOWS = { Merchant = 'merchant', Banker = 'bank', Auctioneer = 'auctionHouse' }
local INTERACTION_FALLBACK = { [5] = 'merchant', [8] = 'bank', [21] = 'auctionHouse' }
-- The frames that say a window is open when tracking starts.
local WINDOW_FRAMES = { merchant = 'MerchantFrame', bank = 'BankFrame', auctionHouse = 'AuctionHouseFrame' }
-- What the AH answer is worth while it is closed: IsSellItemValid is checked only with it open
-- (probe 61), so a refusal then falls back to the binding.
local AUCTION_REFUSED = 'cannot be auctioned'

-- Helpers live at the bottom of the file; declared here so they stay local.
local startWindowTracking, stopWindowTracking, shownWindows, setWindowOpen, interactionWindow, isAnyWindowOpen
local isFrameShown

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

--- The bag slot a tooltip is anchored to, when that slot holds an item. Reads only
--- (GetBagID / GetID / the parent's GetID), never calls the owner's scripts.
--- @return table|nil { bag, slot }
function Methods:TooltipBagSlot(tooltip)
	if type(tooltip) ~= 'table' or not tooltip.GetOwner then
		return nil
	end
	local isOk, owner = pcall(tooltip.GetOwner, tooltip)
	if not isOk or type(owner) ~= 'table' then
		return nil
	end
	local slot = owner.GetID and owner:GetID()
	local bag = owner.GetBagID and owner:GetBagID()
	if bag == nil and owner.GetParent then
		local parent = owner:GetParent()
		bag = type(parent) == 'table' and parent.GetID and parent:GetID() or nil
	end
	if type(bag) ~= 'number' or type(slot) ~= 'number' then
		return nil
	end
	local item = self:ContainerItem(bag, slot)
	return item and item.itemId and { bag = bag, slot = slot } or nil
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

--- Whether the AH takes the item in a bag slot. The client's own check (IsSellItemValid) when it
--- answers yes, or no while the AH is open; otherwise an item the client calls bound is refused.
--- @return boolean
function Methods:CanAuctionSlot(bag, slot, itemId, isBound)
	local sellable, reason = self:SellableItem(bag, slot, itemId)
	if sellable then
		return true
	end
	local openWindows = self.openWindows or shownWindows(self.env)
	if reason == AUCTION_REFUSED and openWindows.auctionHouse then
		return false
	end
	return isBound ~= true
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
end

function stopWindowTracking(wow)
	for event in pairs(WINDOW_EVENTS) do
		wow:OffEvent(event, WINDOWS_OWNER)
	end
	for event in pairs(INTERACTION_EVENTS) do
		wow:OffEvent(event, WINDOWS_OWNER)
	end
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

function isFrameShown(frame)
	if type(frame) ~= 'table' or not frame.IsShown then
		return false
	end
	local isOk, isShown = pcall(frame.IsShown, frame)
	return isOk and isShown == true
end
