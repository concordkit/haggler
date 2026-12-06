local t = ...
local FakeGame = require('tests.fake_game')

local FISH, FEAST, SALT, LINEN, BOLT, SHIRT = 6303, 7000, 2678, 2589, 2996, 1000
local MASTER_CHEF_NODE_ID = 110289
local LEGACY_PROFESSIONS_TREE_ID = 1187
local COOKING = 5

-- A one-item cooking recipe, a three-item one, a 1-3 range recipe and a fixed one.
local FEAST_RECIPE = {
	recipeId = 100,
	outputItemId = FEAST,
	quantity = 1,
	quantityMax = 1,
	isCooking = true,
	materials = { { itemId = FISH, qty = 2 }, { itemId = SALT, qty = 1 } },
}
local BATCH_RECIPE =
	{ recipeId = 101, outputItemId = FEAST, quantity = 3, quantityMax = 3, isCooking = true, materials = {} }
local RANGE_RECIPE =
	{ recipeId = 102, outputItemId = FEAST, quantity = 1, quantityMax = 3, isCooking = false, materials = {} }
local FIXED_RECIPE =
	{ recipeId = 103, outputItemId = FEAST, quantity = 2, quantityMax = 2, isCooking = false, materials = {} }

local function priceOf(copper)
	return copper and { copper = copper, isPriced = true, confidence = { level = 'high', reasons = {} } } or nil
end

-- Fish 10c, salt 5c to buy; the feast is worth 100c a unit; recipes = { [itemId] = schematic }.
local function sources(yieldFacts, recipes)
	local buy = { [FISH] = 10, [SALT] = 5, [LINEN] = 10, [BOLT] = 500 }
	return {
		valuation = 'opportunity',
		yieldFacts = yieldFacts,
		held = function()
			return 0
		end,
		buyPrice = function(itemId)
			return priceOf(buy[itemId])
		end,
		value = function(_, qty)
			return priceOf(100 * qty)
		end,
		recipeFor = recipes and function(itemId)
			return recipes[itemId]
		end or nil,
	}
end

local function masterChefTraits(rank)
	return {
		GetConfigIDByTreeID = function(treeId)
			return treeId == LEGACY_PROFESSIONS_TREE_ID and 41 or nil
		end,
		GetNodeInfo = function(_, nodeId)
			if nodeId ~= MASTER_CHEF_NODE_ID then
				return { ID = 0, activeRank = 0, maxRanks = 0 }
			end
			return { ID = nodeId, activeRank = rank, maxRanks = 5 }
		end,
	}
end

-- A started add-on with a profession frame open on a one-item cooking recipe (100: 2 fish make
-- a feast) and Master Chef at `rank`. Returns the game, the add-on and the recipe form.
local function startCooking(rank)
	local game = FakeGame.new({
		now = 1000000,
		itemInfo = {
			[FISH] = { name = 'Fish', maxStack = 20, vendorPrice = 1 },
			[FEAST] = { name = 'Feast', maxStack = 20, vendorPrice = 1 },
		},
	})
	local env = game.env
	env.Enum = env.Enum or {}
	env.Enum.Profession = { Cooking = COOKING }
	env.C_TradeSkillUI.GetProfessionInfoByRecipeID = function()
		return { profession = COOKING }
	end
	game.schematics[100] = {
		outputItemID = FEAST,
		quantityMin = 1,
		quantityMax = 1,
		reagentSlotSchematics = { { reagentType = 1, quantityRequired = 2, reagents = { { itemID = FISH } } } },
	}
	local frame = FakeGame.newWidget('Frame', env.UIParent)
	local form = FakeGame.newWidget('Frame', frame)
	function form.Init() end
	local scrollBox = FakeGame.newWidget('Frame', frame)
	frame.CraftingPage = { SchematicForm = form, RecipeList = { ScrollBox = scrollBox } }
	env.ProfessionsFrame = frame
	env.ScrollUtil = { AddInitializedFrameCallback = function() end }
	local addon = FakeGame.startAddon(t, game)
	env.C_Traits = masterChefTraits(rank)
	game:Fire('TRADE_SKILL_SHOW')
	return game, addon, form, frame
