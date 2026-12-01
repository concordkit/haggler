--[[
	Disenchant: whether an item can be disenchanted and what disenchanting a stack is worth on the
	auction house, from Data/DisenchantSeed.lua. Pure: the caller reads the item's facts and the
	result prices.

	  Disenchant.bracketOf(facts, seed?) -> Bracket|nil
	  Disenchant.isDisenchantable(itemId, facts, seed?) -> boolean
	  Disenchant.estimate(bracket, priceOf, count) -> Estimate

	facts    = { classId, quality, itemLevel }   GetItemInfoInstant's class, GetItemInfo's quality,
	           C_Item.GetDetailedItemLevelInfo's level
	Bracket  = { class, quality, minLevel, maxLevel, yields = { { itemId, chance, minCount, maxCount }... } }
	priceOf(itemId) -> copper|nil   a result's rule price a unit
	Estimate = { copper|nil, missing = { itemId... } }   copper is the stack's expected AH net

	An item can be disenchanted (register A33) when it is a weapon or armour, Uncommon, Rare or
	Epic (Epic only from item level EPIC_MIN_ITEM_LEVEL), its item level falls in one of
	Forever's ItemDisenchantLoot brackets, and it does not carry the no-disenchant flag.

	The estimate per item is the sum over the bracket's results of chance x mean count x the
	result's rule price; the stack's net is that times the count after the 5% cut, rounded down
	once. A result with no price adds nothing and is named in missing; with no priced result at
	all, copper is nil.
]]
local _, ns = ...

local Disenchant = {}
ns.Disenchant = Disenchant

-- Enum.ItemClass: Weapon and Armor, the only classes ItemDisenchantLoot holds.
Disenchant.CLASSES = { [2] = true, [4] = true }
Disenchant.EPIC_QUALITY = 4
Disenchant.EPIC_MIN_ITEM_LEVEL = 40

-- Helpers live at the bottom of the file; declared here so they stay local.
local seedOrDefault, isWholeNumber, isFinitePositive, bracketFromRow, meanCount

--- The disenchant bracket an item falls in, nil when none does.
--- @param facts table|nil { classId, quality, itemLevel }
--- @param seed table|nil the DisenchantSeed (default ns.DisenchantSeed)
--- @return table|nil Bracket
function Disenchant.bracketOf(facts, seed)
	if type(facts) ~= 'table' then
		return nil
	end
	local classId, quality, itemLevel = facts.classId, facts.quality, facts.itemLevel
	if not Disenchant.CLASSES[classId] or not isWholeNumber(quality) or not isWholeNumber(itemLevel) then
		return nil
	end
	if quality == Disenchant.EPIC_QUALITY and itemLevel < Disenchant.EPIC_MIN_ITEM_LEVEL then
		return nil
	end
	for _, row in ipairs(seedOrDefault(seed).brackets or {}) do
		local isMatch = row[1] == classId and row[2] == quality and itemLevel >= row[3] and itemLevel <= row[4]
		if isMatch then
			return bracketFromRow(row)
		end
	end
	return nil
end

--- True when the item can be disenchanted: it falls in a bracket and is not flagged.
--- @param itemId number
--- @param facts table|nil { classId, quality, itemLevel }
--- @param seed table|nil the DisenchantSeed (default ns.DisenchantSeed)
--- @return boolean
function Disenchant.isDisenchantable(itemId, facts, seed)
	if type(itemId) ~= 'number' then
		return false
	end
	local noDisenchant = seedOrDefault(seed).noDisenchant or {}
	if noDisenchant[itemId] then
		return false
	end
	return Disenchant.bracketOf(facts, seed) ~= nil
end

--- The expected AH net of disenchanting a stack.
--- @param bracket table Bracket
--- @param priceOf function fun(itemId) -> copper|nil a unit
--- @param count number|nil items in the stack (default 1)
--- @return table Estimate { copper|nil, missing }
function Disenchant.estimate(bracket, priceOf, count)
	if type(bracket) ~= 'table' or type(priceOf) ~= 'function' then
		error('Disenchant.estimate: needs a bracket and priceOf', 2)
	end
	local units = isFinitePositive(count) and math.floor(count) or 1
	local grossPerItem, isPriced, missing = 0, false, {}
	for _, yield in ipairs(bracket.yields or {}) do
		local price = priceOf(yield.itemId)
		if isFinitePositive(price) then
			grossPerItem = grossPerItem + yield.chance / 100 * meanCount(yield) * price
			isPriced = true
		else
			missing[#missing + 1] = yield.itemId
		end
	end
	if not isPriced then
		return { copper = nil, missing = missing }
	end
	return { copper = ns.Guardrail.saleNet(grossPerItem, units), missing = missing }
end

-- Helpers ---------------------------------------------------------------------------------

function seedOrDefault(seed)
	return type(seed) == 'table' and seed or ns.DisenchantSeed or {}
end

function isWholeNumber(value)
	return type(value) == 'number' and value % 1 == 0 and value < math.huge and value > -math.huge
end

function isFinitePositive(value)
	return type(value) == 'number' and value > 0 and value < math.huge
end

-- A seed row { class, quality, minLevel, maxLevel, { { itemId, chance, min, max }... } } by name.
function bracketFromRow(row)
	local yields = {}
	for _, yield in ipairs(row[5] or {}) do
		yields[#yields + 1] = { itemId = yield[1], chance = yield[2], minCount = yield[3], maxCount = yield[4] }
	end
	return { class = row[1], quality = row[2], minLevel = row[3], maxLevel = row[4], yields = yields }
end

-- The count is uniform over minCount to maxCount.
function meanCount(yield)
	return (yield.minCount + yield.maxCount) / 2
end

return Disenchant
