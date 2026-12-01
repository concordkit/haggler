local t = ...
local FakeGame = require('tests.fake_game')

-- H13: Small Silk Pack (item 4245) as the user hovered it on 2026-12-01, from their saved data:
-- the Minimum rule (their default), a fresh passive scan with the lowest listing at 21s, a vendor
-- that pays 20s, and an AHledger table 20 days old whose 7- and 30-day medians read 50s 43c.
local SMALL_SILK_PACK = 4245
local MARKET = 'forever/normal/horde/eu'
local NOW = 1796155527
local TABLE_UPDATED = 1794359918
-- AHledger's row: median, min buyout, quantity, 7- and 30-day median, 30-day low and high, sold a day.
local AHLEDGER_ROWS = { [SMALL_SILK_PACK] = { 3700, 2700, 870, 5043, 5043, 2500, 19000, 3490 } }
-- The scan's packed entry for the item, as saved.
local PACKED_SCAN_ENTRY = '566,1,1;2100:36,2129:4,2142:28,2145:23,2149:8,2150:34,2167:3,2168:47,2169:3,'
	.. '2170:17,2200:6,2222:36,2223:33,2224:6,2247:14,2248:21,2249:28,2250:14,2300:77,2400:55,2500:28,'
	.. '2800:15,3000:4,3020:3,3298:7,4000:10,16985:1,3000000:5'
