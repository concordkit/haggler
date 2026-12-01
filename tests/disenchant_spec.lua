local t = ...

local ns = t.loadAddon()
local Disenchant = ns.Disenchant

local WEAPON, ARMOUR, CONSUMABLE = 2, 4, 0
local UNCOMMON, RARE, EPIC, COMMON, LEGENDARY = 2, 3, 4, 1, 5
-- An enchanter's wand: a Rare weapon the client flags as not disenchantable.
local LESSER_MAGIC_WAND = 11287

-- A small seed: armour Uncommon 5-15 and 16-20, weapon Epic 40-45, weapon Rare 5-15 with no
-- yields known.
local SEED = {
	brackets = {
		{ ARMOUR, UNCOMMON, 5, 15, { { 10940, 80, 1, 2 }, { 10938, 20, 1, 2 } } },
		{ ARMOUR, UNCOMMON, 16, 20, { { 10939, 75, 1, 2 } } },
		{ WEAPON, EPIC, 40, 45, { { 20725, 100, 1, 2 } } },
		{ WEAPON, RARE, 5, 15, {} },
	},
	noDisenchant = { [900] = true },
}

local function facts(classId, quality, itemLevel)
	return { classId = classId, quality = quality, itemLevel = itemLevel }
end

local function isDisenchantable(itemId, classId, quality, itemLevel)
	return Disenchant.isDisenchantable(itemId, facts(classId, quality, itemLevel), SEED)
end

t.group('disenchant: which items can be disenchanted (A33)')

t.test('only weapons and armour', function()
	t.eq(isDisenchantable(1, ARMOUR, UNCOMMON, 10), true)
	t.eq(isDisenchantable(1, CONSUMABLE, UNCOMMON, 10), false)
	t.eq(isDisenchantable(1, nil, UNCOMMON, 10), false)
end)

t.test('only Uncommon, Rare and Epic', function()
	t.eq(isDisenchantable(1, ARMOUR, COMMON, 10), false)
	t.eq(isDisenchantable(1, ARMOUR, LEGENDARY, 10), false)
	t.eq(isDisenchantable(1, ARMOUR, nil, 10), false, 'quality not cached yet')
end)

t.test('Epic only from item level 40, whatever the seed holds', function()
	local loose = { brackets = { { WEAPON, EPIC, 30, 45, { { 20725, 100, 1, 1 } } } }, noDisenchant = {} }
	t.eq(Disenchant.isDisenchantable(1, facts(WEAPON, EPIC, 39), loose), false)
	t.eq(Disenchant.isDisenchantable(1, facts(WEAPON, EPIC, 40), loose), true)
	t.eq(isDisenchantable(1, WEAPON, EPIC, 39), false)
	t.eq(isDisenchantable(1, WEAPON, EPIC, 40), true)
end)

t.test('the item level falls in a bracket, both edges inclusive', function()
	t.eq(isDisenchantable(1, ARMOUR, UNCOMMON, 4), false)
	t.eq(isDisenchantable(1, ARMOUR, UNCOMMON, 5), true)
	t.eq(isDisenchantable(1, ARMOUR, UNCOMMON, 15), true)
	t.eq(Disenchant.bracketOf(facts(ARMOUR, UNCOMMON, 15), SEED).maxLevel, 15)
	t.eq(Disenchant.bracketOf(facts(ARMOUR, UNCOMMON, 16), SEED).minLevel, 16)
	t.eq(isDisenchantable(1, ARMOUR, UNCOMMON, 20), true)
	t.eq(isDisenchantable(1, ARMOUR, UNCOMMON, 21), false)
	t.eq(isDisenchantable(1, ARMOUR, UNCOMMON, nil), false, 'no item level')
	t.eq(isDisenchantable(1, ARMOUR, UNCOMMON, 10.5), false, 'not a whole level')
end)

t.test('a flagged item never, even in a bracket', function()
	t.eq(isDisenchantable(900, ARMOUR, UNCOMMON, 10), false)
	t.eq(Disenchant.bracketOf(facts(ARMOUR, UNCOMMON, 10), SEED) ~= nil, true, 'its bracket exists')
end)

