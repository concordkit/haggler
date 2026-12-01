local t = ...
local FakeGame = require('tests.fake_game')
local ns = t.loadAddon()
local TooltipLines, Theme = ns.TooltipLines, ns.Theme

local LINEN, WOOL, SWORD = 2589, 2592, 2488
local MARKET = 'forever/normal/alliance/us'
local NOW = 1000000
local AHLEDGER_ROWS = { [2589] = { 120, 95, 500, 118, 125, 90, 160, 45 } }

local theme = Theme.new(ns.Tokens)
local icons = ns.IconSet.new({ theme = theme })
local COIN_ICONS = FakeGame.COIN_ICONS
local coins = FakeGame.coins
local LOW_ICON = icons:Inline('triangle-alert', 0, 'color.state.caution')
local MEDIUM_ICON = icons:Inline('triangle-alert', 0, 'color.state.warning')
local INFO_ICON = icons:Inline('info', 0, 'color.text.muted')
local CART_ICON = icons:Inline('shopping-cart', 0, 'color.text.accent')
local COINS_ICON = icons:Inline('coins', 0, 'color.text.accent')
-- How texts() writes a separator line between two sections.
local SEPARATOR = '---'

-- A section title as the tooltip writes it: icon, word, and the count in the primary colour.
local function title(icon, word, count)
	return (icon ~= '' and (icon .. ' ') or '') .. word .. ' ' .. theme:Wrap('color.text.primary', '× ' .. count)
end
local BUY_TITLE = title(CART_ICON, 'Buy', 1)
-- The Sell title for a stack, with the Signal's glyph and word after it for a decision.
local function sellTitle(count, decision)
	local text = title(COINS_ICON, 'Sell', count)
	return decision and (text .. ' | ' .. ns.Badges.decisionLabel(decision, icons)) or text
end
-- What every Sell title starts with, whatever its count.
local SELL_WORD_PATTERN = (COINS_ICON ~= '' and (COINS_ICON .. ' ') or '') .. 'Sell '

local function price(copper, level, reasons, trace)
	return {
		copper = copper,
		ageSeconds = 3 * 3600,
		baseAgeSeconds = 3 * 3600,
		source = 'ahledger',
		step = 1,
		confidence = { level = level or 'high', reasons = reasons or {} },
		trace = trace or { { kind = 'base', label = 'scan lowest', copper = copper } },
	}
end

local function quote(options)
	options = options or {}
	return {
		prices = options.prices or {
			{ ruleId = 'realistic', name = 'Realistic', isDefault = true, price = price(94) },
			{ ruleId = 'median', name = 'Median', isDefault = false, price = price(120) },
		},
		facts = options.facts or {
			salesPerDay = 45,
			listedUnits = 60,
			levelCount = 2,
			levels = { { price = 90, qty = 20 }, { price = 99, qty = 40 } },
			lowestListed = 90,
			lowestListedSource = 'scan',
			scanAge = 12 * 60,
			rowAge = 5 * 3600,
			vendor = 13,
		},
		ages = options.ages or { scanAge = 12 * 60, tableAge = 3 * 3600 },
	}
end

local function build(input)
	input.theme = input.theme or theme
	input.icons = input.icons or icons
	input.quote = input.quote or quote()
	-- Most specs read the Sell section, which only an owned stack has.
	if input.isOwned == nil then
		input.isOwned = true
	end
	return TooltipLines.build(input)
end

local function texts(lines)
	local result = {}
	for index, line in ipairs(lines) do
		if line.kind == TooltipLines.SEPARATOR then
			result[index] = SEPARATOR
		else
			result[index] = line.right and (line.left .. ' | ' .. line.right) or line.left
		end
	end
	return result
end

-- The index of the first line whose text holds text, or nil.
local function indexOf(lines, text)
	for index, line in ipairs(texts(lines)) do
		if line:find(text, 1, true) then
			return index
		end
	end
	return nil
end

