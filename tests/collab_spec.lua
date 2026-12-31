local count = 0
local function check(value, message)
  count = count + 1
  if tonumber(os.getenv('COLLAB_CF')) == count then value = not value end
  assert.is_true(value, message or ('assertion ' .. count))
end

local notebooks = dofile('tests/notebooks.lua')
if not notebooks.is_ready then
  describe('collaboration behavior', function() pending('set STRAPS_ROOT and STRAPS_ORG_ROOT') end)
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
notebooks.load()
require('straps').setup({ render = false })
require('straps_collab').register()

local reg, share = require('straps.registry'), require('straps-org.share')
local sessions = require('straps-org.sessions')
local collab = require('straps_collab.collab')

local function drain()
  local done = false
  vim.defer_fn(function() done = true end, 20)
  assert(vim.wait(1000, function() return done end))
end

local tmp, initial_buffers, original_notify, errors, levels, original_ui, notices
local original_steering, original_pipeline, original_send, original_start
local function target() return { bufnr = require('straps.state').new_session() } end
local function call(name, input, ctx) return reg.call('tool.collab_' .. name, input or {}, ctx) end
local function opened(name, ctx)
  local result = ctx and share.start({ name = name }, ctx.bufnr) or share.open({ name = name })
  return result.path, result.bufnr
end
local function save(buf)
  vim.api.nvim_buf_call(buf, function() vim.cmd('silent write') end)
end
local function fails(fn, text)
  local ok, err = pcall(fn)
  check(not ok and (not text or tostring(err):find(text, 1, true) ~= nil))
