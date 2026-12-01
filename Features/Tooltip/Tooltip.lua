--[[
	Tooltip: Haggler's lines on item tooltips (TooltipLines builds them). Compact by default: a
	Buy section (what a vendor charges, from VendorPrices, and the lowest listing, a unit each)
	and, over a bag slot, a Sell section for the stack with Haggler's decision for it
	(Advice.forItem) as its Signal; a muted line closes with how old the prices are. An item that
	can be disenchanted (Engine/Disenchant) gets its expected disenchant value in the Sell section,
	from its results' default-rule prices, and Advice weighs it when the character knows the spell. Where the
	Sell section's Vendor row shows, the client's own "Sell Price:" line is hidden. The detail
	block shows always, on a modifier, or never. A gamepad modifier works through the client's
	GamePadEmulateShift / Ctrl / Alt mapping. Holding or letting go of a modifier redraws the
	tooltip at once; the detail block also opens the Vendor row's details.
	ns.TooltipFeature.vendorError keeps the first vendor price lookup failure (ns.Tooltip is the
	host's tooltip class, never this). Switching the module off removes its lines, its event and
	the sell line hiding.
]]
local _, ns = ...

local TooltipFeature = {}
ns.TooltipFeature = TooltipFeature

-- Helpers live at the bottom of the file; declared here so they stay local.
local buildLines, isDetailShown, detailOptions, bagSlotItem, tooltipIcons, vendorBuyPrice, dropRetiredSettings
local disenchantOf, resultName
local isSellPriceShownByHaggler
-- The icon set the decision glyph comes from, made on first use.
local icons

local MODULE_KEY = 'tooltip'
-- Poor quality: grey items are junk unless they have no vendor value.
local JUNK_QUALITY = 0
-- Settings earlier versions had: the sell time line left the tooltip, so their saved values go.
local RETIRED_SETTINGS = { 'detailSellTime', 'sellTimeNote' }
local DETAIL_TOGGLES = { 'detailTrace', 'detailSales', 'detailListings', 'detailVendor', 'detailVendorInfo' }

local function toggle(key, label)
	return { key = key, type = 'toggle', label = label, default = true }
end

ns.host.AddModule({
	key = MODULE_KEY,
	label = 'Item tooltips',
	settings = {
		{
			key = 'detailShown',
			type = 'choice',
			label = 'Show the detail block',
			default = 'modifier',
			choices = {
				{ value = 'modifier', label = 'While a modifier is held' },
				{ value = 'always', label = 'Always' },
				{ value = 'off', label = 'Never' },
			},
		},
		{
			key = 'detailModifier',
			type = 'choice',
			label = 'Modifier for the detail block (a gamepad modifier works when the client maps it to one of these)',
			default = 'shift',
			choices = {
				{ value = 'shift', label = 'Shift' },
				{ value = 'ctrl', label = 'Ctrl' },
				{ value = 'alt', label = 'Alt' },
			},
		},
		toggle('detailTrace', 'Detail: how the default rule got its price'),
		toggle('detailSales', 'Detail: units sold a day'),
		toggle('detailListings', 'Detail: units and prices listed in the last scan'),
		toggle('detailVendor', 'Detail: vendor pays'),
		toggle('detailVendorInfo', 'Detail: vendor details'),
	},
	onLoad = function(module)
		dropRetiredSettings(module)
	end,
	onEnable = function(module)
		ns.tooltips:AddProvider(MODULE_KEY, function(itemId, info)
			return buildLines(module, itemId, info)
		end)
		ns.wow:OnEvent('MODIFIER_STATE_CHANGED', function()
			ns.wow:RefreshItemTooltip()
		end, MODULE_KEY)
		ns.wow:HideSellPriceLine(MODULE_KEY, isSellPriceShownByHaggler)
	end,
	onDisable = function()
		ns.tooltips:RemoveProvider(MODULE_KEY)
		ns.wow:OffEvent('MODIFIER_STATE_CHANGED', MODULE_KEY)
		ns.wow:HideSellPriceLine(MODULE_KEY, nil)
	end,
})

-- Helpers ---------------------------------------------------------------------------------

function dropRetiredSettings(module)
	for _, key in ipairs(RETIRED_SETTINGS) do
		module.host.Settings:TakeRetired(MODULE_KEY, key)
	end
end

function buildLines(module, itemId, info)
	local prices = ns.prices
	if not prices or not ns.store then
		return {}
	end
	local modifiers = info.modifiers or {}
	-- One context a refresh: each one walks the realized sales again. Only the hovered item may
	-- make the client ask the server; disenchant results price from what it has cached.
	local ctx = prices:Context({ isCacheOnly = true, liveItemId = itemId })
	local slot = bagSlotItem(itemId, info, ctx)
	return ns.TooltipLines.build({
		quote = prices:Quote(itemId, ns.store:ShownRules('tooltip'), ctx),
		stackCount = info.stackCount,
		isDetail = isDetailShown(module, modifiers),
		options = detailOptions(module),
		theme = ns.theme,
		advice = slot and slot.advice,
		icons = tooltipIcons(),
		vendorBuy = vendorBuyPrice(itemId),
		isOwned = slot ~= nil,
		item = slot and slot.item,
		disenchant = slot and slot.disenchant,
	})
end

-- What a vendor charges. ns.vendorPrices is nil while the Vendor prices module is off; a lookup
-- that fails drops only the Vendor row, and its first error is kept, never printed.
function vendorBuyPrice(itemId)
	local prices = ns.vendorPrices
	if not prices then
		return nil
	end
	local isOk, result = pcall(prices.BuyPrice, prices, itemId)
	if not isOk then
		TooltipFeature.vendorError = TooltipFeature.vendorError or tostring(result)
		return nil
	end
	return result
end

-- The bag slot under the tooltip: its item flags and Advice.forItem's BagAdvice; nil elsewhere.
function bagSlotItem(itemId, info, ctx)
	local location = info.location
	if type(location) ~= 'table' then
		return nil
	end
	local wow = ns.wow
	local item = wow:ContainerItem(location.bag, location.slot)
	if not item or item.itemId ~= itemId then
		return nil
	end
	local isBound = item.isBound == true
	-- A bound item never reads Post, whatever the AH says (the bag badge agrees).
	local flags = {
		canAuction = not isBound and wow:CanAuctionSlot(location.bag, location.slot, itemId, isBound),
		isQuest = wow:IsQuestSlot(location.bag, location.slot, itemId),
		isJunk = item.quality == JUNK_QUALITY and not item.hasNoValue,
	}
	flags.isBound = isBound or not flags.canAuction
	local disenchant = disenchantOf(itemId, item, ctx)
	flags.isDisenchantable = disenchant ~= nil
	flags.canDisenchant = disenchant ~= nil and wow:CanDisenchant()
	flags.disenchantNet = disenchant and disenchant.copper
	local advice
	if ns.values then
		local value = ns.values:Stack(itemId, item.count, { isBound = flags.isBound, ctx = ctx })
		advice = ns.Advice.forItem(value, flags)
	end
	return { item = flags, advice = advice, disenchant = disenchant }
end

-- The stack's disenchant estimate for the Sell section, nil when the item cannot be
-- disenchanted: { copper?, missingNames, isYieldUnknown }. Results are priced by the default rule from the
-- tooltip's context, which reads their item info from the client's cache only.
function disenchantOf(itemId, item, ctx)
	local facts = ns.wow:DisenchantItemFacts(itemId, item.link, item.quality)
	if not ns.Disenchant.isDisenchantable(itemId, facts) then
		return nil
	end
	local prices = ns.prices
	local bracket = ns.Disenchant.bracketOf(facts)
	local estimate = ns.Disenchant.estimate(bracket, function(resultId)
		local price = prices:Get(resultId, nil, ctx)
		return type(price) == 'table' and price.copper or nil
	end, item.count)
	local missingNames = {}
	for _, resultId in ipairs(estimate.missing) do
		missingNames[#missingNames + 1] = resultName(prices, resultId)
	end
	return { copper = estimate.copper, missingNames = missingNames, isYieldUnknown = #bracket.yields == 0 }
end

-- A result's name as the client or this session knows it, its item id when neither does.
function resultName(prices, resultId)
	local info = prices:CachedItemInfo(resultId)
	return prices:KnownName(resultId) or (type(info) == 'table' and info.name) or ('Item ' .. resultId)
end

-- The client's sell line goes only where the Sell section's Vendor row shows the figure: a
-- proven bag slot, prices to draw from, and a vendor price for the item. Runs on every tooltip
-- refresh, so it reads the item info the quote's vendor fact comes from, not a full quote.
function isSellPriceShownByHaggler(tooltip)
	local prices, store = ns.prices, ns.store
	if not prices or not store then
		return false
	end
	local slot = ns.wow:TooltipBagSlot(tooltip)
	if not slot then
		return false
	end
	local info = prices:ItemInfo(slot.itemId)
	return ns.TooltipLines.isVendorFigure(type(info) == 'table' and info.vendorPrice or nil)
end

function tooltipIcons()
	icons = icons or ns.IconSet.new({ theme = ns.theme })
	return icons
end

function isDetailShown(module, modifiers)
	local shown = module:Setting('detailShown')
	if shown == 'always' then
		return true
	end
	if shown == 'off' then
		return false
	end
	return modifiers[module:Setting('detailModifier')] == true
end

function detailOptions(module)
	local options = {}
	for _, key in ipairs(DETAIL_TOGGLES) do
		options[key] = module:Setting(key) ~= false
	end
	return options
end
