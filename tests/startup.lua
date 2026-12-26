local M = {}

M.LOOK = [[
local registry_ok, registry = pcall(require, 'straps.registry')
local org_ok, org_config = pcall(require, 'straps-org.config')
local function has(name) return registry_ok and registry.get(name) ~= nil end
local out = { messages = _G.said, collab = has('tool.collab_start'), goal = has('tool.collab_goal_status'), start = has('tool.org_start'),
  read = has('tool.org_read'), prompt = has('fn.system_prompt_layer.org_notebooks'), goals = has('fn.system_prompt_layer.collab'), guard = false,
  own = org_ok and org_config.options().prefix == '<Leader>z', key = vim.fn.maparg('<Leader>oa', 'n') ~= '' or vim.fn.maparg('<Leader>oa', 'n', false, true).callback ~= nil }
for _, entry in ipairs(registry_ok and registry.guard_entries() or {}) do out.guard = out.guard or entry.name == 'hook.guard.straps_org' end
local migrating, migrations = pcall(require, 'straps.migrations')
out.steps = migrating and #migrations.status().steps or -1
]]

M.COMMAND = [[
if not vim.b.straps_session then vim.cmd('Straps') end
local session, before = vim.api.nvim_get_current_buf(), #_G.said
vim.cmd('StrapsCollab plan')
out.said = vim.list_slice(_G.said, before + 1)
out.file = vim.uv.fs_stat(vim.fn.stdpath('data') .. '/straps/collab/plan.org') ~= nil
out.shown = vim.fs.basename(vim.api.nvim_buf_get_name(0)) == 'plan.org'
]]

function M.start(paths, init, body, arguments)
  local folder = vim.fn.tempname()
  for _, name in ipairs({ 'home', 'data', 'state', 'cache', 'config', 'run' }) do vim.fn.mkdir(folder .. '/' .. name, 'p', 448) end
  local lines = { 'vim.o.swapfile = false', '_G.said = {}', 'vim.notify = function(text) table.insert(_G.said, text) end' }
  for _, path in ipairs(paths) do lines[#lines + 1] = ('vim.opt.runtimepath:append(%q)'):format(path) end
  lines[#lines + 1] = ("local ok, err = pcall(function() %s end) _G.failed = not ok and tostring(err) or nil"):format(init)
  lines[#lines + 1] = ([[vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = function() vim.schedule(function()
    local ok, err = pcall(function()
      %s
      %s
      out.failed = _G.failed
      vim.fn.writefile({ vim.json.encode(out) }, %q)
    end)
    if not ok then vim.fn.writefile({ vim.json.encode({ broken = tostring(err) }) }, %q) end
    vim.cmd('qa!')
  end) end })]]):format(M.LOOK, body or '', folder .. '/out.json', folder .. '/out.json')
  vim.fn.writefile(vim.split(table.concat(lines, '\n'), '\n'), folder .. '/init.lua')
  local command = vim.list_extend({ vim.v.progpath, '--headless', '-n', '-i', 'NONE', '-u', folder .. '/init.lua' }, arguments or {})
  local result = vim.system(command, { text = true, stdin = false, clear_env = true, env = {
    PATH = vim.env.PATH, HOME = folder .. '/home', XDG_DATA_HOME = folder .. '/data', XDG_STATE_HOME = folder .. '/state', XDG_CACHE_HOME = folder .. '/cache',
    XDG_CONFIG_HOME = folder .. '/config', XDG_RUNTIME_DIR = folder .. '/run', NVIM_LOG_FILE = folder .. '/log', TMPDIR = folder,
  } }):wait(20000)
  local ok, out = pcall(vim.fn.readfile, folder .. '/out.json')
  vim.fn.delete(folder, 'rf')
  assert(ok, 'the child wrote no result: ' .. (result.stderr or '') .. (result.stdout or ''))
  return vim.json.decode(out[1])
end

return M
