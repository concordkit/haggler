--[[
	Crafting: cost, value, margin and confidence on Blizzard's profession frame; no window of
	Haggler's own. Each recipe row in the list gets its profit and margin; the selected recipe
	gets a side panel with the figures, the known versus estimated share, the confidence and,
	with the V2 venture planner loaded, a "Plan venture" button. Each part has its own setting; low confidence and its reasons show
	whatever is switched off.

	The valuation setting picks how materials the player holds are costed: what they would fetch
	(opportunity, the default) or what was paid for them (cost pools; units of unknown origin
	fall back to opportunity).
	"Count crafting crits" (on by default) values a craft's output at its expected yield, crits
	included where the chance is known (Engine/CraftYield.lua); off, a craft counts its least
	yield, as before the setting.

	Taint: Haggler adds its own font strings and panel to Blizzard's frames and listens through
	hooksecurefunc and the scroll box's frame-initialized callback; it never replaces a
	Blizzard function, never sorts or filters the recipe list and never touches a secure frame.
	Row names: the client's Init sizes each recipe name (row.Label) to its text; after every init
	and every repaint of the figure, a name that would run under the figure is narrowed to end
	NAME_GAP before it, on one line with the client's ellipsis, and gets its native width back
	when the figure hides.
	Placement: Features/Crafting/Anchor.lua puts the panel right of Forever's side tab column,
	measured each time the selected recipe repaints.
	Frame cost: a row costs a cache lookup (Features/Crafting/View.lua); the cache drops on
	prices, scans, rules, the bags and the books, and the visible rows repaint once a frame.
]]
local _, ns = ...

local MODULE_KEY = 'crafting'
local EVENT_OWNER = 'crafting'
-- 8-point grid (Concord DS): whole pixels, heights in 4s, the hairline drawn inside the box.
local PANEL_WIDTH = 264
local PANEL_LINES = 9
local LINE_SIZE = 12
local PANEL_PADDING = 8
local GRID = 8
-- Nine 18-high lines (Widgets:Lines) round up to the grid.
local PANEL_BODY_HEIGHT = math.ceil(PANEL_LINES * (LINE_SIZE + 6) / GRID) * GRID
local ROW_TEXT_INSET = -6
-- Space between a recipe name (or its craftable count) and the figure.
local NAME_GAP = GRID
local LEVEL_TOKENS = { low = 'color.state.danger', medium = 'color.state.warning' }
local INVALIDATING_MESSAGES =
	{ 'SCAN_READY', 'PRICE_TABLE_LOADED', 'RULES_CHANGED', 'DEFAULT_RULE_CHANGED', 'LEDGER_CHANGED' }

-- Helpers live at the bottom of the file; declared here so they stay local.
local attach, paintRow, paintRecipeRow, paintDetail, ensurePanel, invalidate, repaint, planVenture, marketNow, setColor
local placePanel, queuePlacement, watchColumn, fitName, restoreName, recipeName, nameOffset, yieldFacts, legacyIndexes

local state = {
	isOn = false,
	isHooked = false,
	-- Blizzard recycles row frames: weak keys let a dropped frame go.
	rowTexts = setmetatable({}, { __mode = 'k' }),
	rowRecipes = setmetatable({}, { __mode = 'k' }),
	-- A row's name as the client left it: { width (after each init), isWordWrap (before Haggler) }.
	nativeNames = setmetatable({}, { __mode = 'k' }),
	-- Rows whose name Haggler narrowed.
	fittedRows = setmetatable({}, { __mode = 'k' }),
	-- Tab column frames already hooked (a script hook cannot be removed, so once each).
	watchedColumnFrames = setmetatable({}, { __mode = 'k' }),
}

