local setup = dofile('tests/notebooks.lua')
if not setup.is_ready then
  describe('straps integration', function()
    pending('requires STRAPS_ROOT (or legacy STRAPS_TEST_RTP) and STRAPS_ORG_ROOT pointing to checkouts of straps and straps-org')
  end)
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
setup.load()
require('straps').setup({ render = false })
require('straps_collab').register()
local registry = require('straps.registry')
local count = 0
local function check(value)
  count = count + 1
  if tonumber(os.getenv('COLLAB_CF')) == count then value = not value end
  assert.is_true(value, 'integration assertion ' .. count)
end
local function drain()
  local done = false
  vim.defer_fn(function() done = true end, 50)
  assert(vim.wait(1000, function() return done end))
end
local function text(buf) return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n') end

describe('actual straps registry and notification integration', function()
  local state, loop = require('straps.state'), require('straps.loop')
  local tmp, stdpath, ctx, notebooks
  local function tool(name, args)
    if vim.startswith(name, 'goal_') then return registry.call('tool.collab_' .. name, args, ctx) end
    ctx.await = function(start)
      local done, result = false, nil
      start(function(value) result, done = value, true end)
      vim.wait(10000, function() return done end, 5)
      return result
    end
    return registry.call('tool.org_' .. name, args, ctx)
  end
  local function notebook(name)
    local before = {}
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do before[buf] = true end
    check(tool('start', { name = name }):find('Made the notebook.', 1, true) == 1)
    local buf = vim.iter(vim.api.nvim_list_bufs()):find(function(each) return not before[each] and vim.bo[each].filetype == 'org' end)
    notebooks[#notebooks + 1] = buf
    return buf
  end
  local function save(buf, lines)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.api.nvim_buf_call(buf, function() vim.cmd('silent write') end)
  end
  local function requests() return vim.b[ctx.bufnr].provider_requests or {} end
  local function once(s, needle)
    local _, last = s:find(needle, 1, true)
    return last ~= nil and s:find(needle, last + 1, true) == nil
  end

  before_each(function()
    tmp, stdpath, notebooks = vim.fn.tempname(), vim.fn.stdpath, {}
    vim.fn.stdpath = function(kind) return kind == 'data' and tmp or stdpath(kind) end
    setup.use_folder(tmp .. '/straps/collab')
    ctx = { bufnr = state.new_session(), cancelled = function() return false end, on_cancel = function() end }
    registry.ensure_scope(ctx.bufnr)
    registry.define({ name = 'fn.provider', kind = 'fn', source = [[return function(req, ctx)
      local requests = vim.b[ctx.bufnr].provider_requests or {}
      requests[#requests + 1] = req.messages
      vim.b[ctx.bufnr].provider_requests = requests
      ctx.emit({ type = 'text_delta', text = 'notebook reviewed' })
      return { stop_reason = 'end_turn', content = { { type = 'text', text = 'notebook reviewed' } } }
    end]] }, { scope = ctx.bufnr })
  end)
  after_each(function()
    for _, b in ipairs(notebooks) do vim.api.nvim_buf_delete(b, { force = true }) end
    vim.api.nvim_buf_delete(ctx.bufnr, { force = true })
    vim.fn.stdpath = stdpath
    vim.fn.delete(tmp, 'rf')
  end)

  it('sends each saved change once in the first provider request', function()
    local a, b = notebook('first'), notebook('second')
    local read, removed = notebook('read'), notebook('removed')
    local scope = registry.active_scope()
    local final = vim.list_extend({ 'human edit', '%%[straps:user]%%', '' }, vim.api.nvim_buf_get_lines(a, 0, -1, false))
    save(a, { 'intermediate revision' })
    save(b, { 'second notebook edit' })
    save(read, { 'already read edit' })
    save(removed, { 'unsubscribed edit' })
    save(a, final)
    check(tool('read', { file = vim.api.nvim_buf_get_name(read) }):find('1\talready read edit', 1, true) ~= nil)
    tool('unsubscribe', { name = 'removed' })
    drain()
    check(#requests() == 1)
    local parts = {}
    for _, m in ipairs(requests()[1]) do
      if m.role == 'user' then
        for _, p in ipairs(type(m.content) == 'table' and m.content or { { text = m.content } }) do
          if p.text then parts[#parts + 1] = p.text end
        end
      end
    end
    local sent = table.concat(parts, '\n')
    check(once(sent, vim.api.nvim_buf_get_name(a)))
    check(once(sent, '+human edit\n+%%[straps:user]%%\n+\n'))
    local _, endings = sent:gsub('%(end of diff%)', '')
    check(endings == 2)
    check(once(sent, vim.api.nvim_buf_get_name(b)))
    check(once(sent, '+second notebook edit'))
    check(once(sent, '+intermediate revision'))
    check(sent:find('already read edit', 1, true) == nil)
    check(sent:find('unsubscribed edit', 1, true) == nil)
    check(not loop.running(ctx.bufnr) and text(ctx.bufnr):find('notebook reviewed', 1, true) ~= nil)
    check(registry.active_scope() == scope)
    check(registry.call('fn.capability', 'org_read', { file = vim.api.nvim_buf_get_name(a) }) == 'read')
    check(registry.call('fn.capability', 'org_edit', { file = vim.api.nvim_buf_get_name(a) }) == 'edit')
    local before = text(ctx.bufnr)
    tool('edit', { file = vim.api.nvim_buf_get_name(a), old_string = 'human edit', new_string = 'agent edit' })
    tool('patch', { file = vim.api.nvim_buf_get_name(a), hunks = { { start_line = 1, end_line = 1, new_text = 'patched', expected_old_text = 'agent edit' } } })
    drain()
    check(vim.fn.readfile(vim.api.nvim_buf_get_name(a))[1] == 'patched')
    check(vim.b[a].straps_last_writer.session == ctx.bufnr)
    check(text(ctx.bufnr) == before and #requests() == 1)
  end)

  it('preserves an unsent draft and displays the save without sending it', function()
    local b = notebook('draft')
    save(b, { 'draft case edit' })
    local draft = 'unfinished human prompt'
    if state.open_draft then
      state.open_draft(ctx.bufnr)
      vim.api.nvim_buf_set_lines(ctx.bufnr, -2, -1, false, { draft })
    else
      state.seed_user(ctx.bufnr, draft)
    end
    drain()
    check(#requests() == 0)
    check(once(text(ctx.bufnr), '+draft case edit'))
    check(once(text(ctx.bufnr), draft))
    local remaining = state.draft_text and state.draft_text(ctx.bufnr) or state.last_user_text(ctx.bufnr)
    check(remaining == draft)
  end)

  it('displays a save without waking a stopped session', function()
    local b = notebook('stop')
    save(b, { 'stopped case edit' })
    if loop.user_stop then loop.user_stop(ctx.bufnr) else vim.b[ctx.bufnr].straps_run_reason = 'cancelled' end
    drain()
    check(#requests() == 0)
    check(once(text(ctx.bufnr), '+stopped case edit'))
    check(vim.b[ctx.bufnr].straps_watch_paused == true or vim.b[ctx.bufnr].straps_run_reason == 'cancelled')
  end)

  it('GoalCheck gates the tool and observes a real command with compatible Straps', function()
    local ok, pipeline = pcall(require, 'straps.pipeline')
    local buf = notebook('goal')
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '#+TITLE: Test', '* Scope and exclusions', '* Requirements',
      '- R1: Report exit', '* Checks', '- R1: Compare status', '* Evidence references' })
    local args = { bufnr = buf, id = 'R1', command = "exec sh -c 'printf observed; printf diagnostic >&2; exit 7'" }
    if os.getenv('COLLAB_REQUIRE_OBSERVE') == '1' then check(ok and type(pipeline.observe_command) == 'function') end
    if not ok or not pipeline.observe_command then
      local ran, err = pcall(tool, 'goal_check', args)
      check(not ran and tostring(err):find('update Straps', 1, true) ~= nil)
      return
    end
    local allowed, reason = registry.gate_tool('collab_goal_check', args, ctx, { confirm = function() return false, 'denied' end })
    check(allowed == false and reason == 'user denied: denied')
    ctx.await = function(start)
      local done, result = false, nil
      start(function(value) result, done = value, true end)
      vim.wait(10000, function() return done end, 5)
      return result
    end
    registry.define({ name = 'hook.confirm', kind = 'hook', source = [[return function(name, input)
      return name == 'bash' and input.command == "exec sh -c 'printf observed; printf diagnostic >&2; exit 7'"
    end]] }, { scope = ctx.bufnr })
    local previous = registry.set_active_scope(ctx.bufnr)
    local ran, json = pcall(tool, 'goal_check', args)
    registry.set_active_scope(previous)
    if not ran then error(json) end
    local packet = vim.json.decode(json)
    check(packet.revision == vim.json.decode(tool('goal_review', args)).revision)
    check(packet.observation.exit == 7 and packet.observation.stdout == 'observed')
    check(packet.observation.stderr == 'diagnostic' and packet.observation.command == args.command)
  end)
end)
