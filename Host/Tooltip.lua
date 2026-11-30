--[[
	Tooltip: the host's item-tooltip line providers. A module adds a provider that returns lines
	for an item; the host draws them under the tooltip's own lines. Haggler only adds its own
	lines: it never changes another add-on's lines or the tooltip's look.

	  Tooltip.new({ wow, theme?, onError? })                     theme defaults to ns.theme
	  tooltips:AddProvider(owner, fun(itemId, info) -> Line[])     replaces the owner's provider
	  tooltips:RemoveProvider(owner)
	  info = { stackCount, location? = { bag, slot }, modifiers = { shift, ctrl, alt } }
	  Line = { left, right?, color?, rightColor?, wrap?, textSize?, indent? }   colours { r, g, b }
	       | { kind = 'separator' }   a rule between two sections of the block
	  textSize = 'small': both columns in the client's small tooltip font (GameTooltipTextSmall)
	  indent   = UI units before the left text, drawn as Haggler's transparent spacer texture

	Providers run in the order they were added, each under pcall: one that fails adds no lines
	and is reported, the others still draw. The client hook is installed with the first provider
	(Wow:HookItemTooltips) and its handler removed with the last.

	Separators: the block stands between two separators, each a 1px rule on a blank line (the
	DS strong border: color.border.strong at its own alpha, border.hairline physical pixels high). A
	line is blank when its left and right text are blank and no shown money frame sits on it.
	When the line next to the block is already blank, the rule goes on that line and its text is
	left alone; otherwise Haggler adds a ' ' line for it. Haggler cannot know whether a later
	add-on adds lines, so the closing line is added with the block, collapsed to '', and every
	Show of the tooltip settles it: no line after it, no rule; a blank line after it carries the
	rule; any other line opens it up to ' ' with its own rule. A tooltip without OnTooltipCleared
	gets the lines but no separators, since its rules could outlive their lines. A separator
	line inside the block is a ' ' line with its own rule, the same token, height and pixel
	snapping as the outer two; on a tooltip without separators it draws nothing.

	Small lines: the client keeps a line's font object until someone sets another, through
	clears and reuse (its own AH buy dialog sets and restores GameTooltipTextLeft1 by hand). So
	each small line's left and right font strings keep the font object and font they had, and get
	them back on OnTooltipCleared, on OnHide and, for a line reused without a clear, before the
	next Render; no later line, Haggler's or another add-on's, inherits the small font. Its
	colour is set again after each font change, since SetFontObject takes the object's white. Like the separators, this needs OnTooltipCleared: a tooltip
	without it gets the indent but keeps its font. The indent is text (an inline texture), so the
	client counts it in the line's width and the tooltip widens instead of overlapping the value.
]]
local _, ns = ...

local Tooltip = {}
ns.Tooltip = Tooltip

Tooltip.HOOK_OWNER = 'host'
Tooltip.SEPARATOR_KIND = 'separator'
local WHITE = { r = 1, g = 1, b = 1 }
local SEPARATOR_TEXT = ' '
local COLLAPSED_TEXT = ''
-- The strongest DS border: a 1px rule needs 3:1 on the game's near-black tooltip, which the
-- quieter tooltip border (about 1.8:1 at 60%) did not reach.
local SEPARATOR_COLOR_TOKEN = 'color.border.strong'
local SEPARATOR_HEIGHT_TOKEN = 'border.hairline'
-- The client's left inset of tooltip lines, used when the edges cannot be read yet.
local LINE_INSET = 10
-- The UI's reference height: one physical pixel is 768 / screen height units at scale 1.
local UI_REFERENCE_HEIGHT = 768
local MONEY_FRAME_LIMIT = 20
-- The client's own small tooltip font. Lines in the game's tooltip follow its font objects
-- (GameTooltipText, GameTooltipTextSmall), never a literal size, so they match the game's lines
-- on every client and UI scale (DS D2). The DS scale starts at 13, above the tooltip's own text.
local SMALL_FONT_OBJECT = 'GameTooltipTextSmall'
-- A fully transparent 8x8 texture Haggler ships: the client's Interface\\Common\\spacer is a
-- retail file that Forever may not have.
local SPACER_TEXTURE = 'Interface\\AddOns\\Haggler\\media\\spacer.png'