t.test('no facts, no item id: never', function()
	t.eq(Disenchant.isDisenchantable(1, nil, SEED), false)
	t.eq(Disenchant.isDisenchantable(nil, facts(ARMOUR, UNCOMMON, 10), SEED), false)
end)

t.group('disenchant: the bundled seed')

t.test('the seed covers both classes and every quality, with the enchanter wand flagged', function()
	local seed = ns.DisenchantSeed
	t.eq(seed.build, '1.60.1.71037')
	t.eq(#seed.brackets, 54)
	t.eq(seed.noDisenchant[LESSER_MAGIC_WAND], true)
	t.eq(Disenchant.isDisenchantable(LESSER_MAGIC_WAND, facts(WEAPON, RARE, 13)), false)
end)

t.test('the bracket join: weapons lean to essence, armour to dust', function()
	local weapon = Disenchant.bracketOf(facts(WEAPON, UNCOMMON, 10))
	local armour = Disenchant.bracketOf(facts(ARMOUR, UNCOMMON, 10))
	local function chanceOf(bracket, itemId)
		for _, yield in ipairs(bracket.yields) do
			if yield.itemId == itemId then
				return yield.chance
			end
		end
	end
	-- Lesser Magic Essence 10938, Strange Dust 10940.
	t.eq(chanceOf(weapon, 10938), 80)
	t.eq(chanceOf(weapon, 10940), 20)
	t.eq(chanceOf(armour, 10938), 20, 'a zero chance in a group takes what is left')
	t.eq(chanceOf(armour, 10940), 80)
	t.eq(#Disenchant.bracketOf(facts(ARMOUR, RARE, 10)).yields, 0, 'no CMaNGOS item there')
	local epic = Disenchant.bracketOf(facts(WEAPON, EPIC, 65))
	t.same(epic.yields, { { itemId = 20725, chance = 100, minCount = 1, maxCount = 2 } })
end)

t.test('every bracket of the seed holds chances that add to at most 100 a group', function()
	for _, row in ipairs(ns.DisenchantSeed.brackets) do
		local total = 0
		for _, yield in ipairs(row[5]) do
			t.truthy(yield[2] > 0 and yield[3] >= 1 and yield[4] >= yield[3], 'a sane yield')
			total = total + yield[2]
		end
		t.truthy(total <= 100.0001, row[1] .. '/' .. row[2] .. '/' .. row[3] .. ': ' .. total)
	end
end)

t.group('disenchant: the expected value')

local ARMOUR_LOW = Disenchant.bracketOf(facts(ARMOUR, UNCOMMON, 10), SEED)

t.test('chance x mean count x price, after the cut, rounded down once for the stack', function()
	local priced = { [10940] = 100, [10938] = 1000 }
	local estimate = Disenchant.estimate(ARMOUR_LOW, function(itemId)
		return priced[itemId]
	end, 3)
	-- A unit: 0.8 x 1.5 x 100 + 0.2 x 1.5 x 1000 = 420; three: 1260, after the cut 1197.
	t.eq(estimate.copper, 1197)
	t.same(estimate.missing, {})
	t.eq(
		Disenchant.estimate(ARMOUR_LOW, function(itemId)
			return priced[itemId]
		end).copper,
		399,
		'one item by default'
	)
end)

t.test('a result with no price adds nothing and is named', function()
	local estimate = Disenchant.estimate(ARMOUR_LOW, function(itemId)
		return itemId == 10940 and 100 or nil
	end, 1)
	-- 0.8 x 1.5 x 100 = 120, after the cut 114.
	t.eq(estimate.copper, 114)
	t.same(estimate.missing, { 10938 })
end)

t.test('no priced result at all: no value', function()
	local estimate = Disenchant.estimate(ARMOUR_LOW, function()
		return nil
	end, 4)
	t.eq(estimate.copper, nil)
	t.same(estimate.missing, { 10940, 10938 })
	local empty = Disenchant.estimate(Disenchant.bracketOf(facts(WEAPON, RARE, 10), SEED), function()
		return 100
	end, 1)
	t.eq(empty.copper, nil, 'a bracket with no yields')
	t.raises(function()
		Disenchant.estimate(nil, function() end)
	end, 'needs a bracket')
end)

t.group('disenchant: the generator')

local Gen = dofile('tools/gen-disenchant-seed.lua')

t.test('a grouped zero chance shares what the group leaves; group 0 rolls on its own', function()
	local yields = Gen.resolveChances({
		{ item = 10940, chance = 0, group = 1, minCount = 1, maxCount = 2 },
		{ item = 10938, chance = 80, group = 1, minCount = 1, maxCount = 2 },
		{ item = 11084, chance = 0, group = 2, minCount = 1, maxCount = 1 },
		{ item = 11083, chance = 0, group = 2, minCount = 1, maxCount = 1 },
		{ item = 20725, chance = 0.5, group = 0, minCount = 1, maxCount = 1 },
		{ item = 14344, chance = 0, group = 0, minCount = 1, maxCount = 1 },
	})
	t.same(yields, {
		{ itemId = 10938, chance = 80, minCount = 1, maxCount = 2 },
		{ itemId = 10940, chance = 20, minCount = 1, maxCount = 2 },
		{ itemId = 11083, chance = 50, minCount = 1, maxCount = 1 },
		{ itemId = 11084, chance = 50, minCount = 1, maxCount = 1 },
		{ itemId = 20725, chance = 0.5, minCount = 1, maxCount = 1 },
	})
end)

t.test('the join is by class, quality and level, never by id; the majority table wins', function()
	local brackets = Gen.readBrackets(table.concat({
		'ID,Subclass,Quality,MinLevel,MaxLevel,SkillRequired,ExpansionID,Class',
		'7,0,2,5,15,0,0,4',
		'1,0,2,16,20,0,0,4',
		'9,0,3,5,15,0,0,4',
	}, '\n'))
	local cmangos = {
		loot = {
			[1] = { { item = 10940, chance = 100, group = 0, minCount = 1, maxCount = 2 } },
			[2] = { { item = 10939, chance = 100, group = 0, minCount = 1, maxCount = 1 } },
			[3] = { { item = 10998, chance = 100, group = 0, minCount = 1, maxCount = 1 } },
		},
		items = {
			{ class = 4, quality = 2, itemLevel = 10, disenchantId = 1 },
			{ class = 4, quality = 2, itemLevel = 12, disenchantId = 1 },
			{ class = 4, quality = 2, itemLevel = 15, disenchantId = 3 },
			{ class = 4, quality = 2, itemLevel = 16, disenchantId = 2 },
			{ class = 2, quality = 2, itemLevel = 10, disenchantId = 3 },
		},
	}
	local joined = Gen.join(brackets, cmangos)
	t.eq(joined[1].minLevel, 5)
	t.eq(joined[1].entry, 1, 'two of three items')
	t.eq(joined[1].yields[1].itemId, 10940)
	t.eq(joined[2].entry, 2, 'DB2 id 1 does not mean CMaNGOS entry 1')
	t.eq(joined[3].entry, nil)
	t.same(joined[3].yields, {})
end)

-- The CREATE TABLEs of the pinned dump, cut to the columns the generator reads.
local function createTables(itemColumns)
	local item = { '  `entry` mediumint,', '  `class` tinyint,' }
	for index = 3, 123 do
		item[#item + 1] = string.format('  `%s` int,', itemColumns[index] or ('c' .. index))
	end
	return 'CREATE TABLE `disenchant_loot_template` (\n  `entry` mediumint,\n  `item` mediumint,\n'
		.. '  `ChanceOrQuestChance` float,\n  `groupid` tinyint,\n  `mincountOrRef` mediumint,\n'
		.. '  `maxcount` tinyint,\n  PRIMARY KEY (`entry`,`item`)\n) ENGINE=MyISAM;\n'
		.. 'CREATE TABLE `item_template` (\n'
		.. table.concat(item, '\n')
		.. '\n  PRIMARY KEY (`entry`)\n) ENGINE=MyISAM;\n'
end

local PINNED_ITEM_COLUMNS = { [6] = 'Quality', [14] = 'ItemLevel', [123] = 'DisenchantID' }

t.test('SQL tuples keep quoted commas, parentheses and escapes inside one field', function()
	local sql = createTables(PINNED_ITEM_COLUMNS)
		.. "INSERT INTO `disenchant_loot_template` VALUES (1,10940,80,1,1,2,0,'Dust, (x) it\\'s'),"
		.. "(1,10938,0,1,1,2,0,'');\nINSERT INTO `other` VALUES (9,9);\n"
		.. "INSERT INTO `disenchant_loot_template` VALUES (2,10939,100,0,1,1,0,'a;b');"
	local rows = Gen.sqlRows(sql, 'disenchant_loot_template')
	t.eq(#rows, 3)
	t.eq(rows[1][8], "Dust, (x) it's")
	t.eq(rows[3][8], 'a;b')
	t.eq(Gen.readCmangos(sql).loot[1][2].item, 10938)
end)

t.test('a dump whose columns are not the pinned ones fails loudly', function()
	local moved = { [6] = 'Quality', [14] = 'ItemLevel', [123] = 'FoodType' }
	t.raises(function()
		Gen.readCmangos(createTables(moved))
	end, 'column 123 is FoodType, expected DisenchantID')
	t.raises(function()
		Gen.readCmangos('INSERT INTO `item_template` VALUES (1,2);')
	end, 'no CREATE TABLE')
	t.eq(#Gen.readCmangos(createTables(PINNED_ITEM_COLUMNS)).items, 0, 'the pinned columns pass')
end)

t.test('the no-disenchant set: the flag at Uncommon to Epic only', function()
	local ids = Gen.readNoDisenchant(table.concat({
		'ID,Flags_0,OverallQualityID',
		'11287,32768,3',
		'11288,32769,2',
		'500,32768,1',
		'501,16384,2',
	}, '\n'))
	t.same(ids, { [11287] = true, [11288] = true })
end)

t.test('the generated file names its sources and loads as the seed', function()
	local source = Gen.render(
		{
			{
				class = 4,
				quality = 2,
				minLevel = 5,
				maxLevel = 15,
				yields = { { itemId = 10940, chance = 80, minCount = 1, maxCount = 2 } },
			},
			{ class = 4, quality = 3, minLevel = 5, maxLevel = 15, yields = {} },
		},
		{ [11287] = true },
		{ build = '1.60.1.71037', cmangosCommit = '04bc476', cmangosDump = 'z2815', date = '2026-12-01' }
	)
	t.truthy(source:find('ItemDisenchantLoot', 1, true))
	t.truthy(source:find('build 1.60.1.71037', 1, true))
	t.truthy(source:find('CMaNGOS classic-db commit 04bc476, dump z2815, disenchant_loot_template', 1, true))
	t.truthy(source:find('LICENSE-CMaNGOS-classic-db-GPL-3.0.md', 1, true))
	local loaded = {}
	assert(loadstring(source))(nil, loaded)
	t.same(loaded.DisenchantSeed.brackets[1], { 4, 2, 5, 15, { { 10940, 80, 1, 2 } } })
	t.same(loaded.DisenchantSeed.brackets[2][5], {})
	t.eq(loaded.DisenchantSeed.noDisenchant[11287], true)
	t.raises(function()
		Gen.render({}, {}, {})
	end, 'build is required')
	t.raises(function()
		Gen.render({}, {}, { build = '1.60.1.71037' })
	end, 'CMaNGOS commit is required')
	t.eq(Gen.WAGO_BUILD, '1.60.1.71037')
	t.eq(Gen.CMANGOS_COMMIT, '04bc476')
end)
