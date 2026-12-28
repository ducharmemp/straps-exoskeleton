local count = 0
local function check(value, message)
  count = count + 1
  if tonumber(os.getenv('COLLAB_CF')) == count then value = not value end
  assert.is_true(value, message or ('rename assertion ' .. count))
end

local notebooks = dofile('tests/notebooks.lua')
local migrating = notebooks.is_ready and vim.uv.fs_stat(notebooks.straps .. '/lua/straps/migrations.lua')
if not migrating then
  describe('renamed tools', function() pending('set STRAPS_ROOT, with straps.migrations, and STRAPS_ORG_ROOT') end)
  return
end
notebooks.load()

local uv = vim.uv
local scratch = uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ':h'))
local folder = scratch .. '/sessions'
vim.fn.mkdir(folder, 'p')
local folders = { XDG_CONFIG_HOME = 'config', XDG_DATA_HOME = 'data', XDG_STATE_HOME = 'state', XDG_CACHE_HOME = 'cache' }
folders.XDG_RUNTIME_DIR = 'run'
for name, part in pairs(folders) do
  vim.env[name] = scratch .. '/' .. part
  vim.fn.mkdir(scratch .. '/' .. part, 'p', 448)
end
assert(vim.startswith(vim.fn.stdpath('config'), scratch), 'the tests must not read the real config folder')
local data = vim.fn.stdpath('data')
assert(vim.startswith(data, scratch), 'the tests must not touch the real data folder')
assert(vim.startswith(vim.fn.stdpath('run'), scratch), 'the tests must not ask other Neovims')
require('straps').setup({ render = false, session_dir = folder })
local renamed, collab = require('straps_collab.renamed'), require('straps_collab.collab')
require('straps_collab').register()
local migrations, registry = require('straps.migrations'), require('straps.registry')

local root = vim.fs.normalize(data .. '/straps/collab')
local old_texts = require('straps_collab.old_prompts')
local new_text = vim.trim(require('straps-org.notebook_prompt').text()) .. '\n\n' .. vim.trim(collab.goal_prompt())

local function has(text, part) return text:find(part, 1, true) ~= nil end

local function transcript(system, calls)
  local lines = { '%%[straps:system]%%', 'You are Cinch.', '' }
  vim.list_extend(lines, vim.split(system, '\n'))
  vim.list_extend(lines, { '', '%%[straps:user]%%', 'Go on.', '' })
  for i, call in ipairs(calls or {}) do
    vim.list_extend(lines, { '%%[straps:assistant]%%', 'I call it.', '',
      ('%%%%[straps:tool_use]%%%% {"id":"call_%d","name":"%s"}'):format(i, call[1]), call[2], '',
      ('%%%%[straps:tool_result]%%%% {"id":"call_%d","is_error":false}'):format(i), 'call collab_read {bufnr = 7} for full content.', '' })
  end
  vim.list_extend(lines, { '%%[straps:user]%%', 'next' })
  return table.concat(lines, '\n') .. '\n'
end

