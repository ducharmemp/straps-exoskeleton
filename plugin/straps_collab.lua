if vim.g.loaded_straps_collab then return end
vim.g.loaded_straps_collab = true

local function report(err) require('straps_collab.collab').report(err) end

local function set_up_org()
  if package.loaded['straps_suite'] then return end
  local ok, org = pcall(require, 'straps-org')
  if ok and org.ensure then org.ensure() end
end

if vim.v.vim_did_enter == 1 then
  set_up_org()
else
  vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = set_up_org })
end

local function ready_plugin()
  local plugin = require('straps_collab').register()
  require('straps_collab.collab').need_notebooks()
  return plugin
end

local function session_buffer()
  local target = vim.api.nvim_get_current_buf()
  if vim.b[target].straps_session ~= true then
    report('run this command from a straps session buffer')
    return nil
  end
  return target
end

local function in_scope(target, fn, ...)
  local registry = require('straps.registry')
  local prior = registry.set_active_scope(target)
  local ok, result = pcall(fn, ...)
  registry.set_active_scope(prior)
  if not ok then error(result, 0) end
  return result
end

local function window_showing(buf)
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(win) == buf then return win end
  end
end

local function goal_ready(target)
  local loaded, steering = pcall(require, 'straps.steering')
  local available, pipeline = pcall(require, 'straps.pipeline')
  if not loaded or type(steering.goal_ready) ~= 'function' or type(steering.start_goal) ~= 'function'
    or not available or pipeline.strict_observation ~= true then
    error('update Straps to a version with goal steering and strict command observations', 0)
  end
  local ready, reason = steering.goal_ready(target)
  if not ready then error(reason, 0) end
  return steering
end
local function start_goal(steering, plugin, target, text, notebook, outcome, project)
  local review = require('straps_collab.lifecycle').new(notebook, outcome, project)
  local started, reason = steering.start_goal(target, text, review, plugin.goal_continuations())
  if not started then error(reason, 0) end
end

local function create(input)
  local target = session_buffer()
  if not target then return end
  local ok, err = pcall(function()
    local steering = input.outcome and goal_ready(target)
    local plugin = ready_plugin()
    if steering and input.outcome ~= '' then plugin.assessment_options(target) end
    local result = in_scope(target, require('straps_collab.collab').start,
      input, { bufnr = target })
    assert(vim.api.nvim_buf_is_valid(result.bufnr), 'start did not return a valid buffer')
    vim.cmd('vsplit')
    vim.api.nvim_win_set_buf(0, result.bufnr)
    if steering then
      local text = require('straps_collab.collab').goal_text(input.outcome, vim.fn.fnamemodify(result.path, ':t:r'), result.bufnr)
      start_goal(steering, plugin, target, text, result.bufnr, input.outcome, result.project)
    end
  end)
  if not ok then report(err) end
end

vim.api.nvim_create_user_command('StrapsCollab', function(opts)
  create({ name = opts.args ~= '' and opts.args or nil })
end, { nargs = '?', desc = 'straps_collab: create a collaboration notebook and subscribe this session' })

vim.api.nvim_create_user_command('StrapsGoal', function(opts)
  local outcome = vim.trim(opts.args)
  create({ name = require('straps_collab.collab').goal_name(outcome), outcome = outcome })
end, { nargs = '*', desc = 'straps_collab: start work on a one-line outcome with a shared specification' })

vim.api.nvim_create_user_command('StrapsGoalStatus', function()
  local ok, result = pcall(require('straps_collab.collab').goal_status, { bufnr = vim.api.nvim_get_current_buf() })
  if ok then vim.notify(result, vim.log.levels.INFO) else report(result) end
end, { desc = 'straps_collab: compare evidence stamps with the current notebook specification' })
local function open(target, name)
  ready_plugin()
  local result = in_scope(target, require('straps_collab.collab').resume, { name = name }, { bufnr = target })
  assert(vim.api.nvim_buf_is_valid(result.bufnr), 'resume did not return a valid buffer')
  local win = window_showing(result.bufnr)
  if win then
    vim.api.nvim_set_current_win(win)
  else
    vim.cmd('vsplit')
    vim.api.nvim_win_set_buf(0, result.bufnr)
  end
  return result
end

local function attachable(target)
  local steering = goal_ready(target)
  local plugin = ready_plugin()
  plugin.assessment_options(target)
  return steering, plugin
end

local function attach(target, name)
  local collab = require('straps_collab.collab')
  local steering, plugin = attachable(target)
  local title, project = collab.goal_header(name)
  local outcome = collab.outcome(title)
  local question = 'Start a goal run with a completion review?\nOutcome: %s\nProject: %s\nNotebook: %s'
  local resolved, current = pcall(collab.project)
  if not resolved or current ~= project then
    question = question .. "\nThe project is not Neovim's working directory. Reviewer commands run in the project."
  end
  if vim.fn.confirm(question:format(outcome, project, name), '&Cancel\n&Start goal', 1) ~= 2 then return end
  local result = open(target, name)
  local text = ('Work on this outcome: %s\nProject: %s\nUse collaboration notebook %s (bufnr %d), which already exists. ')
    :format(outcome, project, vim.fn.fnamemodify(result.path, ':t:r'), result.bufnr)
    .. 'Before other work, give it the goal headings: * Scope and exclusions, * Requirements, * Checks, * Sources and * Evidence references. '
    .. 'Derive measurable requirements and checks. Resolve ambiguities with the user. Obey existing permissions.'
  local started, reason = pcall(start_goal, steering, plugin, target, text, result.bufnr, outcome, project)
  if not started then error(('%s. No review is attached to %s'):format(tostring(reason), name), 0) end
end

local function choose(target, choice, act)
  if not choice then return end
  if not vim.api.nvim_buf_is_valid(target) or vim.b[target].straps_session ~= true then
    report('session buffer ' .. target .. ' is gone')
    return
  end
  local win = window_showing(target)
  if win then vim.api.nvim_set_current_win(win) end
  local ok, err = pcall(act, target, choice.name)
  if not ok then report(err) end
end

local function for_notebook(prompt, act, admit)
  return function(opts)
    local target = session_buffer()
    if not target then return end
    if opts.args ~= '' then
      local ok, err = pcall(act, target, opts.args)
      if not ok then report(err) end
      return
    end
    local admitted, refusal = pcall(admit, target)
    if not admitted then return report(refusal) end
    local collab = require('straps_collab.collab')
    local ok, items = pcall(collab.notebooks)
    if not ok then return report(items) end
    if #items == 0 then
      vim.notify('straps_collab: no notebooks in ' .. collab.root(), vim.log.levels.INFO)
      return
    end
    require('straps.ui').pick(items, { prompt = prompt, format_item = collab.label }, function(choice)
      vim.schedule(function() choose(target, choice, act) end)
    end)
  end
end

local function complete(arglead) return require('straps_collab.collab').complete(arglead) end

vim.api.nvim_create_user_command('StrapsCollabOpen', for_notebook('straps: open collab notebook', open, function() end), {
  nargs = '?',
  desc = 'straps_collab: reopen a collaboration notebook and subscribe this session',
  complete = complete,
})

vim.api.nvim_create_user_command('StrapsGoalAttach', for_notebook('straps: attach goal review to notebook', attach, attachable), {
  nargs = '?',
  desc = 'straps_collab: start a goal run with a completion review for an existing notebook',
  complete = complete,
})
