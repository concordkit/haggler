local t = ...

-- A static check of ask-first order in Host, Features and v2. It covers two shapes inside a
-- top-level function: a parameter the function asks issecretvalue (or a wrapper) about, and a
-- local assigned from a :Get...() or :IsShown() call that the function asks about later. Before
-- the ask, nothing may compare the value, index it, call a method on it, use it as a key, take
-- its length, do arithmetic on it or test its truth. It does not see a value that is never asked
-- about, tostring or format, nested functions, or a use at a call site before the value reaches
-- a helper. The fake secrets cannot catch the order: Lua 5.1 never runs __eq against nil, a
-- number or a string (register S3, S12).

local SCANNED_FOLDERS = { 'Host', 'Features', 'v2' }
local SECRET_ASKS = {
	'issecretvalue%(%s*NAME%s*%)',
	'isSecretValue%(%s*NAME%s*%)',
	'isSecretValue%(%s*[%w_.]+%s*,%s*NAME%s*%)',
	'isSecret%(%s*[%w_.]+%s*,%s*NAME%s*%)',
	'isPlainNumber%(%s*[%w_.]+%s*,%s*NAME%s*%)',
	'plainNumberOrNil%(%s*NAME%s*%)',
	'plainValueOrNil%(%s*NAME%s*%)',
}
-- A local assigned on one line from a getter whose result the client may keep secret.
local GETTER_ASSIGNMENT = '\n%s*local%s+([%w_,%s]-)%s*=([^\n]-:[GI][es]t?%w*%([^\n]*)'
local UNGUARDED_PARAMETERS = { self = true, wow = true, env = true }

