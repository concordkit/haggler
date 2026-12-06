local t = ...

local ns = t.loadAddon()
local CraftCost = ns.CraftCost

local LINEN, BOLT, SHIRT = 2589, 2996, 1000
-- Recipe 200 makes 1 Bolt from 2 Linen; recipe 300 makes 1 Shirt from 2 Bolts.
local BOLT_RECIPE = { recipeId = 200, outputItemId = BOLT, quantity = 1, materials = { { itemId = LINEN, qty = 2 } } }
local SHIRT_RECIPE = { recipeId = 300, outputItemId = SHIRT, quantity = 1, materials = { { itemId = BOLT, qty = 2 } } }

local function priceOf(copper)
	return copper and { copper = copper, isPriced = true, confidence = { level = 'high', reasons = {} } } or nil
end

--- spec = { held = { [itemId] = units }, opportunity = { [itemId] = per unit }, buy = { [itemId] = per unit },
---          value = per output unit, recipes = { [itemId] = schematic }, valuation?, crafts? }
local function sources(spec)
	return {
		valuation = spec.valuation or 'opportunity',
		crafts = spec.crafts,
		held = function(itemId)
			return (spec.held or {})[itemId] or 0
		end,
		opportunity = function(itemId, qty)
			local perUnit = (spec.opportunity or {})[itemId]
			return perUnit and priceOf(perUnit * qty) or nil
		end,
		buyPrice = function(itemId)
			return priceOf((spec.buy or {})[itemId])
		end,
		value = function(_, qty)
			return priceOf((spec.value or 0) * qty)
		end,
		recipeFor = spec.recipes and function(itemId)
			return spec.recipes[itemId]
		end or nil,
	}
end

local function hasReason(craft, code)
	for _, reason in ipairs(craft.confidence.reasons or {}) do
		if reason.code == code then
			return true
		end
	end
	return false
end

t.group('craft cost: nested crafts')

t.test('a material the player can craft for less is costed as crafted', function()
	local craft = CraftCost.recipe(
		SHIRT_RECIPE,
		sources({ buy = { [LINEN] = 10, [BOLT] = 50 }, value = 300, recipes = { [BOLT] = BOLT_RECIPE } })
	)
	local bolt = craft.materials[1]
	t.eq(bolt.source, 'crafted')
	t.eq(bolt.craftedUnits, 2)
	t.eq(bolt.copper, 40, 'two bolts at 2 linen each')
	t.eq(bolt.craft.cost, 40, 'the sub-craft makes the two missing bolts')
	t.eq(bolt.craft.made, 2)
	t.eq(craft.cost, 40)
	t.eq(craft.profit, 260)
	t.eq(craft.confidence.level, 'high')
end)

t.test('a material cheaper to buy is bought', function()
	local craft = CraftCost.recipe(
		SHIRT_RECIPE,
		sources({ buy = { [LINEN] = 10, [BOLT] = 15 }, value = 300, recipes = { [BOLT] = BOLT_RECIPE } })
	)
	t.eq(craft.materials[1].source, 'buy')
	t.eq(craft.materials[1].craft, nil)
	t.eq(craft.cost, 30)
end)

t.test('a material with no buy price is costed as crafted, with no missing-price reason', function()
	local craft = CraftCost.recipe(
		SHIRT_RECIPE,
		sources({ buy = { [LINEN] = 10 }, value = 300, recipes = { [BOLT] = BOLT_RECIPE } })
	)
	t.eq(craft.materials[1].source, 'crafted')
	t.eq(craft.cost, 40)
	t.eq(craft.isComplete, true)
	t.eq(hasReason(craft, 'noPrice'), false)
end)

t.test('without recipeFor every missing unit is a buy, as before', function()
	local craft = CraftCost.recipe(SHIRT_RECIPE, sources({ buy = { [LINEN] = 10, [BOLT] = 50 }, value = 300 }))
	t.eq(craft.materials[1].source, 'buy')
	t.eq(craft.cost, 100)
end)

t.test('a cycle stops at the item already being crafted and buys it', function()
	-- Recipe 500 makes item 50 from item 51; recipe 510 makes item 51 from item 50.
	local makesFifty = { recipeId = 500, outputItemId = 50, quantity = 1, materials = { { itemId = 51, qty = 1 } } }
	local makesFiftyOne = { recipeId = 510, outputItemId = 51, quantity = 1, materials = { { itemId = 50, qty = 1 } } }
	local craft = CraftCost.recipe(
		makesFifty,
		sources({ buy = { [50] = 10, [51] = 100 }, value = 300, recipes = { [50] = makesFifty, [51] = makesFiftyOne } })
	)
	local fiftyOne = craft.materials[1]
	t.eq(fiftyOne.source, 'crafted')
	t.eq(fiftyOne.craft.materials[1].source, 'buy', 'item 50 is not crafted again')
	t.eq(craft.cost, 10)
end)

