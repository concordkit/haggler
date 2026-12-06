--[[
	CraftYield: how many items one craft makes on average, crits included, for the craft's income
	and profit (Engine/CraftCost.lua). Pure: the game facts come in, nothing is read here.

	Two things make a craft yield more than its least (client facts register P6, P23):
	  range       quantityMin .. quantityMax, the schematic's widened by the legacy tradeskill
	              range (Wow:RecipeSchematic); the client gives the range but not
	              how often each count comes up, so the average share of the range a craft adds is
	              RANGE_SHARE, nil (unknown) until an in-game probe measures it
	  masterChef  the Master Chef legacy passive: a cooking craft has a chance to make an extra
	              result. The chance per rank is MASTER_CHEF_CHANCE_BY_RANK, empty until probe 67
	              steps 2 and 5 measure it. An extra result is one item for a one-item recipe; for
	              a recipe that makes more, whether it is one item or one craft's worth is unknown
	A part whose chance or count is unknown adds nothing: the expected yield counts only what is
	known, and the basis says some of it is unknown. Nothing is ever guessed.

	  CraftYield.of(schematic, facts) -> Yield
	  schematic = { quantity, quantityMax?, isCooking? }   (Wow:RecipeSchematic)
	  facts = { countsCrits = boolean, masterChefRank? = number (nil: unknown), rangeShare? = 0..1,
	            masterChefChance? = 0..1 }   the last two override the tables, for tests and probes
	  Yield = { min, max, expected, basis, unknown = { code... } }
	  basis 'minimum'   counting crits is off: expected is min, as before the setting
	        'fixed'     nothing makes this craft yield more than min
	        'expected'  every part is known and counted
	        'unknown'   at least one part's chance or count is unknown (listed in unknown) and
	                    left out, so expected may be low

	Planning (how many crafts make a quantity) stays on the minimum: crafts planned on an
	average fall short half the time, crafts planned on the least always fill the target.
]]
local _, ns = ...

local CraftYield = {}
ns.CraftYield = CraftYield

-- The average share of quantityMax - quantityMin a craft adds above quantityMin; nil: unknown.
CraftYield.RANGE_SHARE = nil
-- Master Chef's chance of an extra result, by rank (register P23); filled from probe 67.
CraftYield.MASTER_CHEF_CHANCE_BY_RANK = {}
-- Master Chef is node 110289 of the legacy Professions tree (register P23, V11).
CraftYield.MASTER_CHEF_NODE_ID = 110289

-- Helpers live at the bottom of the file; declared here so they stay local.
local wholePositive, isChance, rangePart, masterChefPart

--- A craft's least, most and expected yield.
--- @param schematic table see the file header
--- @param facts table|nil see the file header; nil counts no crits
--- @return table Yield
function CraftYield.of(schematic, facts)
	if type(schematic) ~= 'table' then
		error('CraftYield.of: needs a schematic', 2)
	end
	facts = type(facts) == 'table' and facts or {}
	local min = wholePositive(schematic.quantity) or 1
	local max = math.max(min, wholePositive(schematic.quantityMax) or min)
	local yield = { min = min, max = max, expected = min, basis = 'fixed', unknown = {} }
	if facts.countsCrits ~= true then
		yield.basis = 'minimum'
		return yield
	end
	local parts = {}
	parts[#parts + 1] = rangePart(min, max, facts)
	parts[#parts + 1] = masterChefPart(schematic, min, facts)
	for _, part in ipairs(parts) do
		if isChance(part.chance) and type(part.extra) == 'number' then
			yield.expected = yield.expected + part.chance * part.extra
			yield.basis = yield.basis == 'unknown' and 'unknown' or 'expected'
		else
			yield.unknown[#yield.unknown + 1] = part.code
			yield.basis = 'unknown'
		end
	end
	return yield
end

-- Helpers ---------------------------------------------------------------------------------

-- The range above the least, or nil when the recipe always makes the same count.
function rangePart(min, max, facts)
	if max <= min then
		return nil
	end
	local share = facts.rangeShare
	if share == nil then
		share = CraftYield.RANGE_SHARE
	end
	return { code = 'range', chance = share, extra = max - min }
end

-- Master Chef's extra result, or nil when the craft is not cooking or the character has no rank.
-- A cooking craft whose rank the client cannot give keeps an unknown bonus, never none.
function masterChefPart(schematic, min, facts)
	local rank = facts.masterChefRank
	if schematic.isCooking ~= true or (type(rank) == 'number' and rank < 1) then
		return nil
	end
	if type(rank) ~= 'number' then
		return { code = 'masterChef' }
	end
	local chance = facts.masterChefChance
	if chance == nil then
		chance = CraftYield.MASTER_CHEF_CHANCE_BY_RANK[rank]
	end
	-- One item for a one-item recipe; for more, the extra's size is unknown (register P23).
	return { code = 'masterChef', chance = chance, extra = min == 1 and 1 or nil }
end

function isChance(value)
	return type(value) == 'number' and value >= 0 and value <= 1
end

function wholePositive(value)
	return type(value) == 'number' and value > 0 and value < math.huge and value % 1 == 0 and value or nil
end

return CraftYield
