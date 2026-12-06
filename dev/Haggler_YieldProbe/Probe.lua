--[[
	Yield probe: measures how many items a craft makes on WoW: Forever, so Engine/CraftYield.lua
	can count crits (register P23, P24, probe 69). Dev-only, never shipped.

	  /hgyield start   arm; the next recipe crafted from the profession window is recorded
	  /hgyield stop    judge the run, print the verdict and keep it in Haggler_YieldProbeDB
	  /hgyield status  what is recorded so far
	  /hgyield reset   forget every run

	A run keeps, at its first craft: the recipe's quantityMin and quantityMax, whether it is
	cooking, Master Chef's rank (C_Traits node 110289), IsPlayerSpell and the spell's description
	at that rank, and the legacy tradeskill list's view of the recipe (GetNumTradeSkills, the
	recipe link, GetTradeSkillNumMade), so the cooking bonus range can be checked against it.
	Then every successful cast of that recipe counts a craft, the output's bag count is read
	after each bag update and once more at stop, and every loot line naming the output is kept
	with its count, so the verdict also says how an extra result arrives (one line or two).
	Nothing is changed in the game: events and a post-hook on C_TradeSkillUI.CraftRecipe only.
	The verdict judges on the wider of the schematic's range and the legacy one, as
	Wow:RecipeSchematic and CraftYield do.

	  Probe.judge(run) -> verdict   pure; tests/yield_probe_spec.lua calls it
	  verdict = { crafts, made, mean, extraPerCraft, masterChefChance?, rangeShare?, lines, isTrusted,
	              reasons = { text... } }
]]
local addonName, ns = ...

local MASTER_CHEF_NODE_ID = 110289
local MASTER_CHEF_SPELL_ID = 1225457
local LEGACY_PROFESSIONS_TREE_ID = 1187
local MIN_CRAFTS = 20
local PREFIX = '|cff66bbff[Haggler yield probe]|r '

local Probe = {}
ns.YieldProbe = Probe

-- Helpers live at the bottom of the file; declared here so they stay local.
local call, safeText, lootCount, masterChefFacts, legacyFacts, startRun, onCraftRecipe, onEvent, say

