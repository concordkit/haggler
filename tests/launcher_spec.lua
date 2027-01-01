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
	rawset(_G, launcherNameFromToc(), nil)
	if not ok then
		error(err, 0)
	end
end

local function focusedEditBoxes(frame, found)
	found = found or {}
	if frame.kind == 'EditBox' and frame:HasFocus() then
		found[#found + 1] = frame
	end
	for _, child in ipairs({ frame:GetChildren() }) do
		focusedEditBoxes(child, found)
	end
	return found
end

t.test('the TOC names the launcher, a global that exists once the bootstrap loaded', function()
	t.eq(launcherNameFromToc(), 'Haggler_OpenWindow')
	local _, addon = start()
	withLauncher(addon, function(launcher)
		t.eq(type(launcher), 'function')
	end)
end)

t.test('the launcher opens the window on the last tab and takes no keyboard focus', function()
	local game, addon = start()
	addon.host.Settings:Set('window', 'lastTab', 'lookup')
	local chatBox = FakeGame.newWidget('EditBox', game.env.UIParent)
	chatBox:SetFocus()
	withLauncher(addon, function(launcher)
		launcher()
		t.truthy(addon.window:IsOpen())
		t.eq(addon.window.currentTabKey, 'lookup')
		t.same(focusedEditBoxes(addon.window.frame), {}, 'no box in the window took focus')
		t.truthy(chatBox:HasFocus(), 'the chat box keeps the keyboard')
		launcher()
		t.truthy(addon.window:IsOpen(), 'a second call leaves it open, no toggle')
	end)
	t.same(addon.errors, {})
end)

t.test('the launcher does nothing before the host started', function()
	local game = FakeGame.new({ now = NOW, itemInfo = {} })
	local addon = t.loadAddon()
	addon.wow = addon.Wow.create(game.env, {})
	addon.host = addon.Host.create({})
	withLauncher(addon, function(launcher)
		launcher()
		t.eq(addon.window, nil)
	end)
end)