local function listLuaFiles()
	local files = {}
	local listing = assert(io.popen('find ' .. table.concat(SCANNED_FOLDERS, ' ') .. " -name '*.lua' 2>/dev/null"))
	for path in listing:lines() do
		files[#files + 1] = path
	end
	listing:close()
	table.sort(files)
	return files
end

-- The source without its line comments, so prose never reads as a use.
local function readCode(path)
	local file = assert(io.open(path, 'r'))
	local source = file:read('*a')
	file:close()
	return (source:gsub('%-%-[^\n]*', ''))
end

-- Every top-level function: its name, parameters and body (after the signature), up to the
-- first unindented 'end'.
local function topLevelFunctions(source)
	local functions = {}
	local text = '\n' .. source
	for name, parameters, bodyStart in text:gmatch('\nfunction%s+([%w_.:]+)%s*%(([^)]*)%)()') do
		local bodyEnd = text:find('\nend%f[^%w_]', bodyStart) or #text
		functions[#functions + 1] = { name = name, parameters = parameters, body = text:sub(bodyStart, bodyEnd) }
	end
	return functions
end

local function escapePattern(text)
	return (text:gsub('[%^%$%(%)%%%.%[%]%*%+%-%?]', '%%%0'))
end

local function firstSecretAsk(body, parameter)
	local first
	for _, ask in ipairs(SECRET_ASKS) do
		local position = body:find((ask:gsub('NAME', escapePattern(parameter))))
		if position and (not first or position < first) then
			first = position
		end
	end
	return first
end

-- A use that raises or taints on a secret: compared, indexed or called on, a key, its length,
-- arithmetic, or a truth test (the client won't let tainted code branch on a secret).
local function isRaisingUse(before, after)
	if before:match('[%.:]$') then
		return false
	end
	return after:match('^%s*[~<>]')
		or after:match('^%s*==')
		or after:match('^%s+and%f[^%w_]')
		or after:match('^%s+or%f[^%w_]')
		or after:match('^%s+then%f[^%w_]')
		or before:match('%f[%w_]if%s+$')
		or before:match('%f[%w_]not%s+$')
		or before:match('%f[%w_]and%s+$')
		or before:match('%f[%w_]or%s+$')
		or after:match('^%s*[%+%-%*/%%%^]')
		or after:match('^[%.:%[]')
		or before:match('[=~<>]=%s*$')
		or before:match('[<>]%s*$')
		or before:match('[%+%-%*/%%%^]%s*$')
		or before:match('%[%s*$')
		or before:match('#%s*$')
end

-- The raising uses of name in body between from and the first ask after it.
local function usesBetween(fn, name, from, findings)
	local body = fn.body:sub(from)
	local askAt = firstSecretAsk(body, name)
	if not askAt then
		return
	end
	local prefix = body:sub(1, askAt - 1)
	local word = '%f[%w_]' .. escapePattern(name) .. '%f[^%w_]'
	for useAt, useEnd in prefix:gmatch('()' .. word .. '()') do
		local before = prefix:sub(math.max(1, useAt - 8), useAt - 1)
		local after = prefix:sub(useEnd, useEnd + 5)
		if isRaisingUse(before, after) then
			findings[#findings + 1] = fn.name .. ' uses ' .. name .. ' before asking'
		end
	end
end

local function raisingUsesBeforeAsk(fn)
	local findings = {}
	for parameter in fn.parameters:gmatch('[%w_]+') do
		if not UNGUARDED_PARAMETERS[parameter] then
			usesBetween(fn, parameter, 1, findings)
		end
	end
	for names, _, afterAssignment in ('\n' .. fn.body):gmatch(GETTER_ASSIGNMENT .. '()') do
		for name in names:gmatch('[%w_]+') do
			if name ~= '_' then
				usesBetween(fn, name, afterAssignment - 1, findings)
			end
		end
	end
	return findings
end

t.test('the scan finds a compare before the ask and passes the ask-first order', function()
	local bad =
		topLevelFunctions('function isSecretValue(wow, value)\n\treturn value ~= nil and issecretvalue(value)\nend\n')
	t.same(raisingUsesBeforeAsk(bad[1]), { 'isSecretValue uses value before asking' })
	local keyed = topLevelFunctions(
		'function f(wow, value)\n\tlocal seen = cache[value]\n\treturn isSecretValue(wow, value)\nend\n'
	)
	t.same(raisingUsesBeforeAsk(keyed[1]), { 'f uses value before asking' })
	local good = topLevelFunctions(
		"function plainNumberOrNil(value)\n\tif type(value) ~= 'number' then\n\t\treturn nil\n\tend\n\tif issecretvalue(value) then\n\t\treturn nil\n\tend\n\treturn value\nend\n"
	)
	t.same(raisingUsesBeforeAsk(good[1]), {})
	local truthTested =
		topLevelFunctions('function f(wow, value)\n\tif value and isSecretValue(wow, value) then\n\tend\nend\n')
	t.same(raisingUsesBeforeAsk(truthTested[1]), { 'f uses value before asking' })
end)

t.test('the scan finds a getter local compared or truth-tested before its ask', function()
	local closingShape = topLevelFunctions(
		"function isClosingLineOurs(wow, closing)\n\tlocal text = closing.fontString and closing.fontString:GetText()\n\tif text == closing.text then\n\t\treturn true\n\tend\n\tif isSecretValue(wow, text) then\n\t\treturn false\n\tend\n\treturn (text or '') == closing.text\nend\n"
	)
	t.same(raisingUsesBeforeAsk(closingShape[1]), { 'isClosingLineOurs uses text before asking' })
	local colourShape = topLevelFunctions(
		'function restoreFont(wow, entry)\n\tlocal r, g, b, a = entry.fontString:GetTextColor()\n\tif r then\n\tend\n\tif isSecretValue(wow, r) or r then\n\tend\nend\n'
	)
	t.same(raisingUsesBeforeAsk(colourShape[1]), { 'restoreFont uses r before asking' })
	local shownShape = topLevelFunctions(
		'function isShownOrSecret(region)\n\tlocal isShown = region:IsShown()\n\treturn isSecretValue(isShown) or isShown == true\nend\n'
	)
	t.same(raisingUsesBeforeAsk(shownShape[1]), {}, 'asked first')
end)

t.test('Host, Features and v2 never use a parameter or getter local before asking about it', function()
	local findings = {}
	local scannedHelpers = 0
	for _, path in ipairs(listLuaFiles()) do
		for _, fn in ipairs(topLevelFunctions(readCode(path))) do
			local uses = raisingUsesBeforeAsk(fn)
			for _, use in ipairs(uses) do
				findings[#findings + 1] = path .. ': ' .. use
			end
			if fn.body:find('issecretvalue%(') or fn.body:find('isSecretValue%(') then
				scannedHelpers = scannedHelpers + 1
			end
		end
	end
	t.truthy(scannedHelpers >= 3, 'the helpers were found')
	t.same(findings, {})
end)