end
local function notified(text)
  check(errors[#errors] ~= nil and errors[#errors]:find(text, 1, true) ~= nil)
end

before_each(function()
  tmp = vim.fn.tempname()
  vim.fn.mkdir(tmp, 'p')
  notebooks.use_folder(tmp .. '/straps/collab')
  original_notify = vim.notify
  errors, levels, notices = {}, {}, {}
  vim.notify = function(text, level) errors[#errors + 1] = text; levels[#errors] = level end
  original_ui = package.loaded['straps.ui']
  original_steering, original_pipeline = package.loaded['straps.steering'], package.loaded['straps.pipeline']
  package.loaded['straps.steering'] = { goal_ready = function() return true end, start_goal = function() return true end }
  package.loaded['straps.pipeline'] = { strict_observation = true }
  original_send, original_start = sessions.notify, collab.start
  sessions.notify = function(session, text)
    notices[#notices + 1] = { target = session, text = text }
    return 'append'
  end
  initial_buffers = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do initial_buffers[b] = true end
end)

after_each(function()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if not initial_buffers[b] then pcall(vim.api.nvim_buf_delete, b, { force = true }) end
  end
  drain()
  sessions.notify, collab.start = original_send, original_start
  vim.notify = original_notify
  package.loaded['straps.ui'] = original_ui
  package.loaded['straps.steering'], package.loaded['straps.pipeline'] = original_steering, original_pipeline
  vim.fn.delete(tmp, 'rf')
end)

describe('collaboration behavior', function()
  it('registers executable entries without replacing custom definitions', function()
    local entry = reg.get('tool.collab_goal_status')
    require('straps_collab').register()
    check(reg.get('tool.collab_goal_status').identity == entry.identity)
    local goals, shared = reg.call('fn.system_prompt_layer.collab'), reg.call('fn.system_prompt_layer.org_notebooks')
    check(vim.startswith(goals, '# Goals in notebooks\n') and shared:find('call ask_user with those options', 1, true) ~= nil)
    check((goals .. shared):gsub('collab_goal_', ''):find('collab_', 1, true) == nil)
    check(reg.get('tool.org_start') ~= nil and reg.get('tool.collab_start') == nil and reg.get('hook.collab_on_write') == nil)
    check(sessions.guard_ready())
  end)

  it('registers command with explicit context, opens a split, rejects other buffers', function()
    dofile('plugin/straps_collab.lua')
    vim.cmd('StrapsCollab refuse')
    notified('straps_collab: run this command from a straps session buffer')
    check(levels[#errors] == vim.log.levels.ERROR)
    check(vim.uv.fs_stat(tmp .. '/straps/collab') == nil)
    local ctx = target()
    vim.api.nvim_set_current_buf(ctx.bufnr)
    local win = vim.api.nvim_get_current_win()
    local wins = #vim.api.nvim_list_wins()
    vim.cmd('StrapsCollab command')
    local notebook = vim.api.nvim_get_current_buf()
    check(#vim.api.nvim_list_wins() == wins + 1)
    check(vim.fn.winlayout()[1] == 'row')
    check(vim.api.nvim_win_get_buf(win) == ctx.bufnr)
    check(vim.deep_equal(share.subscribers(vim.api.nvim_buf_get_name(notebook)), { ctx.bufnr }))
    vim.cmd('close')
  end)

  local function specification()
    return { '#+TITLE: Goal', '* Scope and exclusions', 'Scope', '* Requirements', '- R1: A', '- R2: A',
      '* Checks', '- R1: B', '- R2: B', '* Tasks', 'TODO', '* Evidence references' }
  end

  describe('GoalCheck', function()
    local core, pipeline, ctx, buf, args, calls, output
    before_each(function()
      core, pipeline = package.loaded.straps, package.loaded['straps.pipeline']
      package.loaded.straps = { config = { max_tool_result_bytes = 1024 } }
      ctx, calls, output = target(), 0, '✓\n"quoted"'
      local _, b = opened('check', ctx)
      buf = b
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, specification())
      args = { bufnr = buf, id = 'R1', command = 'exit 7', timeout_ms = 3000 }
      package.loaded['straps.pipeline'] = { observe_command = function(input, session)
        calls = calls + 1
        return { command = input.command, exit = 7, stdout = output, stderr = tostring(session == ctx and input.timeout_ms) }
      end }
    end)
    after_each(function()
      package.loaded.straps, package.loaded['straps.pipeline'] = core, pipeline
    end)
    local function run() return call('goal_check', args, ctx) end

    it('binds command output to the current review', function()
      local spec = reg.get('tool.collab_goal_check')
      check(spec.capability == 'exec')
      check(vim.deep_equal(spec.input_schema.required, { 'id', 'command' }))
      check(reg.get('tool.collab_goal_review').input_schema.properties.command == nil)
      local packet = vim.json.decode(run())
      check(calls == 1 and packet.revision == vim.json.decode(call('goal_review', args, ctx)).revision)
      check(packet.observation.id == 'O1' and packet.observation.command == args.command)
      check(packet.observation.exit == 7 and packet.observation.stderr == '3000')
      check(packet.observation.stdout == output and packet.verdict == nil)
      check(vim.bo[buf].modified and #notices == 0)
    end)

    it('requires a valid target and a compatible runner', function()
      args.id = 'R9'
      fails(run, 'unknown')
      check(calls == 0)
      package.loaded['straps.pipeline'] = {}
      fails(run, 'update Straps')
    end)

    it('rejects changed requirements and propagates permission refusals', function()
      local runner = package.loaded['straps.pipeline']
      runner.observe_command = function() error('denied') end
      fails(run, 'denied')
      runner.observe_command = function()
        vim.api.nvim_buf_set_lines(buf, 4, 5, false, { '- R1: changed' })
        return {}
      end
      fails(run, 'specification changed')
    end)

    it('rejects invalid text and packets over the encoded byte limit', function()
      output = '\255'
      fails(run, 'UTF-8')
      output = string.rep('"', 520)
      fails(run, 'max_tool_result_bytes')
      output = ''
      local revision = vim.json.decode(call('goal_review', args, ctx)).revision
      vim.api.nvim_buf_set_lines(buf, -1, -1, false, { '- R1@' .. revision .. ': ' .. string.rep('a', 1024) })
      fails(run, 'max_tool_result_bytes')
    end)
  end)
  it('GoalReview selects matching references for one live requirement without consuming notices', function()
    local ctx = target()
    local path, buf = opened('review', ctx)
    local lines = specification()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    save(buf)
    lines[5], lines[6] = '- R1: edited', '- R2: unrelated'
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    local status = call('goal_status', { bufnr = buf }, ctx)
    local first, second = status:match('R1@(%x+)'), status:match('R2@(%x+)')
    vim.api.nvim_buf_set_lines(buf, -1, -1, false, {
      '- R1@' .. first .. ': run "A"', '- R1@' .. second .. ': obsolete', '- R1: notes',
      '- R2@' .. second .. ': unrelated', '- R1@' .. first .. ': run B', '- R1: more notes',
    })
    local json = call('goal_review', { name = 'review', id = 'R1' }, ctx)
    local result = vim.json.decode(json)
    check(result.id == 'R1' and result.revision == first)
    check(result.title == 'Goal' and result.scope == 'Scope\n')
    check(result.requirement == 'edited' and result.check == 'B')
    check(result.stale == 1 and result.unstamped == 2)
    check(#result.evidence == 2)
    check(result.evidence[1].line == 13 and result.evidence[1].text == 'run "A"')
    check(result.evidence[2].line == 17 and result.evidence[2].text == 'run B')
    check(not json:find('unrelated') and not json:find('obsolete') and not json:find('notes'))
    check(vim.bo[buf].modified and vim.fn.readfile(path)[5] == '- R1: A')
    drain()
    check(#notices == 1 and notices[1].text:find('+- R1: A', 1, true) ~= nil)
  end)

  it('GoalReview returns an empty array and rejects invalid targets and ambiguous specifications', function()
    local _, buf = opened('review')
    local lines = specification()
    lines[6] = '- R2: '
    local function review(id) return call('goal_review', { bufnr = buf, id = id }) end
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    local result = vim.json.decode(review('R1'))
    check(vim.islist(result.evidence) and #result.evidence == 0)
    check(result.stale == 0 and result.unstamped == 0)
    fails(function() review('R2') end, 'incomplete requirement or check')
    fails(function() review('R3') end, 'unknown ID')
    fails(function() review('R01') end, 'expected an ID')
    fails(function() review(nil) end, 'expected an ID')
    fails(function() call('goal_review', { path = 'review.org', id = 'R1' }) end, 'pass bufnr or name')
    vim.api.nvim_buf_set_lines(buf, 5, 6, false, { '- R1: duplicate' })
    fails(function() review('R1') end, 'duplicate requirement')
    vim.api.nvim_buf_set_lines(buf, 5, 6, false, { ' continuation' })
    fails(function() review('R1') end, 'malformed requirement')
    local tool = reg.get('tool.collab_goal_review')
    check(tool.capability == 'read' and tool.input_schema.properties.path == nil)
    check(tool.input_schema.required[1] == 'id' and tool.input_schema.properties.id.type == 'string')
    check(reg.get('tool.collab_goal_status').input_schema.properties.id == nil)
  end)
  it('GoalStatus distinguishes no scope lines from one blank line', function()
    local status = require('straps_collab.goal').status
    local lines = specification()
    lines[3] = ''
    lines[13] = '- R1@' .. status(lines):match('R1@(%x+)') .. ': run'
    table.remove(lines, 3)
    check(status(lines):find('stale: run', 1, true) ~= nil)
  end)
  it('GoalStatus compares each reference and isolates specification changes', function()
    local status = require('straps_collab.goal').status
    local lines = specification()
    local initial = status(lines)
    local first, second = initial:match('R1@(%x+)'), initial:match('R2@(%x+)')
    check(first == vim.fn.sha256('2:R14:Goal6:Scope\n1:A1:B'))
    check(second ~= nil and second ~= first)
    check(initial:find('R1: missing evidence', 1, true) ~= nil)
    lines[13] = '- R1@' .. first .. ': run 1'
    lines[14] = '- R1@' .. second .. ': run 2'
    lines[15] = '- R1: notes'
    lines[16] = '- R2@' .. second .. ': run 3'
    lines[11] = 'DONE'
    local result = status(lines)
    check(result:find('R1 line 13: matching: run 1', 1, true) ~= nil)
    check(result:find('R1 line 14: stale: run 2', 1, true) ~= nil)
    check(result:find('R1 line 15: unstamped: notes', 1, true) ~= nil)
    for _, i in ipairs({ 5, 8, 1, 3 }) do
      local changed = vim.deepcopy(lines)
      changed[i] = changed[i] .. ' changed'
      local report = status(changed)
      check(report:find('R1 line 13: stale', 1, true) ~= nil)
      check(report:find('R2 line 16: ' .. (i < 4 and 'stale' or 'matching'), 1, true) ~= nil)
    end
  end)

  it('GoalStatus rejects ambiguous rows and identifies missing definitions', function()
    local status = require('straps_collab.goal').status
    local lines = specification()
    lines[13] = '- R1@' .. status(lines):match('R1@(%x+)') .. ': run'
    for _, extra in ipairs({ '  continuation', '- R1@abc: bad', '- R1: ', '* Checks' }) do
      lines[14] = extra
      check(status(lines):find('unassessed: run', 1, true) ~= nil)
    end
    lines[14] = nil
    lines[6] = '- R1: duplicate'
    check(status(lines):find('duplicate requirement', 1, true) ~= nil)
    lines[6], lines[9] = '- R2: ', '- R2: '
    lines[14] = '- R3: orphan ref'
    table.insert(lines, 9, '- R4: orphan check')
    local result = status(lines)
    check(result:find('R2: incomplete requirement', 1, true) ~= nil)
    check(result:find('R2: incomplete check', 1, true) ~= nil)
    check(result:find('R2@', 1, true) == nil)
    check(result:find('orphan: orphan ref', 1, true) ~= nil)
    check(result:find('R4: orphan check', 1, true) ~= nil)
  end)

  it('GoalStatus preserves pending notices, filetype and unsaved edits', function()
    dofile('plugin/straps_collab.lua')
    local ctx = target()
    local path, buf = opened('spec', ctx)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, specification())
    save(buf)
    vim.bo[buf].filetype = 'text'
    vim.api.nvim_buf_set_lines(buf, 4, 5, false, { '- R1: edited' })
    local result = call('goal_status', { name = 'spec' }, ctx)
    check(result:match('R1@(%x+)') == vim.fn.sha256('2:R14:Goal6:Scope\n6:edited1:B'))
    check(vim.bo[buf].filetype == 'text' and vim.bo[buf].modified)
    check(vim.fn.readfile(path)[5] == '- R1: A')
    vim.api.nvim_buf_call(buf, function() vim.cmd('StrapsGoalStatus') end)
    notified(result)
    drain()
    check(#notices == 1 and notices[1].text:find('+- R1: A', 1, true) ~= nil)
    check(reg.get('tool.collab_goal_status').capability == 'read')
    check(reg.get('tool.collab_goal_status').input_schema.properties.path == nil)
  end)

  it('GoalStatus reads saved specifications without loading buffers and refuses other files', function()
    local root = tmp .. '/straps/collab'
    vim.fn.mkdir(root, 'p')
    local path = root .. '/saved.org'
    local lines = specification()
    lines[13] = '- R1@' .. vim.fn.sha256('2:R14:Goal6:Scope\n1:A1:B') .. ': saved'
    vim.fn.writefile(lines, path)
    check(call('goal_status', { name = 'saved' }, target()):find('matching: saved', 1, true) ~= nil)
    check(vim.fn.bufnr(path) == -1)
    local link = root .. '/link.org'
    local buf = vim.fn.bufadd(link)
    vim.uv.fs_symlink(path, link)
    fails(function() call('goal_status', { bufnr = buf }) end, 'regular file')
    check(not vim.api.nvim_buf_is_loaded(buf))
    vim.fn.writefile(lines, root .. '/other.txt')
    fails(function() call('goal_status', { bufnr = vim.fn.bufadd(root .. '/other.txt') }) end, '.org notebook')
    fails(function() call('goal_status', { path = path }) end, 'pass bufnr or name')
  end)
  it('creates a subscribed StrapsGoal specification without treating the outcome as a path', function()
    dofile('plugin/straps_collab.lua')
    local ctx, plugin = target(), require('straps_collab')
    local options = plugin.assessment_options
    finally(function() plugin.assessment_options = options end)
    plugin.assessment_options = function() return { provider = 'openai', model = 'reviewer' } end
    vim.api.nvim_set_current_buf(ctx.bufnr)
    vim.cmd('StrapsGoal Keep a/b intact')
    local path = tmp .. '/straps/collab/goal-keep-a-b-intact.org'
    local lines = vim.fn.readfile(path)
    check(lines[1] == '#+TITLE: Keep a/b intact')
    check(table.concat(lines, '\n'):find('* Requirements\n- R1: \n\n* Checks\n- R1: ', 1, true) ~= nil)
    drain()
    check(#notices == 0)
    vim.api.nvim_buf_set_lines(0, -1, -1, false, { 'R1 evidence' })
    vim.cmd('silent write')
    drain()
    check(#notices == 1 and notices[1].target == ctx.bufnr and notices[1].text:find('+R1 evidence', 1, true) ~= nil)
    vim.cmd('close')
    local function check_name(outcome, expected)
      vim.cmd('StrapsGoal ' .. outcome)
      check(vim.fn.expand('%:t') == expected)
      vim.cmd('close')
    end
    check_name('Keep a/b intact', 'goal-keep-a-b-intact-1.org')
    check_name('...Another   outcome 2!', 'goal-another-outcome-2.org')
    check_name(string.rep('a', 80), 'goal-' .. string.rep('a', 72) .. '.org')
    check_name('?!', 'goal.org')
    check(reg.call('fn.system_prompt_layer.collab'):find('link its check and evidence by ID', 1, true) ~= nil)
  end)

  it('rejects missing and multiline StrapsGoal outcomes before creating files', function()
    dofile('plugin/straps_collab.lua')
    local ctx = target()
    vim.api.nvim_set_current_buf(ctx.bufnr)
    vim.cmd('StrapsGoal')
    notified('straps_collab: provide a nonempty one-line outcome')
    local ok, err = pcall(require('straps_collab.collab').start, { name = 'goal', outcome = 'a\nb' }, ctx)
    check(not ok and tostring(err):find('nonempty one-line outcome', 1, true) ~= nil)
    check(vim.uv.fs_stat(tmp .. '/straps/collab') == nil)
  end)

  it('writes the trimmed outcome as the title of a new goal', function()
    local result = collab.start({ name = 'spaced', outcome = '  Ship the label  ' }, target())
    check(vim.fn.readfile(result.path)[1] == '#+TITLE: Ship the label')
  end)

  it('trims an outcome and refuses text that a confirmation prompt would not show', function()
    check(collab.outcome('  Ship the label\t') == 'Ship the label')
    check(collab.outcome(' ' .. string.rep('a', 512) .. ' ') == string.rep('a', 512))
    check(collab.outcome('R\195\169sum\195\169 \230\151\165\230\156\172 e\204\129') == 'R\195\169sum\195\169 \230\151\165\230\156\172 e\204\129')
    for _, case in ipairs({
      { 7, 'provide a nonempty one-line outcome' }, { ' \t', 'provide a nonempty one-line outcome' },
      { 'a\n', 'provide a nonempty one-line outcome' }, { 'a\rb', 'provide a nonempty one-line outcome' },
      { 'a\255b', 'the outcome must be valid UTF-8' }, { 'a\237\160\128b', 'the outcome must be valid UTF-8' }, { string.rep('a', 513), 'the outcome exceeds 512 bytes' },
      { 'a\tb', 'a control or invisible character' }, { 'a\194\133b', 'a control or invisible character' },
      { 'a\226\129\166b', 'a control or invisible character' }, { 'a\226\128\139b', 'a control or invisible character' },
      { 'a\239\187\191b', 'a control or invisible character' },
      { 'a\194\160b', 'a control or invisible character' }, { 'a\194\173b', 'a control or invisible character' },
      { 'a\205\143b', 'a control or invisible character' }, { 'a\216\156b', 'a control or invisible character' },
      { 'a\225\133\159b', 'a control or invisible character' }, { 'a\225\158\180b', 'a control or invisible character' },
      { 'a\225\160\139b', 'a control or invisible character' }, { 'a\226\128\128b', 'a control or invisible character' },
      { 'a\226\128\175b', 'a control or invisible character' }, { 'a\226\129\159b', 'a control or invisible character' },
      { 'a\226\160\128b', 'a control or invisible character' }, { 'a\227\128\128b', 'a control or invisible character' },
      { 'a\227\133\164b', 'a control or invisible character' }, { 'a\239\184\143b', 'a control or invisible character' },
      { 'a\239\190\160b', 'a control or invisible character' }, { 'a\239\191\176b', 'a control or invisible character' },
      { 'a\240\157\133\179b', 'a control or invisible character' }, { 'a\243\160\129\129b', 'a control or invisible character' },
      { 'a\225\133\160b', 'a control or invisible character' }, { 'a\225\158\181b', 'a control or invisible character' },
      { 'a\225\160\143b', 'a control or invisible character' }, { 'a\226\128\143b', 'a control or invisible character' },
      { 'a\226\129\175b', 'a control or invisible character' }, { 'a\239\184\128b', 'a control or invisible character' },
      { 'a\239\191\187b', 'a control or invisible character' }, { 'a\240\157\133\186b', 'a control or invisible character' },
      { 'a\243\160\128\128b', 'a control or invisible character' }, { 'a\243\160\191\191b', 'a control or invisible character' },
    }) do
      local ok, err = pcall(collab.outcome, case[1])
      check(not ok and err == 'straps_collab: ' .. (vim.startswith(case[2], 'a control') and 'the outcome contains ' or '') .. case[2])
    end
    local ok, err = pcall(collab.outcome, string.rep('a', 600) .. '\255')
    check(not ok and err == 'straps_collab: the outcome must be valid UTF-8')
  end)

  it('reports the first header problem that prevents attaching a goal review', function()
    local header, project = require('straps_collab.goal').header, vim.uv.fs_realpath(tmp)
    local title, root, problem = header({ '#+TITLE: Ship the label ', '#+PROJECT: ' .. project, '* Context' })
    check(title == 'Ship the label' and root == project and problem == nil)
    for _, case in ipairs({
      { 'duplicate_title', { '#+TITLE: One', '#+TITLE: Two', '#+PROJECT: ' .. project, '#+PROJECT: ' .. project },
        'the notebook has more than one #+TITLE: line' },
      { 'duplicate_project', { '#+TITLE: One', '#+PROJECT: ' .. project, '#+PROJECT: ' .. project .. '/missing' },
        'the notebook has more than one #+PROJECT: line' },
      { 'project_directory', { '#+PROJECT: ' .. project .. '/missing' }, '#+PROJECT: must hold a canonical absolute project directory' },
      { 'project_directory', { '#+TITLE: One', '#+PROJECT: ' .. project .. '/' }, '#+PROJECT: must hold a canonical absolute project directory' },
      { 'title', { '#+TITLE:  ' }, 'the notebook needs a nonblank #+TITLE: line, with TITLE in upper case' },
      { 'title', { '#+title: One', '#+PROJECT: ' .. project }, 'the notebook needs a nonblank #+TITLE: line, with TITLE in upper case' },
      { 'project', { '#+TITLE: One', '#+project: ' .. project }, 'the notebook needs a #+PROJECT: line, with PROJECT in upper case' },
    }) do
      local _, _, found = header(case[2])
      check(found ~= nil and found.key == case[1] and found.message == case[3])
    end
  end)
  describe('StrapsCollabOpen', function()
    local function notebook(name, lines)
      local result = share.open({ name = name })
      if lines then
        vim.api.nvim_buf_set_lines(result.bufnr, 0, -1, false, lines)
        vim.api.nvim_buf_call(result.bufnr, function() vim.cmd('silent noautocmd write') end)
      end
      return result.path, result.bufnr
    end
    local function unload(buf) vim.api.nvim_buf_delete(buf, { force = true }) end
    local function in_session()
      local ctx = target()
      vim.api.nvim_set_current_buf(ctx.bufnr)
      return ctx, vim.api.nvim_get_current_win()
    end
    local function watch(buf, ctx) return vim.list_contains(share.subscribers(vim.api.nvim_buf_get_name(buf)), ctx.bufnr) end
    local function stub_picker(choose)
      local seen = {}
      package.loaded['straps.ui'] = { pick = function(items, opts, cb)
        seen.items, seen.opts = items, opts
        seen.calls = (seen.calls or 0) + 1
        cb(choose and choose(items) or nil)
      end }
      return seen
    end

    before_each(function()
      dofile('plugin/straps_collab.lua')
    end)

    it('validates context and name when resuming directly', function()
      fails(function() collab.resume({ name = 'x' }, { bufnr = 0 }) end, 'session context')
      fails(function() collab.resume({}, target()) end, 'name is required')
    end)

    it('refuses outside a session buffer without subscribing', function()
      local _, buf = notebook('outside')
      local ctx = target()
      vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(false, true))
      vim.cmd('StrapsCollabOpen outside')
      notified('straps_collab: run this command from a straps session buffer')
      check(not watch(buf, ctx) and #share.subscribers(vim.api.nvim_buf_get_name(buf)) == 0)
    end)

    it('reports command errors without a source location or a repeated prefix', function()
      vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(false, true))
      vim.cmd('StrapsGoalStatus')
      check(errors[#errors] == 'straps_collab: buffer ' .. vim.api.nvim_get_current_buf() .. ' is not a collaboration notebook')
      check(levels[#errors] == vim.log.levels.ERROR)
      collab.report('straps_collab: first line\ninit.lua:7: detail')
      check(errors[#errors] == 'straps_collab: first line\ninit.lua:7: detail')
      collab.report('BufReadPost Autocommands: /p/user.lua:3: boom')
      check(errors[#errors] == 'straps_collab: BufReadPost Autocommands: /p/user.lua:3: boom')
      collab.report('/p/user.lua:3: attempt to index a nil value')
      check(errors[#errors] == 'straps_collab: /p/user.lua:3: attempt to index a nil value')
    end)

    it('describes every command with the plugin prefix', function()
      local commands = vim.api.nvim_get_commands({})
      for _, name in ipairs({ 'StrapsCollab', 'StrapsCollabOpen', 'StrapsGoal', 'StrapsGoalAttach', 'StrapsGoalStatus' }) do
        check(vim.startswith(commands[name].desc or commands[name].definition, 'straps_collab: '))
      end
    end)

    it('reports a missing notebook without creating the root', function()
      in_session()
      vim.cmd('StrapsCollabOpen missing')
      notified('straps_collab: no notebook')
      check(levels[#errors] == vim.log.levels.ERROR)
      check(vim.uv.fs_stat(tmp .. '/straps/collab') == nil)
      check(reg.active_scope() == nil)
    end)

    it('runs resume in the session scope and restores the prior scope', function()
      notebook('scoped')
      local ctx = in_session()
      local resume, during = collab.resume, nil
      collab.resume = function(...) during = reg.active_scope(); return resume(...) end
      local other = target().bufnr
      local before = reg.set_active_scope(other)
      vim.cmd('StrapsCollabOpen scoped')
      collab.resume = resume
      check(during == ctx.bufnr)
      check(reg.set_active_scope(before) == other)
      vim.cmd('close')
    end)

    it('reopens an unloaded notebook, subscribes the session and opens a split', function()
      local path, buf = notebook('existing', { '#+TITLE: existing', 'kept line' })
      unload(buf)
      local ctx, win = in_session()
      local wins = #vim.api.nvim_list_wins()
      vim.cmd('StrapsCollabOpen existing')
      local nb = vim.api.nvim_get_current_buf()
      check(vim.fs.normalize(vim.api.nvim_buf_get_name(nb)) == path)
      check(vim.api.nvim_buf_get_lines(nb, 0, -1, false)[2] == 'kept line')
      check(vim.bo[nb].filetype == 'org')
      check(watch(nb, ctx))
      check(vim.uv.fs_stat(tmp .. '/straps/collab/existing-1.org') == nil)
      check(#vim.api.nvim_list_wins() == wins + 1)
      check(vim.fn.winlayout()[1] == 'row')
      check(vim.api.nvim_win_get_buf(win) == ctx.bufnr)
      local result = collab.resume({ name = 'existing' }, ctx)
      check(result.path == path and result.bufnr == nb and result.created == false)
      vim.cmd('close')
    end)

    it('reuses the subscription and the notebook window on a second resume', function()
      notebook('again')
      local ctx, win = in_session()
      vim.cmd('StrapsCollabOpen again')
      local nb_win = vim.api.nvim_get_current_win()
      local nb = vim.api.nvim_get_current_buf()
      local wins = #vim.api.nvim_list_wins()
      vim.api.nvim_set_current_win(win)
      vim.cmd('StrapsCollabOpen again')
      check(#share.subscribers(vim.api.nvim_buf_get_name(nb)) == 1)
      check(#vim.api.nvim_list_wins() == wins)
      check(vim.api.nvim_get_current_win() == nb_win)
      vim.api.nvim_buf_set_lines(nb, -1, -1, false, { 'seen by reopening' })
      vim.api.nvim_buf_call(nb, function() vim.cmd('silent noautocmd write') end)
      vim.api.nvim_set_current_win(win)
      vim.cmd('StrapsCollabOpen again')
      vim.api.nvim_buf_set_lines(nb, -1, -1, false, { 'after reopening' })
      save(nb)
      drain()
      local text = notices[#notices] and notices[#notices].text or ''
      check(text:find('+after reopening', 1, true) ~= nil)
      check(text:find('+seen by reopening', 1, true) == nil)
      vim.cmd('close')
    end)

    it('splits in the current tab when only another tab shows the notebook', function()
      local _, buf = notebook('tabbed')
      local ctx = in_session()
      local home = vim.api.nvim_get_current_tabpage()
      vim.cmd('tabnew')
      local other = vim.api.nvim_get_current_tabpage()
      finally(function()
        if vim.api.nvim_tabpage_is_valid(other) then
          vim.cmd('tabclose ' .. vim.api.nvim_tabpage_get_number(other))
        end
      end)
      vim.api.nvim_win_set_buf(0, buf)
      vim.api.nvim_set_current_tabpage(home)
      local wins = #vim.api.nvim_tabpage_list_wins(home)
      vim.cmd('StrapsCollabOpen tabbed')
      check(vim.api.nvim_get_current_tabpage() == home)
      check(#vim.api.nvim_tabpage_list_wins(home) == wins + 1)
      check(watch(buf, ctx))
      vim.cmd('close')
    end)

    it('keeps unsaved edits and reports them with the next save, because the session has not seen them', function()
      local _, buf = notebook('unsaved', { 'saved' })
      vim.api.nvim_buf_set_lines(buf, -1, -1, false, { 'unsaved line' })
      local ctx = in_session()
      vim.cmd('StrapsCollabOpen unsaved')
      check(vim.api.nvim_buf_get_lines(buf, 0, -1, false)[2] == 'unsaved line')
      vim.api.nvim_buf_set_lines(buf, -1, -1, false, { 'after resume' })
      save(buf)
      drain()
      check(#notices == 1 and notices[1].target == ctx.bufnr)
      local text = notices[1] and notices[1].text or ''
      check(text:find('+after resume', 1, true) ~= nil)
      check(text:find('+unsaved line', 1, true) ~= nil)
      vim.cmd('close')
    end)

    it('refuses a loaded notebook whose file is gone', function()
      local path = notebook('deleted')
      vim.uv.fs_unlink(path)
      in_session()
      vim.cmd('StrapsCollabOpen deleted')
      notified('no file on disk')
    end)

    it('matches loaded buffers by exact name', function()
      vim.fn.mkdir(tmp .. '/straps/collab', 'p')
      vim.fn.bufload(vim.fn.bufadd(tmp .. '/straps/collab/x.org.bak'))
      in_session()
      vim.cmd('StrapsCollabOpen x')
      notified('no notebook')
    end)

    it('completes resumable notebook names by prefix without creating the root', function()
      check(#collab.complete('') == 0)
      check(vim.uv.fs_stat(tmp .. '/straps/collab') == nil)
      local dir = tmp .. '/straps/collab'
      vim.fn.mkdir(dir, 'p')
      for _, name in ipairs({ 'alpha.org', 'alps.org', 'beta.org', 'a b.org', '..org' }) do vim.fn.writefile({}, dir .. '/' .. name) end
      check(vim.deep_equal(collab.complete('al'), { 'alpha', 'alps' }))
      check(vim.deep_equal(collab.complete(''), { 'alpha', 'alps', 'beta' }))
      check(vim.deep_equal(vim.fn.getcompletion('StrapsCollabOpen al', 'cmdline'), { 'alpha', 'alps' }))
    end)

    it('lists notebooks newest first with titles, dates and subscribers', function()
      local old = notebook('old', { '#+title: Older notes' })
      local new = notebook('new', { 'no title here' })
      vim.uv.fs_utime(old, 1000, 1000)
      vim.uv.fs_utime(new, 2000000000, 2000000000)
      local ctx = target()
      assert(share.subscribe(ctx.bufnr, old))
      local items = collab.notebooks()
      check(#items == 2 and items[1].name == 'new' and items[2].name == 'old')
      check(items[2].title == 'Older notes' and items[1].title == '')
      local label = collab.label(items[2])
      check(label:find('Older notes', 1, true) ~= nil)
      check(label:find(os.date('%Y-%m-%d', 1000), 1, true) ~= nil)
      check(label:find('sessions: ' .. ctx.bufnr, 1, true) ~= nil)
      check(collab.label(items[1]):find('sessions', 1, true) == nil)
      check(collab.label({ name = 'same', title = 'same', mtime = 0, sessions = {} }):find('same  ·  same', 1, true) == nil)
    end)

    it('opens the picked notebook for the session captured before the picker', function()
      local _, buf = notebook('picked')
      local ctx, win = in_session()
      vim.cmd('split')
      local elsewhere = vim.api.nvim_get_current_win()
      vim.api.nvim_win_set_buf(elsewhere, vim.api.nvim_create_buf(false, true))
      vim.api.nvim_set_current_win(win)
      local seen = stub_picker(function(items)
        vim.api.nvim_set_current_win(elsewhere)
        return items[1]
      end)
      local wins = #vim.api.nvim_list_wins()
      vim.cmd('StrapsCollabOpen')
      drain()
      check(seen.calls == 1 and seen.opts.format_item == collab.label)
      check(watch(buf, ctx))
      check(vim.api.nvim_get_current_buf() == buf)
      check(#vim.api.nvim_list_wins() == wins + 1)
      check(vim.api.nvim_win_get_buf(win) == ctx.bufnr)
      check(vim.fn.win_screenpos(vim.api.nvim_get_current_win())[1] == vim.fn.win_screenpos(win)[1])
      vim.cmd('close')
      vim.api.nvim_win_close(elsewhere, true)
    end)

    it('does nothing when the picker is cancelled', function()
      local _, buf = notebook('cancelled')
      in_session()
      local seen = stub_picker(nil)
      local wins = #vim.api.nvim_list_wins()
      vim.v.errmsg = ''
      vim.cmd('StrapsCollabOpen')
      drain()
      check(seen.calls == 1)
      check(#errors == 0 and vim.v.errmsg == '')
      check(#share.subscribers(vim.api.nvim_buf_get_name(buf)) == 0)
      check(#vim.api.nvim_list_wins() == wins)
    end)

    for _, case in ipairs({ { 'a missing', false }, { 'an unaddressable-only', true } }) do
      it('reports ' .. case[1] .. ' collaboration directory without opening the picker', function()
        if case[2] then
          vim.fn.mkdir(tmp .. '/straps/collab', 'p')
          vim.fn.writefile({}, tmp .. '/straps/collab/a b.org')
        end
        in_session()
        local seen = stub_picker(nil)
        vim.cmd('StrapsCollabOpen')
        check(seen.calls == nil)
        check(errors[#errors] and errors[#errors]:find('no notebooks', 1, true) ~= nil)
      end)
    end

    it('reports a picked notebook that disappeared before the choice', function()
      local path, buf = notebook('vanished')
      unload(buf)
      in_session()
      stub_picker(function(items)
        vim.uv.fs_unlink(path)
        return items[1]
      end)
      vim.cmd('StrapsCollabOpen')
      drain()
      check(errors[#errors] and errors[#errors]:find('no notebook', 1, true) ~= nil)
      check(#share.subscribers(path) == 0)
    end)

    describe('StrapsGoalAttach', function()
      local plugin, confirm = require('straps_collab'), vim.fn.confirm
      local options = plugin.assessment_options
      local launches, questions, project
      before_each(function()
        launches, questions, project = {}, 0, vim.uv.fs_realpath(tmp)
        plugin.assessment_options = function() return { provider = 'openai', model = 'reviewer' } end
        vim.fn.confirm = function() questions = questions + 1; return 2 end
        package.loaded['straps.steering'].start_goal = function(...) launches[#launches + 1] = { ... }; return true end
      end)
      after_each(function() plugin.assessment_options, vim.fn.confirm = options, confirm end)
      local function goal(name) return notebook(name, { '#+TITLE: Picked goal', '#+PROJECT: ' .. project }) end

      it('attaches the picked notebook for the session captured before the picker', function()
        local _, buf = goal('picked')
        local ctx, win = in_session()
        vim.cmd('split')
        local elsewhere = vim.api.nvim_get_current_win()
        vim.api.nvim_win_set_buf(elsewhere, vim.api.nvim_create_buf(false, true))
        vim.api.nvim_set_current_win(win)
        local seen = stub_picker(function(items)
          vim.api.nvim_set_current_win(elsewhere)
          return items[1]
        end)
        vim.cmd('StrapsGoalAttach')
        drain()
        check(seen.calls == 1 and seen.opts.prompt == 'straps: attach goal review to notebook' and seen.opts.format_item == collab.label)
        check(questions == 1 and #launches == 1 and launches[1][1] == ctx.bufnr and launches[1][2]:find('Picked goal', 1, true) ~= nil)
        check(watch(buf, ctx) and #errors == 0)
        vim.cmd('close')
        vim.api.nvim_win_close(elsewhere, true)
      end)

      it('reports a session buffer wiped before the choice arrives', function()
        local _, buf = goal('orphan')
        local ctx = in_session()
        stub_picker(function(items)
          vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(false, true))
          vim.api.nvim_buf_delete(ctx.bufnr, { force = true })
          return items[1]
        end)
        vim.cmd('StrapsGoalAttach')
        drain()
        check(errors[#errors] and errors[#errors]:find('is gone', 1, true) ~= nil)
        check(questions == 0 and #launches == 0 and #share.subscribers(vim.api.nvim_buf_get_name(buf)) == 0)
      end)

      it('checks readiness again after the pick', function()
        local _, buf = goal('late')
        local ctx = in_session()
        stub_picker(function(items)
          package.loaded['straps.steering'].goal_ready = function() return nil, 'session busy' end
          return items[1]
        end)
        vim.cmd('StrapsGoalAttach')
        drain()
        check(errors[#errors] == 'straps_collab: session busy')
        check(questions == 0 and #launches == 0 and not watch(buf, ctx))
      end)

      it('checks readiness before it shows the picker', function()
        goal('early')
        in_session()
        package.loaded['straps.steering'].goal_ready = function() return nil, 'session busy' end
        local seen = stub_picker(function(items) return items[1] end)
        vim.cmd('StrapsGoalAttach')
        drain()
        check(seen.calls == nil and errors[#errors] == 'straps_collab: session busy' and questions == 0)
      end)

      it('does nothing when the picker is cancelled', function()
        local _, buf = goal('cancelled')
        in_session()
        local seen = stub_picker(nil)
        vim.cmd('StrapsGoalAttach')
        drain()
        check(seen.calls == 1 and #errors == 0 and questions == 0 and #launches == 0)
        check(#share.subscribers(vim.api.nvim_buf_get_name(buf)) == 0)
      end)

      it('reports an empty notebook folder without opening the picker', function()
        in_session()
        local seen = stub_picker(nil)
        vim.cmd('StrapsGoalAttach')
        check(seen.calls == nil and errors[#errors] and errors[#errors]:find('no notebooks in ', 1, true) ~= nil)
      end)
    end)

    it('reports a session buffer wiped before the choice arrives', function()
      local _, buf = notebook('orphan')
      local ctx = in_session()
      stub_picker(function(items)
        vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(false, true))
        vim.api.nvim_buf_delete(ctx.bufnr, { force = true })
        return items[1]
      end)
      vim.cmd('StrapsCollabOpen')
      drain()
      check(errors[#errors] and errors[#errors]:find('is gone', 1, true) ~= nil)
      check(#share.subscribers(vim.api.nvim_buf_get_name(buf)) == 0)
    end)
  end)

  describe('plugin contract', function()
    it('setup forwards to register and returns the module', function()
      local plugin = require('straps_collab')
      check(plugin.setup({}) == plugin)
    end)

    it('guards plugin reloads and describes both commands', function()
      vim.g.loaded_straps_collab = nil
      dofile('plugin/straps_collab.lua')
      local commands = vim.api.nvim_get_commands({})
      for _, command in ipairs({ commands.StrapsCollab, commands.StrapsCollabOpen }) do check((command.desc or command.definition) ~= '') end
      check(vim.g.loaded_straps_collab == true)
      vim.api.nvim_del_user_command('StrapsCollab')
      dofile('plugin/straps_collab.lua')
      check(vim.api.nvim_get_commands({}).StrapsCollab == nil)
      vim.g.loaded_straps_collab = nil
      dofile('plugin/straps_collab.lua')
      check(vim.api.nvim_get_commands({}).StrapsCollab ~= nil)
    end)
  end)
end)

teardown(function() print('COLLAB_ASSERTIONS=' .. count) end)
