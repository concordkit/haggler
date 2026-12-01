--[[
	TooltipLines: builds Haggler's tooltip lines from a price quote (PriceService:Quote). Pure:
	no game calls, so every line is tested in luajit.

	  build(input) -> Line[]
	  input = { quote, stackCount, isDetail, options, theme, advice?, icons?, vendorBuy?, isOwned?, item?,
	            disenchant? }
	  advice    = Advice.forItem's BagAdvice for a bag slot
	  vendorBuy = VendorPrices:BuyPrice's BuyPrice, what a vendor charges for the item
	  isOwned   = the tooltip is a bag slot's: the stack is the player's
	  item      = { canAuction?, isJunk? } for the owned stack
	  disenchant = { copper?, missingNames = { name... }, isYieldUnknown? } for an owned stack
	              that can be disenchanted (Engine/Disenchant's estimate, the unpriced results by
	              name; isYieldUnknown when its bracket lists no results); nil for any other
	  options = { detailTrace, detailSales, detailListings, detailVendor, detailVendorInfo }
	  detailVendor is the Vendor pays line; detailVendorInfo the Buy vendor detail rows

	The lines come in sections with a separator line ({ kind = 'separator' }, which the host
	draws as a rule) between each two. A section without rows is left out, separator and all.
	"Vendor" always means buying from or selling to a vendor, "Price" at the auction house. Icons
	sit only on the section titles and the money values. An empty price reads as an em dash.

	Buy: a title (the shopping cart) "Buy × 1", the count in the primary text colour, then what
	one unit costs: "Vendor" when a vendor sells it, and "Price", the lowest listing. A vendor
	price that is not a whole copper a unit (arrows) reads "Vendor × N" at the stack price. A
	price below the vendor's base (BuyPrice.isBasePrice false) carries the discount icon after it,
	or "Discounted" without the atlas. While the detail block shows, small rows go under it: who
	sold it, the standing it was read at as a word (left out when the price is a base kept from
	an earlier read), how long ago it was read, and "Limited stock"; each only when known, and
	only while detailVendorInfo is on. An item the AH will not take has no Price row.

	Sell, only for an owned stack: a title (coins) "Sell × N" with the Signal at its right end,
	the decision's glyph and word in its colour: Post, Vendor, Wait or Disenchant; an undecided
	item has none.
	Then the stack's rows: "Vendor", what a vendor pays for it (the game's own Sell Price line is
	hidden where this row shows), and "Price", what posting it at the default rule's price brings
	in after the 5% cut (Guardrail.saleNet; the deposit comes back on a sale). Junk and an item
	the AH will not take have no Price row. An item that can be disenchanted gets a "Disenchant"
	row last: its expected AH net after the 5% cut behind the estimate mark (≈, muted), an em
	dash when no result has a price, and a short reason row under it for each unpriced result.
	The row the Signal picks stays lit (Post and Wait: Price, Vendor: Vendor, Disenchant:
	Disenchant); the others are muted, label, value and coins. The Disenchant row is muted
	whenever the Signal is not Disenchant, for a character without the spell too. Details close the
	section: a Wait says why in short label and value rows (small, indented, muted): how far under
	the usual price the lowest listing is, that the market holds steady, and what posting at the
	usual price nets over the vendor. A low-confidence price carries the caution triangle before
	its value, here and in the detail block; while the detail block is off a wrapped line closes
	the section with "Low confidence" and its top reason.

	Detail, a section of its own after Sell: the other shown rules (Minimum and the like) for
	the stack, how the default rule got its price, every confidence reason, sales a day,
	listings and what a vendor pays. There is no sell time (user decision).

	Last, a muted "Prices from 3 h ago": the oldest age among the AH prices shown, left out when
	none has one.

	A label line stays short and anything that can grow long goes on a wrapped line of its own,
	so Haggler's own lines keep the tooltip narrow (an item name or another add-on may still
	widen it). Money reads with the game's coin icons, by texture path, as GetCoinTextureString
	writes it. The price source's credit is not in the tooltip: the options panel and the
	window footer carry it.
]]
local _, ns = ...

