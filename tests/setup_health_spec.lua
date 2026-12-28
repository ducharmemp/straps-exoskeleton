package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path
local scratch = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ':h'))
local folders = { XDG_CONFIG_HOME = 'config', XDG_DATA_HOME = 'data', XDG_STATE_HOME = 'state', XDG_CACHE_HOME = 'cache' }
folders.XDG_RUNTIME_DIR = 'run'
for name, part in pairs(folders) do
  vim.env[name] = scratch .. '/' .. part
  vim.fn.mkdir(scratch .. '/' .. part, 'p', 448)
end
assert(vim.startswith(vim.fn.stdpath('config'), scratch), 'the tests must not read the real config folder')
assert(vim.startswith(vim.fn.stdpath('data'), scratch), 'the tests must not touch the real data folder')
assert(vim.startswith(vim.fn.stdpath('run'), scratch), 'the tests must not ask other Neovims')

it('setup accepts a table, warns on unknown options and preserves register', function()
  local plugin = require('straps_collab')
  assert.is_false(pcall(plugin.setup, false))
  local register, notify = plugin.register, vim.notify
  local called, messages = 0, {}
  plugin.register = function() called = called + 1; return plugin end
  vim.notify = function(msg) messages[#messages + 1] = msg end
  assert.equals(plugin, plugin.setup({ typo = true }))
  assert.equals(1, called)
  assert.is_truthy(messages[1]:find('unknown option typo', 1, true))
  plugin.register, vim.notify = register, notify
end)

it('health checks registration without creating notebooks', function()
  local saved, health = package.loaded['straps.registry'], vim.health
  local reports = {}
  vim.health = setmetatable({}, { __index = function(_, key) return function(msg) reports[#reports + 1] = key .. ':' .. msg end end })
  package.loaded['straps.registry'] = { get = function() return {} end }
  require('straps_collab.health').check()
  local all = table.concat(reports, '\n')
  assert.is_truthy(all:find('ok:goal tools registered', 1, true))
  assert.is_nil(all:find('orgmode.nvim is optional', 1, true))
  assert.is_true(all:find('error:straps-org is missing', 1, true) ~= nil or all:find('ok:notebook tools registered', 1, true) ~= nil)
  local plugin = require('straps_collab')
  local register = plugin.register
  plugin.register = function() return plugin end
  local function check(assessment)
    plugin.setup({ assessment = assessment })
    reports = {}
    require('straps_collab.health').check()
  end
  check({ openai = { model = 'reviewer' }, anthropic = { model = 'session' } })
  assert.is_true(vim.tbl_contains(reports, "info:anthropic reviewer model: the session's model"))
  assert.is_true(vim.tbl_contains(reports, "info:reviewer provider: the session's provider"))
  assert.is_true(vim.tbl_contains(reports, 'ok:openai reviewer model: reviewer'))
  assert.is_true(vim.tbl_contains(reports, 'warn:assessment.llamacpp.model is unset; goal reviews are unavailable with llamacpp'))
  check({ provider = 'openai', openai = { model = 'reviewer' } })
  assert.is_true(vim.tbl_contains(reports, 'info:reviewer provider: openai'))
  assert.is_nil(table.concat(reports):find('llamacpp', 1, true))
  plugin.setup({ assessment = {} })
  plugin.register = register
  package.loaded['straps.registry'], vim.health = saved, health
end)
