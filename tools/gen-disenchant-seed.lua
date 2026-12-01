--[[
	gen-disenchant-seed: writes Data/DisenchantSeed.lua, what Haggler ships to tell whether an item
	can be disenchanted and what disenchanting it yields on average.

	The inputs are pinned (Gen.WAGO_BUILD, Gen.CMANGOS_COMMIT, Gen.CMANGOS_DUMP), and both headers
	name them. Moving to new inputs means changing the pins with them; the generator fails loudly
	when the dump's columns are not the ones it reads.

	From WoW: Forever's own DB2 tables, as wago.tools exports them for product wowf, build
	1.60.1.71037:
	  --brackets  ItemDisenchantLoot: the (class, quality, item level) brackets that can be
	              disenchanted. SkillRequired is 0 on every row, so no skill is kept.
	  --itemsparse ItemSparse: items carrying the no-disenchant flag (Flags_0 & 0x8000) at
	              Uncommon, Rare or Epic quality.
	From the CMaNGOS classic-db SQL dump (GPL-3.0) at commit 04bc476, Full_DB dump z2815:
	  --cmangos   disenchant_loot_template (result item, chance, group, count range) and
	              item_template (class, Quality, ItemLevel, DisenchantID).

	The yields are joined to Forever's brackets by (class, quality, item-level bracket), never by
	id: there is no sign CMaNGOS's DisenchantID matches ItemDisenchantLoot.ID. For each bracket the
	CMaNGOS table most of its items in that bracket use is taken (ties to the lowest id), and its
	share is printed. A bracket no CMaNGOS item falls in ships no yields.

	Loot chances follow the MaNGOS loot rules: rows of one group (groupid above 0) drop exactly
	one item, and a row with chance 0 there shares what the group's explicit chances leave, equally
	with the group's other zero rows; a row of group 0 rolls on its own chance. The count is
	uniform over mincount to maxcount.

	  curl -L -o ItemDisenchantLoot.csv 'https://wago.tools/db2/ItemDisenchantLoot/csv?product=wowf'
	  curl -L -o ItemSparse.csv 'https://wago.tools/db2/ItemSparse/csv?product=wowf'
	  (both exports must show build 1.60.1.71037)
	  git clone https://github.com/cmangos/classic-db && git -C classic-db checkout 04bc476
	  (unpack its Full_DB dump z2815 to ClassicDB.sql)
	  luajit tools/gen-disenchant-seed.lua --brackets ItemDisenchantLoot.csv --itemsparse ItemSparse.csv \
	    --cmangos ClassicDB.sql --out Data/DisenchantSeed.lua

	Loaded with dofile, the file returns its functions for tests and runs nothing.
]]

local bit = require('bit')

local Gen = {}

-- ItemSparse.Flags_0: the item cannot be disenchanted (register A33, inferred).
Gen.NO_DISENCHANT_FLAG = 0x8000
-- Uncommon, Rare and Epic: the only qualities ItemDisenchantLoot holds.
Gen.QUALITIES = { [2] = true, [3] = true, [4] = true }
-- The inputs the seed is made from.
Gen.WAGO_BUILD = '1.60.1.71037'
Gen.CMANGOS_COMMIT = '04bc476'
Gen.CMANGOS_DUMP = 'z2815'
-- item_template columns, 1-based, in the dump's CREATE TABLE order, and the names they must have.
Gen.ITEM_COLUMNS = { entry = 1, class = 2, quality = 6, itemLevel = 14, disenchantId = 123 }
Gen.ITEM_COLUMN_NAMES =
	{ entry = 'entry', class = 'class', quality = 'Quality', itemLevel = 'ItemLevel', disenchantId = 'DisenchantID' }
-- disenchant_loot_template columns.
Gen.LOOT_COLUMNS = { entry = 1, item = 2, chance = 3, group = 4, minCount = 5, maxCount = 6 }
Gen.LOOT_COLUMN_NAMES = {
	entry = 'entry',
	item = 'item',
	chance = 'ChanceOrQuestChance',
	group = 'groupid',
	minCount = 'mincountOrRef',
	maxCount = 'maxcount',
}

-- Helpers live at the bottom of the file; declared here so they stay local.
local readFile, parseArgs, columnsOf, isWholePositive, insertRows, sortedKeys, formatNumber
local createTableColumns

