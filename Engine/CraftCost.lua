--[[
	CraftCost: what one recipe costs to craft, what the result is worth and the margin, with a
	confidence, for the profession frame and the venture forecast.

	Each material splits into units the player holds and units they would have to buy:
	  held units, valuation 'opportunity' (default)  what they would fetch instead (Value:Stack)
	  held units, valuation 'paid'                   what was paid, from the cost pool; units of
	                                                 unknown origin fall back to opportunity
	  missing units                                  the rule's price, as a buy (estimated); or,
	                                                 when sources.recipeFor knows a recipe for the
	                                                 material, the cheaper of the buy and crafting
	                                                 them (a sub-craft costed the same way, at most
	                                                 MAX_CRAFT_DEPTH deep, never through an item it
	                                                 is already crafting). No buy price: crafted.
	Paid copper is known; everything else is estimated. The output is valued like any owned
	stack (after the cut and the deposit risk, never below vendor). Margin is the return on cost:
	profit / material cost, so an output priced at nothing is -100%; no cost (0 or unknown) or no
	price for the output means no margin.
	Yield: the output's value counts the expected yield (Engine/CraftYield.lua, crits included
	when sources.yieldFacts.countsCrits is on): the stack of the least yield is valued, then
	scaled to the expected count. Without yieldFacts, or with countsCrits off, the value counts the
	least yield, as before. A sub-craft (a crafted material) is planned and charged on its least
	yield: enough whole crafts to fill the units for sure (steward note, 2026-12-06).
	Bound: an output that binds when made (sources.bindType, Enum.ItemBind on acquire or quest)
	can't be sold, so it has no value, profit or margin; its materials are still costed. While
	the bind type is unknown (the client has not cached the item) the output is valued as usual
	and isBound is nil. A crafted material is costed whatever it binds on: it is made to be used.

	  CraftCost.recipe(schematic, sources) -> Craft
	  CraftCost.isBoundWhenMade(bindType) -> true|false|nil   nil when the bind type is not known
	  schematic = { recipeId, outputItemId, quantity, quantityMax?, legacyMax?, isCooking?, materials = { { itemId, qty } } }
	  sources = { valuation, crafts?, yieldFacts? (CraftYield.of), held = fun(itemId) -> units,
	              split = fun(itemId, units, held)
	              -> Split (CostPool.split), opportunity = fun(itemId, qty) -> ItemValue|nil,
	              buyPrice = fun(itemId) -> Price|nil, value = fun(itemId, qty) -> ItemValue|nil,
	              recipeFor? = fun(itemId) -> schematic|nil   a known recipe that makes the item,
	              bindType? = fun(itemId) -> Enum.ItemBind|nil   what the output binds on }
	  Craft = { cost, value?, profit?, margin?, isBound? (true: no value or profit), knownCopper, estimatedCopper, knownShare?, made (the
	            least yield of all crafts), expectedMade, yield (CraftYield's Yield of one craft),
	            isComplete, confidence, usesPriceSource (an AHledger figure went in), materials = { { itemId, qty, held, copper, knownCopper,
	            source, craftedUnits?, craft? } } }
	  source 'crafted': craftedUnits of the missing units are costed by craft, a sub-craft with
	  cost, made, materials and confidence but no value
]]
local _, ns = ...

local CraftCost = {}
ns.CraftCost = CraftCost

-- How many crafts deep a material may be costed by crafting; deeper materials are bought.
CraftCost.MAX_CRAFT_DEPTH = 4

-- Enum.ItemBind values (71037 ItemConstantsDocumentation) that bind an item to whoever makes it.
-- On equip and on use leave a fresh craft sellable; the account binds are not counted here.
local BINDS_WHEN_MADE = { [1] = true, [4] = true }

-- Helpers live at the bottom of the file; declared here so they stay local.
local costMaterials, costMaterial, ownedCost, missingCost, craftedCost, buyCost, safeCall, lowReason, isWholePositive, valueUsesSource, scaledToExpected, outputBinding

