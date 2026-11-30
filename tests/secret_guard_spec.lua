local t = ...

-- A static check of the secret helpers: inside a top-level function that asks issecretvalue (or
-- a wrapper of it) about a parameter, nothing may compare that parameter, index it, use it as a
-- key, take its length or do arithmetic on it before the ask. The fake secrets cannot catch
-- this: Lua 5.1 never runs __eq against nil, a number or a string (register S3, S12).

local SCANNED_FOLDERS = { 'Host', 'Features', 'v2' }
local SECRET_ASKS = {
	'issecretvalue%(%s*NAME%s*%)',
	'isSecretValue%(%s*[%w_.]+%s*,%s*NAME%s*%)',
	'isSecret%(%s*[%w_.]+%s*,%s*NAME%s*%)',
}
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

-- A use that raises on a secret: compared, indexed or called on, a key, its length, arithmetic.
local function isRaisingUse(before, after)
	return after:match('^%s*[=~<>]')
		or after:match('^%s*[%+%-%*/%%%^]')
		or after:match('^[%.:%[]')
		or before:match('[=~<>]=%s*$')
		or before:match('[<>]%s*$')
		or before:match('[%+%-%*/%%%^]%s*$')
		or before:match('%[%s*$')
		or before:match('#%s*$')
end

local function raisingUsesBeforeAsk(fn)
	local findings = {}
	for parameter in fn.parameters:gmatch('[%w_]+') do
		local askAt = not UNGUARDED_PARAMETERS[parameter] and firstSecretAsk(fn.body, parameter)
		if askAt then
			local prefix = fn.body:sub(1, askAt - 1)
			local word = '%f[%w_]' .. escapePattern(parameter) .. '%f[^%w_]'
			for useAt, useEnd in prefix:gmatch('()' .. word .. '()') do
				local before = prefix:sub(math.max(1, useAt - 3), useAt - 1)
				local after = prefix:sub(useEnd, useEnd + 2)
				if isRaisingUse(before, after) then
					findings[#findings + 1] = fn.name .. ' uses ' .. parameter .. ' before asking'
				end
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
end)

t.test('no secret helper in Host, Features or v2 compares or keys a value before asking about it', function()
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
