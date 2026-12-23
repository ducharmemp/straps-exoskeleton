local M = {}
local name = 'collab_goal_finish'
local pending = setmetatable({}, { __mode = 'k' })
M.source = "return function(input, ctx) return require('straps_collab.lifecycle').run(input, ctx) end"

local function confirm(tool, args, ctx)
  local reg = require('straps.registry')
  local allowed, why, source = reg.call('hook.confirm', tool, args, ctx)
  if not allowed then return false, why, source end
  reg.call_hooks('hook.before_tool', tool, args, ctx)
  return true
end

local function observe(input, ctx, row, command, validate)
  local assessment = require('straps_collab.assessment')
  local args = { bufnr = input.bufnr, id = row.id, command = command, timeout_ms = 120000 }
  local rev, expanded, _, inner = require('straps_collab.collab').prepare_check(args, ctx)
  assert(validate())
  assert(rev == row.revision, 'goal revision changed')
  local consent = require('straps.attention').prompt(ctx, 'permission', function()
    assert(validate())
    return vim.fn.confirm('Run reviewer command once? Timeout: 120000 ms\n' .. expanded, '&Cancel\n&Run once', 1)
  end)
  assert(consent == 2, 'reviewer command declined')
  assert(validate())
  local strict = { command = expanded, timeout_ms = args.timeout_ms }
  local json = require('straps.pipeline').assess_check(args, inner, assessment.check_source, assessment.source, validate, strict)
  assert(validate())
  local packet = vim.json.decode(json)
  assert(packet.id == row.id and packet.revision == rev and packet.observation.id == 'O1'
    and packet.observation.command == expanded, 'goal observation changed')
  return packet.observation
end

local function evaluate(input, ctx, goal, validate)
  local model = require('straps.model_request')
  local decision = require('straps_collab.decision')
  local function options() return require('straps_collab').assessment_options(ctx.bufnr) end
  local first = model.prepare(ctx, options)
  local function current()
    if not first.current() then return false, 'goal reviewer changed' end
    return validate()
  end
  local data = { goal = goal, claim = input.claim, observations = {} }
  for attempt = 1, 3 do
    assert(current())
    local route = attempt == 1 and first or model.prepare(ctx, options)
    local raw = route.request(decision.instructions, vim.json.encode(data), current)
    assert(current())
    local result = decision.parse(raw, goal, data.observations)
    if result.status ~= 'request' then return vim.json.encode(result) end
    assert(attempt <= 2, 'goal evidence request limit reached')
    local observation = observe(input, ctx, goal.requirements[1], result.command, current)
    observation.id = 'O' .. attempt
    data.observations[attempt] = observation
  end
end

function M.run(input, ctx)
  local invoke = pending[ctx]
  pending[ctx] = nil
  assert(invoke, 'only a goal run can request finish review')
  return invoke(input)
end

function M.new(buf, outcome, project)
  return function(ctx, claim, current)
    local reg = require('straps.registry')
    local pipeline = require('straps.pipeline')
    local assessment = require('straps_collab.assessment')
    local tool = 'tool.' .. name
    local entry = assert(reg.get(tool), 'goal finish tool missing')
    assert(entry.source == M.source and entry.capability == 'net' and pipeline.strict_observation, 'incompatible goal review')
    local snapshot, goal
    local grants = reg.granted(ctx.bufnr)
    local validate = pipeline.assessment_guard(ctx, assessment.check_source, assessment.source, function()
      local valid, why = current()
      if not valid then return false, why end
      if goal and not vim.deep_equal(snapshot(), goal) then return false, 'goal specification changed' end
      local active = reg.granted(ctx.bufnr)
      for key in pairs(grants) do
        if not active[key] then return false, 'session grant revoked' end
      end
      grants = active
      local filter = vim.b[ctx.bufnr].straps_tool_filter
      if type(filter) == 'table' and #filter > 0 and not vim.tbl_contains(filter, name) then return false, 'goal finish unavailable' end
      if not reg.is_default(tool) or reg.get(tool).identity ~= entry.identity then return false, 'goal finish tool changed' end
      return current()
    end)
    assert(validate())
    snapshot = require('straps_collab.collab').goal_snapshot(buf, ctx, outcome, project)
    goal = snapshot()
    assert(validate())
    assert(goal.title == outcome and goal.project == project and project and vim.uv.fs_realpath(project) == project,
      'goal outcome or project changed')
    if goal.incomplete then return { status = 'continue', reason = goal.incomplete } end
    local args = { bufnr = buf, claim = claim }
    local inner = setmetatable({ emit = function() end, batch_preview = false }, { __index = ctx })
    local allowed, why, run, discard = reg.gate_tool(name, args, inner, { confirm = confirm })
    assert(allowed, why or 'goal review denied')
    local valid, reason = validate()
    if not valid then discard(reason); error(reason, 0) end
    pending[inner] = function(input)
      assert(input.bufnr == buf and input.claim == claim, 'goal review input changed')
      return evaluate(input, ctx, goal, validate)
    end
    local ok, raw = run(inner)
    pending[inner] = nil
    local result, accepted, withheld = reg.after_guards(name, args, tostring(raw), ok, inner)
    assert(not withheld and result == raw, 'goal review withheld or changed')
    assert(ok and accepted, 'goal review failed')
    assert(validate())
    return vim.json.decode(result)
  end
end

return M