t.test('past four nested crafts a material falls back to its buy price, with a low reason', function()
	-- Item 60 is made from 61, 61 from 62 ... 65 from 66; intermediates cost 1000 to buy.
	local recipes, buy = {}, { [65] = 100, [66] = 1 }
	for itemId = 60, 65 do
		recipes[itemId] = {
			recipeId = itemId * 10,
			outputItemId = itemId,
			quantity = 1,
			materials = { { itemId = itemId + 1, qty = 1 } },
		}
		buy[itemId] = buy[itemId] or 1000
	end
	local craft = CraftCost.recipe(recipes[60], sources({ buy = buy, value = 3000, recipes = recipes }))
	t.eq(craft.cost, 100, 'item 65 is bought, not crafted from item 66')
	t.eq(craft.confidence.level, 'low')
	t.truthy(hasReason(craft, 'craftDepth'))
	local line = craft.materials[1]
	for _ = 1, 3 do
		t.eq(line.source, 'crafted')
		line = line.craft.materials[1]
	end
	t.eq(line.source, 'crafted', 'the fourth nested craft still happens')
	t.eq(line.craft.materials[1].source, 'buy')
end)

t.test('held units keep their valuation; only missing units are crafted', function()
	-- 1 of 2 bolts held (worth 70), and 2 linen held (worth 5 each) for the one bolt crafted.
	local craft = CraftCost.recipe(
		SHIRT_RECIPE,
		sources({
			held = { [BOLT] = 1, [LINEN] = 2 },
			opportunity = { [BOLT] = 70, [LINEN] = 5 },
			buy = { [LINEN] = 10, [BOLT] = 50 },
			value = 300,
			recipes = { [BOLT] = BOLT_RECIPE },
		})
	)
	local bolt = craft.materials[1]
	t.eq(bolt.held, 1)
	t.eq(bolt.craftedUnits, 1)
	t.eq(bolt.craft.materials[1].source, 'value', 'the held linen at what it would fetch')
	t.eq(bolt.copper, 70 + 10)
	t.eq(craft.cost, 80)
end)

t.test('paid valuation reaches into the sub-craft', function()
	local market = { ledger = {}, auctions = {}, costPools = {}, ventures = {} }
	ns.CostPool.add(market, LINEN, 2, 6)
	local spec = sources({
		valuation = 'paid',
		held = { [LINEN] = 2 },
		opportunity = { [LINEN] = 5 },
		buy = { [LINEN] = 10, [BOLT] = 50 },
		value = 300,
		recipes = { [BOLT] = BOLT_RECIPE },
	})
	spec.split = function(itemId, units, held)
		return ns.CostPool.split(market, itemId, units, held)
	end
	local craft = CraftCost.recipe(SHIRT_RECIPE, spec)
	-- One bolt from the 2 paid linen (6c), one from 2 bought linen (20c).
	t.eq(craft.cost, 26)
	t.eq(craft.knownCopper, 6, 'the paid linen stays known')
end)

t.test('a known recipe with no materials is not craftable; the material is bought', function()
	local emptyBolt = { recipeId = 201, outputItemId = BOLT, quantity = 1, materials = {} }
	local craft = CraftCost.recipe(
		SHIRT_RECIPE,
		sources({ buy = { [BOLT] = 50 }, value = 300, recipes = { [BOLT] = emptyBolt } })
	)
	t.eq(craft.materials[1].source, 'buy')
	t.eq(craft.cost, 100)
	local unpriced = CraftCost.recipe(SHIRT_RECIPE, sources({ value = 300, recipes = { [BOLT] = emptyBolt } }))
	t.eq(unpriced.materials[1].source ~= 'crafted', true, 'no free craft stands in for a missing price')
	t.eq(unpriced.isComplete, false)
end)

t.group('craft cost: margin is return on cost')

t.test('margin is profit over material cost', function()
	local craft = CraftCost.recipe(BOLT_RECIPE, sources({ buy = { [LINEN] = 50 }, value = 150 }))
	t.eq(craft.cost, 100)
	t.eq(craft.profit, 50)
	t.eq(craft.margin, 0.5)
end)