local TooltipLines = {}
ns.TooltipLines = TooltipLines

TooltipLines.SEPARATOR = 'separator'
-- The section titles: icon pair A (user, 2026-11-30), then the word and the count.
TooltipLines.BUY_ICON = 'shopping-cart'
TooltipLines.BUY_WORD = 'Buy'
TooltipLines.SELL_ICON = 'coins'
TooltipLines.SELL_WORD = 'Sell'
TooltipLines.VENDOR_LABEL = 'Vendor'
TooltipLines.EMPTY_PRICE = '—'
TooltipLines.FRESHNESS = 'Prices from %s'
-- What a vendor pays the player, apart from what a vendor charges.
TooltipLines.VENDOR_PAYS_LABEL = 'Vendor pays'
TooltipLines.DISCOUNT_ICON = 'badge-percent'
TooltipLines.DISCOUNT_FALLBACK = 'Discounted'
TooltipLines.VENDOR_NAME_LABEL = 'Sold by'
TooltipLines.VENDOR_STANDING_LABEL = 'Standing'
TooltipLines.VENDOR_READ_LABEL = 'Read'
TooltipLines.VENDOR_LIMITED = 'Limited stock'
-- The client's standing levels, 1 to 8, as the reputation pane names them.
local STANDING_WORDS = { 'Hated', 'Hostile', 'Unfriendly', 'Neutral', 'Friendly', 'Honored', 'Revered', 'Exalted' }
TooltipLines.PRICE_LABEL = 'Price'
-- The Sell row each Signal keeps lit; Wait holds out for a better AH price.
TooltipLines.LIT_ROWS = { post = 'price', wait = 'price', sell = 'vendor', disenchant = 'disenchant' }
TooltipLines.DISENCHANT_LABEL = 'Disenchant'
-- The DS estimate mark, muted, before a value that is an expectation and not a price.
TooltipLines.ESTIMATE_MARK = '≈'
TooltipLines.DISENCHANT_UNPRICED_LABEL = 'No price'
TooltipLines.DISENCHANT_YIELD_UNKNOWN_LABEL = 'Yield unknown'
TooltipLines.LOW_CONFIDENCE = 'Low confidence'
-- Why an item waits, one label and value row each; the Signal line already says Wait. A wait
-- only ever happens in a steady market (Advice), so Market always reads Steady.
TooltipLines.WAIT_LOWEST_LABEL = 'Lowest listing'
TooltipLines.WAIT_LOWEST_VALUE = '%d%% under usual'
TooltipLines.WAIT_MARKET_LABEL = 'Market'
TooltipLines.WAIT_MARKET_VALUE = 'Steady'
TooltipLines.WAIT_GAIN_LABEL = 'Over vendor'
-- The reason rows hang off the Sell rows by one grid step.
local REASON_INDENT_TOKEN = 'space.3'
-- A unit price says each; a stack reads ' × 12', the DS quantity format.
TooltipLines.EACH_SUFFIX = ' (each)'
TooltipLines.QUANTITY_MARK = ' × '
-- A count in its own column carries the sign too: '× 60'.
TooltipLines.COUNT_MARK = '× '
TooltipLines.OWN_SALES_VALUE = 'Own scans'
-- The price sources whose age the freshness line counts.
local MARKET_SOURCES = { scan = true, ahledger = true }
-- The detail line of a shown rule that fails validation.
TooltipLines.UNUSABLE_RULE_NAMED = "%s can't be used"
local SECONDS_PER_HOUR = 3600
local SECONDS_PER_DAY = 86400
local COPPER_PER_SILVER = 100
local COPPER_PER_GOLD = 10000
-- The client's own coin textures, referenced by path as GetCoinTextureString does: no art ships.
local COIN_ICONS = {
	gold = '|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0%s|t',
	silver = '|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0%s|t',
	copper = '|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0%s|t',
}
-- A muted row's coins: the 16 px coin textures tinted mid grey, as near half opacity as an
-- inline texture gets (|T has no alpha).
TooltipLines.DIMMED_COIN_TINT = ':16:16:0:16:0:16:128:128:128'
-- Low confidence is a caution (triangle-alert); circle-alert is for danger only. A high-level
-- reason informs and does not lower confidence (e.g. where sales a day comes from).
local LEVEL_COLORS =
	{ low = ns.IconSet.LOW_CONFIDENCE_COLOR, medium = 'color.state.warning', high = 'color.text.muted' }