end

-- The open recipe's detail panel text, after the form shows recipe 100 again.
local function panelText(game, form, frame)
	form:Init({ recipeID = 100 })
	for _, created in ipairs(game.createdFrames) do
		if created.parent == frame and created.lines then
			local texts = {}
			for _, line in ipairs(created.lines.strings) do
				texts[#texts + 1] = line:GetText() or ''
			end
			return table.concat(texts, '\n')
		end
	end
	return ''
end

-- The feature files only load with a started add-on.
local _, ns = startCooking(0)
local CraftYield = ns.CraftYield
local CraftCost = ns.CraftCost

t.group('craft yield')

t.test('with counting crits off the yield is the least, whatever could raise it', function()
	local facts = { countsCrits = false, masterChefRank = 3, masterChefChance = 0.3, rangeShare = 0.5 }
	for _, recipe in ipairs({ FEAST_RECIPE, RANGE_RECIPE, FIXED_RECIPE }) do
		local yield = CraftYield.of(recipe, facts)
		t.eq(yield.expected, recipe.quantity)
		t.eq(yield.basis, 'minimum')
	end
	t.eq(CraftYield.of(FEAST_RECIPE, nil).basis, 'minimum', 'no facts counts no crits')
	local legacyFeast = { recipeId = 104, quantity = 1, quantityMax = 1, legacyMax = 3, isCooking = true }
	local yield = CraftYield.of(legacyFeast, facts)
	t.eq(yield.expected, 1, 'a legacy range changes nothing either')
	t.eq(yield.basis, 'minimum')
end)

t.test('a legacy range and Master Chef never both count', function()
	local legacyFeast = { recipeId = 104, quantity = 1, quantityMax = 1, legacyMax = 2, isCooking = true }
	local facts = { countsCrits = true, masterChefRank = 2, masterChefChance = 0.3, rangeShare = 0.5 }
	local yield = CraftYield.of(legacyFeast, facts)
	t.eq(yield.max, 2)
	t.eq(string.format('%.2f', yield.expected), '1.30', 'the legacy most is the Master Chef extra, counted once')
	t.eq(yield.basis, 'expected')
	local legacyRange = { recipeId = 105, quantity = 1, quantityMax = 1, legacyMax = 2, isCooking = false }
	t.eq(CraftYield.of(legacyRange, facts).expected, 1.5, 'no Master Chef: the legacy range counts as a range')
	facts.masterChefRank = 0
	t.eq(CraftYield.of(legacyFeast, facts).expected, 1.5, 'rank 0: the range')
end)

t.test('a recipe whose least and most are equal keeps its yield', function()
	local yield = CraftYield.of(FIXED_RECIPE, { countsCrits = true, masterChefRank = 5, masterChefChance = 0.3 })
	t.same(yield, { min = 2, max = 2, expected = 2, basis = 'fixed', unknown = {} }, 'not cooking: no Master Chef')
	yield = CraftYield.of(FEAST_RECIPE, { countsCrits = true, masterChefRank = 0, masterChefChance = 0.3 })
	t.eq(yield.basis, 'fixed', 'rank 0')
	t.eq(yield.expected, 1)
end)

t.test('a range recipe with a known share counts the average', function()
	local yield = CraftYield.of(RANGE_RECIPE, { countsCrits = true, rangeShare = 0.5 })
	t.eq(yield.min, 1)
	t.eq(yield.max, 3)
	t.eq(yield.expected, 2)
	t.eq(yield.basis, 'expected')
end)

t.test('Master Chef with a known chance adds an extra result to a one-item cooking recipe', function()
	local yield = CraftYield.of(FEAST_RECIPE, { countsCrits = true, masterChefRank = 1, masterChefChance = 0.3 })
	t.eq(yield.expected, 1.3)
	t.eq(yield.basis, 'expected')
	local saved = CraftYield.MASTER_CHEF_CHANCE_BY_RANK
	CraftYield.MASTER_CHEF_CHANCE_BY_RANK = { [2] = 0.25 }
	yield = CraftYield.of(FEAST_RECIPE, { countsCrits = true, masterChefRank = 2 })
	CraftYield.MASTER_CHEF_CHANCE_BY_RANK = saved
	t.eq(yield.expected, 1.25, 'the chance by rank')
end)

t.test('an unknown chance or extra falls back to the least and says so', function()
	t.eq(CraftYield.RANGE_SHARE, nil, 'the range share is unmeasured on Forever')
	t.same(CraftYield.MASTER_CHEF_CHANCE_BY_RANK, {}, 'probe 67 has not measured the chance')
	local yield = CraftYield.of(FEAST_RECIPE, { countsCrits = true, masterChefRank = 3 })
	t.same(yield, { min = 1, max = 1, expected = 1, basis = 'unknown', unknown = { 'masterChefChance' } })
	yield = CraftYield.of(RANGE_RECIPE, { countsCrits = true })
	t.same(yield, { min = 1, max = 3, expected = 1, basis = 'unknown', unknown = { 'range' } })
	yield = CraftYield.of(BATCH_RECIPE, { countsCrits = true, masterChefRank = 1, masterChefChance = 0.3 })
	t.eq(yield.expected, 3, 'an extra result of a three-item recipe has no known size')
	t.same(yield.unknown, { 'masterChefSize' })
	t.eq(CraftYield.of(RANGE_RECIPE, { countsCrits = true, rangeShare = 1.5 }).basis, 'unknown', 'not a chance')
end)

t.test('a known part still counts beside an unknown one', function()
	local cookingRange = { quantity = 1, quantityMax = 3, isCooking = true }
	local yield = CraftYield.of(cookingRange, { countsCrits = true, rangeShare = 0.5, masterChefRank = 2 })
	t.eq(yield.expected, 2)
	t.eq(yield.basis, 'unknown')
	t.same(yield.unknown, { 'masterChefChance' })
end)

t.test('a cooking craft whose Master Chef rank the client cannot give keeps an unknown bonus', function()
	local yield = CraftYield.of(FEAST_RECIPE, { countsCrits = true })
	t.same(yield, { min = 1, max = 1, expected = 1, basis = 'unknown', unknown = { 'masterChefChance' } })
	t.eq(CraftYield.of(FEAST_RECIPE, { countsCrits = true, masterChefRank = 0 }).basis, 'fixed', 'rank 0: no bonus')
	t.eq(CraftYield.of(RANGE_RECIPE, { countsCrits = true, rangeShare = 0.5 }).basis, 'expected', 'not cooking')
end)

t.test('a schematic is required; bad counts read as one', function()
	t.raises(function()
		CraftYield.of(nil, {})
	end, 'needs a schematic')
	local yield = CraftYield.of({ quantity = 0, quantityMax = -1 }, { countsCrits = true })
	t.eq(yield.min, 1)
	t.eq(yield.max, 1)
	t.eq(yield.basis, 'fixed')
end)

t.group('craft cost with crits')

t.test('with counting crits off the numbers are the same as without yield facts', function()
	local before = CraftCost.recipe(FEAST_RECIPE, sources(nil))
	local off =
		CraftCost.recipe(FEAST_RECIPE, sources({ countsCrits = false, masterChefRank = 3, masterChefChance = 0.3 }))
	for _, field in ipairs({ 'cost', 'value', 'profit', 'margin', 'made', 'knownCopper', 'estimatedCopper' }) do
		t.eq(off[field], before[field], field)
	end
	t.eq(before.value, 100)
	t.eq(before.profit, 75)
	t.eq(before.made, 1)
	t.eq(before.expectedMade, 1)
end)

t.test('a known chance raises the value, profit and margin; cost stays', function()
	local craft =
		CraftCost.recipe(FEAST_RECIPE, sources({ countsCrits = true, masterChefRank = 1, masterChefChance = 0.3 }))
	t.eq(craft.cost, 25)
	t.eq(craft.made, 1, 'made stays the least yield')
	t.eq(craft.expectedMade, 1.3)
	t.eq(craft.value, 130)
	t.eq(craft.profit, 105)
	t.eq(craft.margin, 105 / 25)
	t.eq(craft.yield.basis, 'expected')
	local five = CraftCost.recipe(
		FEAST_RECIPE,
		(function()
			local s = sources({ countsCrits = true, masterChefRank = 1, masterChefChance = 0.3 })
			s.crafts = 5
			return s
		end)()
	)
	t.eq(five.made, 5)
	t.eq(five.expectedMade, 6.5)
	t.eq(five.value, 650)
end)

t.test('an unknown chance values the least yield and marks the yield unknown', function()
	local craft = CraftCost.recipe(FEAST_RECIPE, sources({ countsCrits = true, masterChefRank = 4 }))
	t.eq(craft.value, 100)
	t.eq(craft.profit, 75)
	t.eq(craft.yield.basis, 'unknown')
end)

t.test('a min = max recipe is unchanged with crits counted', function()
	local off = CraftCost.recipe(FIXED_RECIPE, sources(nil))
	local on = CraftCost.recipe(FIXED_RECIPE, sources({ countsCrits = true, masterChefRank = 5, masterChefChance = 1 }))
	t.eq(on.value, off.value)
	t.eq(on.value, 200)
	t.eq(on.yield.basis, 'fixed')
end)

t.test('a crafted material plans and charges its crafts on the least yield', function()
	-- A bolt recipe makes 1 to 3 bolts from 2 linen; with a known share it averages 2.
	local boltRecipe = {
		recipeId = 200,
		outputItemId = BOLT,
		quantity = 1,
		quantityMax = 3,
		materials = { { itemId = LINEN, qty = 2 } },
	}
	local shirtRecipe = {
		recipeId = 300,
		outputItemId = SHIRT,
		quantity = 1,
		quantityMax = 1,
		materials = { { itemId = BOLT, qty = 3 } },
	}
	local craft =
		CraftCost.recipe(shirtRecipe, sources({ countsCrits = true, rangeShare = 0.5 }, { [BOLT] = boltRecipe }))
	local bolt = craft.materials[1]
	t.eq(bolt.source, 'crafted')
	t.eq(bolt.craftedUnits, 3)
	t.eq(bolt.craft.made, 3, 'three crafts: the least yield fills three bolts for sure')
	t.eq(bolt.copper, 60, 'three crafts of 2 linen at 10c')
	t.eq(CraftCost.recipe(shirtRecipe, sources(nil, { [BOLT] = boltRecipe })).materials[1].copper, 60, 'same off')
end)

t.group('crafting view with crits')

-- A view on one recipe, the feast unless `recipe` names another.
local function feastView(yieldFacts, recipe)
	recipe = recipe or FEAST_RECIPE
	return ns.CraftingView.new({
		schematic = function(recipeId)
			return recipeId == recipe.recipeId and recipe or nil
		end,
		held = function()
			return 0
		end,
		prices = {
			Context = function()
				return {}
			end,
			Get = function(_, itemId)
				return priceOf(({ [FISH] = 10, [SALT] = 5 })[itemId])
			end,
		},
		values = {
			Stack = function(_, _, qty)
				return priceOf(100 * qty)
			end,
		},
		knownRecipes = false,
		yieldFacts = yieldFacts,
	})
end

t.test('the view reads the yield facts once a cache generation', function()
	local reads = 0
	local view = feastView(function()
		reads = reads + 1
		return { countsCrits = true, masterChefRank = 1, masterChefChance = 0.3 }
	end)
	t.eq(view:Craft(FEAST_RECIPE.recipeId).value, 130)
	t.eq(view:Craft(FEAST_RECIPE.recipeId, 2).value, 260)
	t.eq(reads, 1)
	view:Invalidate()
	view:Craft(FEAST_RECIPE.recipeId)
	t.eq(reads, 2)
	t.eq(feastView(nil):Craft(FEAST_RECIPE.recipeId).value, 100, 'no yield facts: the least yield')
end)

t.test('the detail panel shows the yield only when crits are counted and could change it', function()
	local function yieldLines(craft)
		local texts = {}
		for _, line in ipairs(ns.CraftingView.detailLines(craft, { figures = true })) do
			if line.text:find('^Yield') then
				texts[#texts + 1] = line.text
			end
		end
		return texts
	end
	local function craftWith(facts)
		return feastView(function()
			return facts
		end):Craft(FEAST_RECIPE.recipeId)
	end
	t.same(yieldLines(craftWith({ countsCrits = true, masterChefRank = 1, masterChefChance = 0.3 })), {
		'Yield 1.3 a craft with crits',
	})
	t.same(yieldLines(craftWith({ countsCrits = true, masterChefRank = 2 })), {
		'Yield 1 a craft, crit chance unknown',
	})
	t.same(yieldLines(craftWith({ countsCrits = true, masterChefRank = 0 })), {}, 'nothing raises it')
	t.same(yieldLines(craftWith({ countsCrits = false, masterChefRank = 2 })), {}, 'setting off')
end)

t.test('the yield line names what is unknown: the odds of a range, a crit chance or its size', function()
	local function yieldLineOf(recipe, facts)
		local craft = feastView(function()
			return facts
		end, recipe):Craft(recipe.recipeId)
		for _, line in ipairs(ns.CraftingView.detailLines(craft, { figures = true })) do
			if line.text:find('^Yield') then
				return line.text
			end
		end
		return nil
	end
	t.eq(yieldLineOf(RANGE_RECIPE, { countsCrits = true }), 'Yield 1 to 3 a craft, odds unknown', 'no crit here')
	t.eq(
		yieldLineOf(BATCH_RECIPE, { countsCrits = true, masterChefRank = 2, masterChefChance = 0.3 }),
		'Yield 3 a craft, crit size unknown'
	)
end)

t.test('the cost names the count the value counts', function()
	local craft = feastView(function()
		return { countsCrits = true, masterChefRank = 1, masterChefChance = 0.3 }
	end):Craft(FEAST_RECIPE.recipeId)
	local cost = ns.CraftingView.detailLines(craft, { figures = true })[1].text
	t.truthy(cost:find(' for 1.3$'), cost)
	cost = ns.CraftingView.detailLines(feastView(nil):Craft(FEAST_RECIPE.recipeId), { figures = true })[1].text
	t.eq(cost:find(' for ', 1, true), nil, 'one item: no count')
end)

t.test('over the panel lines the figures give way, never the credit or a reason', function()
	local craft = {
		cost = 100,
		value = 130,
		profit = 30,
		margin = 0.3,
		yield = { basis = 'expected', expected = 1.3, unknown = {} },
		knownShare = 0.5,
		knownCopper = 50,
		estimatedCopper = 50,
		usesPriceSource = true,
		confidence = { level = 'low', reasons = { 'a', 'b', 'c', 'd' } },
	}
	local parts = { figures = true, share = true, credit = 'Prices from AHledger' }
	t.eq(#ns.CraftingView.detailLines(craft, parts), 11, 'no limit: every line')
	local function textsWithin(maxLines)
		parts.maxLines = maxLines
		local texts = {}
		for _, line in ipairs(ns.CraftingView.detailLines(craft, parts)) do
			t.eq(line.role, nil, 'roles stay in the view')
			texts[#texts + 1] = line.text
		end
		return table.concat(texts, '\n')
	end
	local text = textsWithin(9)
	t.eq(text:find('Yield', 1, true), nil, 'the yield goes first')
	t.eq(text:find('Known', 1, true), nil, 'then the share')
	t.truthy(text:find('Value', 1, true))
	text = textsWithin(7)
	t.eq(text:find('Value', 1, true), nil)
	t.eq(text:find('Cost', 1, true), nil)
	t.truthy(text:find('Profit', 1, true))
	t.truthy(text:find('Prices from AHledger', 1, true))
	t.truthy(text:find('  d', 1, true), 'the last reason')
end)

t.group('crafting yield reads')

t.test('a schematic carries its yield range and whether it is cooking', function()
	local game = FakeGame.new({ now = 1000000 })
	local env = game.env
	env.Enum = env.Enum or {}
	env.Enum.Profession = { Cooking = COOKING, Tailoring = 7 }
	game.schematics[100] = { outputItemID = FEAST, quantityMin = 1, quantityMax = 3, reagentSlotSchematics = {} }
	game.schematics[200] = { outputItemID = BOLT, quantityMin = 2, reagentSlotSchematics = {} }
	local professions = { [100] = { professionID = 185, profession = COOKING }, [200] = { profession = 7 } }
	env.C_TradeSkillUI.GetProfessionInfoByRecipeID = function(recipeId)
		return professions[recipeId] or { professionID = 0 }
	end
	local wow = ns.Wow.create(env)
	local feast = wow:RecipeSchematic(100)
	t.eq(feast.quantity, 1)
	t.eq(feast.quantityMax, 3)
	t.eq(feast.isCooking, true)
	local bolt = wow:RecipeSchematic(200)
	t.eq(bolt.quantityMax, 2, 'no quantityMax: the least')
	t.eq(bolt.isCooking, false)
	game.schematics[300] = { outputItemID = SHIRT, quantityMin = 4, quantityMax = 1, reagentSlotSchematics = {} }
	t.eq(wow:RecipeSchematic(300).quantityMax, 4, 'a most below the least reads as the least')
	t.eq(wow:RecipeSchematic(300).isCooking, nil, 'no profession: unknown')
	env.C_TradeSkillUI.GetProfessionInfoByRecipeID = function()
		error('client error')
	end
	t.eq(wow:RecipeSchematic(100).isCooking, true, 'a known answer is kept: a recipe never changes profession')
	local fresh = ns.Wow.create(env)
	t.eq(fresh:RecipeSchematic(100).isCooking, nil, 'under a guard')
	env.C_TradeSkillUI.GetProfessionInfoByRecipeID = nil
	t.eq(fresh:RecipeSchematic(100).isCooking, nil, 'API missing')
	env.C_TradeSkillUI.GetProfessionInfoByRecipeID = function(recipeId)
		return professions[recipeId]
	end
	t.eq(fresh:RecipeSchematic(100).isCooking, true, 'an unknown answer is asked again')
end)

t.test('the legacy tradeskill list widens the yield range (cooking bonus)', function()
	local game = FakeGame.new({ now = 1000000 })
	local env = game.env
	game.schematics[100] = { outputItemID = FEAST, quantityMin = 1, quantityMax = 1, reagentSlotSchematics = {} }
	game.schematics[200] = { outputItemID = BOLT, quantityMin = 2, quantityMax = 2, reagentSlotSchematics = {} }
	local legacy = {
		{ link = '|cffffd000|Henchant:200|h[Bolt]|h|r', least = 2, most = 2 },
		{ link = '|cffffd000|Henchant:100|h[Feast]|h|r', least = 1, most = 3 },
	}
	env.GetNumTradeSkills = function()
		return #legacy
	end
	env.GetTradeSkillRecipeLink = function(index)
		return legacy[index] and legacy[index].link
	end
	env.GetTradeSkillNumMade = function(index)
		return legacy[index].least, legacy[index].most
	end
	local wow = ns.Wow.create(env)
	t.same(wow:LegacyRecipeIndexes(), { [200] = 1, [100] = 2 })
	local feast = wow:RecipeSchematic(100)
	t.eq(feast.quantity, 1)
	t.eq(feast.quantityMax, 1, 'the schematic most')
	t.eq(feast.legacyMax, 3, 'the legacy most')
	t.eq(wow:RecipeSchematic(200).legacyMax, nil, 'no higher than the schematic: none')
	t.eq(wow:RecipeSchematic(100, {}).legacyMax, nil, 'a caller passes the indexes it read, none here')
	game.schematics[300] = { outputItemID = SHIRT, quantityMin = 1, quantityMax = 1, reagentSlotSchematics = {} }
	t.eq(wow:RecipeSchematic(300).legacyMax, nil, 'not in the list')
	game.schematics[100] = { outputItemID = FEAST, quantityMin = 1, quantityMax = 4, reagentSlotSchematics = {} }
	t.eq(wow:RecipeSchematic(100).legacyMax, nil, 'the schematic is wider')
	game.schematics[100] = { outputItemID = FEAST, reagentSlotSchematics = {} }
	t.eq(wow:RecipeSchematic(100).quantity, 1, 'no quantityMin: 1, never the legacy least')
	legacy[2].least = 2
	t.eq(wow:RecipeSchematic(100).quantity, 1, 'counting no crits stays as before')
	env.GetTradeSkillNumMade = function()
		error('client error')
	end
	t.eq(wow:RecipeSchematic(100).legacyMax, nil, 'under a guard')
	env.GetNumTradeSkills = nil
	t.same(wow:LegacyRecipeIndexes(), {}, 'no legacy list')
end)

t.test('the Master Chef rank is read from the legacy Professions tree', function()
	local game = FakeGame.new({ now = 1000000 })
	local wow = ns.Wow.create(game.env)
	for _, rank in ipairs({ 0, 3, 5 }) do
		game.env.C_Traits = masterChefTraits(rank)
		t.eq(wow:LegacyProfessionRank(MASTER_CHEF_NODE_ID), rank)
	end
	game.env.C_Traits = masterChefTraits(6)
	t.eq(wow:LegacyProfessionRank(MASTER_CHEF_NODE_ID), nil, 'above maxRanks')
	t.eq(wow:LegacyProfessionRank(nil), nil)
	game.env.C_Traits = nil
	t.eq(wow:LegacyProfessionRank(MASTER_CHEF_NODE_ID), nil)
end)

t.group('crafting crits setting')

t.test('Count crafting crits is on by default and off drops the yield line', function()
	local game, addon, form, frame = startCooking(2)
	local module = addon.host.Module('crafting')
	t.eq(module:Setting('countCrits'), true)
	local labels = {}
	for _, entry in ipairs(module.schema or {}) do
		labels[entry.key] = entry.label
	end
	t.eq(labels.countCrits, 'Count crafting crits')
	local text = panelText(game, form, frame)
	t.truthy(text:find('Yield 1 a craft, crit chance unknown', 1, true), 'rank 2, chance unmeasured')
	module:SetSetting('countCrits', false)
	t.eq(panelText(game, form, frame):find('Yield', 1, true), nil, 'off: the least yield, no line')
	t.same(addon.errors, {})
end)

t.test('a talent change reads the Master Chef rank again', function()
	local game, addon, form, frame = startCooking(2)
	t.truthy(panelText(game, form, frame):find('crit chance unknown', 1, true), 'rank 2')
	game.env.C_Traits = masterChefTraits(0)
	game:Fire('TRAIT_CONFIG_UPDATED')
	t.eq(panelText(game, form, frame):find('Yield', 1, true), nil, 'rank 0: nothing raises the yield')
	t.same(addon.errors, {})
end)