-- Helpers live at the bottom of the file; declared here so they stay local.
local drawLine, isUsableLine, isBlankText, canDrawSeparators, releaseSeparators, ruleOffset, restoreFonts
local indentedText, isRestylable, restoreFont, withoutStraySeparators, isPlainNumber, isSecretValue
local isClosingLineOurs, isStillHagglersText, setRuleWanted, isShownOrSecret, provenBagSlot

local TooltipMethods = {}
TooltipMethods.__index = TooltipMethods

--- @param options table { wow, theme?, onError = fun(owner, err)? }
function Tooltip.new(options)
	if type(options) ~= 'table' or not options.wow then
		error('Tooltip.new: needs wow', 2)
	end
	return setmetatable({
		wow = options.wow,
		onError = options.onError,
		theme = options.theme or ns.theme,
		providers = {},
		separatorsByTooltip = setmetatable({}, { __mode = 'k' }),
	}, TooltipMethods)
end

function TooltipMethods:AddProvider(owner, provider)
	if type(owner) ~= 'string' or type(provider) ~= 'function' then
		error('Tooltip:AddProvider: needs an owner and a function', 2)
	end
	self:RemoveProvider(owner)
	self.providers[#self.providers + 1] = { owner = owner, provider = provider }
	if #self.providers == 1 then
		self.wow:HookItemTooltips(Tooltip.HOOK_OWNER, function(tooltip, itemId, stackCount, location)
			stackCount, location = provenBagSlot(self.wow, tooltip, itemId, stackCount, location)
			self:Render(tooltip, itemId, stackCount, location)
		end)
	end
end

function TooltipMethods:RemoveProvider(owner)
	for index = #self.providers, 1, -1 do
		if self.providers[index].owner == owner then
			table.remove(self.providers, index)
		end
	end
	if #self.providers == 0 then
		self.wow:HookItemTooltips(Tooltip.HOOK_OWNER, nil)
	end
end

function TooltipMethods:HasProviders()
	return #self.providers > 0
end

--- The lines every provider gives for an item.
--- @param itemId number
--- @param info table { stackCount, location?, modifiers }
--- @return table Line[]
function TooltipMethods:Lines(itemId, info)
	local lines = {}
	for _, entry in ipairs(self.providers) do
		local ok, provided = pcall(entry.provider, itemId, info)
		if not ok then
			if self.onError then
				self.onError(entry.owner, provided)
			end
		elseif type(provided) == 'table' then
			for _, line in ipairs(provided) do
				if isUsableLine(line) then
					lines[#lines + 1] = line
				end
			end
		end
	end
	return withoutStraySeparators(lines)
end

--- Draws the providers' lines on a tooltip; shows it again only when lines were added.
function TooltipMethods:Render(tooltip, itemId, stackCount, location)
	local wow = self.wow
	local info = {
		stackCount = stackCount or 1,
		location = location,
		modifiers = {
			shift = wow:IsModifierDown('shift'),
			ctrl = wow:IsModifierDown('ctrl'),
			alt = wow:IsModifierDown('alt'),
		},
	}
	local lines = self:Lines(itemId, info)
	local separators = self:SeparatorsOf(tooltip)
	if separators then
		releaseSeparators(separators)
		-- Only lines reused without a clear; a block still on screen (a duplicate post-call) stays.
		restoreFonts(wow, separators, true)
	end
	if #lines == 0 then
		return 0
	end
	if separators then
		self:AddSeparatorAbove(tooltip, separators)
	end
	for _, line in ipairs(lines) do
		if line.kind == Tooltip.SEPARATOR_KIND then
			if separators then
				self:AddSectionSeparator(tooltip, separators)
			end
		else
			drawLine(tooltip, line)
			if separators and line.textSize == 'small' then
				self:SetSmallFont(tooltip, separators, tooltip:NumLines(), line)
			end
		end
	end
	if separators then
		separators.closing = self:AddClosingSeparator(tooltip, separators)
	end
	-- The client sizes a tooltip when it is shown; lines added after that need another Show.
	if tooltip.Show then
		tooltip:Show()
	end
	return #lines
end

--- The separator state of a tooltip that can draw them, hooked on first use; nil otherwise.
function TooltipMethods:SeparatorsOf(tooltip)
	local known = self.separatorsByTooltip[tooltip]
	if known ~= nil then
		return known or nil
	end
	local separators = false
	if self.theme and canDrawSeparators(tooltip) then
		local state = { rules = {}, used = {}, fonts = {}, wanted = {} }
		local isClearHooked = self.wow:HookFrameScript(tooltip, 'OnTooltipCleared', function()
			releaseSeparators(state)
			restoreFonts(self.wow, state)
		end)
		-- A hidden tooltip may be reused without a clear; its lines get their fonts back too.
		self.wow:HookFrameScript(tooltip, 'OnHide', function()
			restoreFonts(self.wow, state)
		end)
		local isShowHooked = isClearHooked
			and self.wow:HookMethod(tooltip, 'Show', function()
				self:SettleClosingSeparator(tooltip, state)
			end)
		if isShowHooked then
			separators = state
		end
	end
	self.separatorsByTooltip[tooltip] = separators
	return separators or nil
end

--- Sets a line's left and right font strings to the client's small tooltip font, keeping the
--- font object and the font (a skin may SetFont without an object) each had so restoreFonts can
--- give them back. SetFontObject also takes the object's white, so the line's colours go back on.
function TooltipMethods:SetSmallFont(tooltip, separators, index, line)
	local small = self.wow:Global(SMALL_FONT_OBJECT)
	if not small then
		return
	end
	local name = tooltip:GetName()
	local sides = {
		{ fontString = self.wow:Global(name .. 'TextLeft' .. index), color = line.color or WHITE },
		{ fontString = self.wow:Global(name .. 'TextRight' .. index), color = line.rightColor or WHITE },
	}
	for _, side in ipairs(sides) do
		local fontString = side.fontString
		if isRestylable(fontString) then
			separators.fonts[#separators.fonts + 1] = {
				fontString = fontString,
				fontObject = fontString:GetFontObject(),
				font = { fontString:GetFont() },
			}
			fontString:SetFontObject(small)
			fontString:SetTextColor(side.color.r, side.color.g, side.color.b)
			-- A secret text is never kept to compare later; the line then counts as reused.
			local text = fontString:GetText()
			separators.fonts[#separators.fonts].text = not isSecretValue(self.wow, text) and text or nil
		end
	end
end

--- The rule above the block: on the line before when that is blank, else on a new ' ' line.
function TooltipMethods:AddSeparatorAbove(tooltip, separators)
	local index = tooltip:NumLines()
	if index == 0 then
		return
	end
	if not self:IsBlankLine(tooltip, index) then
		tooltip:AddLine(SEPARATOR_TEXT, WHITE.r, WHITE.g, WHITE.b, false)
		index = tooltip:NumLines()
	end
	local rule = self:AcquireRule(tooltip, separators)
	self:PlaceRule(tooltip, rule, index)
	setRuleWanted(separators, rule, true)
end

--- A rule between two sections of the block, on a ' ' line of its own.
function TooltipMethods:AddSectionSeparator(tooltip, separators)
	tooltip:AddLine(SEPARATOR_TEXT, WHITE.r, WHITE.g, WHITE.b, false)
	local rule = self:AcquireRule(tooltip, separators)
	self:PlaceRule(tooltip, rule, tooltip:NumLines())
	setRuleWanted(separators, rule, true)
end

--- The closing line, added collapsed; SettleClosingSeparator opens it when lines follow.
--- @return table closing { index, fontString, text, rule, mode = 'none' | 'borrowed' | 'own' }
function TooltipMethods:AddClosingSeparator(tooltip, separators)
	tooltip:AddLine(SEPARATOR_TEXT, WHITE.r, WHITE.g, WHITE.b, false)
	local index = tooltip:NumLines()
	local fontString = self:LineFontString(tooltip, index)
	if fontString then
		fontString:SetText(COLLAPSED_TEXT)
	end
	local rule = self:AcquireRule(tooltip, separators)
	setRuleWanted(separators, rule, false)
	return { index = index, fontString = fontString, text = COLLAPSED_TEXT, rule = rule, mode = 'none' }
end

function TooltipMethods:AcquireRule(tooltip, separators)
	local rule = separators.rules[#separators.used + 1]
	if not rule then
		rule = tooltip:CreateTexture(nil, 'ARTWORK')
		local color = self.theme:Color(SEPARATOR_COLOR_TOKEN)
		rule:SetColorTexture(color.r, color.g, color.b, color.a)
		-- Older clients lack these; the snapped size and offset keep the rule whole without them.
		if rule.SetSnapToPixelGrid then
			rule:SetSnapToPixelGrid(true)
		end
		if rule.SetTexelSnappingBias then
			rule:SetTexelSnappingBias(0)
		end
		separators.rules[#separators.rules + 1] = rule
	end
	separators.used[#separators.used + 1] = rule
	local pixel = self:PixelSize(tooltip)
	rule:SetHeight(math.max(1, math.floor(self.theme:Number(SEPARATOR_HEIGHT_TOKEN))) * pixel)
	self:SizeRule(tooltip, rule, pixel)
	return rule
end

--- Anchors a rule to a line's top, halfway down it, on a whole physical pixel.
function TooltipMethods:PlaceRule(tooltip, rule, index)
	local fontString = self:LineFontString(tooltip, index)
	rule:ClearAllPoints()
	if fontString then
		rule:SetPoint('TOPLEFT', fontString, 'TOPLEFT', 0, ruleOffset(self.wow, fontString, self:PixelSize(tooltip)))
	end
end

--- Settles the closing line on every Show, so lines a later add-on adds are seen: no line
--- after it, no rule; a blank line after it carries the rule; any other line opens it up. A
--- change of its text shows the tooltip again to resize it; that Show settles to no change.
function TooltipMethods:SettleClosingSeparator(tooltip, separators)
	local closing = separators.closing
	if closing and not isClosingLineOurs(self.wow, closing) then
		-- Cleared or reused without OnTooltipCleared: the line is no longer Haggler's.
		setRuleWanted(separators, closing.rule, false)
		separators.closing = nil
		closing = nil
	end
	if closing then
		local mode = self:ClosingMode(tooltip, closing.index + 1)
		if mode ~= closing.mode and self:SetClosingMode(tooltip, separators, closing, mode) then
			tooltip:Show()
		end
	end
	-- A secret width hides every rule until a Show with plain geometry: two anchors would each set
	-- the rule's top, and nothing says how the client settles that. Rules are decoration; the
	-- lines all stay.
	local width = tooltip.GetWidth and tooltip:GetWidth()
	local isWidthPlain = isPlainNumber(self.wow, width)
	local pixel = self:PixelSize(tooltip)
	for _, rule in ipairs(separators.used) do
		rule:SetShown(isWidthPlain and separators.wanted[rule] == true)
		if isWidthPlain then
			self:SizeRule(tooltip, rule, pixel)
		end
	end
end

function TooltipMethods:ClosingMode(tooltip, nextIndex)
	if nextIndex > tooltip:NumLines() then
		return 'none'
	end
	return self:IsBlankLine(tooltip, nextIndex) and 'borrowed' or 'own'
end

--- @return boolean isTextChanged
function TooltipMethods:SetClosingMode(tooltip, separators, closing, mode)
	local text = mode == 'own' and SEPARATOR_TEXT or COLLAPSED_TEXT
	local isTextChanged = text ~= closing.text
	closing.fontString:SetText(text)
	closing.text, closing.mode = text, mode
	if mode == 'none' then
		setRuleWanted(separators, closing.rule, false)
	else
		self:PlaceRule(tooltip, closing.rule, mode == 'own' and closing.index or closing.index + 1)
		setRuleWanted(separators, closing.rule, true)
	end
	return isTextChanged
end

--- A rule runs from the lines' left inset to the same inset from the right edge, snapped down
--- to whole physical pixels. Geometry the client keeps secret (a tooltip anchored to a secret
--- frame) is never computed with: a secret edge keeps the default inset, and a secret width
--- leaves the rule unsized (SettleClosingSeparator hides it then). Every Show sizes the rules
--- again, so plain values take over at once.
function TooltipMethods:SizeRule(tooltip, rule, pixel)
	local width = tooltip.GetWidth and tooltip:GetWidth()
	if not isPlainNumber(self.wow, width) then
		return
	end
	local inset = LINE_INSET
	local firstLine = self:LineFontString(tooltip, 1)
	local lineLeft = firstLine and firstLine.GetLeft and firstLine:GetLeft()
	if isPlainNumber(self.wow, lineLeft) then
		local tooltipLeft = tooltip.GetLeft and tooltip:GetLeft()
		if isPlainNumber(self.wow, tooltipLeft) then
			inset = lineLeft - tooltipLeft
		end
	end
	rule:SetWidth(math.max(0, math.floor((width - 2 * inset) / pixel)) * pixel)
end

--- One physical pixel in the tooltip's own units; a secret scale reads as 1.
function TooltipMethods:PixelSize(tooltip)
	local scale = tooltip.GetEffectiveScale and tooltip:GetEffectiveScale()
	if not isPlainNumber(self.wow, scale) or scale <= 0 then
		scale = 1
	end
	local pixelUtil = self.wow:Global('PixelUtil')
	if type(pixelUtil) == 'table' and type(pixelUtil.GetPixelToUIUnitFactor) == 'function' then
		local factor = pixelUtil.GetPixelToUIUnitFactor()
		if type(factor) == 'number' and factor > 0 then
			return factor / scale
		end
	end
	local getScreenSize = self.wow:Global('GetPhysicalScreenSize')
	if type(getScreenSize) == 'function' then
		local _, height = getScreenSize()
		if type(height) == 'number' and height > 0 then
			return UI_REFERENCE_HEIGHT / height / scale
		end
	end
	return 1
end

--- Blank: left and right text blank, and no shown money frame (the sell price) on the line. A
--- secret text, or a money frame whose anchor the client keeps secret, may be anything, so the
--- line is not blank and is left alone.
function TooltipMethods:IsBlankLine(tooltip, index)
	local name = tooltip:GetName()
	local left = self:LineFontString(tooltip, index)
	if not isBlankText(self.wow, left and left.GetText and left:GetText()) then
		return false
	end
	local right = self.wow:Global(name .. 'TextRight' .. index)
	if right and right.GetText and isShownOrSecret(self.wow, right) and not isBlankText(self.wow, right:GetText()) then
		return false
	end
	local leftName = name .. 'TextLeft' .. index
	for moneyIndex = 1, MONEY_FRAME_LIMIT do
		local moneyFrame = self.wow:Global(name .. 'MoneyFrame' .. moneyIndex)
		if not moneyFrame then
			break
		end
		if isShownOrSecret(self.wow, moneyFrame) and moneyFrame.GetPoint then
			local _, relativeTo = moneyFrame:GetPoint(1)
			if isSecretValue(self.wow, relativeTo) then
				return false
			end
			if relativeTo ~= nil and (relativeTo == left or relativeTo == leftName) then
				return false
			end
		end
	end
	return true
end

--- The client's left font string of a line (<tooltip>TextLeft<n>), or nil.
function TooltipMethods:LineFontString(tooltip, index)
	return self.wow:Global(tooltip:GetName() .. 'TextLeft' .. index)
end

-- Helpers ---------------------------------------------------------------------------------

function drawLine(tooltip, line)
	local color = line.color or WHITE
	local left = indentedText(line.left, line.indent)
	if line.right ~= nil then
		local rightColor = line.rightColor or WHITE
		tooltip:AddDoubleLine(
			left,
			tostring(line.right),
			color.r,
			color.g,
			color.b,
			rightColor.r,
			rightColor.g,
			rightColor.b
		)
	else
		tooltip:AddLine(left, color.r, color.g, color.b, line.wrap == true)
	end
end

-- The text after a blank spacer texture as wide as the indent (whole UI units); no indent, as is.
function indentedText(text, indent)
	local width = type(indent) == 'number' and math.floor(indent) or 0
	if width <= 0 then
		return text
	end
	return '|T' .. SPACER_TEXTURE .. ':1:' .. width .. '|t' .. text
end

function isUsableLine(line)
	return type(line) == 'table' and (type(line.left) == 'string' or line.kind == Tooltip.SEPARATOR_KIND)
end

-- A separator only between two text lines: leading, trailing and doubled ones go, and a list of
-- separators alone is no lines at all.
function withoutStraySeparators(lines)
	local kept = {}
	local hasPendingSeparator = false
	for _, line in ipairs(lines) do
		if line.kind == Tooltip.SEPARATOR_KIND then
			hasPendingSeparator = #kept > 0
		else
			if hasPendingSeparator then
				kept[#kept + 1] = { kind = Tooltip.SEPARATOR_KIND }
				hasPendingSeparator = false
			end
			kept[#kept + 1] = line
		end
	end
	return kept
end

-- A region without IsShown counts as shown, and so does one whose shown state the client keeps
-- secret: that is never used as a truth value.
function isShownOrSecret(wow, region)
	if not region.IsShown then
		return true
	end
	local isShown = region:IsShown()
	return isSecretValue(wow, isShown) or isShown == true
end

-- A secret text is never matched: it reads as not blank.
function isBlankText(wow, text)
	if isSecretValue(wow, text) then
		return false
	end
	return type(text) ~= 'string' or text:match('^%s*$') ~= nil
end

-- The closing line is Haggler's while it still shows the text Haggler set. A secret text is never
-- compared: someone else set it, so the line is no longer ours. The client can read a line set to
-- '' back as nil.
function isClosingLineOurs(wow, closing)
	local text = closing.fontString and closing.fontString:GetText()
	if isSecretValue(wow, text) then
		return false
	end
	return (text or '') == closing.text
end

-- A named tooltip with the methods and the OnTooltipCleared script the separators need;
-- another add-on's bare tooltip gets Haggler's lines without them.
function canDrawSeparators(tooltip)
	return type(tooltip.GetName) == 'function'
		and type(tooltip:GetName()) == 'string'
		and type(tooltip.NumLines) == 'function'
		and type(tooltip.CreateTexture) == 'function'
		and type(tooltip.HasScript) == 'function'
		and tooltip:HasScript('OnTooltipCleared') == true
end

function releaseSeparators(separators)
	for _, rule in ipairs(separators.rules) do
		rule:Hide()
	end
	separators.used = {}
	separators.wanted = {}
	separators.closing = nil
end

-- Gives every small line its own font back, newest first, so a line set twice ends on the font
-- it had before Haggler touched it. With isReusedOnly, a line still showing Haggler's text is
-- left small: its block is still on screen. A line whose text reads secret is never compared: it
-- is kept for the clear or the hide, which give every font back without reading the text.
function restoreFonts(wow, separators, isReusedOnly)
	local fonts = separators.fonts
	local kept = {}
	for index = #fonts, 1, -1 do
		local entry = fonts[index]
		if isReusedOnly and isStillHagglersText(wow, entry) then
			table.insert(kept, 1, entry)
		else
			restoreFont(wow, entry)
		end
	end
	separators.fonts = kept
end

-- Whether Haggler shows a rule; SettleClosingSeparator still hides it while the width is secret.
function setRuleWanted(separators, rule, isWanted)
	separators.wanted[rule] = isWanted or nil
	rule:SetShown(isWanted)
end

-- True while a small line shows the text Haggler set, and for a secret text, which is never
-- compared; restoreFonts keeps the line small either way.
function isStillHagglersText(wow, entry)
	local text = entry.fontString:GetText()
	return isSecretValue(wow, text) or text == entry.text
end

-- The font object, then the font if a skin had set another over it; the colour the line has now
-- (its owner's, on a reused line) survives the object's own. A secret colour is handed back
-- untested: SetTextColor takes secrets from tainted code (VertexColor and Alpha aspects).
function restoreFont(wow, entry)
	local fontString = entry.fontString
	local r, g, b, a = fontString:GetTextColor()
	if entry.fontObject then
		fontString:SetFontObject(entry.fontObject)
	end
	local path, size, flags = entry.font[1], entry.font[2], entry.font[3]
	if path then
		local nowPath, nowSize, nowFlags = fontString:GetFont()
		if nowPath ~= path or nowSize ~= size or nowFlags ~= flags then
			fontString:SetFont(path, size, flags)
		end
	end
	if isSecretValue(wow, r) or r then
		fontString:SetTextColor(r, g, b, a)
	end
end

-- A font string whose font and colour Haggler can read and set back.
function isRestylable(fontString)
	return type(fontString) == 'table'
		and type(fontString.GetFontObject) == 'function'
		and type(fontString.SetFontObject) == 'function'
		and type(fontString.GetFont) == 'function'
		and type(fontString.SetFont) == 'function'
		and type(fontString.GetTextColor) == 'function'
		and type(fontString.SetTextColor) == 'function'
		and type(fontString.GetText) == 'function'
end

-- Halfway down the line, snapped to a whole physical pixel below its top; at the top when the
-- client keeps the height secret.
function ruleOffset(wow, fontString, pixel)
	local height = fontString.GetHeight and fontString:GetHeight()
	if not isPlainNumber(wow, height) then
		return 0
	end
	return -math.floor(height / 2 / pixel) * pixel
end

-- A number Haggler may compute with. The client hands tainted code secret numbers that pass a
-- type check but raise on arithmetic and comparison, and comparing one even under pcall
-- taints what runs after (register S3, S12), so issecretvalue is asked before any use. A
-- client without issecretvalue has no secret values.
function isPlainNumber(wow, value)
	return type(value) == 'number' and not isSecretValue(wow, value)
end

function isSecretValue(wow, value)
	local issecretvalue = wow:Global('issecretvalue')
	-- Asked before anything else touches the value: even a nil check compares it (S3, S12).
	-- issecretvalue(nil) is false.
	return type(issecretvalue) == 'function' and issecretvalue(value) == true
end

-- The stack and slot only when the tooltip provably shows a bag slot's item (Wow:TooltipBagSlot):
-- the owner's ids alone also match paper doll slots and merchant buttons.
function provenBagSlot(wow, tooltip, itemId, stackCount, location)
	if not wow.TooltipBagSlot then
		return stackCount, location
	end
	local slot = wow:TooltipBagSlot(tooltip)
	if not slot or slot.itemId ~= itemId then
		return 1, nil
	end
	return slot.count or stackCount, { bag = slot.bag, slot = slot.slot }
end

return Tooltip