local LEVEL_ICONS = { low = ns.IconSet.LOW_CONFIDENCE, medium = ns.IconSet.LOW_CONFIDENCE, high = 'info' }
local LEVEL_WORDS = { low = 'low confidence', medium = 'medium confidence' }
-- Text marks for a client or build without the icon atlas.
local LEVEL_MARKERS = { low = '(!)', medium = '(?)', high = '(i)' }
-- An inline icon of height 0 takes the line's own text height.
local LINE_HEIGHT_ICON = 0

-- Helpers live at the bottom of the file; declared here so they stay local.
local appendSection, buySection, sellSection, detailSection, freshnessSection, titleLine, sellTitleLine
local auctionHouseRow, sellRow, sellRows, priceRow, traceLines, reasonLines, salesLines, listingsLines
local vendorLine, hasAnyData, defaultEntry, color, levelIcon, topLowReason, lowReasonLine, capitalized
local iconSetFor, waitReasonRows, reasonRow, stackSuffix, detailRow, vendorRow, isPositiveFinite
local vendorPriceText, vendorDetailRows, noteAge, listingAge, sellPriceAges, hasSellPriceRow
local disenchantRows
-- One icon set per theme, built on first use instead of on every hover.
local iconSetsByTheme = setmetatable({}, { __mode = 'k' })

--- Builds the lines for one item; an item Haggler knows nothing about gets none.
--- @param input table see the file header
--- @return table Line[]
function TooltipLines.build(input)
	local quote = input.quote
	local isOwned = input.isOwned == true
	if not hasAnyData(quote, isOwned) then
		return {}
	end
	local item = type(input.item) == 'table' and input.item or {}
	local view = {
		stackCount = math.max(1, input.stackCount or 1),
		theme = input.theme,
		icons = input.icons or iconSetFor(input.theme),
		isDetail = input.isDetail,
		isVendorInfoShown = (input.options or {}).detailVendorInfo ~= false,
		vendorBuy = type(input.vendorBuy) == 'table' and input.vendorBuy or nil,
		isAuctionRefused = item.canAuction == false,
		isJunk = item.isJunk == true,
		disenchant = type(input.disenchant) == 'table' and input.disenchant or nil,
		-- The ages of the AH prices shown, for the freshness line.
		ages = {},
	}
	local advice = type(input.advice) == 'table' and input.advice or nil
	local lines = {}
	appendSection(lines, buySection(quote, view))
	if isOwned then
		appendSection(lines, sellSection(quote, advice, view))
	end
	if input.isDetail then
		appendSection(lines, detailSection(quote, input.options or {}, view))
	end
	if #lines > 0 then
		appendSection(lines, freshnessSection(view))
	end
	return lines
end

--- Whether a vendor price gives the Sell section's Vendor row a figure (the one test the row
--- itself uses). Where it does, the game's own Sell Price line can go.
--- @param vendorPrice unknown what a vendor pays for one unit (facts.vendor, vendorPrice)
--- @return boolean
function TooltipLines.isVendorFigure(vendorPrice)
	return isPositiveFinite(vendorPrice)
end

