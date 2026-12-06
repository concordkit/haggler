local t = ...

local PROBE_PATH = 'dev/Haggler_YieldProbe/Probe.lua'

-- The probe is dev only and not in the harness's file list: load it with its own namespace.
-- It boots only where CreateFrame is a global, which the spec run never has.
local function loadProbe()
	return assert(loadfile(PROBE_PATH))('Haggler_YieldProbe', {})
end

local Probe = loadProbe()

-- Three decimals: the verdict's shares are float divisions.
local function rounded(value)
	return value and math.floor(value * 1000 + 0.5) / 1000
end

local function run(fields)
	local base = {
		crafts = 20,
		startCount = 0,
		lastCount = 20,
		quantityMin = 1,
		quantityMax = 1,
		isCooking = false,
		masterChefRank = 0,
		lines = {},
	}
	for key, value in pairs(fields or {}) do
		base[key] = value
	end
	return base
end

t.group('yield probe judge')

t.test('a one-item cooking recipe with Master Chef gives the chance', function()
	local verdict = Probe.judge(run({ isCooking = true, masterChefRank = 2, lastCount = 26 }))
	t.eq(verdict.isTrusted, true)
	t.eq(verdict.made, 26)
	t.eq(rounded(verdict.masterChefChance), 0.3)
	t.eq(verdict.rangeShare, nil)
end)

t.test('a range recipe without Master Chef gives the range share', function()
	local verdict = Probe.judge(run({ quantityMax = 3, lastCount = 40 }))
	t.eq(verdict.isTrusted, true)
	t.eq(verdict.rangeShare, 0.5)
	t.eq(verdict.masterChefChance, nil)
end)

t.test('a legacy range counts as a range, so it never folds into the chance', function()
	local verdict = Probe.judge(run({ isCooking = true, masterChefRank = 2, legacyMax = 2, lastCount = 26 }))
	t.eq(verdict.isTrusted, false)
	t.eq(verdict.masterChefChance, nil)
	verdict = Probe.judge(run({ legacyMax = 3, lastCount = 40 }))
	t.eq(verdict.rangeShare, 0.5, 'judged on the wider range')
end)

t.test('a cooking recipe without a Master Chef rank is not trusted', function()
	local unranked = run({ isCooking = true, lastCount = 26 })
	unranked.masterChefRank = nil
	local verdict = Probe.judge(unranked)
	t.eq(verdict.isTrusted, false)
	t.eq(verdict.masterChefChance, nil)
end)

t.test('too few crafts, or fewer items than the least yield, are not trusted', function()
	t.eq(Probe.judge(run({ crafts = 5, lastCount = 5 })).isTrusted, false)
	local verdict = Probe.judge(run({ lastCount = 10 }))
	t.eq(verdict.isTrusted, false)
	t.eq(#verdict.reasons, 1)
	verdict = Probe.judge(run({ crafts = 0, lastCount = 0 }))
	t.eq(verdict.mean, nil)
end)

t.test('a multi-item recipe with Master Chef gives the extra size, not a chance', function()
	local verdict =
		Probe.judge(run({ isCooking = true, masterChefRank = 1, quantityMin = 3, quantityMax = 3, lastCount = 66 }))
	t.eq(verdict.masterChefChance, nil)
	t.eq(rounded(verdict.extraPerCraft), 0.3)
	t.eq(#verdict.reasons, 1)
end)

t.test('judge needs a run', function()
	t.raises(function()
		Probe.judge(nil)
	end, 'needs a run')
end)

t.test('stop reads the bags once more, so the last craft counts', function()
	local count = 20
	local printed = {}
	local state = {
		env = {
			C_Item = {
				GetItemCount = function()
					return count
				end,
			},
			print = function(text)
				printed[#printed + 1] = text
			end,
		},
		db = { runs = {} },
		run = run({ outputItemId = 7000, lastCount = 25, isCooking = true, masterChefRank = 1 }),
	}
	count = 26
	local verdict = Probe.stop(state)
	t.eq(verdict.made, 26)
	t.eq(#state.db.runs, 1)
	t.eq(state.run, nil)
	t.eq(#printed > 0, true)
end)