--- Prices one recipe crafted `sources.crafts` times (default 1). Never throws on data: a
--- material or output without a price counts as 0 and leaves a low-confidence reason.
--- @param schematic table see the file header
--- @param sources table see the file header
--- @return table Craft
function CraftCost.recipe(schematic, sources)
	if type(schematic) ~= 'table' or type(sources) ~= 'table' then
		error('CraftCost.recipe: needs a schematic and sources', 2)
	end
	if not ns.Ventures.VALUATIONS[sources.valuation] then
		error('CraftCost.recipe: unknown valuation ' .. tostring(sources.valuation), 2)
	end
	local crafts = isWholePositive(sources.crafts) and sources.crafts or 1
	local crafting = isWholePositive(schematic.outputItemId) and { [schematic.outputItemId] = true } or {}
	local craft, confidences = costMaterials(schematic, crafts, sources, { crafting = crafting, depth = 0 })
	local made = craft.made
	craft.yield = ns.CraftYield.of(schematic, sources.yieldFacts)
	craft.expectedMade = craft.yield.expected * crafts
	craft.knownShare = craft.cost > 0 and craft.knownCopper / craft.cost or nil
	craft.isBound = outputBinding(schematic, sources)
	if craft.isBound then
		craft.confidence = ns.Value.mergeConfidence(confidences, 3)
		return craft
	end
	local value = isWholePositive(schematic.outputItemId) and safeCall(sources.value, schematic.outputItemId, made)
		or nil
	local isOutputPriced = value ~= nil and value.isPriced ~= false and type(value.copper) == 'number'
	if isOutputPriced then
		craft.value = scaledToExpected(value.copper, made, craft.expectedMade)
		craft.usesPriceSource = craft.usesPriceSource or valueUsesSource(value)
		confidences[#confidences + 1] = value.confidence
	else
		craft.value = 0
		craft.isComplete = false
		confidences[#confidences + 1] = lowReason('noValue', 'the crafted item has no price')
	end
	craft.profit = craft.value - craft.cost
	-- An unpriced output counts as 0 in the profit but is unknown, not a total loss: no margin.
	craft.margin = isOutputPriced and craft.cost > 0 and craft.profit / craft.cost or nil
	craft.confidence = ns.Value.mergeConfidence(confidences, 3)
	return craft
end

--- Whether an item of this bind type is bound to whoever makes it.
--- @param bindType number|nil Enum.ItemBind, from GetItemInfo
--- @return boolean|nil nil when the bind type is not known
function CraftCost.isBoundWhenMade(bindType)
	if type(bindType) ~= 'number' then
		return nil
	end
	return BINDS_WHEN_MADE[bindType] == true
end

-- Helpers ---------------------------------------------------------------------------------

-- Whether the recipe's output binds when made; nil when its bind type is not known.
function outputBinding(schematic, sources)
	if not isWholePositive(schematic.outputItemId) then
		return nil
	end
	return CraftCost.isBoundWhenMade(safeCall(sources.bindType, schematic.outputItemId))
end

-- The materials of `crafts` crafts: a Craft without value. chain = { crafting = { [itemId] = true }, depth }.
function costMaterials(schematic, crafts, sources, chain)
	local craft =
		{ cost = 0, knownCopper = 0, estimatedCopper = 0, isComplete = true, usesPriceSource = false, materials = {} }
	local confidences = {}
	for _, material in ipairs(type(schematic.materials) == 'table' and schematic.materials or {}) do
		if isWholePositive(material.itemId) and isWholePositive(material.qty) then
			local line = costMaterial(material.itemId, material.qty * crafts, sources, chain)
			craft.materials[#craft.materials + 1] = line
			craft.knownCopper = craft.knownCopper + line.knownCopper
			craft.estimatedCopper = craft.estimatedCopper + line.copper - line.knownCopper
			craft.isComplete = craft.isComplete and line.isPriced
			craft.usesPriceSource = craft.usesPriceSource or line.usesPriceSource
			confidences[#confidences + 1] = line.confidence
		end
	end
	craft.cost = craft.knownCopper + craft.estimatedCopper
	craft.made = (isWholePositive(schematic.quantity) and schematic.quantity or 1) * crafts
	return craft, confidences
end

function costMaterial(itemId, qty, sources, chain)
	local held = math.max(0, math.floor(tonumber(safeCall(sources.held, itemId)) or 0))
	local ownedUnits = math.min(held, qty)
	local owned = ownedCost(itemId, ownedUnits, held, sources)
	local missing = missingCost(itemId, qty - ownedUnits, sources, chain)
	return {
		itemId = itemId,
		qty = qty,
		held = held,
		copper = owned.copper + missing.copper,
		knownCopper = owned.knownCopper + (missing.knownCopper or 0),
		-- A crafted part names the line, so the craft window can say so.
		source = missing.source == 'crafted' and 'crafted' or (owned.source or missing.source),
		craftedUnits = missing.craft and (qty - ownedUnits) or nil,
		craft = missing.craft,
		isPriced = owned.isPriced and missing.isPriced,
		usesPriceSource = owned.usesPriceSource == true or missing.usesPriceSource == true,
		confidence = ns.Value.mergeConfidence({ owned.confidence, missing.confidence }),
	}
end

-- Missing units: bought, or crafted when a known recipe makes them for less (or there is no buy).
function missingCost(itemId, units, sources, chain)
	local bought = buyCost(itemId, units, sources)
	if units == 0 or chain.crafting[itemId] then
		return bought
	end
	local schematic = safeCall(sources.recipeFor, itemId)
	if type(schematic) ~= 'table' then
		return bought
	end
	if chain.depth >= CraftCost.MAX_CRAFT_DEPTH then
		bought.confidence = ns.Value.mergeConfidence({
			bought.confidence,
			lowReason('craftDepth', 'a material nested too deep to cost by crafting is bought'),
		})
		return bought
	end
	local crafted = craftedCost(itemId, units, schematic, sources, chain)
	-- A recipe with no materials the engine can read would cost nothing and always win.
	local isCraftable = #crafted.craft.materials > 0
	local isCraftCheaper = isCraftable and crafted.isPriced and (not bought.isPriced or crafted.copper < bought.copper)
	return isCraftCheaper and crafted or bought
end

-- Enough whole crafts for `units` on the least yield, charged per unit of that yield.
function craftedCost(itemId, units, schematic, sources, chain)
	local perCraft = isWholePositive(schematic.quantity) and schematic.quantity or 1
	local crafting = setmetatable({ [itemId] = true }, { __index = chain.crafting })
	local craft, confidences =
		costMaterials(schematic, math.ceil(units / perCraft), sources, { crafting = crafting, depth = chain.depth + 1 })
	craft.confidence = ns.Value.mergeConfidence(confidences, 3)
	local share = units / craft.made
	return {
		copper = math.floor(craft.cost * share + 0.5),
		knownCopper = math.floor(craft.knownCopper * share + 0.5),
		isPriced = craft.isComplete,
		source = 'crafted',
		craft = craft,
		confidence = craft.confidence,
		usesPriceSource = craft.usesPriceSource,
	}
end

-- Held units: paid from the pool where known, the opportunity value for the rest.
function ownedCost(itemId, units, held, sources)
	if units == 0 then
		return { copper = 0, knownCopper = 0, isPriced = true }
	end
	local knownUnits, knownCopper = 0, 0
	if sources.valuation == 'paid' then
		local split = safeCall(sources.split, itemId, units, held)
		if type(split) == 'table' and isWholePositive(split.knownUnits) then
			knownUnits, knownCopper = split.knownUnits, split.knownCopper or 0
		end
	end
	local otherUnits = units - knownUnits
	local source = knownUnits == units and 'paid' or (knownUnits > 0 and 'paid and value' or 'value')
	if otherUnits == 0 then
		return { copper = knownCopper, knownCopper = knownCopper, isPriced = true, source = source }
	end
	local value = safeCall(sources.opportunity, itemId, otherUnits)
	if not value or value.isPriced == false or type(value.copper) ~= 'number' then
		return {
			copper = knownCopper,
			knownCopper = knownCopper,
			isPriced = false,
			source = source,
			confidence = lowReason('noPrice', 'a material you hold has no value'),
		}
	end
	return {
		copper = knownCopper + value.copper,
		knownCopper = knownCopper,
		isPriced = true,
		source = source,
		confidence = value.confidence,
		usesPriceSource = valueUsesSource(value),
	}
end

-- Missing units at the rule price, as a buy.
function buyCost(itemId, units, sources)
	if units == 0 then
		return { copper = 0, isPriced = true }
	end
	local price = safeCall(sources.buyPrice, itemId)
	if type(price) ~= 'table' or type(price.copper) ~= 'number' then
		return {
			copper = 0,
			isPriced = false,
			source = 'buy',
			confidence = lowReason('noPrice', 'a material to buy has no price'),
		}
	end
	return {
		copper = price.copper * units,
		isPriced = true,
		source = 'buy',
		confidence = price.confidence,
		usesPriceSource = price.usesPriceSource == true,
	}
end

-- An ItemValue whose rule price used an AHledger figure.
function valueUsesSource(value)
	return type(value.rulePrice) == 'table' and value.rulePrice.usesPriceSource == true
end

-- The least yield's stack value scaled to the expected count; unchanged when they are equal.
function scaledToExpected(copper, made, expectedMade)
	if expectedMade <= made then
		return copper
	end
	return math.floor(copper * expectedMade / made + 0.5)
end

function safeCall(fn, ...)
	if type(fn) ~= 'function' then
		return nil
	end
	local ok, result = pcall(fn, ...)
	return ok and result or nil
end

function lowReason(code, text)
	return { level = 'low', reasons = { { code = code, level = 'low', text = text } } }
end

function isWholePositive(value)
	return type(value) == 'number' and value > 0 and value < math.huge and value % 1 == 0
end

return CraftCost