local vendorGen = dofile((debug.getinfo(1, 'S').source:match('^@(.*[/\\])') or './') .. 'gen-vendor-seed.lua')

--- The brackets of an ItemDisenchantLoot CSV.
--- @param text string the CSV
--- @return table { { class, quality, minLevel, maxLevel }... } sorted by class, quality, minLevel
function Gen.readBrackets(text)
	local rows = vendorGen.parseCsv(text)
	local columns = columnsOf(rows[1], { 'Class', 'Quality', 'MinLevel', 'MaxLevel' }, 'ItemDisenchantLoot')
	local brackets = {}
	for index = 2, #rows do
		local row = rows[index]
		local bracket = {
			class = tonumber(row[columns.Class]),
			quality = tonumber(row[columns.Quality]),
			minLevel = tonumber(row[columns.MinLevel]),
			maxLevel = tonumber(row[columns.MaxLevel]),
		}
		if bracket.class and bracket.quality and bracket.minLevel and bracket.maxLevel then
			brackets[#brackets + 1] = bracket
		end
	end
	table.sort(brackets, function(a, b)
		if a.class ~= b.class then
			return a.class < b.class
		end
		if a.quality ~= b.quality then
			return a.quality < b.quality
		end
		return a.minLevel < b.minLevel
	end)
	return brackets
end

--- Uncommon to Epic items of an ItemSparse CSV that carry the no-disenchant flag.
--- @param text string the CSV
--- @return table { [itemId] = true }
function Gen.readNoDisenchant(text)
	local rows = vendorGen.parseCsv(text)
	local columns = columnsOf(rows[1], { 'ID', 'Flags_0', 'OverallQualityID' }, 'ItemSparse')
	local ids = {}
	for index = 2, #rows do
		local row = rows[index]
		local itemId = tonumber(row[columns.ID])
		local flags = tonumber(row[columns.Flags_0])
		local quality = tonumber(row[columns.OverallQualityID])
		if isWholePositive(itemId) and flags and Gen.QUALITIES[quality] then
			if bit.band(flags, Gen.NO_DISENCHANT_FLAG) ~= 0 then
				ids[itemId] = true
			end
		end
	end
	return ids
end

--- The rows of every INSERT INTO `tableName` of a SQL dump, as field lists.
--- @param text string the dump
--- @param tableName string
--- @return table { { field... }... }
function Gen.sqlRows(text, tableName)
	local rows = {}
	local marker = 'INSERT INTO `' .. tableName .. '` VALUES '
	local from = 1
	while true do
		local start, stop = text:find(marker, from, true)
		if not start then
			return rows
		end
		from = insertRows(text, stop + 1, rows)
	end
end

--- Raises an error unless the dump's CREATE TABLE gives each read column the expected name: a
--- dump from another commit may order item_template differently, and reading it by position
--- would join the wrong fields without a word.
--- @param text string the dump
--- @param tableName string
--- @param positions table { [key] = 1-based column }
--- @param names table { [key] = column name }
function Gen.checkColumns(text, tableName, positions, names)
	local columns = createTableColumns(text, tableName)
	if #columns == 0 then
		error(tableName .. ': no CREATE TABLE in the dump; is it the pinned CMaNGOS ' .. Gen.CMANGOS_COMMIT .. '?')
	end
	for _, key in ipairs(sortedKeys(positions)) do
		local actual = columns[positions[key]]
		if actual ~= names[key] then
			error(
				string.format(
					'%s: column %d is %s, expected %s; the dump does not match CMaNGOS %s',
					tableName,
					positions[key],
					tostring(actual),
					names[key],
					Gen.CMANGOS_COMMIT
				)
			)
		end
	end
end

--- CMaNGOS's disenchant tables: the loot rows per entry and, per disenchantable item, its class,
--- quality, item level and entry. Checks the column names first (Gen.checkColumns).
--- @param text string the dump
--- @return table { loot = { [entry] = { { item, chance, group, minCount, maxCount }... } },
---   items = { { class, quality, itemLevel, disenchantId }... } }
function Gen.readCmangos(text)
	Gen.checkColumns(text, 'disenchant_loot_template', Gen.LOOT_COLUMNS, Gen.LOOT_COLUMN_NAMES)
	Gen.checkColumns(text, 'item_template', Gen.ITEM_COLUMNS, Gen.ITEM_COLUMN_NAMES)
	local loot = {}
	local lootColumns = Gen.LOOT_COLUMNS
	for _, row in ipairs(Gen.sqlRows(text, 'disenchant_loot_template')) do
		local entry = tonumber(row[lootColumns.entry])
		local minCount = tonumber(row[lootColumns.minCount])
		-- A negative mincount names a reference table; the disenchant tables use none.
		if isWholePositive(entry) and minCount and minCount > 0 then
			loot[entry] = loot[entry] or {}
			table.insert(loot[entry], {
				item = tonumber(row[lootColumns.item]),
				chance = tonumber(row[lootColumns.chance]) or 0,
				group = tonumber(row[lootColumns.group]) or 0,
				minCount = minCount,
				maxCount = math.max(minCount, tonumber(row[lootColumns.maxCount]) or minCount),
			})
		end
	end
	local items = {}
	local itemColumns = Gen.ITEM_COLUMNS
	for _, row in ipairs(Gen.sqlRows(text, 'item_template')) do
		local disenchantId = tonumber(row[itemColumns.disenchantId])
		if isWholePositive(disenchantId) then
			items[#items + 1] = {
				class = tonumber(row[itemColumns.class]),
				quality = tonumber(row[itemColumns.quality]),
				itemLevel = tonumber(row[itemColumns.itemLevel]),
				disenchantId = disenchantId,
			}
		end
	end
	return { loot = loot, items = items }
end

--- Each loot row's chance in percent, with a grouped zero chance given its share of what the
--- group's explicit chances leave. Rows that can never drop are left out.
--- @param rows table { { item, chance, group, minCount, maxCount }... }
--- @return table { { itemId, chance, minCount, maxCount }... } sorted by item id
function Gen.resolveChances(rows)
	local explicitByGroup, zerosByGroup = {}, {}
	for _, row in ipairs(rows) do
		if row.group > 0 then
			if row.chance > 0 then
				explicitByGroup[row.group] = (explicitByGroup[row.group] or 0) + row.chance
			else
				zerosByGroup[row.group] = (zerosByGroup[row.group] or 0) + 1
			end
		end
	end
	local yields = {}
	for _, row in ipairs(rows) do
		local chance = row.chance
		if row.group > 0 and chance == 0 then
			chance = math.max(0, 100 - (explicitByGroup[row.group] or 0)) / zerosByGroup[row.group]
		end
		if chance > 0 and isWholePositive(row.item) then
			yields[#yields + 1] =
				{ itemId = row.item, chance = chance, minCount = row.minCount, maxCount = row.maxCount }
		end
	end
	table.sort(yields, function(a, b)
		return a.itemId < b.itemId
	end)
	return yields
end

--- Joins CMaNGOS's tables to Forever's brackets by class, quality and item level.
--- @param brackets table Gen.readBrackets
--- @param cmangos table Gen.readCmangos
--- @return table { { class, quality, minLevel, maxLevel, yields, entry?, share? }... }
function Gen.join(brackets, cmangos)
	local joined = {}
	for _, bracket in ipairs(brackets) do
		local counts, total = {}, 0
		for _, item in ipairs(cmangos.items) do
			local isInBracket = item.class == bracket.class
				and item.quality == bracket.quality
				and item.itemLevel >= bracket.minLevel
				and item.itemLevel <= bracket.maxLevel
			if isInBracket then
				counts[item.disenchantId] = (counts[item.disenchantId] or 0) + 1
				total = total + 1
			end
		end
		local entry
		for _, id in ipairs(sortedKeys(counts)) do
			if entry == nil or counts[id] > counts[entry] then
				entry = id
			end
		end
		joined[#joined + 1] = {
			class = bracket.class,
			quality = bracket.quality,
			minLevel = bracket.minLevel,
			maxLevel = bracket.maxLevel,
			entry = entry,
			share = entry and counts[entry] / total or nil,
			yields = entry and Gen.resolveChances(cmangos.loot[entry] or {}) or {},
		}
	end
	return joined
end

--- The Lua source of Data/DisenchantSeed.lua.
--- @param joined table Gen.join
--- @param noDisenchant table Gen.readNoDisenchant
--- @param meta table { build, date }
--- @return string
function Gen.render(joined, noDisenchant, meta)
	if type(meta.build) ~= 'string' or meta.build == '' then
		error('render: a build is required')
	end
	if type(meta.cmangosCommit) ~= 'string' or meta.cmangosCommit == '' then
		error('render: a CMaNGOS commit is required')
	end
	local lines = {
		'--[[',
		'\tData/DisenchantSeed.lua: generated by tools/gen-disenchant-seed.lua; never edit by hand.',
		'\tWhich items can be disenchanted and what disenchanting yields on average.',
		'',
		'\t  brackets = { { class, quality, minLevel, maxLevel, yields }... }   item level, inclusive',
		'\t  yields   = { { itemId, chance, minCount, maxCount }... }   chance in percent a cast',
		'\t  noDisenchant[itemId] = true   carries the no-disenchant flag',
		'',
		'\tSources:',
		"\t  brackets and noDisenchant: WoW: Forever's DB2 ItemDisenchantLoot and ItemSparse",
		'\t    (Flags_0 & 0x8000), wago.tools, product wowf, build ' .. meta.build .. ';',
		'\t  yields: CMaNGOS classic-db commit '
			.. meta.cmangosCommit
			.. (meta.cmangosDump and (', dump ' .. meta.cmangosDump) or '')
			.. ', disenchant_loot_template (GPL-3.0, see',
		'\t    Data/LICENSE-CMaNGOS-classic-db-GPL-3.0.md), joined by class, quality and item-level',
		'\t    bracket. Classic emulation data: an estimate for Forever, not a measurement.',
		'\tGenerated ' .. (meta.date or '?') .. '. Regenerate: see the header of tools/gen-disenchant-seed.lua.',
		']]',
		'local _, ns = ...',
		'',
		'ns.DisenchantSeed = {',
		string.format("\tbuild = '%s',", meta.build),
		string.format("\tgeneratedAt = '%s',", meta.date or ''),
		'\tbrackets = {',
	}
	for _, bracket in ipairs(joined) do
		local yields = {}
		for _, yield in ipairs(bracket.yields) do
			yields[#yields + 1] = string.format(
				'{ %d, %s, %d, %d }',
				yield.itemId,
				formatNumber(yield.chance),
				yield.minCount,
				yield.maxCount
			)
		end
		lines[#lines + 1] = string.format(
			'\t\t{ %d, %d, %d, %d, %s },',
			bracket.class,
			bracket.quality,
			bracket.minLevel,
			bracket.maxLevel,
			#yields > 0 and '{ ' .. table.concat(yields, ', ') .. ' }' or '{}'
		)
	end
	lines[#lines + 1] = '\t},'
	lines[#lines + 1] = '\tnoDisenchant = {'
	for _, itemId in ipairs(sortedKeys(noDisenchant)) do
		lines[#lines + 1] = string.format('\t\t[%d] = true,', itemId)
	end
	lines[#lines + 1] = '\t},'
	lines[#lines + 1] = '}'
	return table.concat(lines, '\n') .. '\n'
end

--- Runs the generator from the command line.
--- @param args table the script's arguments
function Gen.main(args)
	local options = parseArgs(args)
	if not (options.brackets and options.itemsparse and options.cmangos) then
		io.stderr:write('usage: luajit tools/gen-disenchant-seed.lua --brackets FILE --itemsparse FILE\n')
		io.stderr:write('       --cmangos FILE [--date YYYY-MM-DD] [--out FILE]\n')
		os.exit(2)
	end
	local joined = Gen.join(Gen.readBrackets(readFile(options.brackets)), Gen.readCmangos(readFile(options.cmangos)))
	local noDisenchant = Gen.readNoDisenchant(readFile(options.itemsparse))
	local meta = {
		build = Gen.WAGO_BUILD,
		cmangosCommit = Gen.CMANGOS_COMMIT,
		cmangosDump = Gen.CMANGOS_DUMP,
		date = options.date or os.date('!%Y-%m-%d'),
	}
	local source = Gen.render(joined, noDisenchant, meta)
	if options.out then
		local file = assert(io.open(options.out, 'wb'))
		file:write(source)
		file:close()
	else
		io.write(source)
	end
	for _, bracket in ipairs(joined) do
		io.stderr:write(
			string.format(
				'class %d quality %d %d-%d: entry %s, share %s\n',
				bracket.class,
				bracket.quality,
				bracket.minLevel,
				bracket.maxLevel,
				tostring(bracket.entry or 'none'),
				bracket.share and string.format('%.0f%%', bracket.share * 100) or '-'
			)
		)
	end
	io.stderr:write(string.format('%d brackets, %d no-disenchant items\n', #joined, #sortedKeys(noDisenchant)))
end

-- Helpers ---------------------------------------------------------------------------------

function readFile(path)
	local file = assert(io.open(path, 'rb'))
	local text = file:read('*a')
	file:close()
	return text
end

function parseArgs(args)
	local options = {}
	local index = 1
	while args[index] do
		local name = args[index]:match('^%-%-([%w]+)$')
		if not name or args[index + 1] == nil then
			error('bad argument ' .. tostring(args[index]))
		end
		options[name] = args[index + 1]
		index = index + 2
	end
	return options
end

-- The index of each named column; a missing one is an error naming the table.
function columnsOf(header, names, tableName)
	if not header then
		error(tableName .. ': the file is empty')
	end
	local columns = {}
	for index, name in ipairs(header) do
		columns[name] = index
	end
	for _, name in ipairs(names) do
		if not columns[name] then
			error(tableName .. ': no ' .. name .. ' column')
		end
	end
	return columns
end

-- The column names of a dump's CREATE TABLE `tableName`, in order; empty when there is none.
function createTableColumns(text, tableName)
	local start = text:find('CREATE TABLE `' .. tableName .. '` (', 1, true)
	if not start then
		return {}
	end
	local stop = text:find('\n)', start, true) or #text
	local columns = {}
	for name in text:sub(start, stop):gmatch('\n%s+`([^`]+)`') do
		columns[#columns + 1] = name
	end
	return columns
end

function isWholePositive(value)
	return type(value) == 'number' and value > 0 and value < math.huge and value % 1 == 0
end

-- Reads the value tuples of one INSERT from `from` up to its closing ';', appending each as a
-- field list. Quoted strings may hold commas, parentheses and backslash escapes. Returns where
-- the statement ends.
function insertRows(text, from, rows)
	local index, length = from, #text
	local fields, field, isQuoted, isInTuple = nil, {}, false, false
	while index <= length do
		local char = text:sub(index, index)
		if isQuoted then
			if char == '\\' then
				field[#field + 1] = text:sub(index + 1, index + 1)
				index = index + 1
			elseif char == "'" then
				isQuoted = false
			else
				local runEnd = text:find("[\\']", index) or (length + 1)
				field[#field + 1] = text:sub(index, runEnd - 1)
				index = runEnd - 1
			end
		elseif char == "'" then
			isQuoted = true
		elseif char == '(' and not isInTuple then
			fields, field, isInTuple = {}, {}, true
		elseif char == ')' and isInTuple then
			fields[#fields + 1] = table.concat(field)
			rows[#rows + 1] = fields
			isInTuple = false
		elseif char == ',' and isInTuple then
			fields[#fields + 1] = table.concat(field)
			field = {}
		elseif char == ';' and not isInTuple then
			return index + 1
		elseif isInTuple then
			local runEnd = text:find("[',()]", index) or (length + 1)
			field[#field + 1] = text:sub(index, runEnd - 1)
			index = runEnd - 1
		end
		index = index + 1
	end
	return index
end

function sortedKeys(map)
	local keys = {}
	for key in pairs(map) do
		keys[#keys + 1] = key
	end
	table.sort(keys)
	return keys
end

-- A chance with no trailing zeros: 75, 0.5, 33.333333.
function formatNumber(value)
	if value % 1 == 0 then
		return string.format('%d', value)
	end
	return (string.format('%.6f', value):gsub('0+$', ''))
end

if type(arg) == 'table' and type(arg[0]) == 'string' and arg[0]:match('gen%-disenchant%-seed%.lua$') then
	Gen.main(arg)
end

return Gen
