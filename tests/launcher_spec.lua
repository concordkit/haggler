local t = ...
local FakeGame = require('tests.fake_game')

-- The Concord button (CP-022) reads ## X-Concord-Launcher from the TOC and calls that global.
local LAUNCHER_FIELD = '## X%-Concord%-Launcher:%s*(%S+)'
local NOW = 1000000

local function launcherNameFromToc()
	local toc = assert(io.open('Haggler.toc', 'r'))
	local text = toc:read('*a')
	toc:close()
	return text:match(LAUNCHER_FIELD)
end

local function start()
	local game = FakeGame.new({ now = NOW, itemInfo = {} })
	game.env.AHledgerAPI = FakeGame.newAHledgerAPI({ market = 'forever/normal/alliance/us', updated = NOW, rows = {} })
	game.env.GetRealmName = function()
		return 'Realm'
	end
	return game, FakeGame.startAddon(t, game)
end

-- Loads the bootstrap over the started add-on, as the TOC does last, and runs fn with the
-- launcher; the global is removed again afterwards.
local function withLauncher(addon, fn)
	assert(loadfile('Haggler.lua'))('Haggler', addon)
	local launcher = rawget(_G, launcherNameFromToc())
	local ok, err = pcall(fn, launcher)
	rawset(_G, 'Haggler_OpenWindow', nil)
	if not ok then
		error(err, 0)
	end
end

local function editBoxesUnder(frame, found)
	found = found or {}
	if frame.kind == 'EditBox' then
		found[#found + 1] = frame
	end
	for _, child in ipairs({ frame:GetChildren() }) do
		editBoxesUnder(child, found)
	end
	return found
end

local function printedLines(game)
	return table.concat(game.printed, '\n')
end

t.test('the TOC names the launcher, a global that exists once the bootstrap loaded', function()
	t.eq(launcherNameFromToc(), 'Haggler_OpenWindow')
	local _, addon = start()
	withLauncher(addon, function(launcher)
		t.eq(type(launcher), 'function')
	end)
end)

t.test('the launcher opens the window on the last tab and takes no keyboard focus', function()
	local _, addon = start()
	addon.host.Settings:Set('window', 'lastTab', 'lookup')
	withLauncher(addon, function(launcher)
		launcher()
		t.truthy(addon.window:IsOpen())
		t.eq(addon.window.currentTabKey, 'lookup')
		local boxes = editBoxesUnder(addon.window.frame)
		t.truthy(#boxes > 0, 'the Lookup tab has a box to check')
		for _, box in ipairs(boxes) do
			t.eq(box:HasFocus(), false, 'no box in the window took focus')
			t.eq(box.isAutoFocus, false, 'no box takes focus when it shows')
		end
		launcher()
		t.truthy(addon.window:IsOpen(), 'a second call leaves it open, no toggle')
	end)
	t.same(addon.errors, {})
end)

t.test('with the window turned off the launcher says so and opens nothing', function()
	local game, addon = start()
	addon.host.Settings:Set('window', 'enabled', false)
	withLauncher(addon, function(launcher)
		launcher()
		t.eq(addon.window:IsOpen(), false)
		t.eq(addon.window.frame, nil, 'no frame built')
		t.truthy(printedLines(game):find('the Haggler window is turned off', 1, true), printedLines(game))
	end)
end)

t.test('before the host started (newer saved data) the launcher says so and opens nothing', function()
	local game = FakeGame.new({ now = NOW, itemInfo = {} })
	game.env.AHledgerAPI = FakeGame.newAHledgerAPI({ market = 'forever/normal/alliance/us', updated = NOW, rows = {} })
	local addon = FakeGame.loadAddon(t, game)
	t.truthy(addon.window, 'the window feature loaded')
	withLauncher(addon, function(launcher)
		launcher()
		t.eq(addon.window:IsOpen(), false)
		t.eq(addon.window.frame, nil, 'no frame built')
		local printed = printedLines(game)
		t.truthy(printed:find('Saved data is from a newer Haggler', 1, true), printed)
		t.eq(printed:find('turned off', 1, true), nil, 'no advice about the window setting')
	end)
end)