ns.host.AddModule({
	key = MODULE_KEY,
	label = 'Profession window',
	settings = {
		{ key = 'showList', type = 'toggle', label = 'Profit and margin on each recipe', default = true },
		{
			key = 'showDetail',
			type = 'toggle',
			label = 'Cost, value and profit of the selected recipe',
			default = true,
		},
		{ key = 'showShare', type = 'toggle', label = 'Known and estimated share of the cost', default = true },
		{
			key = 'countCrits',
			type = 'toggle',
			label = 'Count crafting crits',
			default = true,
		},
		{
			key = 'valuation',
			type = 'choice',
			label = 'Materials you hold cost',
			default = 'opportunity',
			choices = {
				{ value = 'opportunity', label = 'What they would sell for' },
				{ value = 'paid', label = 'What you paid, or sell value if origin unknown' },
			},
		},
		-- V2: only with the venture planner loaded (a saved value is kept without it).
		ns.Ventures.hasPlanner and { key = 'showPlan', type = 'toggle', label = 'Plan venture button', default = true }
			or nil,
	},
	onEnable = function(module)
		state.isOn = true
		state.module = module
		state.view = ns.CraftingView.new({
			schematic = function(recipeId)
				return ns.wow:RecipeSchematic(recipeId, legacyIndexes())
			end,
			prices = ns.prices,
			values = ns.values,
			market = marketNow,
			held = function(itemId)
				return ns.wow:ItemCount(itemId)
			end,
			valuation = function()
				return module:Setting('valuation')
			end,
			yieldFacts = function()
				return yieldFacts(module)
			end,
			-- Uncached, GetItemInfo asks the server; GET_ITEM_INFO_RECEIVED brings the answer.
			bindType = function(itemId)
				local info = ns.prices and ns.prices:ItemInfo(itemId)
				return info and info.bindType
			end,
		})
		ns.wow:OnEvent('TRADE_SKILL_SHOW', function()
			attach()
			invalidate(true)
		end, EVENT_OWNER)
		ns.wow:OnEvent('BAG_UPDATE_DELAYED', invalidate, EVENT_OWNER)
		-- A legacy node bought or refunded (Master Chef) changes the yield.
		ns.wow:OnEvent('TRAIT_CONFIG_UPDATED', invalidate, EVENT_OWNER)
		-- A soulbound output reads Soulbound once the client knows what it binds on. A failed load
		-- repaints nothing: the repaint would ask again, and the failure would come back.
		ns.wow:OnEvent('GET_ITEM_INFO_RECEIVED', function(_, itemId, isSuccess)
			if isSuccess and state.view:IsWaitingOn(itemId) then
				invalidate()
			end
		end, EVENT_OWNER)
		module:On(ns.Host.SETTINGS_CHANGED, invalidate)
		for _, message in ipairs(INVALIDATING_MESSAGES) do
			module:On(message, invalidate)
		end
		attach()
		repaint()
	end,
	onDisable = function()
		state.isOn = false
		ns.wow:OffEvent('TRADE_SKILL_SHOW', EVENT_OWNER)
		ns.wow:OffEvent('BAG_UPDATE_DELAYED', EVENT_OWNER)
		ns.wow:OffEvent('TRAIT_CONFIG_UPDATED', EVENT_OWNER)
		ns.wow:OffEvent('GET_ITEM_INFO_RECEIVED', EVENT_OWNER)
		for row, text in pairs(state.rowTexts) do
			text:Hide()
			restoreName(row)
		end
		if state.panel then
			state.panel:Hide()
		end
	end,
})

--- Hooks the profession frame once it exists (Blizzard_Professions loads on demand).
function attach()
	local env = ns.wow.env
	local frame = env.ProfessionsFrame
	local page = type(frame) == 'table' and frame.CraftingPage
	if state.isHooked or type(page) ~= 'table' then
		return
	end
	state.isHooked = true
	state.frame = frame
	-- The tab column lays out with the frame and changes with the profession: place again then.
	ns.wow:HookFrameScript(frame, 'OnShow', queuePlacement)
	ns.wow:HookFrameScript(frame, 'OnSizeChanged', queuePlacement)
	ns.wow:HookMethod(page.SchematicForm, 'Init', function(_, recipeInfo)
		state.recipeId = type(recipeInfo) == 'table' and recipeInfo.recipeID or nil
		paintDetail()
	end)
	local scrollBox = type(page.RecipeList) == 'table' and page.RecipeList.ScrollBox
	local scrollUtil = env.ScrollUtil
	if scrollBox and type(scrollUtil) == 'table' and type(scrollUtil.AddInitializedFrameCallback) == 'function' then
		scrollUtil.AddInitializedFrameCallback(scrollBox, function(_, row, node)
			local ok, err = pcall(paintRow, row, node)
			if not ok then
				ns.wow:ReportHookError('recipe row', err)
			end
		end, MODULE_KEY, true)
	end
end

function paintRow(row, node)
	if type(row) ~= 'table' then
		return
	end
	-- The client's Init just ran and sized the name: that width is the native one.
	local name = recipeName(row)
	if name then
		local native = state.nativeNames[row]
		state.nativeNames[row] = {
			width = name:GetWidth(),
			isWordWrap = native and native.isWordWrap or (name.GetWordWrap == nil or name:GetWordWrap()),
		}
	end
	local data = type(node) == 'table' and node.GetData and node:GetData()
	local recipeInfo = type(data) == 'table' and data.recipeInfo
	paintRecipeRow(row, type(recipeInfo) == 'table' and recipeInfo.recipeID or nil)
