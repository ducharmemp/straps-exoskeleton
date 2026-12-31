local notebooks = dofile('tests/notebooks.lua')
local count = 0
local function check(value)
  count = count + 1
  if tonumber(os.getenv('GOAL_CF')) == count then value = not value end
  assert.is_true(value, 'goal assertion ' .. count)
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

local request = '{"status":"request","command":"printf evidence","reason":"Read the report"}'
local function supported()
  local findings = {}
  for _, id in ipairs({ 'outcome', 'R1', 'R2' }) do
    findings[#findings + 1] = { id = id, reason = 'The report matches', observation = 'O1', stream = 'stdout', quote = 'evidence' }
  end
  return { status = 'supported', reason = 'Both checks match', findings = findings }
end

describe('goal completion', function()
  teardown(function() print('GOAL_ASSERTIONS=' .. count) end)
  if not notebooks.is_ready then pending('set STRAPS_ROOT and STRAPS_ORG_ROOT for integration'); return end
  notebooks.load()
  require('straps').setup({ render = false })
  local loaded, pipeline = pcall(require, 'straps.pipeline')
  if not loaded or not pipeline.strict_observation then pending('requires strict command observations'); return end
  local plugin = require('straps_collab').register()
  local lifecycle = require('straps_collab.lifecycle')
  local parse = require('straps_collab.decision').parse
  local reg, steering = require('straps.registry'), require('straps.steering')
  local attention, transport = require('straps.attention'), require('straps.provider_transport')
  local prompt, confirm, call, send = attention.prompt, vim.fn.confirm, reg.call, transport.system
  local system, stdpath, notify = vim.system, vim.fn.stdpath, vim.notify
  local ready, start = steering.goal_ready, steering.start_goal
  local attachable, attach, show = steering.goal_attachable, steering.attach_goal, require('straps-org.share').show
  local can_attach = type(attachable) == 'function' and type(attach) == 'function'
  dofile('plugin/straps_collab.lua')
  reg.define({ name = 'hook.guard.goal_finish_test', kind = 'hook', source = [[return function(op, name)
    if op == 'after' and name == 'collab_goal_finish' and _G.goal_after_finish then return _G.goal_after_finish() end
    if op == 'after' and name == 'read_file' and _G.goal_read_guard then _G.goal_read_guard() end
    if op == 'after' and name == 'bash' and _G.goal_finish_guard then return _G.goal_finish_guard() end
  end]] })

  it('requires one finding per ID and outcome with exact quotes from the cited stream', function()
    local snapshot = { requirements = { { id = 'R1' }, { id = 'R2' } } }
    local observations = { { id = 'O1', stdout = 'evidence', stderr = 'warning' }, { id = 'O2', stdout = 'other' } }
    local answer = supported()
    answer.findings[3].observation, answer.findings[3].quote = 'O2', 'other'
    local raw = vim.json.encode(answer)
    check(parse(raw, snapshot, observations).status == 'supported')
    check(not pcall(parse, raw, snapshot, {}))
    for _, invalid in ipairs({ (raw:gsub('outcome', 'R3')), (raw:gsub('R2', 'R1')), (raw:gsub('R1', 'R3')),
      (raw:gsub('O2', 'O1')), (raw:gsub('O2', 'O3')), (raw:gsub('stdout', 'stderr')), (raw:gsub('evidence', 'evid.nce')),
      (raw:gsub('evidence', ' ')), (raw:gsub('"status"', '"status":"blocked","status"')),
      (request:gsub('printf evidence', ' ')), (request:gsub('printf evidence', 'printf a\\nprintf b')),
      (request:gsub('"command"', '"extra":true,"command"')), (request:gsub('"command"', '"command":"other","command"')) }) do
      check(not pcall(parse, invalid, snapshot, observations))
    end
    table.remove(answer.findings, 1)
    check(not pcall(parse, vim.json.encode(answer), snapshot, observations))
  end)

  describe('review of a live notebook', function()
    local tmp, project, ctx, previous, notebook, review, replies, requests, prompts, gates, starts, denied, approval, during, stale
    local outcome, claim = 'Print the report', 'The worker finished'
    local function current()
      if stale then return false, 'worker changed' end
      return true
    end
    local function run() return review(ctx, claim, current) end
    local function refused()
      local ok, result = pcall(run)
      return not ok or (type(result) == 'table' and result.status == 'blocked')
    end
    local function spec()
      vim.api.nvim_buf_set_lines(notebook, 0, -1, false, { '#+TITLE: ' .. outcome, '#+PROJECT: ' .. project,
        '* Scope and exclusions', 'One report', '* Requirements', '- R1: Print a line', '- R2: Include the label',
        '* Checks', '- R1: Read the output', '- R2: Compare the label', '* Evidence references', '- R1: old reference' })
    end
    local function change()
      vim.api.nvim_buf_set_lines(notebook, 9, 10, false, { '- R2: Compare another label' })
    end
    before_each(function()
      plugin.setup({ assessment = { openai = { model = 'openai-reviewer' }, anthropic = { model = 'anthropic-reviewer' } } })
      tmp = vim.fn.tempname()
      vim.fn.stdpath = function(kind) return kind == 'data' and tmp or stdpath(kind) end
      notebooks.use_folder(tmp .. '/straps/collab')
      ctx = { bufnr = require('straps.state').new_session(), cancelled = function() return false end, on_cancel = function() end }
      vim.b[ctx.bufnr].straps_provider = 'openai'
      reg.ensure_scope(ctx.bufnr)
      previous = reg.set_active_scope(ctx.bufnr)
      ctx.await = function(begin)
        local done, result = false, nil
        begin(function(value) result, done = value, true end)
        vim.wait(10000, function() return done end, 5)
        return result
      end
      notebook = notebooks.start('sample', ctx.bufnr).bufnr
      vim.fn.mkdir(tmp .. '/project')
      project = vim.uv.fs_realpath(tmp .. '/project')
      spec()
      review = lifecycle.new(notebook, outcome, project)
      replies, requests, prompts, gates, starts = { request, vim.json.encode(supported()) }, {}, {}, {}, 0
      denied, approval, during, stale = nil, nil, nil, false
      vim.system = function(...) starts = starts + 1; return system(...) end
      reg.call = function(name, ...)
        if name == 'fn.openai_api_key' then return 'fixture-key', 'env' end
        return call(name, ...)
      end
      _G.goal_finish_confirm = function(name)
        gates[#gates + 1] = name
        return name ~= denied
      end
      reg.define({ name = 'hook.confirm', kind = 'hook', source = 'return function(name) return _G.goal_finish_confirm(name) end' },
        { scope = ctx.bufnr })
      attention.prompt = function(_, _, fn) return fn() end
      vim.fn.confirm = function(message, choices, default)
        prompts[#prompts + 1] = { message = message, choices = choices, default = default }
        if approval then return approval(#prompts) end
        return 2
      end
      transport.system = function(_, opts, exit)
        local body = vim.json.decode(opts.stdin)
        requests[#requests + 1] = body.input[1].content
        if during then during(#requests) end
        local message = { type = 'message', role = 'assistant', status = 'completed',
          content = { { type = 'output_text', text = replies[#requests] or '{}' } } }
        local event = { type = 'response.completed', response = { status = 'completed', output = { message } } }
        opts.stdout(nil, 'data: ' .. vim.json.encode(event) .. '\n\n')
        opts.stderr(nil, '\nSTRAPS_HTTP_STATUS:200\n')
        exit({ code = 0 })
        return { kill = function() end }
      end
    end)
    after_each(function()
      reg.set_active_scope(previous)
      attention.prompt, vim.fn.confirm, reg.call, transport.system = prompt, confirm, call, send
      vim.system, vim.fn.stdpath, vim.notify = system, stdpath, notify
      steering.goal_ready, steering.start_goal = ready, start
      steering.goal_attachable, steering.attach_goal, require('straps-org.share').show = attachable, attach, show
      _G.goal_after_finish = nil
      _G.goal_finish_confirm = nil
      plugin.setup({ goal_continuations = 2 })
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if buf == ctx.bufnr or vim.api.nvim_buf_get_name(buf):sub(1, #tmp + 1) == tmp .. '/' then
          vim.api.nvim_buf_delete(buf, { force = true })
        end
      end
      vim.fn.delete(tmp, 'rf')
    end)

    it('rejects invalid continuation limits', function()
      for _, value in ipairs({ -1, 0.5, '2', false, 2 ^ 54 }) do
        check(not pcall(plugin.setup, { goal_continuations = value }))
      end
    end)
    it('checks readiness before creating a file and starts the goal with its continuation limit', function()
      local launches, notice = {}, ''
      vim.notify = function(text) notice = text end
      steering.goal_ready = function() return nil, 'session busy' end
      steering.start_goal = function(buf, text, callback, limit)
        launches[#launches + 1] = { buf = buf, text = text, review = callback, limit = limit }
        return true
      end
      vim.api.nvim_set_current_buf(ctx.bufnr)
      vim.cmd('StrapsGoal ' .. outcome)
      check(#launches == 0 and notice:find('session busy', 1, true) ~= nil)
      check(vim.fn.filereadable(tmp .. '/straps/collab/goal-print-the-report.org') == 0)
      steering.goal_ready = function(buf) return buf == ctx.bufnr end
      vim.cmd('StrapsGoal ' .. outcome)
      check(#launches == 1 and launches[1].buf == ctx.bufnr and launches[1].limit == 2)
      check(launches[1].text:find(outcome, 1, true) ~= nil)
      check(launches[1].review(ctx, claim, current).status == 'continue' and #requests == 0)
      plugin.setup({ goal_continuations = 1 })
      vim.api.nvim_set_current_buf(ctx.bufnr)
      vim.cmd('StrapsGoal Another report')
      check(#launches == 2 and launches[2].limit == 1)
    end)
    it('returns an empty specification for correction', function()
      vim.api.nvim_buf_set_lines(notebook, 2, -1, false, {})
      check(run().status == 'continue' and #requests == 0)
    end)
    it('refuses a goal without a reviewer model before creating a notebook or starting a run', function()
      plugin.setup({ assessment = {} })
      local before, started, messages = #vim.api.nvim_list_bufs(), false, {}
      steering.start_goal = function() started = true end
      vim.notify = function(message) messages[#messages + 1] = message end
      vim.api.nvim_set_current_buf(ctx.bufnr)
      vim.cmd('StrapsGoal ' .. outcome)
      check(messages[1] == "straps_collab: set assessment.openai.model to a model ID or 'session'")
      check(not started and #vim.api.nvim_list_bufs() == before)
    end)
    it('continues after reviewer feedback without another submission', function()
      table.insert(replies, 1, '{"status":"continue","reason":"Add a label"}')
      local turns, dispatch = {}, reg.call
      reg.call = function(name, ...)
        if name ~= 'fn.provider' then return dispatch(name, ...) end
        local req, context = ...
        if context.context_prepare then return { model_entry = { input_limit = 200000 }, body = {} } end
        turns[#turns + 1] = vim.deepcopy(req.messages)
        local text = #turns == 1 and claim or 'Added the label'
        return { complete = true, stop_reason = 'end_turn', content = { { type = 'text', text = text } } }
      end
      check(steering.start_goal(ctx.bufnr, outcome, review, 1) == true)
      check(vim.wait(5000, function() return not require('straps.loop').running(ctx.bufnr) end, 5))
      check(#turns == 2)
      check(#turns[2] == #turns[1] + 2)
      local notice = turns[2][#turns[2]].content[1].text
      check(vim.startswith(notice, '[straps] goal review'))
      check(notice:find('Add a label', 1, true) ~= nil)
      check(vim.json.decode(requests[2]).claim == 'Added the label')
      check(vim.b[ctx.bufnr].straps_run_reason == 'ok')
    end)
    it('starts and reviews a real goal run from the command', function()
      local worker, dispatch = 0, reg.call
      reg.call = function(name, ...)
        if name ~= 'fn.provider' then return dispatch(name, ...) end
        local _, context = ...
        if context.context_prepare then return { model_entry = { input_limit = 200000 }, body = {} } end
        worker = worker + 1
        if worker == 2 then
          notebook = vim.fn.bufnr(tmp .. '/straps/collab/goal-print-the-report.org')
          project = vim.uv.fs_realpath(vim.fn.getcwd(-1, -1))
          spec()
        end
        return { complete = true, stop_reason = 'end_turn', content = { { type = 'text', text = claim } } }
      end
      vim.api.nvim_set_current_buf(ctx.bufnr)
      vim.cmd('StrapsGoal ' .. outcome)
      check(vim.wait(5000, function() return not require('straps.loop').running(ctx.bufnr) end, 5))
      check(worker == 2 and #requests == 2 and starts == 1)
      check(vim.b[ctx.bufnr].straps_run_reason == 'ok')
    end)
    for _, edit in ipairs({ 'notebook', 'unloaded notebook', 'disk', 'earlier source' }) do
      it('rejects a change to the ' .. edit .. ' during the final source read', function()
        vim.fn.writefile({ 'label' }, project .. '/label')
        vim.fn.writefile({ 'other' }, project .. '/other')
        vim.api.nvim_buf_set_lines(notebook, -1, -1, false, { '* Sources', '- R1: label', '- R2: other' })
        local path = vim.api.nvim_buf_get_name(notebook)
        if edit == 'unloaded notebook' then
          vim.fn.writefile(vim.api.nvim_buf_get_lines(notebook, 0, -1, false), path)
          vim.api.nvim_buf_delete(notebook, { unload = true, force = true })
        end
        local reads = 0
        _G.goal_after_finish = function()
          _G.goal_read_guard = function()
            reads = reads + 1
            if reads == 2 then
              if edit == 'notebook' then change()
              elseif edit == 'unloaded notebook' then vim.fn.writefile({ '#+TITLE: Replacement' }, path)
              else vim.fn.writefile({ 'later' }, project .. (edit == 'disk' and '/other' or '/label')) end
            end
          end
        end
        local stopped = refused()
        _G.goal_after_finish, _G.goal_read_guard = nil, nil
        check(stopped and reads == 2 and starts == 1 and #requests == 2)
      end)
    end
    for _, restriction in ipairs({ 'grants', 'filter' }) do
      it('checks ' .. restriction .. ' after the last source guard before spawn', function()
        vim.fn.writefile({ 'label' }, project .. '/label')
        vim.api.nvim_buf_set_lines(notebook, -1, -1, false, { '* Sources', '- R2: label' })
        reg.grant(ctx.bufnr, 'cap:exec')
        local original, revoked = reg.try_call, false
        reg.try_call = function(name, ...)
          if name == 'fn.subprocess_acquire' then
            _G.goal_read_guard = function()
              if restriction == 'grants' then reg.clear_grants(ctx.bufnr)
              else vim.b[ctx.bufnr].straps_tool_filter = { 'read_file', 'collab_goal_finish', 'collab_goal_assess', 'collab_goal_check' } end
              revoked = true
            end
          end
          return original(name, ...)
        end
        local stopped = refused()
        reg.try_call, _G.goal_read_guard = original, nil
        check(stopped and revoked and starts == 0 and #requests == 1)
      end)
    end
    it('stops if the session loses its execution grant during command approval', function()
      reg.grant(ctx.bufnr, 'cap:exec')
      approval = function(n) if n == 2 then reg.clear_grants(ctx.bufnr) end; return 2 end
      check(refused() and starts == 0 and #requests == 1)
    end)
    for _, status in ipairs({ 'supported', 'continue' }) do
      it('keeps the goal and its remaining attempts through a context rollover until the review returns ' .. status, function()
        local entry = require('straps.provider').model_entry('openai', 'gpt-5', require('straps').config)
        local context, predecessor = entry.context, vim.api.nvim_buf_get_name(ctx.bufnr)
        local worker, summaries, continued, dispatch = 0, 0, '', reg.call
        entry.context = 2000
        plugin.setup({ goal_continuations = 1 })
        if status == 'continue' then replies = { '{"status":"continue","reason":"Add a label"}' } end
        reg.call = function(name, ...)
          if name ~= 'fn.provider' then return dispatch(name, ...) end
          local req, context = ...
          if context.context_prepare then
            return { provider = 'openai', model = 'gpt-5', model_entry = { input_limit = 2000 },
              body = { history = worker == 1 and summaries == 0 and string.rep('x', 4200) or '' } }
          end
          local text = claim
          if context.context_summary then
            summaries, text = summaries + 1, 'The report still needs a label'
          else
            worker = worker + 1
            if worker == 2 then
              continued = vim.json.encode(req.messages)
              notebook = vim.fn.bufnr(tmp .. '/straps/collab/goal-print-the-report.org')
              project = vim.uv.fs_realpath(vim.fn.getcwd(-1, -1))
              spec()
            end
          end
          return { complete = true, stop_reason = 'end_turn', content = { { type = 'text', text = text } } }
        end
        vim.api.nvim_set_current_buf(ctx.bufnr)
        vim.cmd('StrapsGoal ' .. outcome)
        local finished = vim.wait(5000, function() return not require('straps.loop').running(ctx.bufnr) end, 5)
        entry.context = context
        check(finished)
        check(summaries == 1)
        check(worker == 2)
        check(vim.api.nvim_buf_get_name(ctx.bufnr) ~= predecessor)
        check(continued:find('Work on this outcome: ' .. outcome, 1, true) ~= nil)
        check(continued:find('The report still needs a label', 1, true) ~= nil)
        check(#requests == (status == 'supported' and 2 or 1))
        check(vim.b[ctx.bufnr].straps_run_reason == (status == 'supported' and 'ok' or 'unverified'))
        local tail = table.concat(vim.api.nvim_buf_get_lines(ctx.bufnr, -6, -1, false), '\n')
        check((tail:find('continuation limit reached: Add a label', 1, true) ~= nil) == (status == 'continue'))
      end)
    end
    it('denies a direct finish invocation', function()
      check(not pcall(reg.call, 'tool.collab_goal_finish', { bufnr = notebook, claim = claim }, ctx) and #requests == 0)
    end)
    it('stops before disclosure when a source read is denied', function()
      denied = 'read_file'
      vim.fn.writefile({ 'label' }, project .. '/label')
      vim.api.nvim_buf_set_lines(notebook, -1, -1, false, { '* Sources', '- R2: label' })
      check(refused() and vim.tbl_contains(gates, denied) and #requests == 0 and starts == 0)
    end)
    it('rejects a changed reviewer route before command execution', function()
      during = function() vim.b[ctx.bufnr].straps_provider = 'anthropic' end
      check(refused() and #requests == 1 and starts == 0)
    end)
    it('rejects oversized claims before disclosure', function()
      check(not pcall(review, ctx, string.rep('x', 32769), current) and #prompts == 0 and #requests == 0)
    end)
    it('requires a check for the second requirement before asking the reviewer', function()
      vim.api.nvim_buf_set_lines(notebook, 9, 10, false, {})
      check(run().status == 'continue' and #requests == 0 and starts == 0)
    end)
    it('rejects a different outcome or project before disclosure', function()
      vim.api.nvim_buf_set_lines(notebook, 0, 1, false, { '#+TITLE: Replacement' })
      check(refused() and #requests == 0)
      spec()
      vim.api.nvim_buf_set_lines(notebook, 1, 2, false, { '#+PROJECT: ' .. vim.uv.fs_realpath(tmp) })
      vim.fn.writefile({ 'other project' }, tmp .. '/report')
      vim.api.nvim_buf_set_lines(notebook, -1, -1, false, { '* Sources', '- R1: report' })
      check(refused() and #requests == 0 and starts == 0)
      check(not vim.tbl_contains(gates, 'read_file'))
    end)
    it('asks before each disclosure and shows the command before execution', function()
      local result = run()
      check(result.status == 'supported' and result.reason == 'Both checks match')
      check(#requests == 2 and starts == 1 and #prompts == 3)
      check(prompts[2].default == 1 and prompts[2].choices == '&Cancel\n&Run once')
      check(prompts[2].message:find('printf evidence', 1, true) ~= nil and prompts[2].message:find(project, 1, true) ~= nil)
      check(vim.tbl_contains(gates, 'collab_goal_finish') and vim.tbl_contains(gates, 'collab_goal_check') and vim.tbl_contains(gates, 'bash'))
      check(requests[1]:find(claim, 1, true) ~= nil and requests[1]:find('Compare the label', 1, true) ~= nil)
      check(not requests[1]:find('old reference', 1, true) and #vim.json.decode(requests[1]).observations == 0)
      local observations = vim.json.decode(requests[2]).observations
      check(#observations == 1 and observations[1].id == 'O1' and observations[1].stdout == 'evidence')
    end)
    it('discards command output rewritten by a guard', function()
      local changed = false
      _G.goal_finish_guard = function() changed = true; return 'replacement' end
      local stopped = refused()
      _G.goal_finish_guard = nil
      check(stopped and changed and #requests == 1 and starts == 1)
    end)
    it('accepts a blocker or a request for more work without a command', function()
      replies = { '{"status":"blocked","reason":"Missing tool"}', '{"status":"continue","reason":"Add a label"}' }
      check(run().status == 'blocked')
      check(run().status == 'continue' and starts == 0 and #requests == 2)
    end)
    it('does not reuse observations from an earlier completion claim', function()
      replies[3] = replies[2]
      check(run().status == 'supported')
      check(refused() and #requests == 3 and starts == 1)
    end)
    it('refuses a third command', function()
      replies = { request, (request:gsub('evidence', 'second')), (request:gsub('evidence', 'third')) }
      local ok, err = pcall(run)
      check(not ok and tostring(err):find('goal evidence request limit reached', 1, true) ~= nil)
      check(starts == 2 and #requests == 3 and #prompts == 5)
    end)
    for _, verdict in ipairs({ false, 'replacement' }) do
      it('hides a guarded finish error for ' .. tostring(verdict), function()
        replies = { request, (request:gsub('evidence', 'second')), (request:gsub('evidence', 'third')) }
        _G.goal_after_finish = function() return verdict end
        local ok, err = pcall(run)
        check(not ok and tostring(err):match('goal review withheld or changed$') ~= nil)
      end)
    end
    for _, gate in ipairs({ 'collab_goal_finish', 'collab_goal_check', 'bash' }) do
      it('stops when the user denies ' .. gate, function()
        denied = gate
        check(refused() and vim.tbl_contains(gates, gate) and starts == 0)
        check(#requests == (gate == 'collab_goal_finish' and 0 or 1))
      end)
    end
    for i = 1, 3 do
      it('stops at consent refusal ' .. i, function()
        approval = function(n) return n == i and 1 or 2 end
        check(refused() and #prompts == i and #requests == (i == 1 and 0 or 1) and starts == (i == 3 and 1 or 0))
      end)
      it('checks the second requirement after approval ' .. i, function()
        approval = function(n) if n == i then change() end; return 2 end
        check(refused() and #prompts == i and #requests == (i == 1 and 0 or 1) and starts == (i == 3 and 1 or 0))
      end)
    end
    it('rejects a response after the worker changes', function()
      during = function(n) if n == 2 then stale = true end end
      check(refused() and #requests == 2 and starts == 1)
    end)
    it('rejects a response after a source for the second requirement changes', function()
      vim.fn.writefile({ 'first version' }, project .. '/label')
      vim.api.nvim_buf_set_lines(notebook, -1, -1, false, { '* Sources', '- R2: label' })
      during = function(n) if n == 2 then vim.fn.writefile({ 'next version' }, project .. '/label') end end
      check(refused() and #requests == 2 and starts == 1 and vim.tbl_contains(gates, 'read_file'))
      check(not requests[1]:find('first version', 1, true))
    end)

    describe('goal attachment', function()
      local loop, state, share, collab = require('straps.loop'), require('straps.state'), require('straps-org.share'), require('straps_collab.collab')
      local title = 'Ship the label'
      local root, cwd, notices
      local function path_of(name) return root .. '/' .. name .. '.org' end
      local function specification(directory)
        return { '#+TITLE: ' .. title, '#+PROJECT: ' .. (directory or cwd), '* Scope and exclusions', 'One label', '* Requirements',
          '- R1: Print a line', '- R2: Include the label', '* Checks', '- R1: Read the output', '- R2: Compare the label' }
      end
      local function write(name, lines)
        vim.fn.writefile(lines, path_of(name))
        return path_of(name)
      end
      local function subscribed(path) return vim.list_contains(share.subscribers(path), ctx.bufnr) end
      local function files() return #vim.fn.glob(root .. '/*.org', false, true) end
      local function notice() return notices[#notices] or '' end
      local function command(text)
        vim.api.nvim_set_current_buf(ctx.bufnr)
        vim.cmd(text)
      end
      local function work(reply)
        local turns, dispatch = {}, reg.call
        reg.call = function(name, ...)
          if name ~= 'fn.provider' then return dispatch(name, ...) end
          local req, context = ...
          if context.context_prepare then return { model_entry = { input_limit = 200000 }, body = {} } end
          turns[#turns + 1] = vim.deepcopy(req.messages)
          return reply(#turns, context)
        end
        return turns
      end
      local function finished() return vim.wait(5000, function() return not loop.running(ctx.bufnr) end, 5) end
      local function send()
        state.append_text(ctx.bufnr, 'Start a goal')
        loop.start(ctx.bufnr)
        return finished()
      end
      local function answer(text) return { complete = true, stop_reason = 'end_turn', content = { { type = 'text', text = text } } } end
      local function goal_start(id, outcome)
        return { type = 'tool_use', id = id, name = 'collab_goal_start', input = { outcome = outcome } }
      end
      local function calling(...) return { complete = true, stop_reason = 'tool_use', content = { ... } } end
      local function result_of(turn) return vim.inspect(turn[#turn]) end
      local function direct(outcome, context) return pcall(reg.call, 'tool.collab_goal_start', { outcome = outcome or title }, context or ctx) end
      local function failed(ok, err, text) return not ok and tostring(err):find(text, 1, true) ~= nil end
      local function recording()
        local calls = {}
        steering.goal_attachable = function() return true end
        steering.attach_goal = function(buf, text, callback, limit)
          calls[#calls + 1] = { buf = buf, text = text, review = callback, limit = limit }
          return true
        end
        return calls
      end

      before_each(function()
        root, cwd, notices = tmp .. '/straps/collab', vim.uv.fs_realpath(vim.fn.getcwd(-1, -1)), {}
        vim.notify = function(message) notices[#notices + 1] = message end
      end)

      it('starts a reviewed run for an existing notebook from the command', function()
        local path = write('existing', specification())
        local turns = work(function() return answer(claim) end)
        command('StrapsGoalAttach existing')
        check(finished() and vim.b[ctx.bufnr].straps_run_reason == 'ok')
        check(#turns == 1 and #requests == 2 and starts == 1)
        check(subscribed(path) and #vim.fn.win_findbuf(vim.fn.bufnr(path)) > 0)
        check(prompts[1].default == 1 and prompts[1].choices == '&Cancel\n&Start goal')
        check(prompts[1].message:find('Outcome: ' .. title, 1, true) ~= nil and prompts[1].message:find('Project: ' .. cwd, 1, true) ~= nil)
        check(prompts[1].message:find('\nNotebook: existing', 1, true) ~= nil)
        local first = vim.inspect(turns[1])
        check(first:find('Work on this outcome: ' .. title, 1, true) ~= nil and first:find('Project: ' .. cwd, 1, true) ~= nil)
        check(first:find(('notebook existing (bufnr %d), which already exists'):format(vim.fn.bufnr(path)), 1, true) ~= nil)
      end)

      for _, case in ipairs({
        { 'no project line', function() return { '#+TITLE: ' .. title, '* Context' } end,
          function()
            return 'straps_collab: ' .. path_of('existing') .. ': the notebook needs a #+PROJECT: line, with PROJECT in upper case. Add this line: #+PROJECT: '
              .. cwd
          end },
        { 'a lower-case title key', function() return { '#+title: ' .. title, '#+PROJECT: ' .. cwd } end,
          function() return 'needs a nonblank #+TITLE: line, with TITLE in upper case' end },
        { 'two titles', function() return { '#+TITLE: ' .. title, '#+TITLE: Other', '#+PROJECT: ' .. cwd } end,
          function() return 'more than one #+TITLE: line' end },
        { 'no file', function() end, function() return 'no notebook ' .. path_of('existing') end },
        { 'a title with a direction override', function() return { '#+TITLE: Ship \226\128\174 label', '#+PROJECT: ' .. cwd } end,
          function() return 'the outcome contains a control or invisible character' end },
        { 'a title over 512 bytes', function() return { '#+TITLE: ' .. string.rep('a', 513), '#+PROJECT: ' .. cwd } end,
          function() return 'the outcome exceeds 512 bytes' end },
        { 'a project path that ends in a space', function()
          vim.fn.mkdir(tmp .. '/project ')
          return { '#+TITLE: ' .. title, '#+PROJECT: ' .. vim.uv.fs_realpath(tmp) .. '/project ' }
        end, function() return 'the #+PROJECT: path has a space at an end or a control or invisible character' end },
        { 'a project path with an invisible character', function()
          vim.fn.mkdir(tmp .. '/project\243\160\129\129')
          return { '#+TITLE: ' .. title, '#+PROJECT: ' .. vim.uv.fs_realpath(tmp) .. '/project\243\160\129\129' }
        end, function() return 'the #+PROJECT: path has a space at an end or a control or invisible character' end },
      }) do
        it('refuses to attach a notebook with ' .. case[1], function()
          local launches, lines = 0, case[2]()
          if lines then write('existing', lines) end
          steering.start_goal = function() launches = launches + 1; return true end
          command('StrapsGoalAttach existing')
          check(notice():find(case[3](), 1, true) ~= nil)
          check((notice():find('Add this line', 1, true) ~= nil) == (case[1] == 'no project line'))
          check(launches == 0 and #prompts == 0 and not subscribed(path_of('existing')))
        end)
      end

      it('refuses to attach during a run', function()
        local path = write('existing', specification())
        reg.define({ name = 'tool.goal_wait', kind = 'tool', capability = 'read', input_schema = { type = 'object' },
          source = 'return function(_, ctx) return ctx.await(function(resolve) ctx.on_cancel(resolve) end) end' }, { scope = ctx.bufnr })
        work(function() return calling({ type = 'tool_use', id = 'wait', name = 'goal_wait', input = {} }) end)
        state.append_text(ctx.bufnr, 'Wait')
        loop.start(ctx.bufnr)
        command('StrapsGoalAttach existing')
        check(notice() == 'straps_collab: running' and loop.running(ctx.bufnr) and #prompts == 0 and not subscribed(path))
        loop.stop(ctx.bufnr)
        check(finished())
      end)

      for _, choice in ipairs({ 1, 0 }) do
        it('starts nothing when the attach confirmation returns ' .. choice, function()
          local path, launches = write('existing', specification()), 0
          steering.start_goal = function() launches = launches + 1; return true end
          approval = function() return choice end
          command('StrapsGoalAttach existing')
          check(#prompts == 1 and launches == 0 and #notices == 0)
          check(not subscribed(path) and vim.fn.bufnr(path) == -1)
        end)
      end

      it('attaches a notebook without goal headings and asks for them through the review', function()
        local path, launches = write('existing', { '#+TITLE: ' .. title, '#+PROJECT: ' .. cwd, '* Context' }), {}
        steering.start_goal = function(buf, text, callback, limit)
          launches[#launches + 1] = { buf = buf, text = text, review = callback, limit = limit }
          return true
        end
        command('StrapsGoalAttach existing')
        check(#launches == 1 and launches[1].buf == ctx.bufnr and launches[1].limit == 2 and subscribed(path))
        check(prompts[1].message:find("not Neovim's working directory", 1, true) == nil)
        check(launches[1].text:find('* Scope and exclusions, * Requirements, * Checks', 1, true) ~= nil)
        local verdict = launches[1].review(ctx, claim, current)
        check(verdict.status == 'continue' and verdict.reason == 'missing * Scope and exclusions' and #requests == 0)
      end)

      it('says in the prompt when the project is not the working directory', function()
        write('existing', specification(project))
        approval = function() return 1 end
        command('StrapsGoalAttach existing')
        check(#prompts == 1 and prompts[1].message:find('Project: ' .. project .. '\n', 1, true) ~= nil)
        check(prompts[1].message:find("\nThe project is not Neovim's working directory. Reviewer commands run in the project.", 1, true) ~= nil)
      end)

      it('says so in the prompt when the working directory does not resolve', function()
        local resolve = collab.project
        finally(function() collab.project = resolve end)
        collab.project = function() error('fixture') end
        write('existing', specification())
        approval = function() return 1 end
        command('StrapsGoalAttach existing')
        check(#prompts == 1 and prompts[1].message:find("\nThe project is not Neovim's working directory.", 1, true) ~= nil)
      end)

      it('reports that no review is attached when the run does not start', function()
        local path = write('existing', specification())
        steering.start_goal = function() return nil, 'goal appended but not started: fixture' end
        command('StrapsGoalAttach existing')
        check(notice() == 'straps_collab: goal appended but not started: fixture. No review is attached to existing')
        check(#prompts == 1 and subscribed(path))
      end)

      it('refuses to attach without a reviewer model', function()
        local path = write('existing', specification())
        plugin.setup({ assessment = {} })
        command('StrapsGoalAttach existing')
        check(notice() == "straps_collab: set assessment.openai.model to a model ID or 'session'")
        check(#prompts == 0 and not subscribed(path))
      end)

      it('completes notebook names for the attach command', function()
        check(vim.deep_equal(vim.fn.getcompletion('StrapsGoalAttach sam', 'cmdline'), { 'sample' }))
      end)

      for _, case in ipairs({ { string.rep('a', 513), 'the outcome exceeds 512 bytes' },
        { 'Ship \226\128\174 label', 'the outcome contains a control or invisible character' } }) do
        it('refuses a new goal because ' .. case[2], function()
          local launches, before = 0, files()
          steering.start_goal = function() launches = launches + 1; return true end
          command('StrapsGoal ' .. case[1])
          check(notice() == 'straps_collab: ' .. case[2])
          check(launches == 0 and files() == before)
        end)
      end

      it('requires goal attachment in Straps for the tool', function()
        if os.getenv('COLLAB_REQUIRE_OBSERVE') == '1' then check(can_attach) end
        steering.goal_attachable = function() return true end
        steering.attach_goal = nil
        local ok, err = direct()
        check(failed(ok, err, 'collab_goal_start: update Straps to a version with goal attachment') and #prompts == 0 and files() == 1)
        steering.goal_attachable, steering.attach_goal = nil, function() return true end
        ok, err = direct()
        check(failed(ok, err, 'collab_goal_start: update Straps to a version with goal attachment') and #prompts == 0 and files() == 1)
        package.loaded['straps.steering'], package.preload['straps.steering'] = nil, function() error('fixture') end
        ok, err = direct()
        package.loaded['straps.steering'], package.preload['straps.steering'] = steering, nil
        check(failed(ok, err, 'collab_goal_start: update Straps to a version with goal attachment') and #prompts == 0 and files() == 1)
      end)

      it('adds no line to the missing project message when the working directory does not resolve', function()
        local resolve = collab.project
        finally(function() collab.project = resolve end)
        collab.project = function() error('fixture') end
        write('existing', { '#+TITLE: ' .. title })
        steering.goal_ready = function() return true end
        command('StrapsGoalAttach existing')
        check(vim.endswith(notice(), 'the notebook needs a #+PROJECT: line, with PROJECT in upper case') and #prompts == 0)
      end)

      it('registers the tool as an edit that never joins a parallel batch', function()
        local entry = reg.get('tool.collab_goal_start')
        check(entry.capability == 'edit' and entry.read == nil and entry.write == nil)
        check(vim.deep_equal(entry.input_schema.required, { 'outcome' }) and entry.input_schema.properties.outcome.type == 'string')
      end)

      if not can_attach then return end

      it('attaches a review to the run that calls the tool', function()
        local path, asked = path_of('goal-ship-the-label'), {}
        attention.prompt = function(context, kind, fn)
          asked[#asked + 1] = { bufnr = context.bufnr, kind = kind, earlier = #prompts }
          return fn()
        end
        local turns = work(function(n)
          if n == 1 then return calling(goal_start('first', '  ' .. title .. '  ')) end
          vim.api.nvim_buf_set_lines(vim.fn.bufnr(path), 0, -1, false, specification())
          return answer(claim)
        end)
        check(send() and vim.b[ctx.bufnr].straps_run_reason == 'ok')
        check(#turns == 2 and #requests == 2 and starts == 1)
        check(vim.fn.readfile(path)[1] == '#+TITLE: ' .. title and vim.fn.readfile(path)[2] == '#+PROJECT: ' .. cwd)
        check(subscribed(path) and #vim.fn.win_findbuf(vim.fn.bufnr(path)) > 0)
        check(prompts[1].default == 1 and prompts[1].choices == '&Cancel\n&Start goal')
        check(prompts[1].message:find('Outcome: ' .. title .. '\n', 1, true) ~= nil and prompts[1].message:find('Project: ' .. cwd, 1, true) ~= nil)
        check(asked[1].bufnr == ctx.bufnr and asked[1].kind == 'permission' and asked[1].earlier == 0)
        local result = result_of(turns[2])
        check(result:find('Notebook goal-ship-the-label (bufnr ' .. vim.fn.bufnr(path) .. ')', 1, true) ~= nil)
        check(result:find('unless the run ends first', 1, true) ~= nil and result:find('Derive measurable requirements and checks', 1, true) ~= nil)
        check(vim.json.decode(requests[1]).claim == claim)
      end)

      it('refuses a second goal in one run without a prompt or a file', function()
        plugin.setup({ goal_continuations = 0 })
        local turns = work(function(n)
          if n == 1 then return calling(goal_start('first', title)) end
          if n == 2 then return calling(goal_start('second', 'Another outcome')) end
          return answer(claim)
        end)
        check(send() and vim.b[ctx.bufnr].straps_run_reason == 'unverified')
        check(#turns == 3 and result_of(turns[3]):find('collab_goal_start: goal already active', 1, true) ~= nil)
        check(#prompts == 1 and files() == 2 and #requests == 0)
      end)

      it('ends unverified without a review when the attaching response is cut off', function()
        local turns = work(function()
          local reply = calling(goal_start('first', title), { type = 'text', text = 'cut' })
          reply.stop_reason = 'max_tokens'
          return reply
        end)
        check(send() and vim.b[ctx.bufnr].straps_run_reason == 'unverified')
        check(#turns == 1 and #requests == 0 and vim.fn.filereadable(path_of('goal-ship-the-label')) == 1)
        local tail = table.concat(vim.api.nvim_buf_get_lines(ctx.bufnr, -6, -1, false), '\n')
        check(tail:find('[straps] goal unverified: incomplete response: max_tokens', 1, true) ~= nil)
      end)

      it('refuses the tool in a child session', function()
        vim.b[ctx.bufnr].straps_parent = 1
        local ok, err = direct()
        check(failed(ok, err, 'collab_goal_start: child session') and #prompts == 0 and files() == 1)
      end)

      it('refuses the tool outside a run', function()
        local ok, err = direct()
        check(failed(ok, err, 'collab_goal_start: no active run') and #prompts == 0 and files() == 1)
      end)

      it('requires a session context for the tool', function()
        recording()
        local ok, err = direct(title, { bufnr = 0 })
        check(failed(ok, err, 'straps_collab: a straps session context is required') and #prompts == 0 and files() == 1)
      end)

      it('validates the outcome before it asks', function()
        recording()
        local ok, err = direct('Ship \226\128\174 label')
        check(failed(ok, err, 'straps_collab: the outcome contains a control or invisible character') and #prompts == 0 and files() == 1)
        ok, err = pcall(reg.call, 'tool.collab_goal_start', nil, ctx)
        check(failed(ok, err, 'straps_collab: provide a nonempty one-line outcome') and #prompts == 0 and files() == 1)
      end)

      it('requires the notebook tools before it asks', function()
        recording()
        local need = collab.need_notebooks
        finally(function() collab.need_notebooks = need end)
        collab.need_notebooks = function() error('straps_collab: the notebook tools are not ready: fixture', 0) end
        local ok, err = direct()
        check(failed(ok, err, 'straps_collab: the notebook tools are not ready: fixture') and #prompts == 0 and files() == 1)
      end)

      it('requires a reviewer model before it asks', function()
        recording()
        plugin.setup({ assessment = {} })
        local ok, err = direct()
        check(failed(ok, err, "straps_collab: set assessment.openai.model to a model ID or 'session'") and #prompts == 0 and files() == 1)
      end)

      for _, choice in ipairs({ 1, 0 }) do
        it('creates nothing when the goal confirmation returns ' .. choice, function()
          local calls = recording()
          approval = function() return choice end
          local ok, err = direct()
          check(failed(ok, err, 'collab_goal_start: declined') and #prompts == 1 and files() == 1 and #calls == 0)
        end)
      end

      it('creates nothing when the run stops accepting a goal during the confirmation', function()
        local calls = recording()
        approval = function()
          steering.goal_attachable = function() return nil, 'stop pending' end
          return 2
        end
        local ok, err = direct()
        check(failed(ok, err, 'collab_goal_start: stop pending') and #prompts == 1 and files() == 1 and #calls == 0)
      end)

      it('creates nothing when the run is cancelled during the confirmation', function()
        local calls, stopped = recording(), false
        approval = function() stopped = true; return 2 end
        local context = setmetatable({ cancelled = function() return stopped end }, { __index = ctx })
        local ok, err = direct(title, context)
        check(failed(ok, err, 'collab_goal_start: run cancelled') and #prompts == 1 and files() == 1 and #calls == 0)
      end)

      it('writes the project that the confirmation showed', function()
        local calls = recording()
        approval = function() vim.cmd.cd(tmp); return 2 end
        finally(function() vim.cmd.cd(cwd) end)
        local ok = direct()
        check(ok and prompts[1].message:find('Project: ' .. cwd, 1, true) ~= nil)
        check(vim.fn.readfile(path_of('goal-ship-the-label'))[2] == '#+PROJECT: ' .. cwd)
        check(calls[1].review(ctx, claim, current).status == 'continue')
      end)

      it('passes the goal text and continuation limit and names a second notebook', function()
        local calls = recording()
        plugin.setup({ goal_continuations = 1 })
        local ok, first = direct()
        local again, second = direct()
        local buf = vim.fn.bufnr(path_of('goal-ship-the-label'))
        check(ok and again and #calls == 2 and calls[1].buf == ctx.bufnr and calls[1].limit == 1)
        check(calls[1].text == collab.goal_text(title, 'goal-ship-the-label', buf))
        check(calls[1].text == ('Work on this outcome: %s\nUse collaboration notebook goal-ship-the-label (bufnr %d). '):format(title, buf)
          .. 'Derive measurable requirements and checks. Resolve ambiguities with the user. Obey existing permissions.')
        check(first:find('Notebook goal-ship-the-label (bufnr', 1, true) ~= nil and second:find('Notebook goal-ship-the-label-1 (bufnr', 1, true) ~= nil)
        check(calls[2].text:find('notebook goal-ship-the-label-1 (bufnr', 1, true) ~= nil)
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '#+TITLE: ' .. title, '#+PROJECT: ' .. cwd })
        check(calls[1].review(ctx, claim, current).status == 'continue' and #requests == 0)
      end)

      for _, case in ipairs({ { 'refuses', function() return nil, 'goal already active' end, 'goal already active' },
        { 'raises', function() error('attach fixture', 0) end, 'attach fixture' } }) do
        it('names the notebook and the recovery command when the attach ' .. case[1], function()
          recording()
          steering.attach_goal = case[2]
          local ok, err = direct()
          local expected = 'collab_goal_start: created notebook goal-ship-the-label, but no review is attached: ' .. case[3]
            .. '. After this run ends, the user can run :StrapsGoalAttach goal-ship-the-label'
          check(not ok and tostring(err) == expected)
          check(files() == 2 and subscribed(path_of('goal-ship-the-label')))
        end)
      end

      for _, case in ipairs({ { 'returns a reason', function() return nil, 'no window fixture' end },
        { 'raises', function() error('no window fixture', 0) end } }) do
        it('keeps the goal attached when showing the notebook ' .. case[1], function()
          local calls = recording()
          share.show = case[2]
          local ok, result = direct()
          check(ok and #calls == 1 and result:find('The notebook window did not open: no window fixture.', 1, true) ~= nil)
        end)
      end
    end)
  end)
end)