--- The run's verdict. A one-item recipe gives Master Chef's chance (extra per craft); a range
--- recipe without Master Chef gives the average share of its range.
--- @param run table { crafts, startCount, lastCount, quantityMin, quantityMax, legacyMax?, isCooking,
---   masterChefRank, lines }
--- @return table verdict see the file header
function Probe.judge(run)
	if type(run) ~= 'table' then
		error('Probe.judge: needs a run', 2)
	end
	local crafts = run.crafts or 0
	local made = (run.lastCount or 0) - (run.startCount or 0)
	local verdict = { crafts = crafts, made = made, lines = #(run.lines or {}), isTrusted = true, reasons = {} }
	local function distrust(text)
		verdict.isTrusted = false
		verdict.reasons[#verdict.reasons + 1] = text
	end
	if crafts < MIN_CRAFTS then
		distrust(string.format('only %d crafts, %d wanted', crafts, MIN_CRAFTS))
	end
	if crafts == 0 then
		return verdict
	end
	local min = run.quantityMin or 1
	local max = math.max(min, run.quantityMax or min, run.legacyMax or min)
	if made < min * crafts then
		distrust('fewer items than the least yield: something left the bags during the run')
	end
	verdict.mean = made / crafts
	verdict.extraPerCraft = verdict.mean - min
	local hasMasterChef = run.isCooking == true and (run.masterChefRank or 0) > 0
	if run.isCooking == true and type(run.masterChefRank) ~= 'number' then
		distrust('a cooking recipe without a Master Chef rank: whether it applied is unknown')
	elseif hasMasterChef and max > min then
		distrust('a cooking range recipe with Master Chef mixes both effects: use a one-item recipe')
	elseif hasMasterChef then
		verdict.masterChefChance = min == 1 and verdict.extraPerCraft or nil
		if min ~= 1 then
			verdict.reasons[#verdict.reasons + 1] =
				'extra per craft of a multi-item recipe: the size of an extra result'
		end
	elseif max > min then
		verdict.rangeShare = verdict.extraPerCraft / (max - min)
	end
	return verdict
end

--- Hooks the client: the slash command, the craft post-hook and the events.
--- @param env table _G
function Probe.boot(env)
	local state = { env = env, db = { runs = {} } }
	local frame = env.CreateFrame('Frame')
	frame:SetScript('OnEvent', function(_, event, ...)
		onEvent(state, event, ...)
	end)
	for _, event in ipairs({ 'ADDON_LOADED', 'UNIT_SPELLCAST_SUCCEEDED', 'BAG_UPDATE_DELAYED', 'CHAT_MSG_LOOT' }) do
		frame:RegisterEvent(event)
	end
	env.SLASH_HAGGLERYIELD1 = '/hgyield'
	env.SlashCmdList.HAGGLERYIELD = function(line)
		local command = (line or ''):match('^%s*(%S*)') or ''
		if command == 'start' then
			state.isArmed, state.run = true, nil
			say(env, 'armed: craft one recipe 20 times or more from the profession window, then /hgyield stop')
		elseif command == 'stop' then
			Probe.stop(state)
		elseif command == 'reset' then
			state.db.runs, state.run, state.isArmed = {}, nil, false
			say(env, 'every run forgotten')
		else
			local run = state.run
			say(
				env,
				run and string.format('%d crafts, %d made so far', run.crafts, run.lastCount - run.startCount)
					or (state.isArmed and 'armed, no craft yet' or 'idle: /hgyield start')
			)
		end
	end
	if type(env.hooksecurefunc) == 'function' and type(env.C_TradeSkillUI) == 'table' then
		env.hooksecurefunc(env.C_TradeSkillUI, 'CraftRecipe', function(recipeId)
			onCraftRecipe(state, recipeId)
		end)
	end
	return state
end

--- Judges the current run, keeps it and prints the verdict.
function Probe.stop(state)
	local run = state.run
	state.isArmed = false
	if not run then
		say(state.env, 'nothing recorded')
		return nil
	end
	-- The last craft's items may land after the last bag update the run saw.
	local items = state.env.C_Item
	run.lastCount = items and call(items.GetItemCount, run.outputItemId) or run.lastCount
	run.verdict = Probe.judge(run)
	run.stoppedAt = call(state.env.date, '%Y-%m-%d %H:%M:%S')
	state.db.runs[#state.db.runs + 1] = run
	state.run = nil
	local verdict = run.verdict
	say(
		state.env,
		string.format(
			'%s: %d crafts made %d (mean %.3f, least %d, most %d); Master Chef rank %s; chance %s; range share %s; %d loot lines',
			verdict.isTrusted and 'TRUSTED' or 'NOT TRUSTED',
			verdict.crafts,
			verdict.made,
			verdict.mean or 0,
			run.quantityMin or 0,
			run.quantityMax or 0,
			tostring(run.masterChefRank),
			verdict.masterChefChance and string.format('%.3f', verdict.masterChefChance) or '-',
			verdict.rangeShare and string.format('%.3f', verdict.rangeShare) or '-',
			verdict.lines
		)
	)
	for _, reason in ipairs(verdict.reasons) do
		say(state.env, '  ' .. reason)
	end
	say(
		state.env,
		string.format(
			'  legacy list: %s, %s entries, recipe %s, made %s to %s',
			tostring(run.hasLegacyList),
			tostring(run.legacyCount),
			run.legacyIndex and 'found' or 'not found',
			tostring(run.legacyMin),
			tostring(run.legacyMax)
		)
	)
	return verdict
end

-- Helpers ---------------------------------------------------------------------------------

function onCraftRecipe(state, recipeId)
	if state.isArmed and not state.run and type(recipeId) == 'number' then
		state.run = startRun(state.env, recipeId)
		if state.run then
			say(state.env, 'recording recipe ' .. recipeId)
		end
	end
end

function startRun(env, recipeId)
	local tradeSkill = env.C_TradeSkillUI
	local schematic = call(tradeSkill.GetRecipeSchematic, recipeId, false)
	if type(schematic) ~= 'table' or type(schematic.outputItemID) ~= 'number' then
		say(env, 'recipe ' .. recipeId .. ' has no output item: not recorded')
		return nil
	end
	local profession = call(tradeSkill.GetProfessionInfoByRecipeID, recipeId)
	local cooking = env.Enum and env.Enum.Profession and env.Enum.Profession.Cooking
	local count = call(env.C_Item.GetItemCount, schematic.outputItemID) or 0
	local run = {
		recipeId = recipeId,
		outputItemId = schematic.outputItemID,
		quantityMin = schematic.quantityMin,
		quantityMax = schematic.quantityMax,
		profession = type(profession) == 'table' and profession.profession or nil,
		isCooking = type(profession) == 'table' and cooking ~= nil and profession.profession == cooking or nil,
		startedAt = call(env.date, '%Y-%m-%d %H:%M:%S'),
		crafts = 0,
		startCount = count,
		lastCount = count,
		lines = {},
	}
	for key, value in pairs(masterChefFacts(env)) do
		run[key] = value
	end
	for key, value in pairs(legacyFacts(env, recipeId)) do
		run[key] = value
	end
	return run
end

-- What the legacy tradeskill list says about the recipe: whether the functions exist, how many
-- entries the list has, and the recipe's link and GetTradeSkillNumMade where a link names it.
function legacyFacts(env, recipeId)
	local facts = {
		hasLegacyList = type(env.GetNumTradeSkills) == 'function',
		hasLegacyNumMade = type(env.GetTradeSkillNumMade) == 'function',
		legacyCount = call(env.GetNumTradeSkills),
	}
	local count = type(facts.legacyCount) == 'number' and facts.legacyCount or 0
	for index = 1, count do
		local link = safeText(env, call(env.GetTradeSkillRecipeLink, index))
		if link and tonumber(link:match('|H%a+:(%d+)')) == recipeId then
			facts.legacyIndex, facts.legacyLink = index, link
			facts.legacyMin, facts.legacyMax = call(env.GetTradeSkillNumMade, index)
			-- No legacy figure means no legacy range for the judge.
			facts.legacyMax = type(facts.legacyMax) == 'number' and facts.legacyMax or facts.legacyMin
			break
		end
	end
	return facts
end

function masterChefFacts(env)
	local facts = {}
	local traits = env.C_Traits
	local configId = traits and call(traits.GetConfigIDByTreeID, LEGACY_PROFESSIONS_TREE_ID)
	local node = configId and call(traits.GetNodeInfo, configId, MASTER_CHEF_NODE_ID)
	if type(node) == 'table' then
		facts.masterChefRank, facts.masterChefMaxRanks = node.activeRank, node.maxRanks
	end
	facts.hasMasterChefSpell = call(env.IsPlayerSpell, MASTER_CHEF_SPELL_ID)
	local spell = env.C_Spell
	facts.masterChefDescription = spell and safeText(env, call(spell.GetSpellDescription, MASTER_CHEF_SPELL_ID)) or nil
	return facts
end

function onEvent(state, event, ...)
	if event == 'ADDON_LOADED' and ... == addonName then
		-- SavedVariables load after this file runs: bind the saved table now.
		local saved = state.env.Haggler_YieldProbeDB
		state.db = type(saved) == 'table' and type(saved.runs) == 'table' and saved or { runs = {} }
		state.env.Haggler_YieldProbeDB = state.db
		return
	end
	local run = state.run
	if not run then
		return
	end
	if event == 'UNIT_SPELLCAST_SUCCEEDED' then
		local unit, _, spellId = ...
		if unit == 'player' and spellId == run.recipeId then
			run.crafts = run.crafts + 1
		end
	elseif event == 'BAG_UPDATE_DELAYED' then
		run.lastCount = call(state.env.C_Item.GetItemCount, run.outputItemId) or run.lastCount
	elseif event == 'CHAT_MSG_LOOT' then
		local text = safeText(state.env, (...))
		if text and text:find('item:' .. run.outputItemId .. ':', 1, true) then
			run.lines[#run.lines + 1] = { count = lootCount(text), craft = run.crafts }
		end
	end
end

-- The count a loot line names ('x3'), 1 when it names none.
function lootCount(text)
	return tonumber(text:match('|rx(%d+)') or text:match('x(%d+)%.?$')) or 1
end

function safeText(env, value)
	local isSecret = env.issecretvalue
	if value == nil or (type(isSecret) == 'function' and isSecret(value)) then
		return nil
	end
	return tostring(value)
end

function call(fn, ...)
	if type(fn) ~= 'function' then
		return nil
	end
	local ok, result, second = pcall(fn, ...)
	if not ok then
		return nil
	end
	return result, second
end

function say(env, text)
	call(env.print, PREFIX .. text)
end

if type(rawget(_G, 'CreateFrame')) == 'function' then
	Probe.boot(_G)
end

return Probe