end

function paintRecipeRow(row, recipeId)
	state.rowRecipes[row] = recipeId
	local text = state.rowTexts[row]
	if not (state.isOn and recipeId and state.module:Setting('showList')) then
		if text then
			text:Hide()
		end
		restoreName(row)
		return
	end
	if not text then
		text = row:CreateFontString(nil, 'OVERLAY', 'GameFontHighlightSmall')
		text:SetPoint('RIGHT', row, 'RIGHT', ROW_TEXT_INSET, 0)
		state.rowTexts[row] = text
	end
	local label, level = ns.CraftingView.rowText(state.view:Craft(recipeId))
	text:SetText(label)
	setColor(text, LEVEL_TOKENS[level] or 'color.text.secondary')
	text:Show()
	fitName(row, text)
end

function paintDetail()
	local module = state.module
	if not state.isOn or not state.frame then
		return
	end
	local craft = state.recipeId and state.view:Craft(state.recipeId)
	local lines = ns.CraftingView.detailLines(craft, {
		figures = module:Setting('showDetail'),
		share = module:Setting('showShare'),
		credit = ns.window and ns.window:Credit() or ns.PriceData.DEFAULT_CREDIT,
		maxLines = PANEL_LINES,
	})
	local canPlan = ns.Ventures.hasPlanner and craft ~= nil and module:Setting('showPlan') and ns.books ~= nil
	local panel = (#lines > 0 or canPlan) and ensurePanel() or state.panel
	if not panel then
		return
	end
	panel.lines:SetLines(lines)
	if panel.plan then
		panel.plan:SetShown(canPlan)
	end
	placePanel()
	panel:SetShown(#lines > 0 or canPlan)
end

function ensurePanel()
	if state.panel then
		return state.panel
	end
	local ui = ns.Widgets.new(ns.wow, ns.theme)
	local panel = ns.wow:CreateFrame('Frame', state.frame)
	local buttonHeight = ns.Widgets.BUTTON_HEIGHT
	panel:SetSize(PANEL_WIDTH, PANEL_PADDING * 3 + PANEL_BODY_HEIGHT + buttonHeight)
	-- The DS window surface and its hairline (--window-bg, --window-border), not a tooltip.
	ui:Fill(panel, 'color.surface.base')
	ui:Border(panel, 'color.border.subtle')
	local body = ns.wow:CreateFrame('Frame', panel)
	body:SetPoint('TOPLEFT', panel, 'TOPLEFT', PANEL_PADDING, -PANEL_PADDING)
	body:SetPoint('RIGHT', panel, 'RIGHT', -PANEL_PADDING, 0)
	body:SetHeight(PANEL_BODY_HEIGHT)
	panel.lines = ui:Lines(body, PANEL_LINES, LINE_SIZE)
	if ns.Ventures.hasPlanner then
		panel.plan = ui:Button(panel, 'Plan venture', 'secondary')
		panel.plan:SetPoint('BOTTOMLEFT', panel, 'BOTTOMLEFT', PANEL_PADDING, PANEL_PADDING)
		panel.plan:OnClick(planVenture)
	end
	state.panel = panel
	return panel
end

--- Plans one craft of the selected recipe in its open venture, or a new one (the Ventures tab plans more).
function planVenture()
	local recipe = ns.CraftingView.ventureRecipe(ns.wow:RecipeSchematic(state.recipeId))
	if not recipe or not ns.books then
		return
	end
	local info = ns.prices and ns.prices:ItemInfo(recipe.itemId)
	local venture = ns.books:PlanCrafts(nil, recipe, 1, {
		name = info and info.name or nil,
		valuation = state.module:Setting('valuation'),
	})
	if venture and ns.window then
		ns.window:Open('ventures')
	end
end

-- Helpers ---------------------------------------------------------------------------------

-- isOpening: the profession frame is opening, so the repaint is queued even while it is hidden.
function invalidate(isOpening)
	if not state.view then
		return
	end
	state.view:Invalidate()
	state.legacyIndexes = nil
	-- Closed: the next TRADE_SKILL_SHOW paints from scratch, so no repaint is queued.
	local isShown = state.frame and state.frame:IsShown()
	if state.isRepaintQueued or not (isShown or isOpening == true) then
		return
	end
	state.isRepaintQueued = true
	ns.wow:After(0, function()
		state.isRepaintQueued = false
		repaint()
	end)
end

function repaint()
	if not state.isOn or not state.frame or not state.frame:IsShown() then
		return
	end
	for row in pairs(state.rowTexts) do
		paintRecipeRow(row, state.rowRecipes[row])
	end
	paintDetail()
end

function placePanel()
	if not state.panel or not state.frame then
		return
	end
	ns.CraftingAnchor.place(state.panel, state.frame, ns.wow.env.UIParent, PANEL_WIDTH)
	watchColumn()
end

-- Next frame: a frame that just showed or resized has not laid out its children yet.
function queuePlacement()
	if state.isPlacementQueued or not state.isOn then
		return
	end
	state.isPlacementQueued = true
	ns.wow:After(0, function()
		state.isPlacementQueued = false
		placePanel()
	end)
end

function watchColumn()
	for _, columnFrame in ipairs(ns.CraftingAnchor.columnFrames(state.frame, state.panel)) do
		if not state.watchedColumnFrames[columnFrame] then
			state.watchedColumnFrames[columnFrame] = true
			ns.wow:HookFrameScript(columnFrame, 'OnShow', queuePlacement)
			ns.wow:HookFrameScript(columnFrame, 'OnHide', queuePlacement)
			ns.wow:HookFrameScript(columnFrame, 'OnSizeChanged', queuePlacement)
		end
	end
end

-- Narrows the row's name so it, and the craftable count after it, end NAME_GAP before the
-- figure; a name that already fits keeps its native width.
function fitName(row, figure)
	local name, native = recipeName(row), state.nativeNames[row]
	local left = name and native and nameOffset(row, name)
	if not left then
		-- No measure to fit by: never leave an earlier narrow width behind.
		restoreName(row)
		return
	end
	local count = row.Count
	local countWidth = type(count) == 'table' and count.IsShown and count:IsShown() and count:GetStringWidth() or 0
	local figureLeft = row:GetWidth() + ROW_TEXT_INSET - figure:GetStringWidth()
	local room = math.floor(figureLeft - NAME_GAP - countWidth - left)
	if room >= native.width then
		restoreName(row)
		return
	end
	-- A width of 0 would let the name run free.
	name:SetWidth(math.max(1, room))
	if name.SetWordWrap then
		name:SetWordWrap(false)
	end
	state.fittedRows[row] = true
end

function restoreName(row)
	if not state.fittedRows[row] then
		return
	end
	state.fittedRows[row] = nil
	local name, native = recipeName(row), state.nativeNames[row]
	if not (name and native) then
		return
	end
	name:SetWidth(native.width)
	if name.SetWordWrap then
		name:SetWordWrap(native.isWordWrap)
	end
end

-- The recipe name of ProfessionsRecipeListRecipeTemplate; nil on any other row.
function recipeName(row)
	local name = row.Label
	if type(name) == 'table' and name.SetWidth and name.GetWidth and name.GetStringWidth then
		return name
	end
	return nil
end

-- The name's left edge from the row's: measured once laid out, else from the template's anchors
-- (name LEFT on SkillUps RIGHT, SkillUps LEFT on the row's LEFT). nil for any other layout.
function nameOffset(row, name)
	local rowLeft, nameLeft = row:GetLeft(), name:GetLeft()
	if rowLeft and nameLeft then
		return nameLeft - rowLeft
	end
	local point, anchor, anchorPoint, x = name:GetPoint(1)
	if point ~= 'LEFT' or anchorPoint ~= 'RIGHT' or type(anchor) ~= 'table' or not anchor.GetPoint then
		return nil
	end
	local anchorFrom, anchorTo, anchorToPoint, anchorX = anchor:GetPoint(1)
	if anchorFrom ~= 'LEFT' or anchorTo ~= row or anchorToPoint ~= 'LEFT' then
		return nil
	end
	return (anchorX or 0) + anchor:GetWidth() + (x or 0)
end

function marketNow()
	local marketKey = ns.prices and ns.prices:MarketKey()
	return marketKey and ns.store:Market(marketKey) or nil
end

-- The legacy tradeskill list by recipe, read once a cache generation.
function legacyIndexes()
	state.legacyIndexes = state.legacyIndexes or ns.wow:LegacyRecipeIndexes()
	return state.legacyIndexes
end

-- What CraftYield needs to know about the character, read once a cache generation.
function yieldFacts(module)
	if module:Setting('countCrits') == false then
		return { countsCrits = false }
	end
	return {
		countsCrits = true,
		masterChefRank = ns.wow:LegacyProfessionRank(ns.CraftYield.MASTER_CHEF_NODE_ID),
	}
end

function setColor(text, token)
	local color = ns.theme:Color(token)
	text:SetTextColor(color.r, color.g, color.b, color.a)
end
