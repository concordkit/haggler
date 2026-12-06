--[[
	CraftingView: what the profession frame shows for a recipe (Features/Crafting/Crafting.lua
	draws it). It prices recipes with Engine/CraftCost.lua and keeps each result until something
	that changes it happens (prices, a scan, the bags, the books), so scrolling the recipe list
	costs a table lookup a row.

	  CraftingView.new(deps) deps = { schematic = fun(recipeId) -> schematic|nil, prices, values,
	    market = fun() -> market|nil, held = fun(itemId) -> units, valuation = fun() -> name,
	    knownRecipes? = fun() -> recipeIds | false, yieldFacts? = fun() -> facts (CraftYield.of),
	    bindType? = fun(itemId) -> Enum.ItemBind|nil }
	    yieldFacts is read once a cache generation; without it a craft counts its least yield.
	    bindType nil means not known yet: the output is noted, and IsWaitingOn tells the feature
	    to invalidate when the client loads it.
	    A material a known recipe makes is costed by crafting when that is cheaper (CraftCost).
	    knownRecipes defaults to the open profession's learned recipes (Wow:KnownRecipeIds);
	    false costs every missing material as a buy, as the venture forecast does.
	  view:Craft(recipeId, crafts?) -> Craft|nil   cached
	  view:Invalidate()                            drops the cache and the price context
	  view:IsWaitingOn(itemId)             -> boolean  an output whose bind type was not known
	  CraftingView.rowText(craft)          -> text, level|nil   '+1g 20s · 15%' for a list row;
	      a soulbound output reads 'Soulbound', muted, in place of profit and margin
	  CraftingView.detailLines(craft, parts) -> { { text, level? } }
	      parts = { figures, share, credit?, maxLines? }; a soulbound output shows its cost and a
	      'Soulbound' line in place of value and profit. Low confidence and its reasons always
	      show; the credit line shows whenever an AHledger figure went into the craft, ahead of
	      the confidence lines. Over maxLines, the yield, crafted, share, value and cost lines
	      give way in that order, so the credit and every reason keep their place. Cost and
	      value name the count the value counts ('for 1.3'). figures adds one line naming the
	      materials costed by crafting: 'Crafted: Bolt of Linen Cloth × 2, …', and one line for
	      the yield when crits are counted and could change it: 'Yield 1.3 a craft with crits',
	      or what is unknown: 'Yield 1 to 3 a craft, odds unknown', 'Yield 1 a craft, crit chance
	      unknown', 'Yield 3 a craft, crit size unknown'
	  CraftingView.ventureRecipe(schematic) -> recipe for Ventures.addCrafts
	  CraftingView.marginToken(margin)      -> token|nil   the colour of a recipe's prices, by margin band
	  CraftingView.MARGIN_BANDS             the bands, best first; tune them here
]]
local _, ns = ...

local CraftingView = {}
ns.CraftingView = CraftingView

local ViewMethods = {}
ViewMethods.__index = ViewMethods

local PERCENT = 100

-- A recipe's margin (profit / material cost, unrounded) takes the first band it reaches; so each edge
-- belongs to the band above it (-25% is orange, 0% green tint), and a loss too small to show
-- as -1% still reads as a loss. Best band first. The thresholds were set when margin was
-- profit / value and stay as they are, now read as return on cost (steward, 2026-12-01).
CraftingView.MARGIN_BANDS = {
	{ atLeast = 0.25, token = 'money.gainStrong' },
	{ atLeast = 0.10, token = 'money.gain' },
	{ atLeast = 0, token = 'money.gainTint' },
	{ atLeast = -0.10, token = 'money.lossTint' },
	{ atLeast = -0.25, token = 'color.state.caution' },
	{ atLeast = -math.huge, token = 'money.loss' },
}

-- Helpers live at the bottom of the file; declared here so they stay local.
local signedMoney, percentText, wholePercent, sourcesFor, colorFor, recipeFinder, craftedLine, itemName, yieldLine, yieldText, fitLines, countText