local function calls_of(text)
  local out = {}
  for name, body in text:gmatch('%%%%%[straps:tool_use%]%%%% {[^\n]-"name":"([%w_]+)"[^\n]*}\n(.-)\n\n?%%%%%[straps:tool_result') do
    out[#out + 1] = { name, vim.trim(body) }
  end
  return out
end

local function rewritten(text)
  local new, why = migrations.rewrite(text)
  assert(new, why)
  check(migrations.rewrite(new) == new, 'a second rewrite changes the text again')
  return new
end

describe('renamed tools', function()
  teardown(function() print('COLLAB_ASSERTIONS=' .. count) end)

  it('registers one step', function()
    check(vim.deep_equal(migrations.status().steps, { 'straps-exoskeleton/notebooks-to-org-1' }))
  end)

  local other = root .. '/below'
  local converted = {
    { 'open', '{"name":"plan"}', '{"name":"plan"}' },
    { 'open', { name = 'plan', dir = other }, { name = 'plan', dir = other } },
    { 'start', '{}', '{}' },
    { 'start', '{"name":"My plan"}', '{"name":"My plan"}' },
    { 'list', '{}', '{}' },
    { 'read', { name = 'plan' }, { file = root .. '/plan.org' } },
    { 'read', { name = 'My plan.ORG' }, { file = root .. '/My-plan.org' } },
    { 'read', { name = 'plan', dir = other }, { file = other .. '/plan.org' } },
    { 'read', { name = 'plan', dir = root .. '/' }, { file = root .. '/plan.org' } },
    { 'edit', { name = 'plan', old_string = 'a', new_string = 'b', replace_all = true },
      { file = root .. '/plan.org', old_string = 'a', new_string = 'b', replace_all = true } },
    { 'edit', { name = 'plan', old_string = 'a' }, { file = root .. '/plan.org', old_string = 'a', new_string = '' } },
    { 'patch', { name = 'plan', hunks = { { start_line = 1, end_line = 1, new_text = 'x', expected_old_text = 'y' } } },
      { file = root .. '/plan.org', hunks = { { start_line = 1, end_line = 1, new_text = 'x', expected_old_text = 'y' } } } },
    { 'patch', { name = 'plan', hunks = { { start_line = 1, end_line = 0, new_text = 'x' } } },
      { file = root .. '/plan.org', hunks = { { start_line = 1, end_line = 0, new_text = 'x' } } } },
  }
  local kept = {
    { 'read', { bufnr = 7 } }, { 'read', { bufnr = 7, name = 'plan' } }, { 'read', '{}' }, { 'read', '' }, { 'read', '{"name":' },
    { 'read', '{"name":null}' }, { 'read', '{"name":"plan","dir":null}' }, { 'read', { name = 4 } }, { 'read', { name = '' } },
    { 'read', { name = '..' } }, { 'read', { name = 'plan', dir = '/elsewhere' } }, { 'read', { name = 'plan', dir = root .. '/../x' } },
    { 'read', { name = 'plan', dir = 'below' } }, { 'read', { name = 'plan', dir = 4 } }, { 'read', { name = 'plan', extra = true } },
    { 'read', { path = root .. '/plan.org' } }, { 'edit', { bufnr = 7, old_string = 'a' } },
    { 'patch', { bufnr = 7, hunks = { { start_line = 1, end_line = 1, new_text = 'x' } } } },
  }
  for _, name in ipairs({ 'subscribe', 'unsubscribe' }) do
    for _, each in ipairs({
      { { name = 'plan' }, { name = 'plan' } },
      { { name = 'plan', dir = other }, { name = 'plan', dir = other } },
      { { name = 'plan', path = '/elsewhere/x.org' }, { name = 'plan' } },
      { { path = root .. '/plan.org' }, { name = 'plan' } },
      { { path = other .. '/plan.org' }, { name = 'plan', dir = other } },
    }) do converted[#converted + 1] = { name, each[1], each[2] } end
    for _, each in ipairs({ { bufnr = 7 }, { bufnr = 7, path = root .. '/plan.org' }, { path = root .. '/My notes.org' }, { path = root .. '/plan.org.org' }, { path = root .. '/plan.ORG' },
      { path = root .. '/plan' }, { path = '/elsewhere/plan.org' }, { path = 'plan.org' }, { path = 4 }, { name = 'plan', dir = '/elsewhere' },
      { name = 'plan', extra = 1 } }) do kept[#kept + 1] = { name, each } end
  end

  local linked = {
    { 'read', { name = 'plan', dir = root .. '/link' } }, { 'edit', { name = 'plan', dir = root .. '/link', old_string = 'a' } },
    { 'patch', { name = 'plan', dir = root .. '/link/deep', hunks = {} } }, { 'read', { name = 'linked' } },
    { 'read', { name = 'x', dir = root .. '/plain' } }, { 'subscribe', { path = root .. '/link/plan.org' } },
    { 'unsubscribe', { path = root .. '/linked.org' } }, { 'subscribe', { name = 'linked', path = root .. '/plan.org' } }, { 'subscribe', { name = 'plan', dir = root .. '/link' } },
  }

  local function json(value) return type(value) == 'string' and value or vim.json.encode(value) end

  it('converts each call whose meaning is known', function()
    for _, case in ipairs(converted) do
      local call = calls_of(rewritten(transcript('Text.', { { 'collab_' .. case[1], json(case[2]) } })))[1]
      check(call[1] == 'org_' .. case[1], json(case[2]))
      check(vim.deep_equal(vim.json.decode(call[2]), vim.json.decode(json(case[3]))), json(case[2]) .. ' became ' .. call[2])
    end
  end)

  it('keeps the input of each call without an equivalent byte for byte', function()
    vim.fn.mkdir(root .. '/below', 'p', 448)
    local cwd = vim.fn.getcwd()
    finally(function() vim.cmd.cd(cwd) end)
    vim.cmd.cd(root)
    for _, case in ipairs(kept) do
      local call = calls_of(rewritten(transcript('Text.', { { 'collab_' .. case[1], json(case[2]) } })))[1]
      check(call[1] == 'org_' .. case[1] and call[2] == json(case[2]), json(case[2]) .. ' became ' .. call[2])
    end
  end)

  it('keeps the input of a call into a linked folder or file, which the old tools refused', function()
    vim.fn.mkdir(scratch .. '/target', 'p')
    vim.fn.mkdir(root, 'p', 448)
    vim.fn.writefile({ '* Target' }, scratch .. '/target/plan.org')
    vim.fn.writefile({ 'text' }, root .. '/plain')
    assert(uv.fs_symlink(scratch .. '/target', root .. '/link') and uv.fs_symlink(scratch .. '/target/plan.org', root .. '/linked.org'))
    finally(function() for _, name in ipairs({ 'link', 'linked.org', 'plain' }) do uv.fs_unlink(root .. '/' .. name) end end)
    for _, case in ipairs(linked) do
      local call = calls_of(rewritten(transcript('Text.', { { 'collab_' .. case[1], json(case[2]) } })))[1]
      check(call[1] == 'org_' .. case[1] and call[2] == json(case[2]), json(case[2]) .. ' became ' .. call[2])
    end
  end)

  it('never names a notebook of another folder when straps-org uses one', function()
    local place, share = require('straps-org.config').options().notebooks, require('straps-org.share')
    local usual = place.path
    finally(function()
      place.path = usual
      uv.fs_unlink(root .. '/plan.org')
    end)
    place.path = scratch .. '/moved'
    vim.fn.mkdir(place.path, 'p', 448)
    vim.fn.mkdir(root, 'p', 448)
    for _, file in ipairs({ place.path .. '/plan.org', root .. '/plan.org', place.path .. '/moved.org' }) do vim.fn.writefile({ '* Notebook' }, file) end
    for _, case in ipairs({
      { 'open', { name = 'plan' }, { name = 'plan', dir = root } }, { 'start', { name = 'plan' }, { name = 'plan' } },
      { 'subscribe', { name = 'plan' }, { name = 'plan', dir = root } }, { 'unsubscribe', { name = 'plan', dir = other }, { name = 'plan', dir = other } },
      { 'open', { name = 'moved' }, { name = 'moved' } }, { 'subscribe', { name = 'moved' }, { name = 'moved' } },
      { 'open', { name = 'missing' }, { name = 'missing', dir = root } },
      { 'subscribe', { path = root .. '/plan.org' }, { path = root .. '/plan.org' } }, { 'read', { name = 'plan' }, { file = root .. '/plan.org' } },
    }) do
      local call = calls_of(rewritten(transcript('Text.', { { 'collab_' .. case[1], json(case[2]) } })))[1]
      local input = vim.json.decode(call[2])
      check(call[1] == 'org_' .. case[1] and vim.deep_equal(input, case[3]), json(case[2]) .. ' became ' .. call[2])
      if input.dir and input.dir == root then check(not pcall(share.notebook_path, input, 'test')) end
    end
  end)

  it('sees no move when the data folder is reached through a link', function()
    local place, stdpath = require('straps-org.config').options().notebooks, vim.fn.stdpath
    local usual, link = place.path, scratch .. '/data-link'
    vim.fn.mkdir(root, 'p', 448)
    assert(uv.fs_symlink(vim.fn.stdpath('data'), link))
    finally(function()
      place.path, vim.fn.stdpath = usual, stdpath
      uv.fs_unlink(link)
    end)
    vim.fn.stdpath = function(kind) return kind == 'data' and link or stdpath(kind) end
    local through = link .. '/straps/collab'
    for _, folder in ipairs({ through, root }) do
      place.path = folder
      for _, case in ipairs({ { 'subscribe', { path = through .. '/plan.org' } }, { 'subscribe', { name = 'plan' } }, { 'open', { name = 'plan' } } }) do
        local call = calls_of(rewritten(transcript('Text.', { { 'collab_' .. case[1], json(case[2]) } })))[1]
        check(vim.deep_equal(vim.json.decode(call[2]), { name = 'plan' }), json(case[2]) .. ' became ' .. call[2])
      end
      for _, case in ipairs({
        { { path = root .. '/plan.org' }, { name = 'plan' } }, { { path = root .. '/below/plan.org' }, { name = 'plan', dir = through .. '/below' } },
        { { path = root .. 'x/plan.org' }, { path = root .. 'x/plan.org' } },
      }) do
        local call = calls_of(rewritten(transcript('Text.', { { 'collab_subscribe', json(case[1]) } })))[1]
        check(vim.deep_equal(vim.json.decode(call[2]), case[2]), json(case[1]) .. ' became ' .. call[2])
      end
    end
  end)

  it('leaves goal calls, results and the text of the user', function()
    local text = transcript('Text.', { { 'collab_goal_status', '{"bufnr":7}' }, { 'collab_list', '{}' } })
    local new = rewritten(text)
    check(vim.deep_equal(calls_of(new)[1], { 'collab_goal_status', '{"bufnr":7}' }))
    local _, results = new:gsub('call collab_read {bufnr = 7} for full content%.', '')
    check(results == 2)
    check(has(new, '- `collab_list` is now `org_list`.') and not has(new, 'collab_goal_status` is now'))
  end)

  it('replaces each known text of the old section, before and after project instructions', function()
    check(#old_texts == 14)
    check(vim.fn.sha256(table.concat(old_texts, '\n')) == 'a7952dbacf54a6b2ed660d93093b7a65800091d569d38e214e3612eac7a4524d')
    local project = '# Project instructions\nUse tabs.\n\nSee the README.'
    for _, old in ipairs(old_texts) do
      old = vim.trim(old)
      for _, system in ipairs({ '%s\n\n' .. project, project .. '\n\n%s', '%s' }) do
        local new = rewritten(transcript((system:gsub('%%s', function() return old end))))
        check(has(new, (system:gsub('%%s', function() return new_text end))))
        check(not has(new, old))
      end
    end
  end)

  it('keeps a section that somebody edited, and a session without one', function()
    local edited = vim.trim(old_texts[1]):gsub('Both the human', 'Both the person')
    check(has(rewritten(transcript(edited)), edited))
    local plain = transcript('Text.', { { 'collab_goal_review', '{"name":"goal","id":"R1"}' } })
    check(rewritten(plain) == plain)
  end)

  local function read(path)
    local file = assert(io.open(path, 'rb'))
    local text = file:read('*a')
    file:close()
    return text
  end

  local function pass()
    local uis = vim.api.nvim_list_uis
    vim.api.nvim_list_uis = function() return { {} } end
    migrations.run()
    local done = vim.wait(9000, function() return not migrations.running() end, 5)
    vim.api.nvim_list_uis = uis
    assert(done, 'the pass did not end')
  end

  it('rewrites saved files, continues one with its new calls, and puts the others back', function()
    local texts = {}
    vim.fn.mkdir(root .. '/below', 'p', 448)
    vim.fn.writefile({ '* Plan', 'text' }, root .. '/plan.org')
    vim.fn.writefile({ '* Deep' }, root .. '/below/plan.org')
    vim.fn.writefile({ '* Another file' }, scratch .. '/plan.org')
    vim.cmd('cd ' .. scratch)
    local all = {}
    for _, case in ipairs(converted) do all[#all + 1] = { 'collab_' .. case[1], json(case[2]) } end
    for _, case in ipairs(kept) do all[#all + 1] = { 'collab_' .. case[1], json(case[2]) } end
    texts['all.straps'] = transcript(vim.trim(old_texts[1]), all)
    texts['short.straps'] = transcript(vim.trim(old_texts[14]), { { 'collab_read', '{"name":"plan"}' },
      { 'collab_edit', '{"name":"plan","old_string":"text","new_string":"new"}' }, { 'collab_read', json({ name = 'plan', dir = other }) } })
    for name, text in pairs(texts) do
      vim.fn.writefile(vim.split(text, '\n'), folder .. '/' .. name, 'b')
      local time = os.time() - 3 * 24 * 60 * 60
      assert(uv.fs_utime(folder .. '/' .. name, time, time))
    end
    pass()
    local first = {}
    for name, text in pairs(texts) do
      first[name] = read(folder .. '/' .. name)
      check(first[name] == migrations.rewrite(text) and first[name] ~= text)
      check(not first[name]:find('"name":"collab_[^g]'))
    end
    pass()
    for name, text in pairs(first) do check(read(folder .. '/' .. name) == text) end

    local session = require('straps.state').open_session_file(folder .. '/short.straps')
    check(vim.b[session].straps_session == true)
    registry.ensure_scope(session)
    registry.define({ name = 'hook.confirm', kind = 'hook', source = 'return function() return true end' }, { scope = session })
    _G.sent = {}
    registry.define({ name = 'fn.provider', kind = 'fn', source = [[return function(request)
      table.insert(_G.sent, vim.deepcopy({ system = request.system, messages = request.messages }))
      if #_G.sent > 1 then return { stop_reason = 'end_turn', content = { { type = 'text', text = 'finished' } } } end
      local content = {}
      for _, message in ipairs(request.messages) do
        for _, part in ipairs(message.role == 'assistant' and type(message.content) == 'table' and message.content or {}) do
          if part.type == 'tool_use' then content[#content + 1] = { type = 'tool_use', id = 'again_' .. #content, name = part.name, input = part.input } end
        end
      end
      return { stop_reason = 'tool_use', content = content }
    end]] }, { scope = session })
    require('straps.loop').start(session)
    check(vim.wait(9000, function() return #_G.sent == 2 and not require('straps.loop').running(session) end, 5))
    local system = type(_G.sent[1].system) == 'table' and vim.inspect(_G.sent[1].system) or _G.sent[1].system
    check(has(system, '# Goals in notebooks') and not has(system, 'collab_read to'))
    local results = {}
    for _, part in ipairs(_G.sent[2].messages[#_G.sent[2].messages].content) do
      if part.type == 'tool_result' then results[#results + 1] = part end
    end
    check(#results == 3)
    local function shown(part) return type(part.content) == 'table' and part.content[1].text or part.content end
    for _, part in ipairs(results) do check(not part.is_error, shown(part)) end
    check(has(shown(results[1]), '* Plan') and has(shown(results[3]), '* Deep'))
    check(table.concat(vim.fn.readfile(root .. '/plan.org'), '\n') == '* Plan\nnew')
    check(vim.fn.readfile(scratch .. '/plan.org')[1] == '* Another file')
    vim.api.nvim_buf_delete(session, { force = true })

    local sets = migrations.backups()
    check(#sets >= 1)
    local ok, restored = pcall(migrations.restore, sets[#sets].name, { [folder .. '/all.straps'] = true })
    check(ok and restored == 1, tostring(restored))
    check(read(folder .. '/all.straps') == texts['all.straps'])
    pass()
    check(read(folder .. '/all.straps') == texts['all.straps'])
  end)
end)
