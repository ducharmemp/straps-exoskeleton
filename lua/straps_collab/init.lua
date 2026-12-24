local M = {}

local defaults = {
  openai = { effort = 'low' },
  anthropic = {},
  llamacpp = {},
}
local assessment = defaults
local continuations = 2
local efforts = { off = true, low = true, medium = true, high = true }

local function configure(options)
  assert(type(options) == 'table', 'straps_collab: assessment must be a table')
  local config = vim.deepcopy(defaults)
  for name, value in pairs(options) do
    if name == 'provider' then
      assert(defaults[value], 'straps_collab: unknown assessment provider')
      config.provider = value
    else
      assert(defaults[name] and type(value) == 'table', 'straps_collab: expected assessment provider settings')
      for key, option in pairs(value) do
        if key == 'model' then
          assert(type(option) == 'string' and option:match('^%S+$') and not option:find('%c'), 'straps_collab: invalid assessment model')
        else
          assert(name == 'openai' and key == 'effort' and efforts[option], 'straps_collab: invalid assessment option ' .. tostring(key))
        end
        config[name][key] = option
      end
    end
  end
  return config
end

function M.assessment_options(bufnr)
  local provider, config = require('straps.provider'), require('straps').config
  local name, _, unresolved = assessment.provider, nil, nil
  if not name then name, _, unresolved = provider.resolve_provider(bufnr, config) end
  if not name then error('straps_collab: ' .. unresolved, 0) end
  local options = assessment[name]
  if not options then error('straps_collab: ' .. provider.unknown_provider_error(name), 0) end
  local model = options.model
  if not model then error("straps_collab: set assessment." .. name .. ".model to a model ID or 'session'", 0) end
  if model == 'session' then
    local err
    model, err = provider.resolve_model(name, bufnr, config)
    if not model then error('straps_collab: ' .. (err or 'the session has no ' .. name .. ' model; choose one with :StrapsModel'), 0) end
  end
  return { provider = name, model = model, effort = options.effort }
end

function M.reviewer_models()
  local models = {}
  for name in pairs(defaults) do models[name] = assessment[name].model end
  return models, assessment.provider
end

function M.prepare_assessment(reviewer, ctx)
  local function options() return M.assessment_options(ctx.bufnr) end
  options()
  return reviewer.prepare(ctx, options)
end

function M.goal_continuations()
  return continuations
end
function M.register()
  require('straps_collab.collab').register()
  return M
end

function M.setup(opts)
  assert(opts == nil or type(opts) == 'table', 'straps_collab: setup options must be a table')
  for key, value in pairs(opts or {}) do
    if key == 'assessment' then
      assessment = configure(value)
    elseif key == 'goal_continuations' then
      assert(type(value) == 'number' and value >= 0 and value <= 9007199254740991 and value % 1 == 0, 'straps_collab: goal_continuations must be a nonnegative integer')
      continuations = value
    else
      vim.notify('straps_collab: unknown option ' .. tostring(key), vim.log.levels.WARN)
    end
  end
  return M.register()
end

return M
