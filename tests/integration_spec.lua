local core = os.getenv('STRAPS_ROOT') or os.getenv('STRAPS_TEST_RTP')
if not core or core == '' then
  describe('straps integration', function()
    pending('requires STRAPS_ROOT (or legacy STRAPS_TEST_RTP) pointing to a straps checkout')
  end)
  return
end

vim.opt.rtp:prepend(core)
package.path = core .. '/lua/?.lua;' .. core .. '/lua/?/init.lua;' .. package.path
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
  vim.schedule(function() vim.schedule(function() done = true end) end)
  assert(vim.wait(1000, function() return done end))
end
local function text(buf) return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n') end

describe('actual straps registry and notification integration', function()
  local state, loop = require('straps.state'), require('straps.loop')
  local tmp, stdpath, ctx, notebooks
  local function tool(name, args) return registry.call('tool.collab_' .. name, args, ctx) end
  local function notebook(name)
    local buf = tonumber(tool('start', { name = name }):match('bufnr: (%d+)'))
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
    ctx = { bufnr = state.new_session() }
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

  it('sends the surviving saved diffs once in the first provider request', function()
    local a, b = notebook('first'), notebook('second')
    local read, removed = notebook('read'), notebook('removed')
    local scope = registry.active_scope()
    local final = vim.list_extend({ 'human edit', '%%[straps:user]%%', '' }, vim.api.nvim_buf_get_lines(a, 0, -1, false))
    save(a, { 'intermediate revision' })
    save(b, { 'second notebook edit' })
    save(read, { 'already read edit' })
    save(removed, { 'unsubscribed edit' })
    save(a, final)
    check(tool('read', { bufnr = read }):find('     1\talready read edit', 1, true) ~= nil)
    tool('unsubscribe', { bufnr = removed })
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
    check(once(sent, 'collaboration saved: ' .. vim.api.nvim_buf_get_name(a)))
    check(once(sent, '+human edit\n+%%[straps:user]%%\n+\n'))
    local _, endings = sent:gsub('%(end of diff%)', '')
    check(endings == 2)
    check(once(sent, 'collaboration saved: ' .. vim.api.nvim_buf_get_name(b)))
    check(once(sent, '+second notebook edit'))
    check(sent:find('intermediate revision', 1, true) == nil)
    check(sent:find('already read edit', 1, true) == nil)
    check(sent:find('unsubscribed edit', 1, true) == nil)
    check(not loop.running(ctx.bufnr) and text(ctx.bufnr):find('notebook reviewed', 1, true) ~= nil)
    check(registry.active_scope() == scope)
    check(registry.call('fn.capability', 'collab_read', { bufnr = a }) == 'read')
    check(registry.call('fn.capability', 'collab_edit', { bufnr = a }) == 'edit')
    local before = text(ctx.bufnr)
    tool('edit', { bufnr = a, old_string = 'human edit', new_string = 'agent edit' })
    tool('patch', { bufnr = a, hunks = { { start_line = 1, end_line = 1, new_text = 'patched', expected_old_text = 'agent edit' } } })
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
end)