local VENDOR_PAYS = 2000
-- Haggler's own sales count for the item over the saved days: 1083 of 1646 vanished units were
-- listed at no profit (21s nets 19s 95c, under the vendor's 20s), which makes the price low.
local SCAN_DAYS = {
	[20776] = { scans = 3, hours = 1.4808333333333, items = { [SMALL_SILK_PACK] = { noProfit = 82 } } },
	[20778] = { scans = 2, hours = 2.2797222222222, items = { [SMALL_SILK_PACK] = { noProfit = 122, sold = 118 } } },
	[20779] = { scans = 5, hours = 9.7077777777778, items = { [SMALL_SILK_PACK] = { noProfit = 452, sold = 136 } } },
	[20781] = { scans = 1, hours = 1.4269444444444, items = { [SMALL_SILK_PACK] = { noProfit = 4, sold = 11 } } },
	[20782] = { scans = 3, hours = 9.2786111111111, items = { [SMALL_SILK_PACK] = { noProfit = 145, sold = 147 } } },
	[20785] = { scans = 6, hours = 7.7038888888889, items = { [SMALL_SILK_PACK] = { noProfit = 246, sold = 99 } } },
	[20786] = { scans = 2, hours = 3.2175, items = { [SMALL_SILK_PACK] = { noProfit = 32, sold = 52 } } },
}

local ns = t.loadAddon()
local theme = ns.Theme.new(ns.Tokens)
local icons = ns.IconSet.new({ theme = theme })

local function newPrices()
	local store = assert(ns.Store.open({}, {}))
	local market = store:Market(MARKET)
	market.scan = { at = NOW - 600, isPacked = true, items = { [SMALL_SILK_PACK] = PACKED_SCAN_ENTRY } }
	market.scanDays = SCAN_DAYS
	local api = FakeGame.newAHledgerAPI({ market = MARKET, updated = TABLE_UPDATED, rows = AHLEDGER_ROWS })
	local prices = ns.PriceService.new({
		now = function()
			return NOW
		end,
		store = store,
		priceSource = ns.PriceData.newAHledgerSource(function()
			return api
		end),
		marketKey = function()
			return MARKET
		end,
		itemInfo = function(itemId)
			return itemId == SMALL_SILK_PACK and { maxStack = 1, vendorPrice = VENDOR_PAYS } or nil
		end,
	})
	return prices, store
end

local function smallSilkPack()
	local prices, store = newPrices()
	local value = assert(ns.Value.new({ prices = prices, store = store }):Stack(SMALL_SILK_PACK, 1, {
		ruleId = 'minimum',
	}))
	local quote = prices:Quote(SMALL_SILK_PACK, { 'minimum' })
	return value, quote
end

t.group('sell net (H13)')

t.test('item 4245: the repro holds the saved figures', function()
	local value = smallSilkPack()
	t.eq(value.rulePrice.copper, 2099, 'Minimum posts 1c under the 21s listing')
	t.eq(value.vendorNet, VENDOR_PAYS)
	t.eq(value.confidence.level, 'low')
	t.eq(value.typicalPrice, 5043)
	t.eq(value.isMarketHistoryStale, true, 'the AHledger table is 20 days old')
end)

t.test('Rules.isStaleLow: past staleLowHours, from the settings when set; an unknown age is not', function()
	local hour = 3600
	t.eq(ns.Rules.isStaleLow(72 * hour), false, 'the default is 72 h, and 72 h is not past it')
	t.eq(ns.Rules.isStaleLow(72 * hour + 1), true)
	t.eq(ns.Rules.isStaleLow(10 * hour, { confidence = { staleLowHours = 8 } }), true, 'the setting')
	t.eq(ns.Rules.isStaleLow(nil), false)
	t.eq(ns.Rules.isStaleLow(0 / 0), false, 'NaN')
end)

t.test('item 4245: the vendor beats the 20s 99c post after the cut, so the Signal is Vendor', function()
	local value = smallSilkPack()
	local advice = ns.Advice.forItem(value, { canAuction = true })
	t.eq(advice and advice.decision, 'sell')
	t.eq(advice and advice.code, 'vendorBeatsBestAh')
end)

t.test('item 4245: the tooltip shows the Vendor Signal with the Vendor row lit', function()
	local value, quote = smallSilkPack()
	local advice = ns.Advice.forItem(value, { canAuction = true })
	local lines = ns.TooltipLines.build({
		quote = quote,
		stackCount = 1,
		theme = theme,
		icons = icons,
		advice = advice,
		isOwned = true,
		item = { canAuction = true },
	})
	local title, vendorRow, priceRow
	for index, line in ipairs(lines) do
		if line.left == 'Vendor' and lines[index + 1] and lines[index + 1].left == 'Price' then
			title, vendorRow, priceRow = lines[index - 1], line, lines[index + 1]
		end
	end
	t.eq(title and title.right, ns.Badges.decisionLabel('sell', icons), 'the Vendor Signal')
	t.same(vendorRow and vendorRow.rightColor, theme:Color('color.text.primary'), 'Vendor lit')
	t.same(priceRow and priceRow.rightColor, theme:Color('color.text.muted'), 'Price muted')
end)

-- A quote with the default rule at `copper` a unit and the Median rule beside it, both at `level`.
local function tooltipQuote(copper, level)
	local function price(unit)
		return {
			copper = unit,
			ageSeconds = 600,
			baseAgeSeconds = 600,
			source = 'scan',
			step = 1,
			confidence = { level = level, reasons = { { code = 'fewSales', level = level, text = 'few sales' } } },
			trace = { { kind = 'base', label = 'scan lowest', copper = unit } },
		}
	end
	return {
		prices = {
			{ ruleId = 'minimum', name = 'Minimum', isDefault = true, price = price(copper) },
			{ ruleId = 'median', name = 'Median', isDefault = false, price = price(copper + 100) },
		},
		facts = { lowestListed = copper + 1, lowestListedSource = 'scan', scanAge = 600, vendor = VENDOR_PAYS },
	}
end

local function tooltipRow(lines, label)
	for _, line in ipairs(lines) do
		if line.left == label then
			return line
		end
	end
	return nil
end

-- The Sell section's Price row: the line after its Vendor row.
local function sellPriceRow(lines)
	for index, line in ipairs(lines) do
		if line.left == 'Vendor' and lines[index + 1] and lines[index + 1].left == 'Price' then
			return lines[index + 1]
		end
	end
	return nil
end

local function buildTooltip(quote, stackCount, isDetail)
	return ns.TooltipLines.build({
		quote = quote,
		stackCount = stackCount,
		isDetail = isDetail,
		theme = theme,
		icons = icons,
		isOwned = true,
	})
end

local money = ns.TooltipLines.money
local LOW_ICON = icons:Inline('triangle-alert', 0, 'color.state.caution')

t.test('the Sell Price row shows what the sale brings in: the net after the 5% cut, no deposit', function()
	local one = sellPriceRow(buildTooltip(tooltipQuote(2099, 'high'), 1))
	t.eq(one and one.right, money(1994), 'one unit: 20s 99c nets 19s 94c')
	local stack = sellPriceRow(buildTooltip(tooltipQuote(94, 'high'), 20))
	t.eq(stack and stack.right, money(ns.Guardrail.saleNet(94, 20)), 'a stack of 20 at 94c nets 17s 86c')
	t.eq(ns.Guardrail.saleNet(94, 20), 1786)
end)

t.test('the Buy Price row stays gross: a buyer pays the posted price', function()
	local lines = buildTooltip(tooltipQuote(2099, 'high'), 1)
	t.eq(tooltipRow(lines, 'Price').right, money(2100), 'the first Price row is Buy, the lowest listing')
end)

t.test('the low-confidence icon sits left of the value, in Sell and in the detail block', function()
	local lines = buildTooltip(tooltipQuote(2099, 'low'), 1, true)
	t.eq(sellPriceRow(lines).right, LOW_ICON .. ' ' .. money(1994), 'Sell Price')
	t.eq(tooltipRow(lines, 'Median').right, LOW_ICON .. ' ' .. money(2199), 'the detail block keeps posted prices')
end)
