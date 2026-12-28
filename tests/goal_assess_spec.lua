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
local assess = require('straps_collab.assessment')
local answer = '{"verdict":"supported","reason":"exit: 7","citations":[{"id":"O1","field":"exit","quote":"7"}]}'
local obs = { exit = 7, stdout = 'observed', stderr = 'diagnostic' }

describe('goal assessment', function()
  teardown(function() print('GOAL_ASSERTIONS=' .. count) end)
  it('validates exact citations and allows insufficient without evidence', function()
    check(assess.verdict(answer, obs).verdict == 'supported')
    local other = answer:gsub('supported', 'contradicted'):gsub('"exit"', '"stderr"'):gsub('"7"', '"diagnostic"')
    check(assess.verdict(other, obs).verdict == 'contradicted')
    check(assess.verdict('{"verdict":"insufficient","reason":"missing history","citations":[]}', obs).reason == 'missing history')
    local space = vim.fn.nr2char(0xa0)
    check(not pcall(assess.verdict, (answer:gsub('exit: 7', space)), obs))
    check(not pcall(assess.verdict, (other:gsub('diagnostic', space)), { stderr = space }))
    for _, invalid in ipairs({ 'bad', '{}', answer .. 'x', (answer:gsub('supported', 'passed')), (answer:gsub('O1', 'O2')),
      (answer:gsub('"7"', '"0"')), (answer:gsub('"exit"', '"stdout"')), (answer:gsub('exit: 7', ' ')),
      (answer:gsub('"reason"', '"extra":"a","reason"')), (answer:gsub('"reason"', '"reason":"b","reason"')),
      (answer:gsub('%[.*%]', '[]')), (answer:gsub('supported', 'insufficient'):gsub('%[.*%]', '{}')) }) do
      check(not pcall(assess.verdict, invalid, obs))
    end
  end)
  local challenge = require('straps_collab.challenge')
  local candidate = '{"scenario":"Exit 7","falsifier":"The report says zero"}'
  local none = '{"reason":"The claim lacks a prediction"}'
  it('accepts one untested challenge or a reason for no candidate', function()
    check(vim.deep_equal(challenge.parse(candidate), { status = 'untested', scenario = 'Exit 7', falsifier = 'The report says zero' }))
    check(vim.deep_equal(challenge.parse(none), { status = 'no_candidate', reason = 'The claim lacks a prediction' }))
    for _, invalid in ipairs({ 'bad', '{}', '[]', candidate .. 'x', '{"scenario":"x"}', '{"falsifier":"x"}',
      '{"reason":null}', '{"reason":" "}', '{"reason":"a","reason":"b"}', '{"scenario":1,"falsifier":"x"}',
      '{"scenario":" ","falsifier":"x"}', '{"scenario":"x","falsifier":false}', '{"scenario":"x","falsifier":"\\u00a0"}',
      '{"reason":"x","status":"no_candidate"}', (candidate:gsub('}$', ',"reason":"x"}')) }) do
      check(not pcall(challenge.parse, invalid))
    end
    for _, field in ipairs({ 'claim', 'id', 'revision', 'status', 'verdict', 'command', 'follow_up' }) do
      check(not pcall(challenge.parse, (candidate:gsub('}$', ',"' .. field .. '":"forged"}'))))
    end
  end)
  local goal = require('straps_collab.goal')
  local function spec(root, paths)
    local lines = { '#+TITLE: Test', '* Scope and exclusions', 'one command', '* Requirements', '- R1: Report exit', '- R2: Other',
      '* Checks', '- R1: Compare status', '- R2: Inspect' }
    if root then table.insert(lines, 2, '#+PROJECT: ' .. root) end
    if paths then
      table.insert(lines, '* Sources')
      for _, path in ipairs(paths) do table.insert(lines, '- R1: ' .. path) end
    end
    return lines
  end
  local function review(lines, id) return vim.json.decode(goal.review(lines, id or 'R1')) end
  describe('source revisions', function()
    local root
    before_each(function()
      root = vim.fn.tempname()
      vim.fn.mkdir(root .. '/sub', 'p')
      root = vim.uv.fs_realpath(root)
      vim.fn.writefile({ 'same' }, root .. '/a')
      vim.fn.writefile({ 'same' }, root .. '/b')
    end)
    after_each(function() vim.fn.delete(root, 'rf') end)
    it('preserves the legacy stamp and labels untracked requirements', function()
      local lines = spec()
      check(review(lines).revision == vim.fn.sha256('2:R14:Test12:one command\n11:Report exit14:Compare status'))
      check(goal.status(lines):find('sources untracked', 1, true) ~= nil)
    end)
    it('binds revisions to the project, sorted paths and disk bytes for the selected ID', function()
      local lines = spec(root, { 'b', 'a' })
      table.insert(lines, '- R2: b')
      local first, second = review(lines).revision, review(lines, 'R2').revision
      check(first == review(spec(root, { 'a', 'b' })).revision)
      check(review(spec(root, { 'a' })).revision ~= review(spec(root, { 'b' })).revision)
      vim.fn.writefile({ 'same' }, root .. '/sub/a')
      check(review(spec(root, { 'a' })).revision ~= review(spec(root .. '/sub', { 'a' })).revision)
      vim.list_extend(lines, { '* Evidence references', '- R1@' .. first .. ': test log' })
      check(#review(lines).evidence == 1)
      vim.fn.writefile({ 'same' }, root .. '/a', 'b')
      local changed = review(lines)
      check(changed.revision ~= first and changed.stale == 1 and #changed.evidence == 0)
      check(review(lines, 'R2').revision == second)
      vim.fn.delete(root .. '/a')
      local status = goal.status(lines)
      check(status:find('R1: sources unavailable', 1, true) ~= nil and not status:find('R1@', 1, true))
      check(status:find('R2@' .. second, 1, true) ~= nil and review(lines, 'R2').revision == second)
      check(not pcall(review, lines))
    end)
    it('refuses unsafe paths, invalid projects, binary files and unsaved edits', function()
      check(vim.uv.fs_symlink(root .. '/a', root .. '/link') == true)
      check(vim.uv.fs_symlink(root, root .. '/alias') == true)
      vim.fn.writefile({ 'x\ny' }, root .. '/binary')
      for _, path in ipairs({ 'link', 'alias/a', 'sub/../a', root .. '/a', 'sub', 'binary' }) do
        check(not pcall(review, spec(root, { path })))
      end
      check(not pcall(review, spec(nil, { 'a' })))
      check(not pcall(review, spec(root .. '/alias', { 'a' })))
      local b = vim.fn.bufadd(root .. '/a')
      vim.fn.bufload(b)
      vim.api.nvim_buf_set_lines(b, 0, -1, false, { 'unsaved' })
      local ok = pcall(review, spec(root, { 'a' }))
      vim.api.nvim_buf_delete(b, { force = true })
      check(not ok)
    end)
    it('accepts the path and byte limits and refuses the next path or byte', function()
      local paths = {}
      for i = 1, 33 do vim.fn.writefile({ 'source' }, root .. '/' .. i) end
      for i = 1, 32 do paths[i] = tostring(i) end
      vim.fn.writefile({ string.rep('a', 256 * 1024) }, root .. '/1', 'b')
      check(#review(spec(root, paths)).revision == 64)
      paths[33] = '33'
      check(not pcall(review, spec(root, paths)))
      vim.fn.writefile({ 'x' }, root .. '/1', 'ab')
      check(not pcall(review, spec(root, { '1' })))
    end)
  end)
  if not notebooks.is_ready then pending('set STRAPS_ROOT and STRAPS_ORG_ROOT for integration'); return end
  notebooks.load()
  require('straps').setup({ render = false })
  local plugin = require('straps_collab').register()
  it('rejects malformed assessment settings', function()
    for _, invalid in ipairs({ false, 'openai', { provider = 'unknown' }, { provider = false }, { typo = {} }, { openai = true },
      { openai = { effort = 'typo' } }, { openai = { model = false } }, { anthropic = { model = ' ' } },
      { anthropic = { effort = 'high' } }, { llamacpp = { base_url = 'http://example.com' } } }) do
      check(not pcall(plugin.setup, { assessment = invalid }))
    end
  end)
  local reg = require('straps.registry')
  local loaded, pipeline = pcall(require, 'straps.pipeline')
  local available, reviewer = pcall(require, 'straps.model_request')
  local can_challenge = available and type(reviewer.prepare) == 'function'
  local can_assess = can_challenge and loaded and type(pipeline.assessment_guard) == 'function' and type(pipeline.assess_check) == 'function'
  if not can_assess then
    it('refuses older Straps before executing', function()
      check(os.getenv('REQUIRE_ASSESS') ~= '1')
      local ok, why = pcall(assess.run, {}, {})
      check(not ok and tostring(why):find('update Straps', 1, true) ~= nil)
    end)
  end
  if not can_challenge then
    it('requires the model request API for challenges', function()
      local ok, why = pcall(reg.call, 'tool.collab_goal_challenge', { name = 'sample', id = 'R1', claim = 'Reports zero' }, {})
      check(not ok and tostring(why):find('update Straps', 1, true) ~= nil)
    end)
    return
  end
  reg.define({ name = 'hook.guard.assessment_test', kind = 'hook', source = [[return function(op, name, input, result)
    if op == 'after' and name == 'collab_goal_check' and _G.goal_transform then return _G.goal_transform(result) end
    if op == 'after' and name == 'read_file' and _G.source_transform then return _G.source_transform(result) end
  end]] })
  local tmp, stdpath, ctx, args, previous, sent, during, starts, system
  local attention, transport = require('straps.attention'), require('straps.provider_transport')
  local prompt, confirm, call, send = attention.prompt, vim.fn.confirm, reg.call, transport.system
  local requests, disclosure, missing, response
  local function run() return reg.call('tool.collab_goal_assess', args, ctx) end
  local function define(name, kind, source)
    reg.define({ name = name, kind = kind, source = source, capability = kind == 'tool' and 'exec' or nil }, { scope = ctx.bufnr })
  end
  before_each(function()
    plugin.setup({ assessment = { openai = { model = 'openai-reviewer' } } })
    tmp, stdpath, system = vim.fn.tempname(), vim.fn.stdpath, vim.system
    vim.fn.stdpath = function(kind) return kind == 'data' and tmp or stdpath(kind) end
    notebooks.use_folder(tmp .. '/straps/collab')
    ctx = { bufnr = require('straps.state').new_session(), cancelled = function() return false end, on_cancel = function() end }
    vim.b[ctx.bufnr].straps_provider = 'openai'
    reg.ensure_scope(ctx.bufnr)
    previous = reg.set_active_scope(ctx.bufnr)
    ctx.await = function(start)
      local done, result = false, nil
      start(function(value) result, done = value, true end)
      vim.wait(10000, function() return done end, 5)
      return result
    end
    local b = notebooks.start('sample', ctx.bufnr).bufnr
    args = { bufnr = b, id = 'R1', command = "exec sh -c 'printf observed; printf diagnostic >&2; exit 7'" }
    vim.api.nvim_buf_set_lines(b, 0, -1, false, { '#+TITLE: Test', '* Scope and exclusions', 'one command', '* Requirements',
      '- R1: Report exit', '* Checks', '- R1: Compare status', '* Evidence references' })
    local revision = vim.json.decode(require('straps_collab.collab').goal_review(args)).revision
    vim.api.nvim_buf_set_lines(b, -1, -1, false, { '- R1@' .. revision .. ': omitted reference' })
    sent, starts = {}, 0
    vim.system = function(...) starts = starts + 1; return system(...) end
    requests = {}
    reg.call = function(name, ...)
      if name == missing or name == 'fn.llamacpp_api_key' then return nil end
      if name == 'fn.openai_api_key' or name == 'fn.anthropic_api_key' then return 'fixture-key', 'env' end
      return call(name, ...)
    end
    attention.prompt = function(_, _, fn) return fn() end
    vim.fn.confirm = function() if disclosure then disclosure() end; return 2 end
    transport.system = function(argv, opts, exit)
      local body = vim.json.decode(opts.stdin)
      requests[#requests + 1] = { body = body, argv = argv }
      sent[#sent + 1] = vim.json.decode((body.input or body.messages)[1].content)
      if during then during() end
      local message = { type = 'message', role = 'assistant', content = { { type = 'text', text = response or answer } }, stop_reason = 'end_turn' }
      if body.input then
        message.status, message.content[1].type = 'completed', 'output_text'
        local event = { type = 'response.completed', response = { status = 'completed', output = { message } } }
        opts.stdout(nil, 'data: ' .. vim.json.encode(event) .. '\n\n')
      else
        opts.stdout(nil, vim.json.encode(message))
      end
      opts.stderr(nil, '\nSTRAPS_HTTP_STATUS:200\n')
      exit({ code = 0 })
      return { kill = function() end }
    end
    _G.goal_confirm = function(name) return name == 'bash' or name == 'collab_goal_check' end
    define('hook.confirm', 'hook', 'return function(name, input) return _G.goal_confirm(name, input) end')
  end)
  after_each(function()
    reg.set_active_scope(previous)
    attention.prompt, vim.fn.confirm, reg.call, transport.system = prompt, confirm, call, send
    disclosure, missing, response = nil, nil, nil
    _G.source_transform = nil
    plugin.setup({ assessment = {} })
    _G.goal_confirm, _G.goal_transform, _G.goal_release, during = nil, nil, nil, nil
    vim.system, vim.fn.stdpath = system, stdpath
    vim.api.nvim_buf_delete(args.bufnr, { force = true })
    vim.api.nvim_buf_delete(ctx.bufnr, { force = true })
    vim.fn.delete(tmp, 'rf')
  end)
  it('has goal tools that Straps accepts, and points to name in place of the buffer number', function()
    local valid, why = pipeline.assessment_guard(ctx, assess.check_source, assess.source, function() return true end)()
    check(valid == true and why == nil)
    for _, name in ipairs({ 'status', 'review', 'challenge', 'check', 'assess' }) do
      local about = reg.get('tool.collab_goal_' .. name).input_schema.properties.bufnr.description
      check(about:find('Use name instead', 1, true) ~= nil and not about:find('collab_start', 1, true))
    end
  end)
  local function tracked()
    local root = vim.uv.fs_realpath(tmp) .. "/project's files"
    vim.fn.mkdir(root)
    vim.fn.writefile({ 'private content' }, root .. '/source')
    vim.api.nvim_buf_set_lines(args.bufnr, 0, -1, false, spec(root, { 'source' }))
    _G.goal_confirm = function() return true end
    return root
  end
  describe('goal challenge', function()
    local claim = '  Reports the actual exit code for every exit  '
    local function ask(input) return reg.call('tool.collab_goal_challenge', input or args, ctx) end
    before_each(function()
      args.command, args.claim, response = nil, claim, candidate
    end)
    it('challenges the live requirement without check or bash access', function()
      local prompts, disclosures = {}, 0
      _G.goal_confirm = function(name) prompts[#prompts + 1] = name; return false end
      disclosure = function() disclosures = disclosures + 1 end
      vim.b[ctx.bufnr].straps_tool_filter = { 'collab_goal_challenge' }
      check(reg.call('fn.capability', 'collab_goal_challenge', args) == 'net')
      local lines = vim.api.nvim_buf_get_lines(args.bufnr, 0, -1, false)
      local result = vim.json.decode(ask())
      check(result.id == 'R1' and result.claim == claim and result.revision == review(lines).revision)
      check(result.status == 'untested' and result.scenario == 'Exit 7' and result.falsifier == 'The report says zero')
      check(vim.deep_equal(sent[1], { title = 'Test', scope = 'one command\n', requirement = 'Report exit', check = 'Compare status', claim = claim }))
      check(#requests == 1 and requests[1].body.model == 'openai-reviewer' and requests[1].body.reasoning.effort == 'low')
      check(disclosures == 1 and #prompts == 0 and starts == 0)
      check(vim.deep_equal(lines, vim.api.nvim_buf_get_lines(args.bufnr, 0, -1, false)) and vim.bo[args.bufnr].modified)
    end)
    it('uses the configured reviewer by notebook name and returns no candidate', function()
      plugin.setup({ assessment = { provider = 'anthropic', anthropic = { model = 'custom-reviewer' } } })
      local claim = 'The feature is complete'
      response = none
      local result = vim.json.decode(ask({ name = 'sample', id = 'R1', claim = claim }))
      check(result.status == 'no_candidate' and result.reason == 'The claim lacks a prediction' and result.scenario == nil)
      check(result.id == 'R1' and result.claim == claim and result.revision == review(spec()).revision)
      check(requests[1].body.model == 'custom-reviewer' and vim.tbl_contains(requests[1].argv, 'https://api.anthropic.com/v1/messages'))
      check(#requests == 1 and starts == 0)
    end)
    it('refuses invalid claims and selectors before disclosure', function()
      local prompts = 0
      disclosure = function() prompts = prompts + 1 end
      for _, input in ipairs({ { id = 'R1', claim = claim }, { bufnr = args.bufnr, claim = claim }, { bufnr = args.bufnr, id = 'R1' },
        { bufnr = args.bufnr, id = 'R1', claim = ' ' }, { bufnr = args.bufnr, id = 'R1', claim = false } }) do
        check(not pcall(ask, input))
      end
      check(prompts == 0 and #requests == 0 and starts == 0)
    end)
    it('stops on disclosure refusal and rejects malformed or forged responses', function()
      local approve, prompts = vim.fn.confirm, 0
      vim.fn.confirm = function() prompts = prompts + 1; return 1 end
      check(not pcall(ask) and prompts == 1 and #requests == 0)
      vim.fn.confirm = approve
      response = 'bad'
      check(not pcall(ask) and #requests == 1)
      response = candidate:gsub('}$', ',"status":"supported"}')
      check(not pcall(ask) and #requests == 2 and starts == 0)
    end)
    it('rejects an oversized challenge result', function()
      local config = require('straps').config
      local limit = config.max_tool_result_bytes
      config.max_tool_result_bytes = 1
      local ok, err = pcall(ask)
      config.max_tool_result_bytes = limit
      check(not ok and err == 'collab_goal_challenge: result exceeds max_tool_result_bytes' and #requests == 1)
    end)
    it('requires source permission and excludes source data from the request', function()
      local root, reads = tracked(), {}
      _G.goal_confirm = function(name, input)
        if name == 'read_file' then reads[#reads + 1] = input.path end
        return false, 'policy refusal'
      end
      local ok, why = pcall(ask)
      check(not ok and tostring(why):find('policy refusal', 1, true) ~= nil and vim.deep_equal(reads, { root .. '/source' }))
      _G.goal_confirm = function(name) return name == 'read_file' end
      _G.source_transform = function() return 'redacted' end
      check(not pcall(ask) and #requests == 0)
      _G.source_transform = nil
      local result = vim.json.decode(ask())
      check(result.revision == review(spec(root, { 'source' })).revision)
      check(vim.deep_equal(sent[1], { title = 'Test', scope = 'one command\n', requirement = 'Report exit', check = 'Compare status', claim = claim }))
      check(starts == 0 and #requests == 1)
    end)
    it('rejects source changes at disclosure and during review', function()
      local path = tracked() .. '/source'
      disclosure = function() vim.fn.writefile({ 'disclosure' }, path) end
      check(not pcall(ask) and #requests == 0 and vim.fn.readfile(path)[1] == 'disclosure')
      disclosure = nil
      during = function() vim.fn.writefile({ 'response' }, path) end
      check(not pcall(ask) and #requests == 1 and vim.fn.readfile(path)[1] == 'response')
    end)
    it('rejects a changed route before sending and a stale notebook after sending', function()
      local changed = false
      disclosure = function() plugin.setup({ assessment = { openai = { model = 'new-model' } } }); changed = true end
      check(not pcall(ask) and changed and #requests == 0)
      disclosure = nil
      during = function() vim.api.nvim_buf_set_lines(args.bufnr, 4, 5, false, { '- R1: Changed' }) end
      check(not pcall(ask) and #requests == 1 and requests[1].body.model == 'new-model')
    end)
  end)
  if not can_assess then return end
  it('records the project on creation and uses it after the working directory changes', function()
    local root, cwd = tracked(), vim.fn.getcwd(-1, -1)
    vim.api.nvim_set_current_dir(root)
    local ok, created = pcall(require('straps_collab.collab').start, { name = 'goal', outcome = 'Test' }, ctx)
    vim.api.nvim_set_current_dir(cwd)
    check(ok)
    local lines = vim.api.nvim_buf_get_lines(created.bufnr, 0, -1, false)
    vim.api.nvim_buf_delete(created.bufnr, { force = true })
    check(vim.tbl_contains(lines, '#+PROJECT: ' .. root) and vim.tbl_contains(lines, '* Sources'))
    local approved, reads = nil, {}
    _G.goal_confirm = function(name, input)
      if name == 'bash' then approved = input.command end
      if name == 'read_file' then reads[#reads + 1] = input.path end
      return true
    end
    args.command = [[exec sh -c 'printf "%s" "$PWD"; exit 7']]
    run()
    check(vim.deep_equal(reads, { root .. '/source' }))
    check(approved:find('builtin cd', 1, true) ~= nil and approved:find(args.command, 1, true) ~= nil)
    check(vim.deep_equal(sent[1], { title = 'Test', scope = 'one command\n', requirement = 'Report exit', check = 'Compare status',
      observation = { id = 'O1', command = approved, exit = 7, stdout = root, stderr = '' } }))
  end)
  it('authorizes each distinct source once per status, review or check', function()
    local root = tracked()
    vim.fn.writefile({ 'another' }, root .. '/second')
    local lines = spec(root, { 'source', 'second' })
    table.insert(lines, '- R2: source')
    vim.api.nvim_buf_set_lines(args.bufnr, 0, -1, false, lines)
    for _, tool in ipairs({ 'status', 'review', 'check' }) do
      local paths = {}
      _G.goal_confirm = function(name, input)
        if name == 'read_file' then paths[#paths + 1] = input.path end
        return true
      end
      local result = reg.call('tool.collab_goal_' .. tool, args, ctx)
      table.sort(paths)
      check(vim.deep_equal(paths, { root .. '/second', root .. '/source' }))
      check(result:find(review(lines).revision, 1, true) ~= nil and not result:find('private content', 1, true))
    end
  end)
  it('requires a session to read sources and hashes after all approvals', function()
    local root = tracked()
    check(reg.call('tool.collab_goal_status', args):find('sources unavailable', 1, true) ~= nil)
    check(not pcall(reg.call, 'tool.collab_goal_review', args))
    vim.fn.writefile({ 'another' }, root .. '/second')
    local lines = spec(root, { 'source', 'second' })
    vim.api.nvim_buf_set_lines(args.bufnr, 0, -1, false, lines)
    for _, tool in ipairs({ 'status', 'review' }) do
      local first
      _G.goal_confirm = function(name, input)
        if name == 'read_file' then
          if first then vim.fn.writefile({ tool }, first) else first = input.path end
        end
        return true
      end
      local before = review(lines).revision
      local result = reg.call('tool.collab_goal_' .. tool, args, ctx)
      check(before ~= review(lines).revision and result:find(review(lines).revision, 1, true) ~= nil)
    end
  end)
  it('stops before execution on denied, redacted or withheld source reads', function()
    tracked()
    local denied, guarded = 0, 0
    _G.goal_confirm = function(name)
      if name == 'read_file' then denied = denied + 1; return false, 'policy refusal' end
      return true
    end
    local ok, why = pcall(run)
    check(not ok and tostring(why):find('policy refusal', 1, true) ~= nil and denied == 1 and starts == 0 and #sent == 0)
    _G.goal_confirm = function() return true end
    _G.source_transform = function() guarded = guarded + 1; return 'redacted' end
    check(not pcall(run) and guarded == 1 and starts == 0 and #sent == 0)
    _G.source_transform = function() guarded = guarded + 1; return false, 'blocked' end
    check(not pcall(run) and guarded == 2 and starts == 0 and #sent == 0)
  end)
  it('rejects source changes during the command, disclosure and response', function()
    local path = tracked() .. '/source'
    local command = args.command
    args.command = 'printf changed > ' .. vim.fn.shellescape(path) .. '; exit 7'
    check(not pcall(run) and starts == 1 and #sent == 0 and vim.fn.readfile(path)[1] == 'changed')
    args.command = command
    disclosure = function() vim.fn.writefile({ 'disclosure' }, path) end
    check(not pcall(run) and starts == 2 and #sent == 0 and vim.fn.readfile(path)[1] == 'disclosure')
    disclosure = nil
    during = function() vim.fn.writefile({ 'response' }, path) end
    check(not pcall(run) and starts == 3 and #sent == 1 and vim.fn.readfile(path)[1] == 'response')
  end)
  it('requires the selected model before preparing a request or running a command', function()
    local prepare, prepared = reviewer.prepare, false
    for _, name in ipairs({ 'openai', 'anthropic', 'llamacpp' }) do
      plugin.setup({ assessment = { provider = name } })
      reviewer.prepare = function() prepared = true end
      local ok, err = pcall(run)
      reviewer.prepare = prepare
      check(not ok and tostring(err):find('assessment.' .. name .. '.model', 1, true) and not prepared and starts == 0 and #requests == 0)
    end
  end)
  it('names the provider when the session has no model for it', function()
    plugin.setup({ assessment = { llamacpp = { model = 'session' } } })
    vim.b[ctx.bufnr].straps_provider = 'llamacpp'
    local ok, err = pcall(run)
    check(not ok and tostring(err):find('the session has no llamacpp model; choose one with :StrapsModel', 1, true) and #requests == 0)
    local function refusal()
      local resolved, message = pcall(plugin.assessment_options, ctx.bufnr)
      return not resolved and message
    end
    check(refusal() == 'straps_collab: the session has no llamacpp model; choose one with :StrapsModel')
    vim.b[ctx.bufnr].straps_provider = 'bogus'
    check(refusal() == 'straps_collab: ' .. require('straps.provider').unknown_provider_error('bogus'))
    local provider = require('straps.provider')
    local resolve = provider.resolve_provider
    provider.resolve_provider = function() return nil, 'source', 'unreadable preference' end
    local message = refusal()
    provider.resolve_provider = resolve
    check(message == 'straps_collab: unreadable preference')
  end)
  it('refuses a session model change during disclosure', function()
    plugin.setup({ assessment = { llamacpp = { model = 'session' } } })
    vim.b[ctx.bufnr].straps_provider, vim.b[ctx.bufnr].straps_llamacpp_model = 'llamacpp', 'first'
    disclosure = function() vim.b[ctx.bufnr].straps_llamacpp_model = 'second' end
    check(not pcall(run) and vim.b[ctx.bufnr].straps_llamacpp_model == 'second' and #requests == 0)
  end)
  it('follows the session provider with explicit model choices', function()
    run()
    check(requests[1].body.model == 'openai-reviewer' and requests[1].body.reasoning.effort == 'low')
    check(vim.tbl_contains(requests[1].argv, 'https://api.openai.com/v1/responses'))
    plugin.setup({ assessment = { openai = { model = 'session', effort = 'off' }, anthropic = { model = 'anthropic-reviewer' },
      llamacpp = { model = 'session' } } })
    check(plugin.assessment_options(ctx.bufnr).effort == 'off')
    vim.b[ctx.bufnr].straps_provider = 'anthropic'
    run()
    check(requests[2].body.model == 'anthropic-reviewer')
    check(vim.tbl_contains(requests[2].argv, 'https://api.anthropic.com/v1/messages'))
    vim.b[ctx.bufnr].straps_provider, vim.b[ctx.bufnr].straps_llamacpp_model = 'llamacpp', 'local-model'
    run()
    check(requests[3].body.model == 'local-model' and vim.tbl_contains(requests[3].argv, 'http://127.0.0.1:8080/v1/messages'))
  end)
  it('preserves configured overrides on register and refuses missing credentials without fallback', function()
    local opts = { provider = 'anthropic', anthropic = { model = 'configured' } }
    plugin.setup({ assessment = opts })
    opts.provider = 'openai'
    plugin.register()
    missing = 'fn.anthropic_api_key'
    check(not pcall(run) and starts == 0 and #sent == 0)
    missing = nil
    run()
    check(requests[1].body.model == 'configured' and vim.tbl_contains(requests[1].argv, 'https://api.anthropic.com/v1/messages'))
    plugin.setup({ assessment = { provider = 'llamacpp', llamacpp = { model = 'local-reviewer' } } })
    run()
    check(requests[2].body.model == 'local-reviewer' and vim.tbl_contains(requests[2].argv, 'http://127.0.0.1:8080/v1/messages'))
    plugin.setup({ assessment = { provider = 'openai', openai = { model = 'custom/reviewer-v2', effort = 'off' } } })
    run()
    check(requests[3].body.model == 'custom/reviewer-v2' and requests[3].body.reasoning == nil)
  end)
  it('refuses changed model, effort and provider during authorization and response', function()
    local changed = false
    _G.goal_confirm = function(name)
      if name == 'bash' then plugin.setup({ assessment = { openai = { model = 'new-model' } } }); changed = true end
      return true
    end
    check(not pcall(run) and changed and starts == 0 and #sent == 0)
    _G.goal_confirm = function() return true end
    changed = false
    disclosure = function() plugin.setup({ assessment = { openai = { model = 'new-model', effort = 'high' } } }); changed = true end
    check(not pcall(run) and changed and starts == 1 and #sent == 0)
    disclosure = nil
    during = function() plugin.setup({ assessment = { provider = 'anthropic', anthropic = { model = 'other' } } }) end
    check(not pcall(run) and starts == 2 and #sent == 1 and requests[1].body.reasoning.effort == 'high')
  end)
  it('identifies the assessment when the notebook selector is missing', function()
    local ok, why = pcall(assess.run, { id = 'R1', command = args.command }, ctx)
    check(not ok and why == 'collab_goal_assess: pass bufnr or name' and starts == 0)
  end)
  it('runs one command and omits matching references from the request', function()
    check(reg.call('fn.capability', 'collab_goal_assess', args) == 'net')
    local result = vim.json.decode(run())
    check(result.verdict == 'supported' and result.id == 'R1')
    check(result.revision == vim.json.decode(require('straps_collab.collab').goal_review(args)).revision)
    check(#sent == 1 and starts == 1 and vim.bo[args.bufnr].modified)
    check(vim.deep_equal(sent[1], { title = 'Test', scope = 'one command\n', requirement = 'Report exit', check = 'Compare status',
      observation = { id = 'O1', command = args.command, exit = 7, stdout = 'observed', stderr = 'diagnostic' } }))
  end)
  local contradiction = answer:gsub('supported', 'contradicted')
  local insufficient = '{"verdict":"insufficient","reason":"missing history","citations":[]}'
  local blocker = 'Report what remains unresolved and what would resolve it.'
  it('shares one follow-up across goal buffers and tool contexts until the run changes', function()
    local prompts, disclosures = {}, 0
    _G.goal_confirm = function(name) prompts[#prompts + 1] = name; return true end
    disclosure = function() disclosures = disclosures + 1 end
    check(vim.json.decode(run()).follow_up == nil)
    response = contradiction
    check(vim.json.decode(run()).follow_up:find('Investigate the discrepancy', 1, true) == 1)
    local original = args.bufnr
    args.bufnr = notebooks.start('second', ctx.bufnr).bufnr
    vim.api.nvim_buf_set_lines(args.bufnr, 0, -1, false, vim.api.nvim_buf_get_lines(original, 0, -1, false))
    vim.api.nvim_buf_delete(original, { force = true })
    ctx = vim.tbl_extend('force', {}, ctx)
    response = insufficient
    check(vim.json.decode(run()).follow_up == blocker)
    ctx.cancelled = function() return false end
    check(vim.json.decode(run()).follow_up:find('Gather better evidence', 1, true) == 1)
    response = contradiction
    check(vim.json.decode(run()).follow_up == blocker)
    check(starts == 5 and #requests == 5 and disclosures == 5)
    check(table.concat(prompts, ',') == ('collab_goal_check,bash,'):rep(5):sub(1, -2))
  end)
  it('preserves the allowance after denial, forged advice and oversized results', function()
    response = contradiction
    local approve = vim.fn.confirm
    vim.fn.confirm = function() return 1 end
    local ok = pcall(run)
    vim.fn.confirm = approve
    check(not ok and starts == 1 and #requests == 0)
    response = contradiction:gsub('}$', ',"follow_up":"retry"}')
    check(not pcall(run) and #requests == 1)
    local config = require('straps').config
    local limit = config.max_tool_result_bytes
    during = function() config.max_tool_result_bytes = 1 end
    response = insufficient
    local accepted, err = pcall(run)
    config.max_tool_result_bytes, during = limit, nil
    check(not accepted and tostring(err):find('result exceeds max_tool_result_bytes', 1, true) ~= nil)
    check(vim.json.decode(run()).follow_up:find('Gather better evidence', 1, true) == 1)
  end)
  it('requires assessment, check and bash permission through capture and pipe', function()
    local prompts = {}
    _G.goal_confirm = function(name) prompts[#prompts + 1] = name; return true end
    response = contradiction
    local captured = pipeline.capture({ tool = 'collab_goal_assess', args = args }, ctx)
    local expected = { 'collab_goal_assess', 'collab_goal_check', 'bash' }
    check(captured.handle ~= nil and vim.deep_equal(prompts, expected) and #sent == 1)
    check(vim.json.decode(run()).follow_up == blocker)
    ctx.cancelled = function() return false end
    local path = tmp .. '/args.json'
    vim.fn.writefile({ vim.json.encode(args) }, path)
    prompts = {}
    local receipt = pipeline.pipe({ buffer = path, to = 'collab_goal_assess' }, ctx)
    table.insert(expected, 1, 'read_file')
    check(receipt.delivered and vim.deep_equal(prompts, expected) and #sent == 3)
    check(vim.json.decode(run()).follow_up == blocker)
  end)
  it('rejects a stale response', function()
    during = function() vim.api.nvim_buf_set_lines(args.bufnr, 4, 5, false, { '- R1: Changed' }) end
    local ok, err = pcall(run)
    check(not ok and tostring(err):find('specification changed', 1, true) ~= nil and #sent == 1)
  end)
  it('rejects altered and withheld check packets', function()
    _G.goal_transform = function(result) return result .. ' ' end
    check(not pcall(run) and #sent == 0 and starts == 1)
    _G.goal_transform = function() return false, 'blocked' end
    check(not pcall(run) and #sent == 0 and starts == 2)
  end)
  it('refuses denial, filtered tools, child sessions and replacement checks', function()
    local prompts = {}
    _G.goal_confirm = function(name) prompts[#prompts + 1] = name; return name == 'bash' end
    check(not pcall(run) and starts == 0 and #sent == 0 and vim.deep_equal(prompts, { 'collab_goal_check' }))
    _G.goal_confirm = function(name) return name == 'collab_goal_check' end
    check(not pcall(run))
    _G.goal_confirm = function() return true end
    vim.b[ctx.bufnr].straps_tool_filter = { 'collab_goal_assess', 'bash' }
    check(not pcall(run))
    vim.b[ctx.bufnr].straps_tool_filter = nil
    vim.b[ctx.bufnr].straps_parent = 1
    check(not pcall(run))
    vim.b[ctx.bufnr].straps_parent = nil
    define('tool.collab_goal_check', 'tool', 'return function() return "{}" end')
    check(not pcall(run) and #sent == 0 and starts == 0)
  end)
  it('stops on deletion during bash approval', function()
    local deleted = false
    _G.goal_confirm = function(name)
      if name == 'bash' then deleted = vim.fn.delete(vim.api.nvim_buf_get_name(args.bufnr)) == 0 end
      return true
    end
    check(not pcall(run) and deleted and starts == 0 and #sent == 0)
  end)
  it('releases the subprocess slot on deletion while acquiring it', function()
    local released = 0
    _G.goal_release = function()
      vim.fn.delete(vim.api.nvim_buf_get_name(args.bufnr))
      return function() released = released + 1 end
    end
    define('fn.subprocess_acquire', 'fn', 'return function() return _G.goal_release() end')
    check(not pcall(run) and released == 1 and starts == 0 and #sent == 0)
  end)
end)