t.test('an output priced at nothing is a total loss: -100%', function()
	local craft = CraftCost.recipe(BOLT_RECIPE, sources({ buy = { [LINEN] = 50 }, value = 0 }))
	t.eq(craft.cost, 100)
	t.eq(craft.margin, -1)
end)

t.test('a cheap craft of a dear item keeps its whole margin, uncapped', function()
	local craft = CraftCost.recipe(BOLT_RECIPE, sources({ buy = { [LINEN] = 5 }, value = 240 }))
	t.eq(craft.cost, 10)
	t.eq(craft.margin, 23)
end)

t.test('no material cost means no margin', function()
	local craft = CraftCost.recipe(BOLT_RECIPE, sources({ buy = { [LINEN] = 0 }, value = 150 }))
	t.eq(craft.cost, 0)
	t.eq(craft.margin, nil)
end)

t.test('an unpriced output has no margin, though its profit counts it as 0', function()
	local unpriced = sources({ buy = { [LINEN] = 50 } })
	unpriced.value = function()
		return nil
	end
	local craft = CraftCost.recipe(BOLT_RECIPE, unpriced)
	t.eq(craft.cost, 100)
	t.eq(craft.profit, -100)
	t.eq(craft.margin, nil)
	unpriced.value = function()
		return { copper = 0, isPriced = false }
	end
	t.eq(CraftCost.recipe(BOLT_RECIPE, unpriced).margin, nil, 'a value flagged unpriced')
end)

t.group('craft cost: bound outputs')

local BIND_ON_ACQUIRE, BIND_ON_EQUIP = 1, 2

local function withBindType(spec, bindType)
	local result = sources(spec)
	result.bindType = function()
		return bindType
	end
	return result
end

t.test('the bind types that bind an item when it is made', function()
	t.eq(CraftCost.isBoundWhenMade(1), true, 'on acquire')
	t.eq(CraftCost.isBoundWhenMade(4), true, 'quest')
	t.eq(CraftCost.isBoundWhenMade(0), false, 'none')
	t.eq(CraftCost.isBoundWhenMade(2), false, 'on equip')
	t.eq(CraftCost.isBoundWhenMade(3), false, 'on use')
	t.eq(CraftCost.isBoundWhenMade(nil), nil, 'not known yet')
	t.eq(CraftCost.isBoundWhenMade('1'), nil)
end)

t.test('a bound output has no value, profit or margin, and still costs its materials', function()
	local craft = CraftCost.recipe(BOLT_RECIPE, withBindType({ buy = { [LINEN] = 10 }, value = 300 }, BIND_ON_ACQUIRE))
	t.eq(craft.isBound, true)
	t.eq(craft.cost, 20)
	t.eq(craft.value, nil)
	t.eq(craft.profit, nil)
	t.eq(craft.margin, nil)
	t.eq(hasReason(craft, 'noValue'), false, 'bound is known, not a missing price')
	t.eq(craft.confidence.level, 'high')
end)

t.test('an unbound output is valued as before', function()
	local craft = CraftCost.recipe(BOLT_RECIPE, withBindType({ buy = { [LINEN] = 10 }, value = 300 }, BIND_ON_EQUIP))
	t.eq(craft.isBound, false)
	t.eq(craft.value, 300)
	t.eq(craft.profit, 280)
end)

t.test('an output whose bind type is not known yet is valued, and says it is unknown', function()
	local craft = CraftCost.recipe(BOLT_RECIPE, withBindType({ buy = { [LINEN] = 10 }, value = 300 }, nil))
	t.eq(craft.isBound, nil)
	t.eq(craft.profit, 280)
	t.eq(
		CraftCost.recipe(BOLT_RECIPE, sources({ buy = { [LINEN] = 10 }, value = 300 })).isBound,
		nil,
		'no bindType source'
	)
end)

t.test('a bound material crafted for the recipe is still costed', function()
	local recipe =
		withBindType({ buy = { [LINEN] = 10, [BOLT] = 50 }, value = 300, recipes = { [BOLT] = BOLT_RECIPE } }, nil)
	recipe.bindType = function(itemId)
		return itemId == BOLT and BIND_ON_ACQUIRE or 0
	end
	local craft = CraftCost.recipe(SHIRT_RECIPE, recipe)
	t.eq(craft.isBound, false)
	t.eq(craft.materials[1].source, 'crafted')
	t.eq(craft.profit, 300 - 40)
end)