-- Over the panel's lines, these give way first to last; the credit, profit and reasons never do.
local LINES_THAT_GIVE_WAY = { 'yield', 'crafted', 'share', 'value', 'cost' }
-- What a recipe whose output binds when made shows in place of its profit.
local SOULBOUND_TEXT = 'Soulbound'
-- What an unknown yield part reads as, in the order the line names them.
local UNKNOWN_YIELD_TEXT = { range = 'odds', masterChefChance = 'crit chance', masterChefSize = 'crit size' }
local UNKNOWN_YIELD_ORDER = { 'range', 'masterChefChance', 'masterChefSize' }

--- @param deps table see the file header
function CraftingView.new(deps)
	if type(deps) ~= 'table' or type(deps.schematic) ~= 'function' or type(deps.held) ~= 'function' then
		error('CraftingView.new: needs schematic and held', 2)
	end
	return setmetatable({ deps = deps, cache = {}, schematics = {}, waitingOn = {} }, ViewMethods)
end

--- The recipe priced under the current valuation, or nil when the client has no schematic.
--- @return table|nil Craft (Engine/CraftCost.lua)
function ViewMethods:Craft(recipeId, crafts)
	if type(recipeId) ~= 'number' then
		return nil
	end
	crafts = type(crafts) == 'number' and crafts >= 1 and math.floor(crafts) or 1
	local valuation = self.deps.valuation and self.deps.valuation() or 'opportunity'
	if not ns.Ventures.VALUATIONS[valuation] then
		valuation = 'opportunity'
	end
	local key = recipeId .. ':' .. crafts .. ':' .. valuation
	local cached = self.cache[key]
	if cached ~= nil then
		return cached or nil
	end
	local schematic = self.deps.schematic(recipeId)
	local craft = schematic and ns.CraftCost.recipe(schematic, sourcesFor(self, valuation, crafts)) or nil
	-- false caches a recipe without a schematic, so the row does not ask again on every scroll.
	self.cache[key] = craft or false
	if craft and craft.isBound == nil and self.deps.bindType and schematic.outputItemId then
		self.waitingOn[schematic.outputItemId] = true
	end
	return craft
end

--- Whether a recipe on show waits for this item's bind type.
--- @param itemId number
--- @return boolean
function ViewMethods:IsWaitingOn(itemId)
	return self.waitingOn[itemId] == true
end

function ViewMethods:Invalidate()
	self.cache = {}
	self.waitingOn = {}
	self.ctx = nil
	self.yieldFacts = nil
	self.recipeByOutput = nil
end

--- The figures a recipe list row shows: profit and margin, '?' when a price is missing.
--- @return string text
--- @return string|nil level the confidence level when it is not high
function CraftingView.rowText(craft)
	if type(craft) ~= 'table' then
		return '', nil
	end
	if craft.isBound then
		return ns.theme:Wrap('color.text.muted', SOULBOUND_TEXT), nil
	end
	local level = craft.confidence and craft.confidence.level
	local mark = level == 'low' and '? ' or ''
	local margin = craft.margin and (' · ' .. percentText(craft.margin)) or ''
	return mark .. colorFor(craft, signedMoney(craft.profit) .. margin), level ~= 'high' and level or nil
end