--- Copper with the game's coin icons, each amount before its coin ('1 20 5' with gold, silver
--- and copper coins); parts that are zero are left out, as the game does (0 copper for nothing).
--- isDimmed tints the coins grey for a muted row.
function TooltipLines.money(copper, isDimmed)
	copper = math.floor(copper or 0)
	local tint = isDimmed == true and TooltipLines.DIMMED_COIN_TINT or ''
	local gold = math.floor(copper / COPPER_PER_GOLD)
	local silver = math.floor((copper % COPPER_PER_GOLD) / COPPER_PER_SILVER)
	local rest = copper % COPPER_PER_SILVER
	local parts = {}
	if gold > 0 then
		parts[#parts + 1] = gold .. string.format(COIN_ICONS.gold, tint)
	end
	if silver > 0 then
		parts[#parts + 1] = silver .. string.format(COIN_ICONS.silver, tint)
	end
	if rest > 0 or #parts == 0 then
		parts[#parts + 1] = rest .. string.format(COIN_ICONS.copper, tint)
	end
	return table.concat(parts, ' ')
end

--- An age in seconds as 'just now', '12 min', '3 h' or '4 d'.
function TooltipLines.age(seconds)
	if seconds < 60 then
		return 'just now'
	end
	if seconds < SECONDS_PER_HOUR then
		return math.floor(seconds / 60) .. ' min'
	end
	if seconds < SECONDS_PER_DAY then
		return math.floor(seconds / SECONDS_PER_HOUR) .. ' h'
	end
	return math.floor(seconds / SECONDS_PER_DAY) .. ' d'
end

--- How long ago, as 'just now', '12 min ago', '3 h ago' or '4 d ago'.
function TooltipLines.ago(seconds)
	local age = TooltipLines.age(seconds)
	return age == 'just now' and age or (age .. ' ago')
end

-- Helpers ---------------------------------------------------------------------------------

-- Adds a section under the lines so far, a separator between; an empty section adds nothing.
function appendSection(lines, section)
	if #section == 0 then
		return
	end
	if #lines > 0 then
		lines[#lines + 1] = { kind = TooltipLines.SEPARATOR }
	end
	for _, line in ipairs(section) do
		lines[#lines + 1] = line
	end
end

-- The header and what a unit costs to buy; nothing when no row has a figure. Each row builder
-- returns a line or nil. The Vendor row reads VendorPrices (what a vendor charges); never feed it
-- facts.vendor or itemInfo.vendorPrice: that is what a vendor pays the player (the sell price).
function buySection(quote, view)
	local rows = {}
	for _, buildRow in ipairs({ vendorRow, auctionHouseRow }) do
		local row = buildRow(quote, view)
		if row then
			rows[#rows + 1] = row
			if buildRow == vendorRow and view.isDetail and view.isVendorInfoShown then
				vendorDetailRows(rows, view.vendorBuy, view)
			end
		end
	end
	if #rows == 0 then
		return {}
	end
	table.insert(rows, 1, titleLine(TooltipLines.BUY_ICON, TooltipLines.BUY_WORD, 1, view))
	return rows
end

function sellSection(quote, advice, view)
	local main = defaultEntry(quote.prices)
	local price = main and main.price
	local decision = advice and advice.decision
	local lines = { sellTitleLine(decision, view) }
	local litRow = TooltipLines.LIT_ROWS[decision]
	for _, row in ipairs(sellRows(quote.facts, price, litRow, view)) do
		lines[#lines + 1] = row
	end
	-- The Wait reasons and the low-confidence line explain the Price row, so they stay under it.
	for _, row in ipairs(advice and waitReasonRows(advice, view) or {}) do
		lines[#lines + 1] = row
	end
	local isLow = price and price.confidence.level == 'low'
	if not view.isDetail and isLow and hasSellPriceRow(view) then
		lines[#lines + 1] = lowReasonLine(topLowReason(price.confidence.reasons), view)
	end
	for _, row in ipairs(disenchantRows(litRow, view)) do
		lines[#lines + 1] = row
	end
	return lines
end

function detailSection(quote, options, view)
	local main = defaultEntry(quote.prices)
	local detail = {}
	for _, entry in ipairs(quote.prices) do
		if entry ~= main then
			local label = entry.name .. stackSuffix(view.stackCount)
			detail[#detail + 1] = priceRow(label, entry.price, view.stackCount, true, view)
		end
	end
	if options.detailTrace ~= false and main and main.price then
		traceLines(detail, main, view)
	end
	reasonLines(detail, quote.prices, view)
	if options.detailSales ~= false then
		salesLines(detail, quote.facts, view)
	end
	if options.detailListings ~= false then
		listingsLines(detail, quote.facts, view)
	end
	if options.detailVendor ~= false and quote.facts.vendor and quote.facts.vendor > 0 then
		detail[#detail + 1] = vendorLine(quote.facts, view)
	end
	return detail
end

-- A section title: its icon (the word alone without the atlas), the word, and the count it
-- prices in the primary text colour.
function titleLine(iconName, word, count, view)
	local icon = view.icons:Inline(iconName, LINE_HEIGHT_ICON, 'color.text.accent')
	local countText = view.theme:Wrap('color.text.primary', TooltipLines.COUNT_MARK .. count)
	return {
		left = (icon ~= '' and (icon .. ' ') or '') .. word .. ' ' .. countText,
		color = color(view, 'color.text.accent'),
	}
end

-- The Sell title with the Signal at its right end: the decision's glyph and word, both in its
-- tone. An undecided item, or none, has no Signal.
function sellTitleLine(decision, view)
	local line = titleLine(TooltipLines.SELL_ICON, TooltipLines.SELL_WORD, view.stackCount, view)
	local style = TooltipLines.LIT_ROWS[decision] and ns.Badges.DECISIONS[decision]
	if style then
		line.right = ns.Badges.decisionLabel(decision, view.icons)
		line.rightColor = color(view, style.color)
	end
	return line
end

-- What a vendor charges a unit, with the discount mark when it is below the vendor's base.
function vendorRow(_, view)
	local buy = view.vendorBuy
	if not buy or not isPositiveFinite(buy.price) then
		return nil
	end
	local label, copper = vendorPriceText(TooltipLines.VENDOR_LABEL, buy.price, buy.stackPrice, buy.stack)
	local right = TooltipLines.money(copper)
	if buy.isBasePrice == false then
		local discount = view.icons:Inline(TooltipLines.DISCOUNT_ICON, LINE_HEIGHT_ICON, 'color.text.muted')
		right = right .. ' ' .. (discount ~= '' and discount or TooltipLines.DISCOUNT_FALLBACK)
	end
	return {
		left = label,
		right = right,
		color = color(view, 'color.text.secondary'),
		rightColor = color(view, 'color.text.primary'),
	}
end

-- A label and copper for a vendor price: a unit (the title says × 1), or "× N" at the stack
-- price whenever the unit is not a whole copper, since coins cannot show a fraction.
function vendorPriceText(label, unitPrice, stackPrice, stack)
	if unitPrice % 1 ~= 0 and isPositiveFinite(stackPrice) and isPositiveFinite(stack) and stack > 1 then
		return label .. TooltipLines.QUANTITY_MARK .. stack, stackPrice
	end
	return label, unitPrice
end

-- The detail rows under the Vendor row, each only when known. A price kept from an earlier base
-- read was not read at the latest standing, so the standing stays out.
function vendorDetailRows(rows, buy, view)
	local vendor = type(buy.cheapestVendor) == 'table' and buy.cheapestVendor or {}
	if type(vendor.name) == 'string' and vendor.name ~= '' then
		rows[#rows + 1] = reasonRow(TooltipLines.VENDOR_NAME_LABEL, vendor.name, view)
	end
	local standing = vendor.priceFromBase ~= true and STANDING_WORDS[vendor.reaction] or nil
	if standing then
		rows[#rows + 1] = reasonRow(TooltipLines.VENDOR_STANDING_LABEL, standing, view)
	end
	if type(buy.ageSeconds) == 'number' and buy.ageSeconds >= 0 then
		rows[#rows + 1] = reasonRow(TooltipLines.VENDOR_READ_LABEL, TooltipLines.ago(buy.ageSeconds), view)
	end
	if buy.isLimited == true then
		rows[#rows + 1] = reasonRow(TooltipLines.VENDOR_LIMITED, nil, view)
	end
end

-- The lowest listing a unit, never the stack: buying is per unit. None for an item the AH will
-- not take.
function auctionHouseRow(quote, view)
	local lowest = type(quote.facts) == 'table' and quote.facts.lowestListed or nil
	if type(lowest) ~= 'number' or view.isAuctionRefused then
		return nil
	end
	noteAge(view, listingAge(quote.facts))
	return {
		left = TooltipLines.PRICE_LABEL,
		right = TooltipLines.money(lowest),
		color = color(view, 'color.text.secondary'),
		rightColor = color(view, 'color.text.primary'),
	}
end

-- The owned stack's rows: Vendor (what a vendor pays), then Price (the default rule's) unless
-- the item is junk or the AH will not take it. litRow names the row the Signal picks; the
-- others are muted. With no Signal nothing is.
function sellRows(facts, price, litRow, view)
	local count = view.stackCount
	local vendorPays = type(facts) == 'table' and TooltipLines.isVendorFigure(facts.vendor) and facts.vendor * count
		or nil
	local rows = { sellRow(TooltipLines.VENDOR_LABEL, vendorPays, litRow ~= nil and litRow ~= 'vendor', view) }
	if hasSellPriceRow(view) then
		-- What the sale brings in, as the Vendor row beside it: a sale refunds the deposit, so
		-- only the cut comes off (user decision 2026-12-01).
		local net = price and ns.Guardrail.saleNet(price.copper, count)
		local row = sellRow(TooltipLines.PRICE_LABEL, net, litRow ~= nil and litRow ~= 'price', view)
		if price and price.confidence.level == 'low' then
			row.right = levelIcon('low', view) .. ' ' .. row.right
		end
		for _, age in ipairs(price and sellPriceAges(price) or {}) do
			noteAge(view, age)
		end
		rows[#rows + 1] = row
	end
	return rows
end

-- One Sell row: an em dash with no figure; a muted row dims its label, value and coins.
function sellRow(label, copper, isDimmed, view)
	local isEmpty = not isPositiveFinite(copper)
	return {
		left = label,
		right = isEmpty and TooltipLines.EMPTY_PRICE or TooltipLines.money(copper, isDimmed),
		color = color(view, isDimmed and 'color.text.muted' or 'color.text.secondary'),
		rightColor = color(view, (isDimmed or isEmpty) and 'color.text.muted' or 'color.text.primary'),
	}
end

-- A price for a quantity; isMarked puts the caution triangle on a low-confidence price.
function priceRow(label, price, quantity, isMarked, view)
	local line = { left = label, color = color(view, 'color.text.secondary') }
	if not price then
		line.right = TooltipLines.EMPTY_PRICE
		line.rightColor = color(view, 'color.text.muted')
		return line
	end
	line.right = TooltipLines.money(price.copper * quantity)
	line.rightColor = color(view, 'color.text.primary')
	if isMarked and price.confidence.level == 'low' then
		line.right = levelIcon('low', view) .. ' ' .. line.right
	end
	return line
end

-- The Disenchant row and a reason row for each unpriced result; none for an item that cannot be
-- disenchanted. Muted unless the Signal picks it.
function disenchantRows(litRow, view)
	local disenchant = view.disenchant
	if not disenchant then
		return {}
	end
	local row = sellRow(TooltipLines.DISENCHANT_LABEL, disenchant.copper, litRow ~= 'disenchant', view)
	if isPositiveFinite(disenchant.copper) then
		row.right = view.theme:Wrap('color.text.muted', TooltipLines.ESTIMATE_MARK) .. ' ' .. row.right
	end
	local rows = { row }
	if disenchant.isYieldUnknown then
		rows[#rows + 1] = reasonRow(TooltipLines.DISENCHANT_YIELD_UNKNOWN_LABEL, nil, view)
		return rows
	end
	for _, name in ipairs(type(disenchant.missingNames) == 'table' and disenchant.missingNames or {}) do
		rows[#rows + 1] = reasonRow(TooltipLines.DISENCHANT_UNPRICED_LABEL, name, view)
	end
	return rows
end

-- Why an item waits, as label and value rows after the prices; none for any other decision, or
-- a wait without its facts. The gain is the stack's, as the Price × N line above it.
function waitReasonRows(advice, view)
	local percent, gain = advice.underTypicalPercent, advice.gainOverVendor
	if advice.decision ~= 'wait' or type(percent) ~= 'number' or type(gain) ~= 'number' then
		return {}
	end
	return {
		reasonRow(TooltipLines.WAIT_LOWEST_LABEL, string.format(TooltipLines.WAIT_LOWEST_VALUE, percent), view),
		reasonRow(TooltipLines.WAIT_MARKET_LABEL, TooltipLines.WAIT_MARKET_VALUE, view),
		reasonRow(TooltipLines.WAIT_GAIN_LABEL .. stackSuffix(view.stackCount), '+' .. TooltipLines.money(gain), view),
	}
end

-- A supporting row: small text, indented a grid step, label and value both muted, so it reads
-- as detail of the Signal and the prices and not as another row.
function reasonRow(label, value, view)
	local muted = color(view, 'color.text.muted')
	return {
		left = label,
		right = value,
		color = muted,
		rightColor = muted,
		textSize = 'small',
		indent = view.theme:Number(REASON_INDENT_TOKEN),
	}
end

-- A stack's label mark: ' × 20', nothing for a single item.
function stackSuffix(stackCount)
	return stackCount > 1 and (TooltipLines.QUANTITY_MARK .. stackCount) or ''
end

-- The word for the icon and the top reason, wrapped under the price line it explains.
function lowReasonLine(reason, view)
	local text = reason and (TooltipLines.LOW_CONFIDENCE .. ', ' .. reason.text) or TooltipLines.LOW_CONFIDENCE
	return { left = text, color = color(view, LEVEL_COLORS.low), wrap = true }
end

-- The level's icon at the line's height, or its text mark when the atlas has no such icon.
function levelIcon(level, view)
	local icon = view.icons:Inline(LEVEL_ICONS[level], LINE_HEIGHT_ICON, LEVEL_COLORS[level])
	if icon == '' then
		return view.theme:Wrap(LEVEL_COLORS[level], LEVEL_MARKERS[level])
	end
	return icon
end

function topLowReason(reasons)
	for _, reason in ipairs(type(reasons) == 'table' and reasons or {}) do
		if type(reason) == 'table' and reason.level == 'low' and type(reason.text) == 'string' then
			return reason
		end
	end
	return nil
end

-- How the default rule got its price, per unit. Confidence entries are left to reasonLines.
function traceLines(detail, entry, view)
	detail[#detail + 1] = { left = entry.name .. TooltipLines.EACH_SUFFIX, color = color(view, 'color.text.muted') }
	for _, step in ipairs(entry.price.trace) do
		if step.kind ~= 'confidence' then
			local line = { left = '  ' .. step.label, color = color(view, 'color.text.muted') }
			if step.copper then
				line.right = TooltipLines.money(step.copper)
				line.rightColor = color(view, 'color.text.muted')
			end
			detail[#detail + 1] = line
		end
	end
end

function reasonLines(detail, entries, view)
	for _, entry in ipairs(entries) do
		local prefix = entry.isDefault and '' or (entry.name .. ', ')
		if not entry.price and entry.reason == ns.Rules.UNUSABLE_RULE then
			detail[#detail + 1] = {
				left = entry.isDefault and entry.reason or string.format(TooltipLines.UNUSABLE_RULE_NAMED, entry.name),
				color = color(view, 'color.text.muted'),
				wrap = true,
			}
		elseif not entry.price then
			detail[#detail + 1] = {
				left = prefix .. 'no price, ' .. tostring(entry.reason or 'no data'),
				color = color(view, 'color.text.muted'),
				wrap = true,
			}
		else
			for _, reason in ipairs(entry.price.confidence.reasons) do
				local word = LEVEL_WORDS[reason.level]
				local text = word and (word .. ', ' .. reason.text) or reason.text
				detail[#detail + 1] = {
					left = levelIcon(reason.level, view)
						.. ' '
						.. (entry.isDefault and capitalized(text) or (prefix .. text)),
					color = color(view, LEVEL_COLORS[reason.level] or 'color.text.muted'),
					wrap = true,
				}
			end
		end
	end
end

-- Sales a day, and a row of its own when the count is the player's own.
function salesLines(detail, facts, view)
	local right = 'unknown'
	if facts.salesPerDay then
		right = (string.format('%.1f', facts.salesPerDay):gsub('%.0$', ''))
	end
	detail[#detail + 1] = detailRow('Sold a day', right, view)
	if facts.salesPerDay and facts.salesSource == 'own' then
		detail[#detail + 1] = detailRow('Sales from', TooltipLines.OWN_SALES_VALUE, view)
	end
end

-- Units listed in the DS quantity format, and how many price levels they sit at.
function listingsLines(detail, facts, view)
	if not facts.listedUnits then
		detail[#detail + 1] = detailRow('Listed', 'no scan', view)
		return
	end
	detail[#detail + 1] = detailRow('Listed', TooltipLines.COUNT_MARK .. facts.listedUnits, view)
	detail[#detail + 1] = detailRow('Price levels', tostring(facts.levelCount or 0), view)
end

function detailRow(label, value, view)
	return {
		left = label,
		right = value,
		color = color(view, 'color.text.muted'),
		rightColor = color(view, 'color.text.secondary'),
	}
end

-- What a vendor pays for the stack, labelled with the count as the other stack rows are.
function vendorLine(facts, view)
	return {
		left = TooltipLines.VENDOR_PAYS_LABEL .. stackSuffix(view.stackCount),
		right = TooltipLines.money(facts.vendor * view.stackCount),
		color = color(view, 'color.text.muted'),
		rightColor = color(view, 'color.text.secondary'),
	}
end

-- Any price or fact to show; for an owned stack a vendor price counts too.
function hasAnyData(quote, isOwned)
	if type(quote) ~= 'table' or type(quote.prices) ~= 'table' then
		return false
	end
	for _, entry in ipairs(quote.prices) do
		if entry.price then
			return true
		end
	end
	local facts = quote.facts or {}
	if isOwned and TooltipLines.isVendorFigure(facts.vendor) then
		return true
	end
	return facts.salesPerDay ~= nil or facts.listedUnits ~= nil or facts.lowestListed ~= nil
end

-- The muted last line: how old the oldest AH price shown is; nothing when none has an age.
function freshnessSection(view)
	local oldest
	for _, age in ipairs(view.ages) do
		oldest = math.max(oldest or age, age)
	end
	if not oldest then
		return {}
	end
	return {
		{
			left = string.format(TooltipLines.FRESHNESS, TooltipLines.ago(oldest)),
			color = color(view, 'color.text.muted'),
		},
	}
end

function noteAge(view, seconds)
	if type(seconds) == 'number' and seconds >= 0 and seconds < math.huge then
		view.ages[#view.ages + 1] = seconds
	end
end

-- The age of the data the lowest listing came from: the item's scan, or AHledger's row.
function listingAge(facts)
	return facts.lowestListedSource == 'scan' and facts.scanAge or facts.rowAge
end

-- The ages behind the default price: its base's, when that is a market source, and AHledger's
-- row when a step read it.
function sellPriceAges(price)
	local ages = {}
	if MARKET_SOURCES[price.source] then
		ages[#ages + 1] = price.baseAgeSeconds
	end
	ages[#ages + 1] = price.rowAgeSeconds
	return ages
end

-- Junk and an item the AH will not take are priced at the vendor alone.
function hasSellPriceRow(view)
	return not view.isAuctionRefused and not view.isJunk
end

function defaultEntry(entries)
	for _, entry in ipairs(entries) do
		if entry.isDefault then
			return entry
		end
	end
	return entries[1]
end

function color(view, name)
	return view.theme:Color(name)
end

function iconSetFor(theme)
	local icons = iconSetsByTheme[theme]
	if not icons then
		icons = ns.IconSet.new({ theme = theme })
		iconSetsByTheme[theme] = icons
	end
	return icons
end

function capitalized(text)
	return (text:gsub('^%l', string.upper))
end

function isPositiveFinite(value)
	return type(value) == 'number' and value > 0 and value < math.huge
end

return TooltipLines