-- The Sell section: its title and the lines after it up to the next separator.
local function sellLines(lines)
	local first = indexOf(lines, SELL_WORD_PATTERN)
	local result = {}
	for index = first or 1, #lines do
		if lines[index].kind == TooltipLines.SEPARATOR then
			break
		end
		result[#result + 1] = lines[index]
	end
	return result
end

-- The Buy section's lines, title first, as texts.
local function buyTexts(lines)
	local result = {}
	for _, text in ipairs(texts(lines)) do
		if text == SEPARATOR then
			break
		end
		result[#result + 1] = text
	end
	return result
end

local function find(lines, text)
	for _, line in ipairs(texts(lines)) do
		if line:find(text, 1, true) then
			return line
		end
	end
	return nil
end

t.group('tooltip lines')

t.test('compact: Buy a unit, Sell the owned stack, then how old the prices are, split by separators', function()
	t.same(texts(build({ stackCount = 20 })), {
		BUY_TITLE,
		'Price | ' .. coins('90c'),
		SEPARATOR,
		sellTitle(20),
		'Vendor | ' .. coins('2s 60c'),
		'Price | ' .. coins('17s 86c'),
		SEPARATOR,
		'Prices from 3 h ago',
	})
end)

t.test('the titles: icon and word in the accent colour, the count in the primary text colour', function()
	local lines = build({ stackCount = 20 })
	t.same(lines[1].color, theme:Color('color.text.accent'))
	t.truthy(lines[1].left:find(theme:Wrap('color.text.primary', '× 1'), 1, true))
	t.truthy(lines[4].left:find(theme:Wrap('color.text.primary', '× 20'), 1, true))
	t.eq(lines[1].right, nil, 'no age on a title')
	t.eq(lines[4].right, nil, 'no Signal without a decision')
	local bare = {
		Inline = function()
			return ''
		end,
	}
	t.eq(build({ icons = bare })[1].left, 'Buy ' .. theme:Wrap('color.text.primary', '× 1'), 'the word alone')
end)

t.test('rows carry no icon and no count; icons sit only on titles and money', function()
	for index, line in ipairs(build({ stackCount = 20, vendorBuy = { price = 40, stackPrice = 40, stack = 1 } })) do
		if line.kind ~= TooltipLines.SEPARATOR and index ~= 1 and index ~= 5 then
			t.eq(line.left:find('|T', 1, true), nil, line.left)
			t.eq(line.left:find('×', 1, true), nil, line.left)
		end
	end
end)

t.test('a single item reads the same rows for one', function()
	t.same({ unpack(texts(build({ stackCount = 1 })), 4, 6) }, {
		sellTitle(1),
		'Vendor | ' .. coins('13c'),
		'Price | ' .. coins('89c'),
	})
end)

t.test('the Buy Price row is one unit from the lowest listing, never a total', function()
	local lines = build({ stackCount = 20, quote = quote({ facts = { lowestListed = 1234, salesPerDay = 2 } }) })
	t.eq(texts(lines)[2], 'Price | ' .. coins('12s 34c'))
	t.same(lines[2].color, theme:Color('color.text.secondary'))
	t.same(lines[2].rightColor, theme:Color('color.text.primary'))
end)

t.test('no listing and no vendor price: the Buy section and its separator are left out', function()
	t.same(texts(build({ stackCount = 20, quote = quote({ facts = { salesPerDay = 2, vendor = 13 } }) })), {
		sellTitle(20),
		'Vendor | ' .. coins('2s 60c'),
		'Price | ' .. coins('17s 86c'),
		SEPARATOR,
		'Prices from 3 h ago',
	})
end)

t.test('not owned: Buy and freshness only, no Sell section and no Signal', function()
	local advice = { decision = 'post', code = 'ahBeatsVendor' }
	t.same(texts(build({ stackCount = 20, isOwned = false, advice = advice })), {
		BUY_TITLE,
		'Price | ' .. coins('90c'),
		SEPARATOR,
		'Prices from 12 min ago',
	})
end)

t.test('a vendor buy price heads the Buy section as Vendor, a unit', function()
	local lines = build({ stackCount = 20, vendorBuy = { price = 40, stackPrice = 40, stack = 1, source = 'seed' } })
	t.same({ unpack(texts(lines), 1, 3) }, {
		BUY_TITLE,
		'Vendor | ' .. coins('40c'),
		'Price | ' .. coins('90c'),
	})
	t.same(lines[2].color, theme:Color('color.text.secondary'))
	t.same(lines[2].rightColor, theme:Color('color.text.primary'))
end)

t.test('a vendor price alone keeps the Buy section', function()
	local lines = build({
		quote = quote({ facts = { salesPerDay = 2, rowAge = 3600 } }),
		vendorBuy = { price = 40, stackPrice = 40, stack = 1, source = 'seen' },
		isOwned = false,
	})
	t.same(texts(lines), { BUY_TITLE, 'Vendor | ' .. coins('40c') })
end)

t.test('items a vendor sells in stacks read the stack price, never a rounded unit', function()
	local arrows = { price = 0.5, stackPrice = 100, stack = 200, source = 'seed' }
	t.eq(texts(build({ vendorBuy = arrows }))[2], 'Vendor × 200 | ' .. coins('1s'))
end)

t.test('no vendor buy price, or none worth a copper figure: no Buy Vendor row', function()
	for _, vendorBuy in ipairs({ false, { price = 0, stackPrice = 0, stack = 1 }, { price = 0 / 0, stack = 1 } }) do
		t.same(buyTexts(build({ vendorBuy = vendorBuy or nil })), { BUY_TITLE, 'Price | ' .. coins('90c') })
	end
end)

local PERCENT_ICON = icons:Inline('badge-percent', 0, 'color.text.muted')
local DISCOUNTED_READ = {
	price = 40,
	stackPrice = 40,
	stack = 1,
	source = 'seen',
	vendorCount = 1,
	isBasePrice = false,
	isLimited = true,
	ageSeconds = 3 * 86400,
	cheapestVendor = { npcId = 7, name = 'Gina Lang', reaction = 6, priceFromBase = false },
}
-- Vendor details show with the detail block only. These options switch the detail section's
-- own rows off, the Vendor pays line too. The Buy vendor details have their own option
-- (detailVendorInfo), left at its default, on.
local VENDOR_ONLY = {
	detailTrace = false,
	detailSales = false,
	detailListings = false,
	detailVendor = false,
}

t.test('a discounted vendor price carries the discount icon, and no details without the detail block', function()
	t.same(buyTexts(build({ vendorBuy = DISCOUNTED_READ })), {
		BUY_TITLE,
		'Vendor | ' .. coins('40c') .. ' ' .. PERCENT_ICON,
		'Price | ' .. coins('90c'),
	})
end)

t.test('the detail block adds who sold it, the standing it was read at, its age and limited stock', function()
	local lines = build({ vendorBuy = DISCOUNTED_READ, isDetail = true, options = VENDOR_ONLY })
	t.same(buyTexts(lines), {
		BUY_TITLE,
		'Vendor | ' .. coins('40c') .. ' ' .. PERCENT_ICON,
		'Sold by | Gina Lang',
		'Standing | Honored',
		'Read | 3 d ago',
		'Limited stock',
		'Price | ' .. coins('90c'),
	})
	for index = 3, 6 do
		t.eq(lines[index].textSize, 'small', texts(lines)[index])
		t.same(lines[index].color, theme:Color('color.text.muted'))
	end
end)

t.test('a full vendor price shows no icon; the detail block adds its read, never a seed price', function()
	local fullRead = {
		price = 40,
		stackPrice = 40,
		stack = 1,
		source = 'seen',
		vendorCount = 1,
		isBasePrice = true,
		isLimited = false,
		ageSeconds = 2 * 3600,
		cheapestVendor = { npcId = 7, name = 'Gina Lang', reaction = 4, priceFromBase = false },
	}
	t.same(buyTexts(build({ vendorBuy = fullRead }))[2], 'Vendor | ' .. coins('40c'))
	t.same(buyTexts(build({ vendorBuy = fullRead, isDetail = true, options = VENDOR_ONLY })), {
		BUY_TITLE,
		'Vendor | ' .. coins('40c'),
		'Sold by | Gina Lang',
		'Standing | Neutral',
		'Read | 2 h ago',
		'Price | ' .. coins('90c'),
	})
	local seedOnly = {
		price = 0.5,
		stackPrice = 100,
		stack = 200,
		source = 'seed',
		vendorCount = 0,
		isLimited = false,
		isBasePrice = true,
	}
	t.same(buyTexts(build({ vendorBuy = seedOnly, isDetail = true, options = VENDOR_ONLY })), {
		BUY_TITLE,
		'Vendor × 200 | ' .. coins('1s'),
		'Price | ' .. coins('90c'),
	}, 'a seed price has no vendor, standing or read to show')
	local unknownStanding = {
		price = 40,
		stackPrice = 40,
		stack = 1,
		source = 'seen',
		vendorCount = 1,
		isLimited = false,
		isBasePrice = false,
		cheapestVendor = { npcId = 7, reaction = 99, priceFromBase = false },
	}
	t.eq(find(build({ vendorBuy = unknownStanding, isDetail = true }), 'Standing'), nil, 'never a raw number')
end)

t.test('a price kept from an earlier base read leaves the standing out', function()
	local keptBase = {
		price = 40,
		stackPrice = 40,
		stack = 1,
		source = 'seen',
		vendorCount = 1,
		isLimited = false,
		isBasePrice = true,
		ageSeconds = 600,
		cheapestVendor = { npcId = 7, name = 'Gina Lang', reaction = 8, priceFromBase = true },
	}
	local lines = build({ vendorBuy = keptBase, isDetail = true, options = VENDOR_ONLY })
	t.eq(find(lines, 'Standing'), nil, 'the latest read was Exalted, the price is not from it')
	t.truthy(find(lines, 'Sold by | Gina Lang'))
end)

t.test('with the detail block the Buy vendor price and the vendor pays line stand apart', function()
	local lines = build({
		stackCount = 20,
		vendorBuy = DISCOUNTED_READ,
		isDetail = true,
		options = { detailTrace = false, detailSales = false, detailListings = false },
	})
	t.eq(texts(lines)[2], 'Vendor | ' .. coins('40c') .. ' ' .. PERCENT_ICON, 'what a vendor charges')
	t.truthy(find(lines, 'Vendor pays × 20 | ' .. coins('2s 60c')), 'what a vendor pays, in the detail block')
	t.truthy(find(build({ stackCount = 1, isDetail = true, options = { detailTrace = false } }), 'Vendor pays | '))
end)

t.test('the vendor details setting hides the Buy detail rows; Vendor pays keeps its own setting', function()
	local options = { detailTrace = false, detailVendorInfo = false }
	local lines = build({ stackCount = 20, vendorBuy = DISCOUNTED_READ, isDetail = true, options = options })
	t.same(buyTexts(lines), {
		BUY_TITLE,
		'Vendor | ' .. coins('40c') .. ' ' .. PERCENT_ICON,
		'Price | ' .. coins('90c'),
	})
	t.truthy(find(lines, 'Vendor pays × 20 | ' .. coins('2s 60c')), 'detailVendor still on')
	local payOff = build({ vendorBuy = DISCOUNTED_READ, isDetail = true, options = { detailVendor = false } })
	t.truthy(find(payOff, 'Sold by | Gina Lang'), 'detailVendor leaves the vendor details alone')
	t.truthy(find(payOff, 'Limited stock'))
	t.eq(find(payOff, 'Vendor pays'), nil)
end)

t.test('without the icon atlas the discount reads as a word', function()
	local bare = {
		Inline = function()
			return ''
		end,
	}
	t.eq(texts(build({ icons = bare, vendorBuy = DISCOUNTED_READ }))[2], 'Vendor | ' .. coins('40c') .. ' Discounted')
end)

t.test('other shown rules move to the detail view', function()
	t.eq(find(build({ stackCount = 20 }), 'Median'), nil, 'compact: the default rule only')
	local detailed = build({ stackCount = 20, isDetail = true, options = { detailTrace = false } })
	t.eq(find(detailed, 'Median'), 'Median × 20 | ' .. coins('24s'))
	local separatorIndex = 7
	t.eq(texts(detailed)[separatorIndex], SEPARATOR, 'the detail block has its own separator after Sell')
	t.eq(texts(detailed)[separatorIndex + 1], 'Median × 20 | ' .. coins('24s'))
end)

t.test('no Shift unit view: Shift changes nothing but the detail block', function()
	t.same(texts(build({ stackCount = 20, isUnitView = true })), texts(build({ stackCount = 20 })))
end)

t.test('low confidence is marked on the Sell Price row; medium is not', function()
	local lines = build({
		quote = quote({
			prices = {
				{ ruleId = 'realistic', name = 'Realistic', isDefault = true, price = price(94, 'low') },
				{ ruleId = 'median', name = 'Median', isDefault = false, price = price(120, 'medium') },
			},
		}),
		stackCount = 20,
	})
	t.eq(lines[6].right, LOW_ICON .. ' ' .. coins('17s 86c'), 'the caution triangle, no text mark')
	t.eq(lines[5].right, coins('2s 60c'), 'never on the Vendor row')
	t.eq(lines[7].left, 'Low confidence', 'the word goes on its own line, last in Sell')
	local detailed = build({
		quote = quote({
			prices = {
				{ ruleId = 'realistic', name = 'Realistic', isDefault = true, price = price(94, 'high') },
				{ ruleId = 'median', name = 'Median', isDefault = false, price = price(120, 'medium') },
			},
		}),
		isDetail = true,
	})
	t.eq(find(detailed, 'Median'), 'Median | ' .. coins('1s 20c'), 'medium is not marked')
end)

t.test('with the detail off, the top low reason wraps on its own line under the price', function()
	local reasons = {
		{ code = 'noProfit', level = 'low', text = '81% of vanished units were listed at no profit and are left out' },
	}
	local lowQuote = quote({
		prices = { { ruleId = 'minimum', name = 'Minimum', isDefault = true, price = price(24, 'low', reasons) } },
	})
	local lines = build({ quote = lowQuote, stackCount = 2 })
	t.same(texts(sellLines(lines)), {
		sellTitle(2),
		'Vendor | ' .. coins('26c'),
		'Price | ' .. LOW_ICON .. ' ' .. coins('45c'),
		'Low confidence, 81% of vanished units were listed at no profit and are left out',
	})
	local reasonLine = sellLines(lines)[4]
	t.eq(reasonLine.wrap, true, 'wraps at the tooltip width instead of widening it')
	t.same(reasonLine.color, theme:Color('color.state.caution'))
end)

t.test('with the detail off, a low line names its top reason inline', function()
	local reasons = {
		{ code = 'stale', level = 'medium', text = 'scan is 3 h old' },
		{ code = 'fewSales', level = 'low', text = 'few sales' },
	}
	local lowQuote = quote({
		prices = { { ruleId = 'realistic', name = 'Realistic', isDefault = true, price = price(94, 'low', reasons) } },
	})
	t.same({ unpack(texts(build({ quote = lowQuote })), 6, 7) }, {
		'Price | ' .. LOW_ICON .. ' ' .. coins('89c'),
		'Low confidence, few sales',
	})
	local detailed = texts(build({ quote = lowQuote, isDetail = true, options = { detailTrace = false } }))
	t.eq(detailed[6], 'Price | ' .. LOW_ICON .. ' ' .. coins('89c'))
	t.eq(detailed[7], SEPARATOR, 'the detail block replaces the short reason')
	t.eq(detailed[8], MEDIUM_ICON .. ' Medium confidence, scan is 3 h old', 'the detail block lists every reason')
end)

t.test('an empty price reads as an em dash, muted, never "no price"', function()
	local lines = build({
		quote = quote({
			prices = { { ruleId = 'realistic', name = 'Realistic', isDefault = true, reason = 'no data' } },
		}),
		stackCount = 20,
	})
	t.same({ unpack(texts(lines), 4, 6) }, { sellTitle(20), 'Vendor | ' .. coins('2s 60c'), 'Price | —' })
	t.same(lines[6].rightColor, theme:Color('color.text.muted'))
	local noVendor = build({ quote = quote({ facts = { lowestListed = 90, lowestListedSource = 'scan' } }) })
	t.eq(find(noVendor, 'Vendor'), 'Vendor | —', 'an item with no sell price')
	for _, line in ipairs(texts(lines)) do
		t.eq(line:find('no price', 1, true), nil, line)
	end
end)

t.test('Sell carries the vendor price for the whole stack', function()
	t.eq(texts(build({ stackCount = 7 }))[5], 'Vendor | ' .. coins('91c'))
	t.eq(texts(build({ stackCount = 1 }))[5], 'Vendor | ' .. coins('13c'))
end)

t.test('the freshness line: the oldest AH price shown, muted, no icon, left out with no age', function()
	local lines = build({ stackCount = 20 })
	t.same(lines[#lines].color, theme:Color('color.text.muted'))
	t.eq(lines[#lines].left:find('|T', 1, true), nil)
	t.eq(texts(build({ isOwned = false }))[4], 'Prices from 12 min ago', 'the listing alone when not owned')
	local fromAHledger = quote({ facts = { lowestListed = 280, lowestListedSource = 'ahledger', rowAge = 7200 } })
	t.eq(texts(build({ quote = fromAHledger, isOwned = false }))[4], 'Prices from 2 h ago', 'its row age')
	local fresh = quote({ facts = { lowestListed = 90, lowestListedSource = 'scan', scanAge = 300 } })
	fresh.prices[1].price.source, fresh.prices[1].price.baseAgeSeconds = 'scan', 300
	t.eq(texts(build({ quote = fresh }))[8], 'Prices from 5 min ago')
	local ageless = quote({ facts = { lowestListed = 90, lowestListedSource = 'ahledger', vendor = 13 } })
	ageless.prices[1].price.source = 'vendor'
	local agelessLines = texts(build({ quote = ageless }))
	t.eq(agelessLines[#agelessLines], 'Price | ' .. coins('89c'), 'no age: no line and no separator')
end)

t.test('a vendor, craft cost or own-sales base dates only its AHledger step', function()
	for _, source in ipairs({ 'vendor', 'craft', 'realized' }) do
		local stepped = quote({ facts = { lowestListed = 90, lowestListedSource = 'scan', scanAge = 60 } })
		local stepPrice = stepped.prices[1].price
		stepPrice.source, stepPrice.baseAgeSeconds, stepPrice.rowAgeSeconds = source, 99999, 7200
		local lines = texts(build({ quote = stepped }))
		t.eq(lines[#lines], 'Prices from 2 h ago', source)
	end
end)

-- A quote for linen priced by the real default rule, from a scan dated scannedAt (nil for a
-- snapshot without a valid time) and an AHledger table two days old.
local function realisticQuote(scannedAt)
	local api = FakeGame.newAHledgerAPI({ market = MARKET, updated = NOW - 2 * 86400, rows = AHLEDGER_ROWS })
	local ctx = ns.PriceContext.build({
		now = NOW,
		marketKey = MARKET,
		priceSource = ns.PriceData.newAHledgerSource(function()
			return api
		end),
		snapshot = {
			at = scannedAt,
			items = { [LINEN] = { min = 100, units = 40, levels = { { price = 100, qty = 40 } } } },
		},
	})
	local defaultPrice = ns.Rules.evaluate(ns.Rules.builtIns().realistic, LINEN, ctx)
	return {
		prices = { { ruleId = 'realistic', name = 'Realistic', isDefault = true, price = defaultPrice } },
		facts = ns.PriceContext.facts(ctx, LINEN),
	}
end

t.test('the freshness line takes the AHledger row age when the scan time is unknown or newer', function()
	local unknownScan = texts(build({ quote = realisticQuote(nil) }))
	t.eq(unknownScan[#unknownScan], 'Prices from 2 d ago', 'the median cap still dates AHledger by its row')
	local recentScan = texts(build({ quote = realisticQuote(NOW - 300) }))
	t.eq(recentScan[#recentScan], 'Prices from 2 d ago', 'the oldest price shown')
end)

t.test('an item Haggler knows nothing about gets no lines', function()
	local unknown = quote({
		prices = { { ruleId = 'realistic', name = 'Realistic', isDefault = true, reason = 'no data' } },
		facts = { vendor = 50 },
	})
	t.same(build({ quote = unknown, isDetail = true, isOwned = false }), {})
end)

t.test('an owned item with a vendor price and nothing else still shows its Sell section', function()
	local vendorOnly = quote({
		prices = { { ruleId = 'realistic', name = 'Realistic', isDefault = true, reason = 'no data' } },
		facts = { vendor = 50 },
	})
	t.same(texts(build({ quote = vendorOnly, stackCount = 2 })), {
		sellTitle(2),
		'Vendor | ' .. coins('1s'),
		'Price | —',
	})
end)

t.test('detail: the trace, reasons, sales, listings and vendor pays, no sell time', function()
	local reasons = {
		{ code = 'stale', level = 'medium', text = 'AHledger data is 30 hours old' },
	}
	local trace = {
		{ kind = 'base', label = 'scan first price with 5 units', copper = 99 },
		{ kind = 'skip', label = 'cap skipped, no median' },
		{ kind = 'step', label = 'undercut by 1c', copper = 98 },
		{ kind = 'snap', label = 'price step 1c', copper = 98 },
		{ kind = 'confidence', label = 'medium confidence, AHledger data is 30 hours old' },
	}
	local detailed = quote({
		prices = {
			{ ruleId = 'realistic', name = 'Realistic', isDefault = true, price = price(98, 'medium', reasons, trace) },
			{
				ruleId = 'median',
				name = 'Median',
				isDefault = false,
				price = price(120, 'low', { { code = 'fewSales', level = 'low', text = 'under 1 sale a day' } }),
			},
		},
	})
	t.same(texts(build({ quote = detailed, stackCount = 20, isDetail = true })), {
		BUY_TITLE,
		'Price | ' .. coins('90c'),
		SEPARATOR,
		sellTitle(20),
		'Vendor | ' .. coins('2s 60c'),
		'Price | ' .. coins('18s 62c'),
		SEPARATOR,
		'Median × 20 | ' .. LOW_ICON .. ' ' .. coins('24s'),
		'Realistic (each)',
		'  scan first price with 5 units | ' .. coins('99c'),
		'  cap skipped, no median',
		'  undercut by 1c | ' .. coins('98c'),
		'  price step 1c | ' .. coins('98c'),
		MEDIUM_ICON .. ' Medium confidence, AHledger data is 30 hours old',
		LOW_ICON .. ' Median, low confidence, under 1 sale a day',
		'Sold a day | 45',
		'Listed | × 60',
		'Price levels | 2',
		'Vendor pays × 20 | ' .. coins('2s 60c'),
		SEPARATOR,
		'Prices from 3 h ago',
	})
end)

t.test('detail lines follow their settings; the reasons always show', function()
	local reasons = { { code = 'stale', level = 'low', text = 'old data' } }
	local lowQuote = quote({
		prices = { { ruleId = 'realistic', name = 'Realistic', isDefault = true, price = price(94, 'low', reasons) } },
	})
	local options = {
		detailTrace = false,
		detailSales = false,
		detailListings = false,
		detailVendor = false,
	}
	t.same(texts(build({ quote = lowQuote, isDetail = true, options = options })), {
		BUY_TITLE,
		'Price | ' .. coins('90c'),
		SEPARATOR,
		sellTitle(1),
		'Vendor | ' .. coins('13c'),
		'Price | ' .. LOW_ICON .. ' ' .. coins('89c'),
		SEPARATOR,
		LOW_ICON .. ' Low confidence, old data',
		SEPARATOR,
		'Prices from 3 h ago',
	})
end)

t.test('detail lines that can grow long wrap at the tooltip width', function()
	local reasons = { { code = 'stale', level = 'low', text = 'old data' } }
	local lowQuote = quote({
		prices = {
			{ ruleId = 'realistic', name = 'Realistic', isDefault = true, price = price(94, 'low', reasons) },
			{ ruleId = 'median', name = 'Median', isDefault = false, reason = 'too few sales in the window' },
		},
		facts = { salesPerDay = 0.2, levels = {} },
	})
	local lines = build({ quote = lowQuote, isDetail = true, options = { detailTrace = false } })
	for _, text in ipairs({ 'old data', 'no price, too few sales' }) do
		local isFound = false
		for _, line in ipairs(lines) do
			if (line.left or ''):find(text, 1, true) then
				isFound = true
				t.eq(line.wrap, true, text)
				t.eq(line.right, nil, text)
			end
		end
		t.truthy(isFound, text)
	end
end)

t.test('a rule that fails validation reads one plain line, no internal detail', function()
	local brokenQuote = quote({
		prices = {
			{ ruleId = 'realistic', name = 'Realistic', isDefault = true, price = price(94) },
			{ ruleId = 'mine', name = 'Mine', isDefault = false, reason = ns.Rules.UNUSABLE_RULE },
		},
	})
	local lefts = {}
	for _, line in ipairs(build({ quote = brokenQuote, isDetail = true, options = { detailTrace = false } })) do
		lefts[#lefts + 1] = line.left or ''
	end
	local joined = table.concat(lefts, ' / ')
	t.truthy(joined:find("Mine can't be used", 1, true), joined)
	t.eq(joined:find('no price, Mine', 1, true), nil)
	t.eq(joined:find('invalid', 1, true), nil, joined)
	for _, left in ipairs(lefts) do
		local words = left:gsub('|T.-|t', '')
		t.eq(words:find('[:;]'), nil, left)
	end
end)

t.test('an informational reason gets its own marker, never a bare leading space', function()
	local reasons = { { code = 'ownSalesThin', level = 'high', text = 'sold a day from AHledger' } }
	local infoQuote = quote({
		prices = { { ruleId = 'realistic', name = 'Realistic', isDefault = true, price = price(94, 'high', reasons) } },
	})
	local lines = build({ quote = infoQuote, isDetail = true, options = { detailTrace = false } })
	t.truthy(find(lines, INFO_ICON .. ' Sold a day from AHledger'))
end)

t.test('the sales line says when sales a day is the own count', function()
	local facts = { salesPerDay = 12.5, salesSource = 'own', listedUnits = 3, levelCount = 1 }
	local lines = build({ isDetail = true, quote = quote({ facts = facts }) })
	t.eq(find(lines, 'Sold a day'), 'Sold a day | 12.5')
	t.eq(find(lines, 'Sales from'), 'Sales from | Own scans')
end)

t.test('no sell time line, even for a slow seller', function()
	local slow = quote({ facts = { salesPerDay = 0.2, levels = {} } })
	for _, text in ipairs(texts(build({ isDetail = true, quote = slow }))) do
		t.eq(text:find('Sell time', 1, true), nil, text)
		t.eq(text:find('under 1 sale a day', 1, true), nil, text)
		t.eq(text:find('not in-game time', 1, true), nil, text)
	end
	t.eq(TooltipLines.sellTimeDays, nil)
	t.eq(TooltipLines.SELL_TIME_NOTE, nil)
end)

t.test('without sales data the sales line reads unknown', function()
	local lines = build({
		isDetail = true,
		quote = quote({ facts = { listedUnits = 3, levelCount = 1, levels = { { price = 90, qty = 3 } } } }),
	})
	t.eq(find(lines, 'Sold a day'), 'Sold a day | unknown')
	t.eq(find(lines, 'Vendor pays'), nil)
end)

t.test('money and ages read short', function()
	t.eq(TooltipLines.money(0), '0' .. COIN_ICONS.c)
	t.eq(TooltipLines.money(48), '48' .. COIN_ICONS.c)
	t.eq(TooltipLines.money(100), '1' .. COIN_ICONS.s)
	t.eq(TooltipLines.money(10000), '1' .. COIN_ICONS.g, 'zero parts are left out, as the game does')
	t.eq(TooltipLines.money(12005), '1' .. COIN_ICONS.g .. ' 20' .. COIN_ICONS.s .. ' 5' .. COIN_ICONS.c)
	t.eq(TooltipLines.money(1230000), '123' .. COIN_ICONS.g)
	t.eq(TooltipLines.age(5), 'just now')
	t.eq(TooltipLines.age(150), '2 min')
	t.eq(TooltipLines.age(7300), '2 h')
	t.eq(TooltipLines.age(3 * 86400), '3 d')
end)

t.test('ago: just now has no "ago"; older ages do', function()
	t.eq(TooltipLines.ago(5), 'just now')
	t.eq(TooltipLines.ago(150), '2 min ago')
	t.eq(TooltipLines.ago(3 * 86400), '3 d ago')
end)

t.test('lines use theme colours', function()
	local lines = build({})
	t.same(lines[1].color, theme:Color('color.text.accent'))
	t.same(lines[2].color, theme:Color('color.text.secondary'))
	t.same(lines[#lines].color, theme:Color('color.text.muted'))
end)

t.group('theme')

t.test('colours come from the theme, then what it extends, then the default theme, then grey', function()
	local tokens = {
		themes = {
			banneret = {
				tokens = { ['color.a'] = { 1, 0, 0, 1 }, ['color.b'] = { 0, 1, 0, 1 }, ['color.c'] = { 0, 0, 1 } },
			},
			base = { tokens = { ['color.b'] = { 0, 0, 0, 1 } } },
			child = { extends = 'base', tokens = { ['color.a'] = { 1, 1, 1, 0.5 } } },
			loop = { extends = 'loop', tokens = {} },
		},
	}
	local child = Theme.new(tokens, 'child')
	t.same(child:Color('color.a'), { r = 1, g = 1, b = 1, a = 0.5 })
	t.same(child:Color('color.b'), { r = 0, g = 0, b = 0, a = 1 }, 'from what it extends')
	t.same(child:Color('color.c'), { r = 0, g = 0, b = 1, a = 1 }, 'from the default theme')
	t.same(child:Color('color.none'), Theme.FALLBACK_COLOR)
	t.same(Theme.new(tokens, 'loop'):Color('color.a'), { r = 1, g = 0, b = 0, a = 1 }, 'a loop ends')
	t.eq(Theme.new(tokens, 'missing').key, 'banneret')
	t.eq(Theme.new(tokens):Hex('color.a'), 'ffff0000')
	t.eq(Theme.new(tokens):Wrap('color.b', 'hi'), '|cff00ff00hi|r')
	t.same(Theme.new(nil, 'x'):Color('color.text.accent'), theme:Color('color.text.accent'))
	t.same(Theme.new({}):Color('color.a'), Theme.FALLBACK_COLOR)
end)

t.test('the generated tokens have the colours the tooltip uses', function()
	for _, name in ipairs({
		'color.text.accent',
		'color.text.primary',
		'color.text.secondary',
		'color.text.muted',
		'color.state.danger',
		'color.state.warning',
	}) do
		t.truthy(theme:Color(name) ~= Theme.FALLBACK_COLOR, name)
	end
end)

t.group('tooltip host')

local function newRegistry(options)
	local game = FakeGame.new(options)
	local errors = {}
	local wow = ns.Wow.create(game.env)
	local tooltips = ns.Tooltip.new({
		wow = wow,
		theme = theme,
		onError = function(owner, err)
			errors[#errors + 1] = owner .. ': ' .. tostring(err)
		end,
	})
	return game, tooltips, errors
end

t.test('the hook goes in with the first provider; lines draw and the tooltip is shown again', function()
	local game, tooltips = newRegistry()
	t.eq(#game.postCalls, 0)
	tooltips:AddProvider('a', function(itemId, info)
		return {
			{ left = 'item ' .. itemId, right = 'x' .. info.stackCount, color = { r = 1, g = 0, b = 0 } },
			{ left = 'note' },
		}
	end)
	t.eq(#game.postCalls, 1)
	local lines = game:ShowItemTooltip(LINEN)
	t.same(lines[1], { left = 'item 2589', right = 'x1', lr = 1, lg = 0, lb = 0, rr = 1, rg = 1, rb = 1 })
	t.same(lines[2], { left = 'note', r = 1, g = 1, b = 1, wrap = false })
	t.eq(game.env.GameTooltip.shownCount, 1)
end)

t.test('one failing provider is reported; the others still draw', function()
	local game, tooltips, errors = newRegistry()
	tooltips:AddProvider('broken', function()
		error('oops')
	end)
	tooltips:AddProvider('junk', function()
		return { 'not a line', { right = 'no left' }, { left = 'kept' } }
	end)
	local lines = game:ShowItemTooltip(LINEN)
	t.eq(#lines, 2, 'the kept line and the collapsed closing separator')
	t.eq(lines[1].left, 'kept')
	t.eq(#errors, 1)
	t.truthy(errors[1]:find('broken'))
end)

t.test('no lines: the tooltip is left alone', function()
	local game, tooltips = newRegistry()
	tooltips:AddProvider('quiet', function()
		return {}
	end)
	game:ShowItemTooltip(LINEN)
	t.eq(game.env.GameTooltip.shownCount, 0)
end)

t.test('removing the last provider stops drawing; adding again reuses the one hook', function()
	local game, tooltips = newRegistry()
	local provider = function()
		return { { left = 'line' } }
	end
	tooltips:AddProvider('a', provider)
	tooltips:AddProvider('a', provider)
	t.eq(#game:ShowItemTooltip(LINEN), 2, 'adding again replaces: one line and the closing separator')
	tooltips:RemoveProvider('a')
	t.eq(tooltips:HasProviders(), false)
	t.eq(#game:ShowItemTooltip(LINEN), 0)
	tooltips:AddProvider('a', provider)
	t.eq(#game:ShowItemTooltip(LINEN), 2)
	t.eq(#game.postCalls, 1, 'the client hook cannot be undone, so it goes in once')
end)

t.test('without the data processor the tooltip scripts are hooked instead', function()
	local game, tooltips = newRegistry({ hasProcessor = false })
	tooltips:AddProvider('a', function()
		return { { left = 'line' } }
	end)
	t.truthy(game.env.GameTooltip.scripts.OnTooltipSetItem)
	t.eq(#game:ShowItemTooltip(LINEN), 2)
end)

t.test('the stack count comes from the bag slot under the cursor, when it holds the item', function()
	local game, tooltips = newRegistry()
	local seen = {}
	tooltips:AddProvider('a', function(_, info)
		seen[#seen + 1] = info.stackCount
		return {}
	end)
	local slot = {
		GetBagID = function()
			return 0
		end,
		GetID = function()
			return 3
		end,
	}
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 17 }
	game.env.GameTooltip.owner = slot
	game:ShowItemTooltip(LINEN)
	game:ShowItemTooltip(WOOL)
	game.env.GameTooltip.owner = nil
	game:ShowItemTooltip(LINEN)
	t.same(seen, { 17, 1, 1 })
end)

t.test('modifiers reach the providers; a forbidden tooltip is skipped', function()
	local game, tooltips = newRegistry()
	local seen
	tooltips:AddProvider('a', function(_, info)
		seen = info.modifiers
		return { { left = 'x' } }
	end)
	game.modifiers.shift = true
	game:ShowItemTooltip(LINEN)
	t.same(seen, { shift = true, ctrl = false, alt = false })
	game.env.GameTooltip.isForbidden = true
	t.eq(#game:ShowItemTooltip(LINEN), 0)
end)

local SPACER_16 = '|TInterface\\AddOns\\Haggler\\media\\spacer.png:1:16|t'

local function lineFonts(game, tooltip, index)
	local left = game.env[tooltip.name .. 'TextLeft' .. index]
	local right = game.env[tooltip.name .. 'TextRight' .. index]
	return left:GetFontObject(), right:GetFontObject()
end

local function lineColors(game, tooltip, index)
	local left = game.env[tooltip.name .. 'TextLeft' .. index]
	local right = game.env[tooltip.name .. 'TextRight' .. index]
	return { left:GetTextColor() }, { right:GetTextColor() }
end

local function runPostCall(game, tooltip)
	game.postCalls[1].handler(tooltip, { id = LINEN })
end

local function withSupportingRow(tooltips)
	tooltips:AddProvider('haggler', function()
		return {
			{ left = 'Decision', right = 'Wait' },
			{
				left = 'Market',
				right = 'Steady',
				color = { r = 0.5, g = 0.5, b = 0.5 },
				rightColor = { r = 0.4, g = 0.4, b = 0.4 },
				textSize = 'small',
				indent = 16,
			},
			{ left = 'Vendor', right = '13c' },
		}
	end)
end

t.test('a small line draws in the client small tooltip font, both columns, indented by a spacer', function()
	local game, tooltips = newRegistry()
	withSupportingRow(tooltips)
	local tooltip = game.env.GameTooltip
	local lines = game:ShowItemTooltip(LINEN)
	local small, normal, header =
		game.env.GameTooltipTextSmall, game.env.GameTooltipText, game.env.GameTooltipHeaderText
	t.eq(lines[2].left, SPACER_16 .. 'Market', 'the spacer is the indent')
	t.eq(lines[2].right, 'Steady', 'the value keeps its right edge')
	t.same({ lineFonts(game, tooltip, 2) }, { small, small })
	t.same(
		{ lineColors(game, tooltip, 2) },
		{ { 0.5, 0.5, 0.5, 1 }, { 0.4, 0.4, 0.4, 1 } },
		'the small font keeps the line colours'
	)
	t.same({ lineFonts(game, tooltip, 1) }, { header, header }, 'the line above keeps its font')
	t.same({ lineFonts(game, tooltip, 3) }, { normal, normal }, 'the line below keeps its font')
	t.eq(lines[3].left, 'Vendor', 'no indent on other lines')
end)

t.test('the spacer texture ships with the add-on and the release keeps it', function()
	local file = io.open('media/spacer.png', 'rb')
	t.truthy(file, 'media/spacer.png')
	if file then
		file:close()
	end
	for line in io.lines('.pkgmeta') do
		t.eq(line:match('^%s*%-%s*media/?$'), nil, 'media is not ignored')
		t.eq(line:match('^%s*%-%s*media/spacer'), nil, 'the spacer is not ignored')
	end
end)

t.test('a reused line gets its own font back: on clear, on hide and for the next item', function()
	local game, tooltips = newRegistry()
	withSupportingRow(tooltips)
	local tooltip = game.env.GameTooltip
	local normal, small = game.env.GameTooltipText, game.env.GameTooltipTextSmall
	game:ShowItemTooltip(LINEN)
	tooltip:ClearLines()
	t.same({ lineFonts(game, tooltip, 2) }, { normal, normal }, 'cleared')
	tooltip:AddDoubleLine('Other add-on', 'value')
	tooltip:AddDoubleLine('Other add-on', 'value')
	t.same({ lineFonts(game, tooltip, 2) }, { normal, normal }, 'another add-on line on the reused index')
	game:ShowItemTooltip(LINEN)
	t.eq(tooltip.isShown, true, 'shown again')
	t.same({ lineFonts(game, tooltip, 2) }, { small, small }, 'small before the hide')
	tooltip:Hide()
	t.same({ lineFonts(game, tooltip, 2) }, { normal, normal }, 'hidden')
	tooltips:RemoveProvider('haggler')
	tooltips:AddProvider('other', function()
		return { { left = 'a' }, { left = 'b', right = 'c' } }
	end)
	game:ShowItemTooltip(LINEN)
	t.same({ lineFonts(game, tooltip, 2) }, { normal, normal }, 'the next item')
end)

t.test('the next render restores a line reused without a clear, keeping its new colour', function()
	local game, tooltips = newRegistry()
	withSupportingRow(tooltips)
	local tooltip = game.env.GameTooltip
	local normal = game.env.GameTooltipText
	game:ShowItemTooltip(LINEN)
	-- Lines dropped and reused with no OnTooltipCleared.
	tooltip.lines = {}
	tooltip:AddLine('x', 1, 0, 0)
	tooltip:AddDoubleLine('Other add-on', 'value', 0, 1, 0, 0, 0, 1)
	runPostCall(game, tooltip)
	t.same({ lineFonts(game, tooltip, 2) }, { normal, normal }, 'restored before drawing')
	t.same({ lineColors(game, tooltip, 2) }, { { 0, 1, 0, 1 }, { 0, 0, 1, 1 } }, 'its owner colours stay')
end)

t.test('a duplicate post-call leaves the small rows still on screen small', function()
	local game, tooltips = newRegistry()
	withSupportingRow(tooltips)
	local tooltip = game.env.GameTooltip
	local small = game.env.GameTooltipTextSmall
	game:ShowItemTooltip(LINEN)
	runPostCall(game, tooltip)
	t.same({ lineFonts(game, tooltip, 2) }, { small, small }, 'the first block')
	t.same({ lineColors(game, tooltip, 2) }, { { 0.5, 0.5, 0.5, 1 }, { 0.4, 0.4, 0.4, 1 } })
end)

t.test('a line that was not normal before keeps its own font after the small row', function()
	local game, tooltips = newRegistry()
	withSupportingRow(tooltips)
	local tooltip = game.env.GameTooltip
	local custom = { name = 'SomeAddonFont', path = 'Fonts\\ARIALN.TTF', size = 11 }
	tooltip:AddLine('x')
	tooltip:AddLine('y')
	game.env.GameTooltipTextLeft2:SetFontObject(custom)
	game:ShowItemTooltip(LINEN)
	t.eq(game.env.GameTooltipTextLeft2:GetFontObject(), game.env.GameTooltipTextSmall)
	tooltip:ClearLines()
	t.eq(game.env.GameTooltipTextLeft2:GetFontObject(), custom, 'restored to what it had')
end)

t.test('a skin font set with SetFont comes back, with or without a font object behind it', function()
	local game, tooltips = newRegistry()
	withSupportingRow(tooltips)
	local tooltip = game.env.GameTooltip
	tooltip:AddLine('x')
	tooltip:AddDoubleLine('y', 'z')
	local left, right = game.env.GameTooltipTextLeft2, game.env.GameTooltipTextRight2
	left:SetFont('Interface\\AddOns\\Skin\\font.ttf', 13, 'OUTLINE')
	right.fontObject = nil
	right:SetFont('Interface\\AddOns\\Skin\\font.ttf', 11, '')
	game:ShowItemTooltip(LINEN)
	t.eq(left:GetFontObject(), game.env.GameTooltipTextSmall)
	tooltip:ClearLines()
	t.same({ left:GetFont() }, { 'Interface\\AddOns\\Skin\\font.ttf', 13, 'OUTLINE' }, 'object and SetFont')
	t.eq(left:GetFontObject(), game.env.GameTooltipText)
	t.same({ right:GetFont() }, { 'Interface\\AddOns\\Skin\\font.ttf', 11, '' }, 'SetFont alone')
end)

t.test('a tooltip without OnTooltipCleared gets the indent but keeps its font', function()
	local game, tooltips = newRegistry()
	withSupportingRow(tooltips)
	local tooltip = game.env.GameTooltip
	tooltip.scriptNames = {}
	local lines = game:ShowItemTooltip(LINEN)
	t.eq(lines[2].left, SPACER_16 .. 'Market')
	t.same({ lineFonts(game, tooltip, 2) }, { game.env.GameTooltipText, game.env.GameTooltipText })
end)

t.group('tooltip separators')

-- The game's tooltip once blended, near-black #0b0b0b (Concord's Theme - Banneret note).
local NATIVE_TOOLTIP_BACKGROUND = { r = 0.043, g = 0.043, b = 0.043 }
local MIN_RULE_CONTRAST = 3

local function relativeLuminance(color)
	local function linear(channel)
		return channel <= 0.04045 and channel / 12.92 or ((channel + 0.055) / 1.055) ^ 2.4
	end
	return 0.2126 * linear(color.r) + 0.7152 * linear(color.g) + 0.0722 * linear(color.b)
end

local function blendedContrast(rgba, background)
	local blended = {
		r = rgba[1] * rgba[4] + background.r * (1 - rgba[4]),
		g = rgba[2] * rgba[4] + background.g * (1 - rgba[4]),
		b = rgba[3] * rgba[4] + background.b * (1 - rgba[4]),
	}
	local lighter = math.max(relativeLuminance(blended), relativeLuminance(background))
	local darker = math.min(relativeLuminance(blended), relativeLuminance(background))
	return (lighter + 0.05) / (darker + 0.05)
end

-- Another add-on's (or the game's) lines, added by a post-call like Haggler's own. A line is
-- its text, { left, right } for a double line, or { money = copper } for the sell-price line.
local function addOtherLines(game, otherLines, shouldShowAfter)
	game.env.TooltipDataProcessor.AddTooltipPostCall(game.env.Enum.TooltipDataType.Item, function(tooltip)
		for _, line in ipairs(otherLines) do
			if type(line) == 'string' then
				tooltip:AddLine(line)
			elseif line.money then
				tooltip:AddMoneyLine(line.money)
			else
				tooltip:AddDoubleLine(line[1], line[2])
			end
		end
		if shouldShowAfter then
			tooltip:Show()
		end
	end)
end

local function withHagglerBlock(tooltips)
	tooltips:AddProvider('haggler', function()
		return { { left = 'Haggler', right = '12 min' }, { left = 'Realistic', right = '94c' } }
	end)
end

local function leftTexts(tooltip)
	local result = {}
	for index, line in ipairs(tooltip.lines) do
		result[index] = line.left
	end
	return result
end

-- The rules shown, as the line index each sits on.
local function shownRuleLines(game, tooltip)
	local result = {}
	for _, texture in ipairs(tooltip.children) do
		if texture.isShown and texture.colorTexture then
			local _, relativeTo = texture:GetPoint(1)
			for index = 1, #tooltip.lines do
				if game.env[tooltip.name .. 'TextLeft' .. index] == relativeTo then
					result[#result + 1] = index
				end
			end
		end
	end
	table.sort(result)
	return result
end

t.test('a separator goes above the block: a blank line with a 1px rule in the strong border colour', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', 'Haggler', 'Realistic', '' })
	t.same(shownRuleLines(game, tooltip), { 2 })
	local rule = tooltip.children[1]
	local border = theme:Color('color.border.strong')
	t.same(rule.colorTexture, { border.r, border.g, border.b, border.a })
	t.eq(rule.height, 1, 'border.hairline, a whole pixel')
	t.truthy(
		blendedContrast(rule.colorTexture, NATIVE_TOOLTIP_BACKGROUND) >= MIN_RULE_CONTRAST,
		'the rule stands at 3:1 or more on the game tooltip'
	)
	t.eq(rule.width, 220, 'the tooltip width less the line inset on both sides')
end)

t.test('a separator line between sections is a blank line with its own rule, like the outer ones', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	tooltips:AddProvider('haggler', function()
		return {
			{ left = 'Buy', right = '12 min' },
			{ left = 'Auction house (each)', right = '90c' },
			{ kind = 'separator' },
			{ left = 'Haggler', right = '3 h' },
			{ left = 'Price', right = '94c' },
		}
	end)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', 'Buy', 'Auction house (each)', ' ', 'Haggler', 'Price', '' })
	t.same(shownRuleLines(game, tooltip), { 2, 5 })
	local border = theme:Color('color.border.strong')
	for _, rule in ipairs(tooltip.children) do
		if rule.isShown then
			t.same(rule.colorTexture, { border.r, border.g, border.b, border.a })
			t.eq(rule.height, 1, 'border.hairline, a whole pixel')
			t.eq(rule.width, 220, 'the same width as the outer rules')
		end
	end
	game:ShowItemTooltip(LINEN)
	t.same(shownRuleLines(game, tooltip), { 2, 5 }, 'a rebuild reuses the rules')
end)

t.test('leading, trailing and doubled separators collapse; only separators is no block at all', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	local sep = { kind = 'separator' }
	tooltips:AddProvider('haggler', function()
		return { sep, sep, { left = 'Buy' }, sep, sep, { left = 'Price' }, sep }
	end)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', 'Buy', ' ', 'Price', '' })
	t.same(shownRuleLines(game, tooltip), { 2, 4 })
	local _, only = newRegistry()
	only:AddProvider('haggler', function()
		return { sep, sep }
	end)
	t.same(only:Lines(LINEN, { stackCount = 1 }), {}, 'separators alone are not a usable block')
end)

t.test('a tooltip without OnTooltipCleared draws no separator line between sections', function()
	local game, tooltips = newRegistry()
	game.env.GameTooltip.scriptNames.OnTooltipCleared = nil
	tooltips:AddProvider('haggler', function()
		return { { left = 'Buy' }, { kind = 'separator' }, { left = 'Price' } }
	end)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(leftTexts(tooltip), { 'Buy', 'Price' })
	t.eq(#tooltip.children, 0)
end)

t.test('no doubled separator: a blank line above the block gets the rule, its text untouched', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth', ' ' })
	withHagglerBlock(tooltips)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', 'Haggler', 'Realistic', '' })
	t.same(shownRuleLines(game, tooltip), { 2 })
end)

t.test('the sell-price money line above is not blank: the block gets its own separator', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth', { money = 13 } })
	withHagglerBlock(tooltips)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', ' ', 'Haggler', 'Realistic', '' })
	t.same(shownRuleLines(game, tooltip), { 3 })
end)

t.test('a double line with only right text above is not blank either', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth', { ' ', '5 charges' } })
	withHagglerBlock(tooltips)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', ' ', 'Haggler', 'Realistic', '' })
	t.same(shownRuleLines(game, tooltip), { 3 })
end)

t.test('a money line after the block gets the separator below', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	addOtherLines(game, { { money = 13 } }, true)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', 'Haggler', 'Realistic', ' ', ' ' })
	t.same(shownRuleLines(game, tooltip), { 2, 5 })
end)

t.test('Haggler last: no separator at the end of the tooltip', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	tooltip:Show()
	t.eq(tooltip.lines[#tooltip.lines].left, '', 'the closing separator collapses to an empty line')
	t.same(shownRuleLines(game, tooltip), { 2 }, 'only the one above shows')
end)

t.test('lines another add-on adds after the block get the separator below', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	addOtherLines(game, { 'Other add-on' }, true)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', 'Haggler', 'Realistic', ' ', 'Other add-on' })
	t.same(shownRuleLines(game, tooltip), { 2, 5 })
end)

t.test('the separator below waits for the next Show when the later add-on does not show', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	addOtherLines(game, { 'Other add-on' })
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	tooltip:Show()
	t.same(shownRuleLines(game, tooltip), { 2, 5 })
end)

t.test('no doubled separator below: a blank line after the block gets the rule, the closing stays collapsed', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	addOtherLines(game, { ' ', 'Other add-on' }, true)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', 'Haggler', 'Realistic', '', ' ', 'Other add-on' })
	t.same(shownRuleLines(game, tooltip), { 2, 6 })
end)

t.test('a tooltip without OnTooltipCleared gets the lines but no separators', function()
	local game, tooltips = newRegistry()
	game.env.GameTooltip.scriptNames.OnTooltipCleared = nil
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(leftTexts(tooltip), { 'Linen Cloth', 'Haggler', 'Realistic' })
	t.eq(#tooltip.children, 0)
end)

t.test('a closing line that no longer holds the separator is never touched', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	game.env.GameTooltipTextLeft5:SetText('Someone else')
	tooltip:AddLine('Later line')
	tooltip:Show()
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', 'Haggler', 'Realistic', 'Someone else', 'Later line' })
	t.same(shownRuleLines(game, tooltip), { 2 })
end)

t.test("a collapsed closing line the client reads back as nil is still Haggler's", function()
	local game, tooltips = newRegistry()
	game.env.GameTooltip.isEmptyTextNil = true
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	tooltip:AddLine('Later line')
	tooltip:Show()
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', 'Haggler', 'Realistic', ' ', 'Later line' })
	t.same(shownRuleLines(game, tooltip), { 2, 5 })
end)

t.test('rules snap to the pixel grid where the client can', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	game:ShowItemTooltip(LINEN)
	local rule = game.env.GameTooltip.children[1]
	t.eq(rule.isSnappedToPixelGrid, true)
	t.eq(rule.texelSnappingBias, 0)
	local older, olderTooltips = newRegistry()
	older.env.GameTooltip.hasPixelSnapping = false
	addOtherLines(older, { 'Linen Cloth' })
	withHagglerBlock(olderTooltips)
	older:ShowItemTooltip(LINEN)
	t.eq(#shownRuleLines(older, older.env.GameTooltip), 1, 'a client without them still draws the rule')
end)

t.test('rules are whole physical pixels: one pixel high, width and offset snapped', function()
	local game, tooltips = newRegistry()
	game.env.GetPhysicalScreenSize = function()
		return 2560, 1440
	end
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	local tooltip = game.env.GameTooltip
	tooltip.width = 241
	game:ShowItemTooltip(LINEN)
	local pixel = 768 / 1440
	local rule = tooltip.children[1]
	t.eq(rule.height, pixel, 'one physical pixel')
	local function isWholePixels(value)
		local count = value / pixel
		return math.abs(count - math.floor(count + 0.5)) < 1e-9
	end
	t.truthy(isWholePixels(rule.width) and rule.width <= 221 and rule.width > 221 - pixel, 'width snapped down')
	local point, relativeTo, relativePoint, x, y = rule:GetPoint(1)
	t.eq(point, 'TOPLEFT')
	t.eq(relativeTo, game.env.GameTooltipTextLeft2)
	t.eq(relativePoint, 'TOPLEFT')
	t.eq(x, 0)
	t.truthy(y < 0 and isWholePixels(y), 'a pixel-snapped offset from the line top')
end)

t.test('a later line that widens the tooltip resizes the rules on the next Show', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	tooltip.width = 300
	tooltip:AddLine('A much wider line from another add-on')
	tooltip:Show()
	t.eq(tooltip.children[1].width, 280)
	t.eq(tooltip.children[2].width, 280)
end)

t.test('clearing the tooltip hides the rules; a rebuild reuses them', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	addOtherLines(game, { 'Other add-on' }, true)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	tooltip:ClearLines()
	t.eq(#tooltip.children, 2)
	t.eq(tooltip.children[1].isShown or tooltip.children[2].isShown, false)
	game:ShowItemTooltip(WOOL)
	t.same(shownRuleLines(game, tooltip), { 2, 5 })
	t.eq(#tooltip.children, 2, 'no new textures')
end)

t.test('no Haggler lines: no separators either', function()
	local game, tooltips = newRegistry()
	addOtherLines(game, { 'Linen Cloth' })
	tooltips:AddProvider('quiet', function()
		return {}
	end)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(leftTexts(tooltip), { 'Linen Cloth' })
end)

t.group('tooltip: secret geometry')

-- Every error the host reports, the tooltip hook's and the Show hook's included.
local function newReportingRegistry(otherLines)
	local game = FakeGame.new()
	local errors = {}
	local function report(where, err)
		errors[#errors + 1] = where .. ': ' .. tostring(err)
	end
	local wow = ns.Wow.create(game.env, { onError = report })
	local tooltips = ns.Tooltip.new({ wow = wow, theme = theme, onError = report })
	addOtherLines(game, otherLines or { 'Linen Cloth' })
	withHagglerBlock(tooltips)
	return game, tooltips, errors
end

-- Every secret the fake handed out was asked about with issecretvalue, so none was compared,
-- matched or computed with: the fake cannot raise on a comparison with nil, a number or a plain
-- string (Lua 5.1 runs __eq only between two tables).
local function assertEverySecretAsked(game)
	t.truthy(#game.secretsHandedOut > 0, 'a secret was read')
	for index, secret in ipairs(game.secretsHandedOut) do
		t.eq(game.askedSecretValues[secret], true, 'secret ' .. index .. ' (' .. tostring(secret) .. ') asked about')
	end
end

local ALL_LINE_GETTERS = { GetLeft = true, GetHeight = true }
local ALL_TOOLTIP_GETTERS = { GetLeft = true, GetWidth = true, GetEffectiveScale = true }

t.test('the fake secret number raises as the client does, and reads as a number', function()
	local game = FakeGame.new()
	local secret = game:Secret()
	t.eq(type(secret), 'number')
	t.eq(game.env.issecretvalue(secret), true)
	t.eq(game.env.issecretvalue(12), false)
	t.eq(
		pcall(function()
			return secret - 1
		end),
		false,
		'arithmetic raises'
	)
	t.eq(
		pcall(function()
			return secret <= 0
		end),
		false,
		'comparison raises'
	)
	t.eq(pcall(math.floor, secret), false, 'math raises')
	t.eq('x' .. secret, 'xsecret number', 'concatenating is allowed')
end)

t.test('a secret left edge on the first line keeps the default inset, and nothing raises', function()
	local game, _, errors = newReportingRegistry()
	local tooltip = game.env.GameTooltip
	tooltip.lineSecretGetters = { GetLeft = true }
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.same(shownRuleLines(game, tooltip), { 2 })
	t.eq(tooltip.children[1].width, 220, 'the tooltip width less the default inset on both sides')
	assertEverySecretAsked(game)
end)

t.test('a secret tooltip left edge alone keeps the default inset, and nothing raises', function()
	local game, _, errors = newReportingRegistry()
	local tooltip = game.env.GameTooltip
	tooltip.secretGetters = { GetLeft = true }
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.same(shownRuleLines(game, tooltip), { 2 })
	t.eq(tooltip.children[1].width, 220, 'the line left is plain, the tooltip left is not')
	assertEverySecretAsked(game)
end)

t.test('secret left edges on the line and the tooltip: neither is read without asking', function()
	local game, _, errors = newReportingRegistry()
	local tooltip = game.env.GameTooltip
	tooltip.secretGetters, tooltip.lineSecretGetters = { GetLeft = true }, { GetLeft = true }
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.eq(tooltip.children[1].width, 220)
	assertEverySecretAsked(game)
end)

t.test('a secret line height puts the rule at the line top, and nothing raises', function()
	local game, _, errors = newReportingRegistry()
	local tooltip = game.env.GameTooltip
	tooltip.lineSecretGetters = { GetHeight = true }
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.same(shownRuleLines(game, tooltip), { 2 })
	local _, _, _, x, y = tooltip.children[1]:GetPoint(1)
	t.eq(x, 0)
	t.eq(y, 0, 'no offset without a readable height')
	assertEverySecretAsked(game)
end)

t.test('a secret tooltip width hides the rule on a first show; the next plain build shows it sized', function()
	local game, _, errors = newReportingRegistry()
	local tooltip = game.env.GameTooltip
	tooltip.secretGetters = { GetWidth = true }
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', 'Haggler', 'Realistic', '' }, 'every line stays')
	t.same(shownRuleLines(game, tooltip), {}, 'hidden, never shown 0 wide')
	t.eq(tooltip.children[1].width, nil, 'sizing skipped')
	assertEverySecretAsked(game)
	tooltip.secretGetters = nil
	game:ShowItemTooltip(LINEN)
	t.same(shownRuleLines(game, tooltip), { 2 })
	t.eq(tooltip.children[1].width, 220)
end)

t.test('a reused rule hides on a secret width rather than keep its old width', function()
	local game, _, errors = newReportingRegistry()
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.eq(tooltip.children[1].width, 220, 'sized on the plain show')
	tooltip.secretGetters = { GetWidth = true }
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.same(shownRuleLines(game, tooltip), {})
	assertEverySecretAsked(game)
end)

t.test('a secret effective scale reads as scale 1, and nothing raises', function()
	local game, _, errors = newReportingRegistry()
	local tooltip = game.env.GameTooltip
	tooltip.secretGetters = { GetEffectiveScale = true }
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.eq(tooltip.children[1].height, 1)
	t.eq(tooltip.children[1].width, 220)
	assertEverySecretAsked(game)
end)

t.test('a money frame with a secret anchor keeps its line: the rule gets a line of its own', function()
	local game = FakeGame.new()
	local errors = {}
	local function report(where, err)
		errors[#errors + 1] = where .. ': ' .. tostring(err)
	end
	local wow = ns.Wow.create(game.env, { onError = report })
	local tooltips = ns.Tooltip.new({ wow = wow, theme = theme, onError = report })
	addOtherLines(game, { { money = 1880 } })
	withHagglerBlock(tooltips)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	local secretAnchor = game:Secret()
	function game.env.GameTooltipMoneyFrame1.GetPoint()
		return 'LEFT', secretAnchor, 'LEFT', 4, 0
	end
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.same(leftTexts(tooltip), { ' ', ' ', 'Haggler', 'Realistic', '' }, 'the money line is never borrowed')
	t.same(shownRuleLines(game, tooltip), { 2 })
	assertEverySecretAsked(game)
end)

t.test('a tooltip with secret anchoring still gets its lines and rules; the next plain build lays them out', function()
	local game, _, errors = newReportingRegistry()
	local tooltip = game.env.GameTooltip
	tooltip.secretGetters, tooltip.lineSecretGetters = ALL_TOOLTIP_GETTERS, ALL_LINE_GETTERS
	game:ShowItemTooltip(LINEN)
	tooltip:Show()
	t.same(errors, {})
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', 'Haggler', 'Realistic', '' })
	t.same(shownRuleLines(game, tooltip), {}, 'hidden while the width is secret')
	assertEverySecretAsked(game)
	tooltip.secretGetters, tooltip.lineSecretGetters = nil, nil
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.same(shownRuleLines(game, tooltip), { 2 })
	local rule = tooltip.children[1]
	t.eq(rule.width, 220)
	local _, _, _, _, y = rule:GetPoint(1)
	t.truthy(y < 0, 'halfway down the line again')
end)

t.group('tooltip: secret text')

t.test('the fake secret string raises as the client does, and reads as a string', function()
	local game = FakeGame.new()
	local secret, other = game:SecretText(), game:SecretText()
	t.eq(type(secret), 'string')
	t.eq(game.env.issecretvalue(secret), true)
	t.eq(
		pcall(function()
			return secret:match('^%s*$')
		end),
		false,
		'matching raises'
	)
	t.eq(
		pcall(function()
			return secret == other
		end),
		false,
		'comparing two secrets raises'
	)
	t.eq('x' .. secret, 'xsecret string', 'concatenating is allowed')
end)

t.test('a blank line with secret text is not blank: the rule gets a line of its own', function()
	local game, _, errors = newReportingRegistry({ 'Linen Cloth', '' })
	local tooltip = game.env.GameTooltip
	tooltip.secretTextLines = { [2] = true }
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.same(leftTexts(tooltip), { 'Linen Cloth', '', ' ', 'Haggler', 'Realistic', '' }, 'the secret line is left alone')
	t.same(shownRuleLines(game, tooltip), { 3 })
	assertEverySecretAsked(game)
end)

t.test('a secret right text on a blank-left line is not blank: the line is left alone', function()
	local game, _, errors = newReportingRegistry({ 'Linen Cloth', { '', 'x' } })
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	t.same(shownRuleLines(game, tooltip), { 3 }, 'a plain right text keeps the line too')
	tooltip.secretTextLines = { [2] = true }
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.same(leftTexts(tooltip), { 'Linen Cloth', '', ' ', 'Haggler', 'Realistic', '' })
	t.same(shownRuleLines(game, tooltip), { 3 })
	assertEverySecretAsked(game)
end)

t.test('a right text whose shown state is secret counts as shown: the line is left alone', function()
	local game, _, errors = newReportingRegistry({ 'Linen Cloth', { '', 'x' } })
	local tooltip = game.env.GameTooltip
	tooltip.lineSecretGetters = { IsShown = true }
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.same(leftTexts(tooltip), { 'Linen Cloth', '', ' ', 'Haggler', 'Realistic', '' })
	t.same(shownRuleLines(game, tooltip), { 3 })
	assertEverySecretAsked(game)
end)

t.test('a money frame whose shown state is secret counts as shown: its line is kept', function()
	local game = FakeGame.new()
	local errors = {}
	local function report(where, err)
		errors[#errors + 1] = where .. ': ' .. tostring(err)
	end
	local wow = ns.Wow.create(game.env, { onError = report })
	local tooltips = ns.Tooltip.new({ wow = wow, theme = theme, onError = report })
	addOtherLines(game, { { money = 1880 } })
	withHagglerBlock(tooltips)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	local secretShown = game:Secret()
	function game.env.GameTooltipMoneyFrame1.IsShown()
		return secretShown
	end
	game:ShowItemTooltip(LINEN)
	t.same(errors, {})
	t.same(leftTexts(tooltip), { ' ', ' ', 'Haggler', 'Realistic', '' }, 'the money line is never borrowed')
	t.same(shownRuleLines(game, tooltip), { 2 })
	assertEverySecretAsked(game)
end)

t.test('a closing line whose text turned secret is no longer ours: its rule goes, the line stays', function()
	local game, _, errors = newReportingRegistry()
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	local closingIndex = #tooltip.lines
	tooltip.secretTextLines = { [closingIndex] = true }
	tooltip:AddLine('Other add-on')
	tooltip:Show()
	t.same(errors, {})
	t.same(leftTexts(tooltip), { 'Linen Cloth', ' ', 'Haggler', 'Realistic', '', 'Other add-on' }, 'not opened up')
	t.same(shownRuleLines(game, tooltip), { 2 }, 'only the rule above the block')
	assertEverySecretAsked(game)
end)

t.test('a small line whose text reads secret keeps its font until the clear gives it back', function()
	local game = FakeGame.new()
	local errors = {}
	local function report(where, err)
		errors[#errors + 1] = where .. ': ' .. tostring(err)
	end
	local wow = ns.Wow.create(game.env, { onError = report })
	local tooltips = ns.Tooltip.new({ wow = wow, theme = theme, onError = report })
	withSupportingRow(tooltips)
	local tooltip = game.env.GameTooltip
	local small, normal = game.env.GameTooltipTextSmall, game.env.GameTooltipText
	tooltip.secretTextLines = true
	game:ShowItemTooltip(LINEN)
	runPostCall(game, tooltip)
	t.same(errors, {})
	t.same({ lineFonts(game, tooltip, 2) }, { small, small }, 'not restored on a secret text')
	tooltip:ClearLines()
	t.same({ lineFonts(game, tooltip, 2) }, { normal, normal }, 'the clear restores without reading the text')
	assertEverySecretAsked(game)
end)

t.test('a small line whose colour reads secret gets it back untested on the clear', function()
	local game = FakeGame.new()
	local errors = {}
	local function report(where, err)
		errors[#errors + 1] = where .. ': ' .. tostring(err)
	end
	local wow = ns.Wow.create(game.env, { onError = report })
	local tooltips = ns.Tooltip.new({ wow = wow, theme = theme, onError = report })
	withSupportingRow(tooltips)
	local tooltip = game.env.GameTooltip
	game:ShowItemTooltip(LINEN)
	runPostCall(game, tooltip)
	tooltip.lineSecretGetters = { GetTextColor = true }
	tooltip:ClearLines()
	t.same(errors, {})
	t.same({ lineFonts(game, tooltip, 2) }, { game.env.GameTooltipText, game.env.GameTooltipText })
	for _, side in ipairs({ 'Left', 'Right' }) do
		local red = game.env[tooltip.name .. 'Text' .. side .. '2'].textColor[1]
		t.eq(game.secretValues[red], true, side .. ': the secret colour is handed back')
		t.eq(game.askedSecretValues[red], true, side .. ': red asked about before any test')
	end
end)

t.group('wow events')

t.test('several owners can listen to one event; each is removed on its own', function()
	local game = FakeGame.new()
	local reported = {}
	local wow = ns.Wow.create(game.env, {
		onError = function(where, err)
			reported[#reported + 1] = where .. ' ' .. tostring(err)
		end,
	})
	local heard = {}
	wow:OnEvent('BAG_UPDATE', function(_, bag)
		heard[#heard + 1] = 'a' .. bag
	end, 'a')
	wow:OnEvent('BAG_UPDATE', function()
		error('broken')
	end, 'b')
	wow:OnEvent('BAG_UPDATE', function(_, bag)
		heard[#heard + 1] = 'c' .. bag
	end, 'c')
	game:Fire('BAG_UPDATE', 1)
	table.sort(heard)
	t.same(heard, { 'a1', 'c1' })
	t.eq(#reported, 1, 'the broken handler is reported, the others still run')
	wow:OffEvent('BAG_UPDATE', 'a')
	wow:OffEvent('BAG_UPDATE', 'b')
	heard = {}
	game:Fire('BAG_UPDATE', 2)
	t.same(heard, { 'c2' })
	t.eq(game.frame.events.BAG_UPDATE, true)
	wow:OffEvent('BAG_UPDATE', 'c')
	t.eq(game.frame.events.BAG_UPDATE, nil)
end)

t.test('timers, clock and replicate calls go through the env', function()
	local game = FakeGame.new({ listings = { { LINEN, 5, 500, 400 } } })
	local wow = ns.Wow.create(game.env)
	local ran = false
	t.eq(
		wow:After(2, function()
			ran = true
		end),
		true
	)
	game:Advance(2)
	t.eq(ran, true)
	t.eq(wow:CanReplicate(), true)
	t.eq(wow:RequestReplicate(), true)
	t.eq(game.replicateRequests, 1)
	t.eq(wow:NumReplicateItems(), 1)
	t.same({ wow:ReplicateItem(0) }, { LINEN, 5, 500, 400, 4 })
	for raw, band in pairs({
		[1] = 1,
		[3] = 3,
		[0] = 'none',
		[5] = 'none',
		[-1] = 'none',
		[2.5] = 'none',
		['2'] = 'none',
	}) do
		game.listings[1][5] = raw
		t.eq(select(5, wow:ReplicateItem(0)) or 'none', band, 'raw time left ' .. raw)
	end
	t.eq(wow:ReplicateItemLink(0), '|Hitem:2589|h')
	t.eq(type(wow:ClockMs()), 'number')
	local bare = ns.Wow.create({})
	t.eq(bare:After(1, function() end), false)
	t.eq(bare:CanReplicate(), false)
	t.eq(bare:NumReplicateItems(), 0)
	t.eq(select(1, bare:RequestReplicate()), false)
end)

t.group('tooltip module')

local function startWithTable(options)
	local game = FakeGame.new({
		now = NOW,
		itemInfo = options and options.itemInfo
			or { [LINEN] = { name = 'Linen Cloth', maxStack = 20, vendorPrice = 13 } },
		hasProcessor = options and options.hasProcessor,
	})
	game.env.AHledgerAPI = FakeGame.newAHledgerAPI({ market = MARKET, updated = NOW - 7200, rows = AHLEDGER_ROWS })
	return game, FakeGame.startAddon(t, game)
end

t.test('item tooltips off the bags get Buy and the prices age, no Sell, no credit; a modifier redraws', function()
	local game, addon = startWithTable()
	local lines = game:ShowItemTooltip(LINEN)
	t.eq(lines[1].left, BUY_TITLE)
	t.eq(lines[1].right, nil, 'no age on the title')
	t.eq(lines[2].left, 'Price')
	t.eq(lines[3].left, ' ', 'the separator line between the sections')
	t.eq(lines[4].left, 'Prices from 2 h ago', 'no scan: AHledger dates the listing')
	t.eq(lines[5].left, '', 'then the closing separator, collapsed as the last line')
	t.eq(#lines, 5, 'no Sell section off the bags, no credit line')
	game.modifiers.shift = true
	game:Fire('MODIFIER_STATE_CHANGED', 'LSHIFT', 1)
	t.eq(game.env.GameTooltip.refreshed, 1)
	local detailed = game.env.GameTooltip.lines
	t.eq(detailed[2].left, 'Price', 'Shift no longer switches to a unit view')
	t.truthy(#detailed > 5, 'Shift shows the detail block')
	t.same(addon.errors, {})
end)

t.test('the Buy section reads what a vendor charges from VendorPrices, and nothing with vendors off', function()
	local game, addon = startWithTable()
	local asked = {}
	addon.vendorPrices = {
		BuyPrice = function(_, itemId)
			asked[#asked + 1] = itemId
			return { price = 40, stackPrice = 40, stack = 1, source = 'seen' }
		end,
	}
	local lines = game:ShowItemTooltip(LINEN)
	t.same(asked, { LINEN })
	t.eq(lines[2].left, 'Vendor')
	t.eq(lines[2].right, FakeGame.coins('40c'))
	t.eq(lines[3].left, 'Price')
	addon.vendorPrices = nil
	t.eq(game:ShowItemTooltip(LINEN)[2].left, 'Price', 'no vendor prices, no row')
	t.same(addon.errors, {})
end)

t.test('the host Tooltip class survives every feature loading', function()
	local _, addon = startWithTable()
	t.eq(type(addon.Tooltip.new), 'function', 'ns.Tooltip is still the host class')
	t.eq(addon.Tooltip.SEPARATOR_KIND, 'separator')
	t.eq(addon.Tooltip.vendorError, nil, 'the feature keeps its state on its own table')
	t.truthy(addon.TooltipFeature ~= addon.Tooltip)
end)

t.test('a vendor price lookup that fails drops only the Vendor row', function()
	local game, addon = startWithTable()
	addon.vendorPrices = {
		BuyPrice = function()
			error('vendor store broke')
		end,
	}
	local lines = game:ShowItemTooltip(LINEN)
	t.eq(lines[2].left, 'Price')
	t.eq(lines[4].left, 'Prices from 2 h ago', 'the rest still shows')
	t.truthy(addon.TooltipFeature.vendorError:find('vendor store broke', 1, true), 'the first error is kept')
	addon.vendorPrices.BuyPrice = function()
		error('second failure')
	end
	game:ShowItemTooltip(LINEN)
	t.eq(addon.TooltipFeature.vendorError:find('second failure', 1, true), nil, 'only the first')
	t.same(game.printed, {}, 'never printed')
	t.same(addon.errors, {})
end)

t.test('vendor details follow the detail block: the chosen modifier, Never and Always', function()
	local game, addon = startWithTable()
	addon.vendorPrices = {
		BuyPrice = function()
			return DISCOUNTED_READ
		end,
	}
	local function hasDetails()
		return find(game:ShowItemTooltip(LINEN), 'Sold by') ~= nil
	end
	t.eq(hasDetails(), false, 'no modifier held')
	game.modifiers.shift = true
	game:Fire('MODIFIER_STATE_CHANGED', 'LSHIFT', 1)
	t.truthy(find(game.env.GameTooltip.lines, 'Sold by'), 'Shift, the default modifier, through the redraw')
	t.truthy(find(game.env.GameTooltip.lines, 'Vendor pays'), 'with the detail vendor line beside it')
	addon.host.RunCommand('set tooltip.detailModifier ctrl')
	t.eq(hasDetails(), false, 'Shift is not the chosen modifier now')
	game.modifiers.shift, game.modifiers.ctrl = false, true
	t.eq(hasDetails(), true, 'Ctrl opens them')
	addon.host.RunCommand('set tooltip.detailModifier alt')
	t.eq(hasDetails(), false, 'Ctrl is not the chosen modifier now')
	game.modifiers.ctrl, game.modifiers.alt = false, true
	t.eq(hasDetails(), true, 'Alt opens them')
	game.modifiers.alt = false
	game:Fire('MODIFIER_STATE_CHANGED', 'LALT', 1)
	t.eq(find(game.env.GameTooltip.lines, 'Sold by'), nil, 'letting go of Alt closes them through the redraw')
	game.modifiers.alt = true
	addon.host.RunCommand('set tooltip.detailShown off')
	t.eq(hasDetails(), false, 'Never hides them, modifier or not')
	game.modifiers.alt = false
	addon.host.RunCommand('set tooltip.detailShown always')
	t.eq(hasDetails(), true, 'Always shows them with no modifier, the gamepad path')
	addon.host.RunCommand('set tooltip.detailVendorInfo off')
	t.eq(hasDetails(), false, 'the vendor details setting hides them')
	t.truthy(find(game.env.GameTooltip.lines, 'Vendor pays'), 'Vendor pays follows its own setting')
	t.same(addon.errors, {})
end)

t.test('the tooltip settings: vendor details on by default, no sell time settings', function()
	local _, addon = startWithTable()
	local byKey = {}
	for _, setting in ipairs(addon.host.Module('tooltip').definition.settings) do
		byKey[setting.key] = setting
	end
	t.eq(byKey.detailVendorInfo.label, 'Detail: vendor details')
	t.eq(byKey.detailVendorInfo.default, true)
	t.eq(byKey.detailVendor.label, 'Detail: vendor pays')
	t.eq(byKey.detailSellTime, nil)
	t.eq(byKey.sellTimeNote, nil)
end)

t.test('saved sell time settings from earlier versions are dropped on load', function()
	local game = FakeGame.new({ now = NOW })
	local saved = { detailSellTime = true, sellTimeNote = false, detailTrace = false }
	local addon = FakeGame.startAddon(t, game, function(addonNs)
		addonNs.store:Settings().tooltip = saved
	end)
	t.eq(saved.detailSellTime, nil)
	t.eq(saved.sellTimeNote, nil)
	t.eq(addon.host.Module('tooltip'):Setting('detailTrace'), false, 'current settings stay')
	t.same(addon.errors, {})
end)

t.test('shown rules come from the store, default first', function()
	local game, addon = startWithTable()
	addon.store.db.shownRules.tooltip = { 'median' }
	local lines = game:ShowItemTooltip(LINEN)
	t.eq(find(lines, 'Median'), nil, 'the other rules wait for the detail view')
	t.eq(#lines, 5)
	addon.host.RunCommand('set tooltip.detailShown always')
	lines = game:ShowItemTooltip(LINEN)
	t.eq(lines[3].left, ' ', 'the detail block opens with its own separator')
	t.eq(lines[4].left, 'Median')
	t.eq(lines[4].right, FakeGame.coins('1s 20c'))
end)

t.test('when the detail block shows, and its modifier, are settings', function()
	local game, addon = startWithTable()
	addon.host.RunCommand('set tooltip.detailShown always')
	t.truthy(#game:ShowItemTooltip(LINEN) > 5)
	addon.host.RunCommand('set tooltip.detailShown modifier')
	addon.host.RunCommand('set tooltip.detailModifier alt')
	game.modifiers.alt = true
	local lines = game:ShowItemTooltip(LINEN)
	t.truthy(#lines > 5)
	t.eq(lines[2].left, 'Price', 'Alt shows the detail, the Buy rows as they were')
	addon.host.RunCommand('set tooltip.detailShown off')
	t.eq(#game:ShowItemTooltip(LINEN), 5)
end)

t.test('items without data get no lines', function()
	local game = startWithTable()
	t.same(game:ShowItemTooltip(SWORD), {})
end)

t.test('switching the module off removes its lines and its event, and back on restores them', function()
	local game, addon = startWithTable()
	addon.host.Disable('tooltip')
	t.same(game:ShowItemTooltip(LINEN), {})
	t.eq(game.frame.events.MODIFIER_STATE_CHANGED, nil)
	addon.host.Enable('tooltip')
	t.eq(#game:ShowItemTooltip(LINEN), 5)
	t.eq(#game.postCalls, 1)
end)

t.test('a modifier change redraws only an item tooltip, and never in combat', function()
	local game = startWithTable()
	game:ShowItemTooltip(LINEN)
	local tooltip = game.env.GameTooltip
	game.inCombat = true
	game:Fire('MODIFIER_STATE_CHANGED', 'LSHIFT', 1)
	t.eq(tooltip.refreshed, nil, 'in combat')
	game.inCombat = false
	tooltip.itemLink = nil
	game:Fire('MODIFIER_STATE_CHANGED', 'LSHIFT', 1)
	t.eq(tooltip.refreshed, nil, 'no item shown')
end)

t.test('a tooltip hook that breaks is reported, never thrown into the client', function()
	local game, addon = startWithTable()
	local brokenData = setmetatable({}, {
		__index = function()
			error('data broke')
		end,
	})
	game.postCalls[1].handler(game.env.GameTooltip, brokenData)
	t.eq(#addon.errors, 1)
	t.truthy(addon.errors[1]:find('data broke', 1, true), addon.errors[1])
end)

t.test('secret values on a tooltip are skipped', function()
	local game, addon = startWithTable()
	game.secretValues = { [LINEN] = true }
	local tooltip = game.env.GameTooltip
	tooltip.lines, tooltip.itemLink = {}, nil
	game.postCalls[1].handler(tooltip, { id = LINEN })
	t.same(tooltip.lines, {})
	t.same(addon.errors, {})
end)

t.group('tooltip: the bag decision')

local GAVEL_PIXELS
do
	local coords, width, height = ns.Icons.texcoords.gavel, ns.Icons.atlasWidth, ns.Icons.atlasHeight
	GAVEL_PIXELS = string.format(
		':%d:%d:%d:%d:',
		math.floor(coords[1] * width + 0.5),
		math.floor(coords[2] * width + 0.5),
		math.floor(coords[3] * height + 0.5),
		math.floor(coords[4] * height + 0.5)
	)
end

local function bagSlot(bag, slot)
	return {
		GetBagID = function()
			return bag
		end,
		GetID = function()
			return slot
		end,
	}
end

t.test('lines: the Signal sits at the right end of the Sell title, glyph and word in its tone', function()
	local tones = {
		post = { 'Post', 'color.state.success' },
		sell = { 'Vendor', 'color.state.info' },
		wait = { 'Wait', 'color.text.secondary' },
	}
	for decision, tone in pairs(tones) do
		local titleLine = sellLines(build({ stackCount = 20, advice = { decision = decision, code = 'x' } }))[1]
		t.eq(titleLine.right, ns.Badges.decisionLabel(decision, icons), decision)
		t.truthy(titleLine.right:find(tone[1] .. '$'), 'the word stays next to the glyph')
		t.same(titleLine.rightColor, theme:Color(tone[2]), decision)
	end
	local post = build({ stackCount = 20, advice = { decision = 'post', code = 'ah' } })
	t.truthy(sellLines(post)[1].right:find(GAVEL_PIXELS, 1, true), 'the badge glyph')
	t.eq(find(post, 'Signal'), nil, 'no Signal row of its own')
	t.eq(#post, 8, 'post: no reason line')
	for _, advice in ipairs({ { decision = 'undecided' }, { decision = 'nonsense' }, false }) do
		local titleLine = sellLines(build({ stackCount = 20, advice = advice or nil }))[1]
		t.eq(titleLine.right, nil, 'no Signal for ' .. tostring(advice and advice.decision))
	end
end)

t.test('lines: the row the Signal picks stays lit; the other Sell rows are muted, coins dimmed', function()
	local secondary, primary, muted =
		theme:Color('color.text.secondary'), theme:Color('color.text.primary'), theme:Color('color.text.muted')
	local litRows = { post = 'Price', wait = 'Price', sell = 'Vendor', undecided = 'both' }
	for decision, litLabel in pairs(litRows) do
		local rows = sellLines(build({ stackCount = 20, advice = { decision = decision, code = 'x' } }))
		t.same({ rows[2].left, rows[3].left }, { 'Vendor', 'Price' }, decision)
		for index = 2, 3 do
			local row = rows[index]
			local isLit = litLabel == 'both' or row.left == litLabel
			local label = decision .. ' ' .. row.left
			t.same(row.color, isLit and secondary or muted, label)
			t.same(row.rightColor, isLit and primary or muted, label)
			t.eq(row.right:find(TooltipLines.DIMMED_COIN_TINT, 1, true) ~= nil, not isLit, label)
		end
	end
	local dimmed = TooltipLines.money(260):gsub(':2:0|t', ':2:0' .. TooltipLines.DIMMED_COIN_TINT .. '|t')
	t.eq(TooltipLines.money(260, true), dimmed, 'the same coins, tinted')
end)

t.test('lines: soulbound or refused by the AH, no Price rows and a Vendor Signal', function()
	local lines = build({ stackCount = 20, item = { canAuction = false }, advice = { decision = 'sell' } })
	t.same(texts(lines), {
		sellTitle(20, 'sell'),
		'Vendor | ' .. coins('2s 60c'),
	}, 'no Buy listing, no Sell Price, so no prices to date either')
	t.same(lines[2].rightColor, theme:Color('color.text.primary'), 'the Vendor row is lit')
end)

t.test('lines: junk sells at the vendor alone, no Sell Price row', function()
	t.same(texts(build({ stackCount = 20, item = { isJunk = true }, advice = { decision = 'sell' } })), {
		BUY_TITLE,
		'Price | ' .. coins('90c'),
		SEPARATOR,
		sellTitle(20, 'sell'),
		'Vendor | ' .. coins('2s 60c'),
		SEPARATOR,
		'Prices from 12 min ago',
	})
end)

local WAIT = {
	decision = 'wait',
	code = 'marketLow',
	underTypicalPercent = 32,
	gainOverVendor = 12345,
}

-- The Sell section's small reason rows, as { label, value } pairs.
local function reasonRows(lines)
	local rows = {}
	for _, line in ipairs(sellLines(lines)) do
		if line.textSize == 'small' then
			rows[#rows + 1] = { line.left, line.right }
		end
	end
	return rows
end

t.test('lines: Sell title with Wait, Vendor, Price, then the wait reason rows last', function()
	local lines = build({ stackCount = 12, advice = WAIT, icons = icons })
	t.same(texts(sellLines(lines)), {
		sellTitle(12, 'wait'),
		'Vendor | ' .. TooltipLines.money(156, true),
		'Price | ' .. coins('10s 71c'),
		'Lowest listing | 32% under usual',
		'Market | Steady',
		'Over vendor × 12 | +' .. TooltipLines.money(12345),
	})
	for index = 7, 9 do
		local row = lines[index]
		t.eq(row.wrap, nil, 'a row never wraps')
		t.eq(row.left:find('[.;:·]'), nil, row.left)
		t.eq(row.right:find('[.;:·]$'), nil, row.right)
		t.eq(row.right:find(' - ', 1, true), nil, row.right)
		t.eq(row.left:find('Wait', 1, true), nil, 'the word Wait stays on the Signal')
	end
	t.truthy(lines[9].right:find(COIN_ICONS.g, 1, true), 'money in coins')
end)

t.test('lines: a low wait keeps its reason rows, then the low-confidence line closes Sell', function()
	local reasons = { { code = 'fewSales', level = 'low', text = 'few sales' } }
	local lowQuote = quote({
		prices = { { ruleId = 'realistic', name = 'Realistic', isDefault = true, price = price(94, 'low', reasons) } },
	})
	local sell = texts(sellLines(build({ quote = lowQuote, stackCount = 12, advice = WAIT, icons = icons })))
	t.eq(sell[3], 'Price | ' .. LOW_ICON .. ' ' .. coins('10s 71c'))
	t.eq(sell[4], 'Lowest listing | 32% under usual')
	t.eq(sell[#sell], 'Low confidence, few sales')
end)

t.test('lines: the wait reason rows are dimmer than the other rows, labels and values alike', function()
	local lines = build({ stackCount = 20, advice = WAIT, icons = icons })
	local muted = theme:Color('color.text.muted')
	for index = 7, 9 do
		t.same(lines[index].color, muted, lines[index].left)
		t.same(lines[index].rightColor, muted, lines[index].left)
	end
	t.same(lines[6].color, theme:Color('color.text.secondary'), 'the lit Price row keeps its colours')
	t.same(lines[6].rightColor, theme:Color('color.text.primary'))
end)

t.test('lines: the wait reason rows hang off the Sell rows, small and indented a grid step', function()
	local lines = build({ stackCount = 20, advice = WAIT, icons = icons })
	for index = 7, 9 do
		t.eq(lines[index].textSize, 'small', lines[index].left)
		t.eq(lines[index].indent, theme:Number('space.3'), lines[index].left)
	end
	t.eq(theme:Number('space.3'), 16, 'a whole grid step')
	for index = 1, 6 do
		t.eq(lines[index].textSize, nil, texts(lines)[index])
		t.eq(lines[index].indent, nil, texts(lines)[index])
	end
end)

t.test('lines: the wait gain is the stack gain, a single item without a count', function()
	t.same(reasonRows(build({ stackCount = 20, advice = WAIT, icons = icons }))[3], {
		'Over vendor × 20',
		'+' .. TooltipLines.money(12345),
	})
	local single = build({ stackCount = 1, advice = WAIT, icons = icons })
	t.same(reasonRows(single)[3], { 'Over vendor', '+' .. TooltipLines.money(12345) })
end)

t.test('lines: the wait reason shows in the detail view too, still in the Sell section', function()
	local lines = build({ stackCount = 20, advice = WAIT, icons = icons, isDetail = true })
	t.same(reasonRows(lines)[1], { 'Lowest listing', '32% under usual' })
end)

t.test('lines: a wait missing its facts still names the decision, without a reason', function()
	local lines = build({ stackCount = 20, advice = { decision = 'wait', code = 'marketLow' }, icons = icons })
	t.eq(sellLines(lines)[1].right, ns.Badges.decisionLabel('wait', icons))
	t.eq(find(lines, 'Lowest listing'), nil)
	t.eq(#lines, 8, 'no reason rows')
end)

t.test('lines: every row is one short line with no tooltip-only facts and no credit', function()
	local credited = quote()
	credited.credit = 'Prices from AHledger (ahledger.com)'
	local lines = build({ quote = credited, stackCount = 12, advice = WAIT, icons = icons })
	t.eq(find(lines, 'AHledger'), nil, 'the credit lives in the options panel and the window footer')
	for _, line in ipairs(lines) do
		if line.kind ~= TooltipLines.SEPARATOR then
			t.eq(line.wrap, nil, line.left)
			local plain = (line.left .. ' ' .. (line.right or '')):gsub('|T.-|t', 'II')
			t.truthy(#plain <= 36, plain)
			t.eq(plain:find('%.$'), nil, plain)
			t.eq(plain:find('[;·]'), nil, plain)
		end
	end
end)

-- The Sell title among a tooltip's lines, and its index.
local function sellTitleOf(lines)
	for index, line in ipairs(lines) do
		if (line.left or ''):find(SELL_WORD_PATTERN, 1, true) then
			return line, index
		end
	end
	return nil
end

t.test('module: a bag slot tooltip names the decision its badge shows', function()
	local game, addon = startWithTable()
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 20 }
	game.env.GameTooltip.owner = bagSlot(0, 3)
	local titleLine = sellTitleOf(game:ShowItemTooltip(LINEN))
	t.truthy(titleLine and titleLine.right:find(GAVEL_PIXELS, 1, true), tostring(titleLine and titleLine.right))
	t.truthy(titleLine and titleLine.right:find('Post', 1, true))
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 20, isBound = true }
	local bound = game:ShowItemTooltip(LINEN)
	t.truthy(sellTitleOf(bound).right:find('Vendor$'), 'bound: sold to a vendor, never posted')
	t.eq(find(bound, 'Price'), nil, 'bound: no AH price, Buy or Sell')
	game.env.GameTooltip.owner = nil
	t.eq(sellTitleOf(game:ShowItemTooltip(LINEN)), nil, 'not in the bags: no Sell section')
	t.same(addon.errors, {})
end)

t.test("module: the game's sell line hides only where the Vendor row shows, with the module on", function()
	local game, addon = startWithTable()
	t.eq(#game.linePreCalls, 1)
	local call = game.linePreCalls[1]
	t.eq(call.lineType, game.env.Enum.TooltipDataLineType.SellPrice)
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 20 }
	local tooltip = game.env.GameTooltip
	tooltip.owner = bagSlot(0, 3)
	game:ShowItemTooltip(LINEN)
	t.eq(call.handler(tooltip), true, 'an owned bag slot')
	tooltip.owner = nil
	t.eq(call.handler(tooltip), nil, 'elsewhere the game line stays')
	tooltip.owner = bagSlot(0, 4)
	t.eq(call.handler(tooltip), nil, 'an empty slot')
	tooltip.owner = bagSlot(0, 3)
	addon.host.Disable('tooltip')
	t.eq(call.handler(tooltip), nil, 'module off')
	addon.host.Enable('tooltip')
	t.eq(call.handler(tooltip), true)
	t.eq(#game.linePreCalls, 1, 'installed once')
	t.same(addon.errors, {})
end)

-- An owner the client anchors item tooltips to that is not a bag slot (a paper doll slot, a
-- merchant button): no bag id, and its parent has the frame default id, 0.
local function frameWithoutBag(id)
	return {
		GetID = function()
			return id
		end,
		GetParent = function()
			return {
				GetID = function()
					return 0
				end,
			}
		end,
	}
end

t.test('module: the paper doll and a merchant button are not bag slots, whatever the backpack holds', function()
	local game, addon = startWithTable()
	local call = game.linePreCalls[1]
	local tooltip = game.env.GameTooltip
	game.containerItems['0:1'] = { itemID = 4306, stackCount = 5 }
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 20 }
	tooltip.owner = frameWithoutBag(1)
	tooltip.processingInfo = { getterName = 'GetInventoryItem', getterArgs = { 'player', 1 } }
	t.eq(sellTitleOf(game:ShowItemTooltip(LINEN)), nil, 'paper doll: no Sell section')
	t.eq(call.handler(tooltip), nil, 'paper doll: the game sell line stays')
	tooltip.owner = frameWithoutBag(3)
	tooltip.processingInfo = { getterName = 'GetMerchantItem', getterArgs = { 3 } }
	t.eq(sellTitleOf(game:ShowItemTooltip(LINEN)), nil, 'merchant item 3: backpack slot 3 holds the same item')
	t.eq(call.handler(tooltip), nil, 'merchant: the game sell line stays')
	tooltip.processingInfo = nil
	tooltip.owner = frameWithoutBag(1)
	t.eq(sellTitleOf(game:ShowItemTooltip(LINEN)), nil, 'no getter: the slot holds another item')
	t.eq(call.handler(tooltip), nil, 'no getter: the item ids differ')
	t.same(addon.errors, {})
end)

t.test('module: the GetBagItem getter names the bag slot, whatever the owner frame is', function()
	local game, addon = startWithTable()
	local call = game.linePreCalls[1]
	local tooltip = game.env.GameTooltip
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 20 }
	tooltip.owner = {}
	tooltip.processingInfo = { getterName = 'GetBagItem', getterArgs = { 0, 3 } }
	local lines = game:ShowItemTooltip(LINEN)
	t.truthy(sellTitleOf(lines), 'the Sell section')
	local stackVendor = find(lines, TooltipLines.money(13 * 20)) or find(lines, TooltipLines.money(13 * 20, true))
	t.truthy(stackVendor, 'the vendor pays for the whole stack of 20')
	t.eq(call.handler(tooltip), true, 'the game sell line hides')
	t.same(addon.errors, {})
end)

t.test("module: the game's sell line stays when the Vendor row has no figure", function()
	local game, addon = startWithTable({ itemInfo = { [LINEN] = { name = 'Linen Cloth', maxStack = 20 } } })
	local call = game.linePreCalls[1]
	local tooltip = game.env.GameTooltip
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 20 }
	tooltip.owner = bagSlot(0, 3)
	local lines = game:ShowItemTooltip(LINEN)
	t.truthy(sellTitleOf(lines), 'the Sell section shows, its Vendor row an em dash')
	t.eq(call.handler(tooltip), nil, 'no vendor figure: the game line stays')
	t.same(addon.errors, {})
end)

t.test("module: the game's sell line stays while Haggler has no prices to draw", function()
	local game, addon = startWithTable()
	local call = game.linePreCalls[1]
	local tooltip = game.env.GameTooltip
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 20 }
	tooltip.owner = bagSlot(0, 3)
	game:ShowItemTooltip(LINEN)
	local prices = addon.prices
	addon.prices = nil
	t.eq(call.handler(tooltip), nil, 'no price service: nothing drawn, the game line stays')
	addon.prices = prices
	t.eq(call.handler(tooltip), true)
	t.same(addon.errors, {})
end)

t.test('module: a bound item the open AH says yes to reads Vendor, with no Price rows', function()
	local game, addon = startWithTable()
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 20, isBound = true }
	game.env.C_AuctionHouse.IsSellItemValid = function()
		return true
	end
	game.env.AuctionHouseFrame:Show()
	game:Fire('AUCTION_HOUSE_SHOW')
	game.env.GameTooltip.owner = bagSlot(0, 3)
	local lines = game:ShowItemTooltip(LINEN)
	t.truthy(sellTitleOf(lines).right:find('Vendor$'), 'the Signal is Vendor')
	t.eq(find(lines, 'Price'), nil, 'no AH price, Buy or Sell')
	t.same(addon.errors, {})
end)

t.test('module: a secret item link proves no bag slot', function()
	local game, addon = startWithTable()
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 20 }
	local tooltip = game.env.GameTooltip
	tooltip.owner = bagSlot(0, 3)
	game:ShowItemTooltip(LINEN)
	t.truthy(addon.wow:TooltipBagSlot(tooltip), 'a plain link: the owner proves the slot')
	game.secretValues[tooltip.itemLink] = true
	t.eq(addon.wow:TooltipBagSlot(tooltip), nil, 'a secret link is never read')
	t.same(addon.errors, {})
end)

t.test('module: the sell line check reads the vendor price, never a full quote', function()
	local game, addon = startWithTable()
	local call = game.linePreCalls[1]
	local tooltip = game.env.GameTooltip
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 20 }
	tooltip.owner = bagSlot(0, 3)
	game:ShowItemTooltip(LINEN)
	local fullQuote = addon.prices.Quote
	local quoteCalls = 0
	addon.prices.Quote = function(...)
		quoteCalls = quoteCalls + 1
		return fullQuote(...)
	end
	t.eq(call.handler(tooltip), true)
	addon.prices.Quote = fullQuote
	t.eq(quoteCalls, 0)
	t.same(addon.errors, {})
end)

t.test('module: a bag slot tooltip says why its item waits', function()
	local game, addon = startWithTable()
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 20 }
	game.env.GameTooltip.owner = bagSlot(0, 3)
	local forItem = addon.Advice.forItem
	addon.Advice.forItem = function()
		return WAIT
	end
	local lines = game:ShowItemTooltip(LINEN)
	addon.Advice.forItem = forItem
	t.truthy(find(lines, 'Wait'), 'the decision')
	t.truthy(find(lines, '32% under usual'), 'and why')
	t.same(addon.errors, {})
end)

t.test('module: the wait reason rows reach the tooltip small, indented and muted', function()
	local game, addon = startWithTable()
	game.containerItems['0:3'] = { itemID = LINEN, stackCount = 20 }
	local tooltip = game.env.GameTooltip
	tooltip.owner = bagSlot(0, 3)
	local forItem = addon.Advice.forItem
	addon.Advice.forItem = function()
		return WAIT
	end
	local lines = game:ShowItemTooltip(LINEN)
	addon.Advice.forItem = forItem
	local muted, secondary = theme:Color('color.text.muted'), theme:Color('color.text.secondary')
	local small, normal = game.env.GameTooltipTextSmall, game.env.GameTooltipText
	local _, signalIndex = sellTitleOf(lines)
	t.truthy(signalIndex, 'a Sell title with the Signal')
	t.same(
		{ lines[signalIndex].rr, lines[signalIndex].rg, lines[signalIndex].rb },
		{ secondary.r, secondary.g, secondary.b },
		'Wait in its tone'
	)
	t.same({ lineFonts(game, tooltip, signalIndex) }, { normal, normal })
	t.same({ lineFonts(game, tooltip, signalIndex + 2) }, { normal, normal }, 'the price rows')
	for index = signalIndex + 3, signalIndex + 5 do
		local line = lines[index]
		t.eq(line.left:sub(1, #SPACER_16), SPACER_16, line.left)
		t.same(
			{ line.lr, line.lg, line.lb, line.rr, line.rg, line.rb },
			{ muted.r, muted.g, muted.b, muted.r, muted.g, muted.b },
			line.left
		)
		t.same({ lineFonts(game, tooltip, index) }, { small, small }, line.left)
		t.same(
			{ lineColors(game, tooltip, index) },
			{ { muted.r, muted.g, muted.b, 1 }, { muted.r, muted.g, muted.b, 1 } },
			'the muted colour reaches the font strings'
		)
	end
	t.same({ lineFonts(game, tooltip, signalIndex + 6) }, { normal, normal }, 'the closing line below')
	t.same(addon.errors, {})
end)

t.group('tooltip: disenchant (H12)')

local DISENCHANT_ROW = 'Disenchant'
local ESTIMATE = theme:Wrap('color.text.muted', '≈') .. ' '
local DISENCHANT_ADVICE = { decision = 'disenchant', code = 'disenchantBeatsBest', gainOverBest = 500 }

local function sellRowNamed(lines, label)
	for _, line in ipairs(sellLines(lines)) do
		if line.left == label then
			return line
		end
	end
	return nil
end

t.test('lines: the Disenchant row comes last, its estimate marked, muted unless the Signal picks it', function()
	local lines = build({ stackCount = 3, advice = { decision = 'post', code = 'ah' }, disenchant = { copper = 1234 } })
	local row = sellRowNamed(lines, DISENCHANT_ROW)
	t.eq(row.right, ESTIMATE .. TooltipLines.money(1234, true))
	t.same(row.color, theme:Color('color.text.muted'))
	t.same(row.rightColor, theme:Color('color.text.muted'))
	t.eq(sellLines(lines)[#sellLines(lines)], row, 'after Vendor and Price')
	t.same(sellRowNamed(lines, 'Price').color, theme:Color('color.text.secondary'), 'Post keeps Price lit')
end)

t.test('lines: Disenchant picked lights its row and the Signal, the others muted', function()
	local lines = build({ stackCount = 3, advice = DISENCHANT_ADVICE, disenchant = { copper = 1234 } })
	t.eq(sellTitleOf(lines).right, ns.Badges.decisionLabel('disenchant', icons))
	t.truthy(sellTitleOf(lines).right:find('Disenchant$'), 'the word, with or without the glyph')
	t.same(sellTitleOf(lines).rightColor, theme:Color('color.state.neutral'))
	local row = sellRowNamed(lines, DISENCHANT_ROW)
	t.eq(row.right, ESTIMATE .. TooltipLines.money(1234))
	t.same(row.color, theme:Color('color.text.secondary'))
	t.same(row.rightColor, theme:Color('color.text.primary'))
	t.same(sellRowNamed(lines, 'Vendor').color, theme:Color('color.text.muted'))
	t.same(sellRowNamed(lines, 'Price').color, theme:Color('color.text.muted'))
end)

t.test('lines: an item that cannot be disenchanted has no row', function()
	local lines = build({ stackCount = 3, advice = { decision = 'post', code = 'ah' } })
	t.eq(sellRowNamed(lines, DISENCHANT_ROW), nil)
	t.eq(find(lines, 'Disenchant'), nil)
end)

t.test('lines: an unpriced result gets a reason row; none priced reads an em dash', function()
	local partly = build({ disenchant = { copper = 120, missingNames = { 'Lesser Magic Essence' } } })
	local reasons = reasonRows(partly)
	t.same(reasons, { { 'No price', 'Lesser Magic Essence' } })
	local none = build({ disenchant = { missingNames = { 'Strange Dust', 'Lesser Magic Essence' } } })
	t.eq(sellRowNamed(none, DISENCHANT_ROW).right, TooltipLines.EMPTY_PRICE, 'no estimate mark on a dash')
	t.eq(#reasonRows(none), 2)
end)

t.test('lines: the Wait reasons stay under Price, the Disenchant row after them', function()
	local lines =
		build({ stackCount = 12, advice = WAIT, disenchant = { copper = 900, missingNames = { 'Strange Dust' } } })
	t.same(texts(sellLines(lines)), {
		sellTitle(12, 'wait'),
		'Vendor | ' .. TooltipLines.money(156, true),
		'Price | ' .. coins('10s 71c'),
		'Lowest listing | 32% under usual',
		'Market | Steady',
		'Over vendor × 12 | +' .. TooltipLines.money(12345),
		'Disenchant | ' .. ESTIMATE .. TooltipLines.money(900, true),
		'No price | Strange Dust',
	})
end)

t.test('lines: a bracket with no known yield reads an em dash and Yield unknown, not No price', function()
	local lines = build({ disenchant = { missingNames = {}, isYieldUnknown = true } })
	t.eq(sellRowNamed(lines, DISENCHANT_ROW).right, TooltipLines.EMPTY_PRICE)
	t.same(reasonRows(lines), { { 'Yield unknown', nil } })
end)

t.test('lines: a bound item keeps the Disenchant row with no Price row', function()
	local lines = build({ item = { canAuction = false }, advice = DISENCHANT_ADVICE, disenchant = { copper = 900 } })
	t.eq(sellRowNamed(lines, 'Price'), nil)
	t.truthy(sellRowNamed(lines, DISENCHANT_ROW))
end)

-- An Uncommon armour piece of item level 10 (Strange Dust 80%, Lesser Magic Essence 20%), the
-- enchanter wand the client flags, and AHledger prices for the dust and the boots only.
local BOOTS, STRANGE_DUST, MAGIC_ESSENCE, ENCHANTER_WAND = 15000, 10940, 10938, 11287
-- A Rare armour piece of item level 10: Forever's bracket 5-15 has no known yield.
local RARE_BRACERS = 15001

local function startWithDisenchant()
	local game = FakeGame.new({
		now = NOW,
		itemInfo = {
			[LINEN] = { name = 'Linen Cloth', maxStack = 20, vendorPrice = 13 },
			[BOOTS] = { name = 'Green Boots', maxStack = 1, vendorPrice = 50, classID = 4, quality = 2, itemLevel = 10 },
			[ENCHANTER_WAND] = {
				name = 'Wand',
				maxStack = 1,
				vendorPrice = 50,
				classID = 2,
				quality = 3,
				itemLevel = 13,
			},
			[RARE_BRACERS] = {
				name = 'Blue Bracers',
				maxStack = 1,
				vendorPrice = 50,
				classID = 4,
				quality = 3,
				itemLevel = 10,
			},
			[STRANGE_DUST] = { name = 'Strange Dust', maxStack = 20, vendorPrice = 0 },
			[MAGIC_ESSENCE] = { name = 'Lesser Magic Essence', maxStack = 10, vendorPrice = 0 },
		},
	})
	local rows = {
		[LINEN] = AHLEDGER_ROWS[LINEN],
		[BOOTS] = { 60, 55, 10, 60, 60, 50, 70, 2 },
		[ENCHANTER_WAND] = { 60, 55, 10, 60, 60, 50, 70, 2 },
		[STRANGE_DUST] = { 1000, 950, 500, 1000, 1000, 900, 1100, 45 },
	}
	game.env.AHledgerAPI = FakeGame.newAHledgerAPI({ market = MARKET, updated = NOW - 7200, rows = rows })
	local addon = FakeGame.startAddon(t, game)
	game.env.GameTooltip.owner = bagSlot(0, 3)
	return game, addon
end

local function holding(game, itemId, fields)
	local slotItem = { itemID = itemId, stackCount = 1, hyperlink = 'item:' .. itemId, quality = 2 }
	for key, field in pairs(fields or {}) do
		slotItem[key] = field
	end
	game.containerItems['0:3'] = slotItem
	return game:ShowItemTooltip(itemId)
end

t.test('module: a disenchantable item shows the row; the Signal reads Disenchant only with the spell', function()
	local game, addon = startWithDisenchant()
	local without = holding(game, BOOTS)
	t.truthy(find(without, 'Disenchant |'), 'the row shows for a character without the spell')
	t.eq((sellTitleOf(without).right or ''):find('Disenchant'), nil)
	t.truthy(find(without, 'No price | Lesser Magic Essence'), 'the unpriced result says so')
	game.canDisenchant = true
	local with = holding(game, BOOTS)
	t.truthy(sellTitleOf(with).right:find('Disenchant$'), tostring(sellTitleOf(with).right))
	t.same(addon.errors, {})
end)

t.test('module: one price context a refresh, for the quote, the value and the estimate', function()
	local game, addon = startWithDisenchant()
	game.canDisenchant = true
	local prices = addon.prices
	local buildContext = prices.Context
	local contexts = 0
	prices.Context = function(self, options)
		contexts = contexts + 1
		return buildContext(self, options)
	end
	local lines = holding(game, BOOTS)
	prices.Context = nil
	t.truthy(find(lines, 'Disenchant |'), 'the estimate was priced')
	t.eq(contexts, 1)
	t.same(addon.errors, {})
end)

t.test('module: an item in a bracket with no known yield reads Yield unknown, never Disenchant', function()
	local game, addon = startWithDisenchant()
	game.canDisenchant = true
	local lines = holding(game, RARE_BRACERS, { quality = 3 })
	t.truthy(find(lines, 'Disenchant | ' .. TooltipLines.EMPTY_PRICE))
	t.truthy(find(lines, 'Yield unknown'))
	t.eq(find(lines, 'No price'), nil)
	t.eq((sellTitleOf(lines).right or ''):find('Disenchant'), nil)
	t.same(addon.errors, {})
end)

t.test('module: a flagged item gets no row and no Disenchant Signal', function()
	local game, addon = startWithDisenchant()
	game.canDisenchant = true
	local lines = holding(game, ENCHANTER_WAND, { quality = 3 })
	t.eq(find(lines, 'Disenchant'), nil)
	t.same(addon.errors, {})
end)

t.test('module: a soulbound item keeps the row and may read Disenchant, never Post', function()
	local game, addon = startWithDisenchant()
	local bound = holding(game, BOOTS, { isBound = true })
	t.truthy(find(bound, 'Disenchant |'))
	t.truthy(sellTitleOf(bound).right:find('Vendor$'), 'no spell: sold to a vendor')
	game.canDisenchant = true
	local withSpell = holding(game, BOOTS, { isBound = true })
	t.truthy(sellTitleOf(withSpell).right:find('Disenchant$'))
	t.eq(sellTitleOf(withSpell).right:find('Post'), nil)
	t.same(addon.errors, {})
end)