--- The selected recipe's lines. Low confidence and its reasons show whatever parts are off.
--- @param parts table { figures = boolean, share = boolean, credit = string|nil }
function CraftingView.detailLines(craft, parts)
	local lines = {}
	if type(craft) ~= 'table' then
		return lines
	end
	parts = parts or {}
	local money = ns.TooltipLines.money
	if parts.figures and craft.isBound then
		lines[#lines + 1] = { role = 'cost', text = 'Cost ' .. money(craft.cost) .. countText(craft) }
		-- 'high' draws the line muted, like the row's label.
		lines[#lines + 1] = { text = SOULBOUND_TEXT, level = 'high' }
		lines[#lines + 1] = yieldLine(craft)
		lines[#lines + 1] = craftedLine(craft)
	elseif parts.figures then
		local marginText = craft.margin and (' · margin ' .. colorFor(craft, percentText(craft.margin))) or ''
		lines[#lines + 1] = { role = 'cost', text = 'Cost ' .. colorFor(craft, money(craft.cost)) .. countText(craft) }
		lines[#lines + 1] = {
			role = 'value',
			text = 'Value ' .. colorFor(craft, money(craft.value)) .. ' after the cut and deposit risk',
		}
		lines[#lines + 1] = {
			text = 'Profit ' .. colorFor(craft, signedMoney(craft.profit)) .. marginText,
			-- The band colour already tells a loss; without a margin the line still reads low.
			level = not craft.margin and craft.profit < 0 and 'low' or nil,
		}
		lines[#lines + 1] = yieldLine(craft)
		lines[#lines + 1] = craftedLine(craft)
	end
	if parts.share and craft.knownShare then
		lines[#lines + 1] = {
			role = 'share',
			text = string.format(
				'Known %s (%s) · estimated %s',
				percentText(craft.knownShare),
				money(craft.knownCopper),
				money(craft.estimatedCopper)
			),
		}
	end
	if craft.usesPriceSource and parts.credit then
		-- 'high' draws the line muted, like the window footer's credit. It goes before the
		-- confidence lines: the panel drops what does not fit, and the credit must not be it.
		lines[#lines + 1] = { text = parts.credit, level = 'high' }
	end
	local confidence = craft.confidence or {}
	if confidence.level and confidence.level ~= 'high' then
		lines[#lines + 1] = { text = 'Confidence ' .. confidence.level, level = confidence.level }
		for _, reason in ipairs(confidence.reasons or {}) do
			lines[#lines + 1] = { text = '  ' .. (reason.text or tostring(reason)), level = confidence.level }
		end
	end
	return fitLines(lines, parts.maxLines)
end

--- The token a recipe's prices take, from its margin band.
--- @param margin number|nil profit / material cost; nil when there is no cost
--- @return string|nil token nil leaves the prices uncoloured
function CraftingView.marginToken(margin)
	if type(margin) ~= 'number' then
		return nil
	end
	for _, band in ipairs(CraftingView.MARGIN_BANDS) do
		if margin >= band.atLeast then
			return band.token
		end
	end
	return nil
end

--- A schematic as the recipe a venture plans (Ventures.addCrafts).
function CraftingView.ventureRecipe(schematic)
	if type(schematic) ~= 'table' or not schematic.outputItemId then
		return nil
	end
	return {
		recipeId = schematic.recipeId,
		itemId = schematic.outputItemId,
		perCraft = schematic.quantity or 1,
		materials = schematic.materials,
	}
end

-- Helpers ---------------------------------------------------------------------------------

function signedMoney(copper)
	copper = copper or 0
	return (copper < 0 and '-' or '+') .. ns.TooltipLines.money(math.abs(copper))
end

function percentText(fraction)
	return string.format('%d%%', wholePercent(fraction))
end

-- Rounds half away from zero: -20.4% is -20, not -21.
function wholePercent(fraction)
	local percent = math.floor(math.abs(fraction) * PERCENT + 0.5)
	return fraction < 0 and -percent or percent
end

-- One line for every material costed by crafting, so a nested recipe costs the panel one row.
function craftedLine(craft)
	local parts = {}
	for _, material in ipairs(type(craft.materials) == 'table' and craft.materials or {}) do
		if material.source == 'crafted' and material.craftedUnits then
			parts[#parts + 1] = string.format('%s × %d', itemName(material.itemId), material.craftedUnits)
		end
	end
	return #parts > 0 and { role = 'crafted', text = 'Crafted: ' .. table.concat(parts, ', ') } or nil
end

-- The yield line: only when crits are counted and something can raise the yield. An unknown
-- range shows the range itself, since no single count can stand for it.
function yieldLine(craft)
	local yield = craft.yield
	if type(yield) ~= 'table' then
		return nil
	end
	if yield.basis == 'expected' then
		return { role = 'yield', text = 'Yield ' .. yieldText(yield.expected) .. ' a craft with crits' }
	end
	if yield.basis ~= 'unknown' then
		return nil
	end
	local isUnknown = {}
	for _, code in ipairs(yield.unknown or {}) do
		isUnknown[code] = true
	end
	local names = {}
	for _, code in ipairs(UNKNOWN_YIELD_ORDER) do
		if isUnknown[code] then
			names[#names + 1] = UNKNOWN_YIELD_TEXT[code]
		end
	end
	local count = isUnknown.range and (yieldText(yield.expected) .. ' to ' .. yield.max) or yieldText(yield.expected)
	return { role = 'yield', text = 'Yield ' .. count .. ' a craft, ' .. table.concat(names, ' and ') .. ' unknown' }
end

-- ' for N' after the cost: the count the value counts (the expected yield), when it is not 1.
function countText(craft)
	local count = craft.expectedMade or craft.made
	if type(count) ~= 'number' or count == 1 then
		return ''
	end
	return ' for ' .. yieldText(count)
end

-- Drops the lines that give way until the rest fit; the roles never leave this file.
function fitLines(lines, maxLines)
	local kept = lines
	for _, role in ipairs(LINES_THAT_GIVE_WAY) do
		if type(maxLines) ~= 'number' or #kept <= maxLines then
			break
		end
		local rest = {}
		for _, line in ipairs(kept) do
			if line.role ~= role then
				rest[#rest + 1] = line
			end
		end
		kept = rest
	end
	local fitted = {}
	for index, line in ipairs(kept) do
		fitted[index] = { text = line.text, level = line.level }
	end
	return fitted
end

-- Up to two decimals, trailing zeros dropped: 1, 1.3, 1.25.
function yieldText(count)
	local text = string.format('%.2f', count):gsub('0+$', ''):gsub('%.$', '')
	return text
end

function itemName(itemId)
	local info = ns.prices and ns.prices:ItemInfo(itemId)
	return info and info.name or ('item ' .. itemId)
end

function colorFor(craft, text)
	local token = CraftingView.marginToken(craft.margin)
	return token and ns.theme:Wrap(token, text) or text
end

-- One price context a cache generation: every row shares it.
function sourcesFor(view, valuation, crafts)
	local deps = view.deps
	if not view.ctx and deps.prices then
		view.ctx = deps.prices:Context()
	end
	local ctx = view.ctx
	if view.yieldFacts == nil then
		view.yieldFacts = deps.yieldFacts and deps.yieldFacts() or false
	end
	local function stack(itemId, qty)
		return deps.values and deps.values:Stack(itemId, qty, { ctx = ctx }) or nil
	end
	return {
		valuation = valuation,
		crafts = crafts,
		yieldFacts = view.yieldFacts or nil,
		held = deps.held,
		split = function(itemId, units, held)
			return ns.CostPool.split(deps.market and deps.market(), itemId, units, held)
		end,
		opportunity = stack,
		buyPrice = function(itemId)
			return deps.prices and deps.prices:Get(itemId, nil, ctx) or nil
		end,
		value = stack,
		recipeFor = recipeFinder(view),
		bindType = deps.bindType,
	}
end

-- The known recipe that makes an item, from one pass over the known recipes a cache generation;
-- when two make the same item, the first in the client's order wins. Schematics never change,
-- so they are kept across generations.
function recipeFinder(view)
	local knownRecipes = view.deps.knownRecipes
	if knownRecipes == false then
		return nil
	end
	return function(itemId)
		if not view.recipeByOutput then
			local recipeIds = knownRecipes and knownRecipes() or (ns.wow and ns.wow:KnownRecipeIds()) or {}
			view.recipeByOutput = {}
			for _, recipeId in ipairs(recipeIds) do
				local schematic = view.schematics[recipeId] or view.deps.schematic(recipeId)
				view.schematics[recipeId] = schematic
				local outputItemId = schematic and schematic.outputItemId
				if outputItemId and not view.recipeByOutput[outputItemId] then
					view.recipeByOutput[outputItemId] = schematic
				end
			end
		end
		return view.recipeByOutput[itemId]
	end
end
