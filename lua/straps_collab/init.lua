local M = {}

local defaults = {
  openai = { model = 'gpt-6.1-sol', effort = 'low' },
  anthropic = { model = 'claude-haiku-4-5-20251001' },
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
  local name = assessment.provider or require('straps.provider').resolve_provider(bufnr, require('straps').config)
  local options = assert(assessment[name], 'straps_collab: unknown assessment provider')
  return { provider = name, model = options.model, effort = options.effort ~= 'off' and options.effort or nil }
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
