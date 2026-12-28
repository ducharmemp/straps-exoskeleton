local count = 0
local function check(value, message)
  count = count + 1
  if tonumber(os.getenv('COLLAB_CF')) == count then value = not value end
  assert.is_true(value, message or ('startup assertion ' .. count))
end

local notebooks, startup = dofile('tests/notebooks.lua'), dofile('tests/startup.lua')
if not notebooks.is_ready then
  describe('startup', function() pending('set STRAPS_ROOT and STRAPS_ORG_ROOT') end)
  return
end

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
local here = vim.fn.getcwd()
local ALL = { notebooks.straps, notebooks.org, here }
local STRAPS, COLLAB = "require('straps').setup({}) ", "require('straps_collab').setup({}) "
local LATE = "straps_collab: call require('straps-org').setup() at startup, then restart Neovim"

local UNGUARDED = 'straps-org: TOOLS/BUDGET are off: '

local function has_goals(out) return out.goal and out.goals and out.start and out.prompt and out.guard end

local function has_nothing(out) return not (out.goal or out.goals or out.start or out.prompt or out.guard) end

local function works(out, own)
  check(not out.failed and not out.broken, vim.inspect(out))
  check(out.file and out.shown and #out.said == 0, vim.inspect(out))
  check(out.guard and out.own == own and out.key ~= own and not out.collab, vim.inspect(out))
end

describe('startup', function()
  teardown(function() print('COLLAB_ASSERTIONS=' .. count) end)

  it('makes the commands work without a setup by the user, and keeps a setup of straps-org', function()
    local out = startup.start(ALL, STRAPS, startup.COMMAND)
    works(out, false)
    check(not out.goal and not out.start and out.read)
    works(startup.start(ALL, '', startup.COMMAND), false)
    works(startup.start(ALL, STRAPS .. "require('straps-org').setup({ prefix = '<Leader>z' })", startup.COMMAND), true)
    out = startup.start(ALL, STRAPS .. COLLAB, startup.COMMAND)
    works(out, false)
    check(has_goals(out))
    works(startup.start(ALL, STRAPS .. "require('straps-org').setup({ prefix = '<Leader>z' }) " .. COLLAB, startup.COMMAND), true)
    works(startup.start(ALL, STRAPS .. COLLAB .. "require('straps-org').setup({ prefix = '<Leader>z' })", startup.COMMAND), true)
  end)

  it('refuses a command when a session was opened before the guard could be set', function()
    works(startup.start(ALL, STRAPS, startup.COMMAND, { '+Straps' }), false)
    local out = startup.start(ALL, '', startup.COMMAND, { '+Straps' })
    check(has_nothing(out) and not out.file and vim.deep_equal(out.said, { LATE }), vim.inspect(out))
    check(vim.deep_equal(out.messages, { UNGUARDED .. 'call setup() at startup, restart', LATE }), vim.inspect(out))
    works(startup.start(ALL, STRAPS .. COLLAB, startup.COMMAND, { '+Straps' }), false)
    out = startup.start({ notebooks.straps, notebooks.org }, STRAPS,
      ("vim.cmd('Straps') vim.opt.runtimepath:append(%q) vim.cmd.source(%q)\n"):format(here, here .. '/plugin/straps_collab.lua') .. startup.COMMAND)
    check(out.guard and out.file and out.shown and #out.said == 0, vim.inspect(out))
  end)

  it('says at the start that limits of headings do not hold, and only once', function()
    local frozen = "require('straps.registry').freeze_guards() "
    local out = startup.start(ALL, STRAPS .. frozen)
    check(vim.deep_equal(out.messages, { UNGUARDED .. 'call setup() at startup, restart' }), vim.inspect(out))
    out = startup.start(ALL, STRAPS .. frozen
      .. "pcall(require('straps-org').setup, { nonsense = true })", "vim.cmd('Straps')")
    check(vim.deep_equal(out.messages, { UNGUARDED .. 'setup() failed, fix it, restart' }), vim.inspect(out))
    out = startup.start(ALL, STRAPS .. 'vim.g.straps_org_disabled = true ' .. frozen, "vim.cmd('Straps')")
    check(#out.messages == 0, vim.inspect(out))
  end)

  it('sets straps-org up when a plugin manager loads this plugin after the start and before a session', function()
    local out = startup.start({ notebooks.straps, notebooks.org }, STRAPS,
      ("vim.opt.runtimepath:append(%q) vim.cmd.source(%q)\n"):format(here, here .. '/plugin/straps_collab.lua') .. startup.COMMAND)
    check(out.file and #out.said == 0, vim.inspect(out))
  end)

  it('leaves the setup of straps-org to the suite', function()
    local out = startup.start(ALL, STRAPS .. "package.loaded['straps_suite'] = {}", startup.COMMAND)
    check(not (out.goal or out.start or out.read or out.key) and out.guard and out.file and #out.said == 0, vim.inspect(out))
  end)

  it('names the error of a refused setup of straps-org, and sets no defaults', function()
    local refused = "pcall(require('straps-org').setup, { nonsense = true }) "
    local out = startup.start(ALL, STRAPS .. refused, startup.COMMAND)
    check(not (out.goal or out.start or out.key or out.file) and out.guard and #out.messages == 1, vim.inspect(out))
    check(#out.said == 1 and out.said[1]:find("setup() failed: ", 1, true) ~= nil and out.said[1]:find('nonsense', 1, true) ~= nil, vim.inspect(out))
  end)

  it('refuses the commands when straps-org is switched off', function()
    local out = startup.start(ALL, 'vim.g.straps_org_disabled = true ' .. STRAPS, startup.COMMAND)
    check(has_nothing(out) and not out.key and not out.file and vim.deep_equal(out.said, { LATE }), vim.inspect(out))
    local goal_command = startup.COMMAND:gsub('StrapsCollab plan', 'StrapsGoal Keep it')
    out = startup.start(ALL, 'vim.g.straps_org_disabled = true ' .. STRAPS, goal_command)
    check(has_nothing(out) and #out.said == 1, vim.inspect(out))
  end)

  it('names a missing or old straps-org and defines nothing', function()
    local out = startup.start({ notebooks.straps, here }, STRAPS .. COLLAB, startup.COMMAND)
    check(has_nothing(out) and out.failed == 'straps_collab: install straps-org' and vim.deep_equal(out.said, { out.failed }), vim.inspect(out))
    out = startup.start({ notebooks.straps, here }, STRAPS .. "package.loaded['straps-org'] = { setup = function() end } " .. COLLAB, startup.COMMAND)
    check(has_nothing(out) and out.failed == 'straps_collab: update straps-org' and vim.deep_equal(out.said, { out.failed }), vim.inspect(out))
  end)

  it('removes the goal tools when straps-org refuses', function()
    local out = startup.start(ALL, STRAPS .. "require('straps.registry').freeze_guards() " .. COLLAB, startup.COMMAND)
    check(has_nothing(out) and out.failed == LATE and not out.file, vim.inspect(out))
    out = startup.start(ALL, STRAPS .. "require('straps-org.look').setup = function() error('broken look', 0) end " .. COLLAB)
    check(not (out.goal or out.start or out.prompt) and out.failed == 'straps_collab: broken look', vim.inspect(out))
  end)

  it('reports a failure after the guard once, raises nothing and refuses the commands', function()
    for _, step in ipairs({
      { "local t = require('straps-org.tool_list') local s = t.setup t.setup = function(o) if o and o.notebooks then return nil, 'broken' end return s(o) end ", 'broken' },
      { "require('straps-org.notebook_prompt').define = function() return nil, 'broken' end ", 'broken' },
    }) do
      local out = startup.start(ALL, STRAPS .. step[1] .. COLLAB, startup.COMMAND)
      local message = 'straps_collab: the notebook tools are not ready: broken'
      check(not out.failed and out.guard and out.goal and not out.file, vim.inspect(out))
      check(vim.deep_equal(out.messages, { message, message }) and vim.deep_equal(out.said, { message }), vim.inspect(out))
    end
  end)

  it('works when the migration cannot be registered', function()
    local out = startup.start(ALL, STRAPS .. "require('straps.migrations').register = function() error('broken', 0) end " .. COLLAB, startup.COMMAND)
    check(out.file and not out.failed and has_goals(out) and #out.said == 0, vim.inspect(out))
    check(vim.deep_equal(out.messages, { 'straps_collab: saved sessions keep the old tool names: broken' }), vim.inspect(out))
    out = startup.start(ALL, STRAPS .. COLLAB, startup.COMMAND)
    check(out.file and #out.messages == 0 and out.steps == 1, vim.inspect(out))
  end)
end)
