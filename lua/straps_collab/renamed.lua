local M = {}

local ID = 'straps-exoskeleton/notebooks-to-org-1'

local function has_only(input, names)
  for name in pairs(input) do if not vim.list_contains(names, name) then return false end end
  return true
end

local function old_root() return vim.fs.normalize(vim.fn.stdpath('data') .. '/straps/collab') end

local function is_moved()
  local function resolved(path) return require('straps-org.paths').resolve(path) or path end
  return resolved(require('straps-org.share').root()) ~= resolved(old_root())
end

local function through_root(path)
  local root = old_root()
  local target = require('straps-org.paths').resolve(root)
  return target and vim.startswith(path, target .. '/') and root .. path:sub(#target + 1) or path
end

local function is_usable(root, folder)
  local current = root
  for _, part in ipairs(vim.list_extend({ false }, vim.split(folder:sub(#root + 2), '/', { trimempty = true }))) do
    if part then current = current .. '/' .. part end
    local stat, _, code = vim.uv.fs_lstat(current)
    if stat and stat.type ~= 'directory' or not stat and code ~= 'ENOENT' then return false end
  end
  return true
end

local function folder_of(dir)
  local root = old_root()
  if dir ~= nil and (type(dir) ~= 'string' or not dir:find('^[/~]')) then return nil end
  local path = dir and vim.fs.normalize(vim.fn.fnamemodify(dir, ':p')):gsub('(.)/$', '%1') or root
  return (path == root or vim.startswith(path, root .. '/')) and is_usable(root, path) and path or nil, root
end

local function is_other_kind(path)
  local stat = vim.uv.fs_lstat(path)
  return stat ~= nil and stat.type ~= 'file'
end

local function file_name(name)
  if type(name) ~= 'string' or name == '' then return nil end
  local clean = name:gsub('[^%w%._-]', '-'):gsub('%.[oO][rR][gG]$', '')
  return clean ~= '' and clean ~= '.' and clean ~= '..' and clean .. '.org' or nil
end

local function old_folder_for(folder, name)
  if not is_moved() then return nil end
  local moved = vim.uv.fs_lstat(require('straps-org.share').root() .. '/' .. name)
  local was_moved = folder == old_root() and moved and moved.type == 'file' and not vim.uv.fs_lstat(folder .. '/' .. name)
  return not was_moved and folder or nil
end

local function with_file(names)
  names = vim.list_extend({ 'name', 'dir' }, names)
  return function(input)
    local folder, name = folder_of(input.dir), file_name(input.name)
    if not (folder and name and has_only(input, names)) or is_other_kind(folder .. '/' .. name) then return nil end
    input.name, input.dir, input.file = nil, nil, folder .. '/' .. name
    return input
  end
end

local function edit(input)
  local out = with_file({ 'old_string', 'new_string', 'replace_all' })(input)
  if out and out.new_string == nil then out.new_string = '' end
  return out
end

local function subscription(input)
  if not has_only(input, { 'name', 'dir', 'path' }) then return nil end
  if input.name ~= nil then
    local folder, name = folder_of(input.dir), file_name(input.name)
    if not (folder and name) or is_other_kind(folder .. '/' .. name) then return nil end
    return { name = input.name, dir = input.dir or old_folder_for(folder, name) }
  end
  if type(input.path) ~= 'string' or not input.path:find('^[/~]') then return nil end
  local path = through_root(vim.fs.normalize(vim.fn.fnamemodify(input.path, ':p')))
  local file, folder, root = vim.fs.basename(path), folder_of(vim.fs.dirname(path))
  if not folder or is_moved() or is_other_kind(path) or file_name(file:sub(1, -5)) ~= file then return nil end
  return { name = file:sub(1, -5), dir = folder ~= root and folder or nil }
end

local function open(input)
  local folder, name = folder_of(), file_name(input.name)
  local old = folder and name and has_only(input, { 'name' }) and old_folder_for(folder, name)
  return old and { name = input.name, dir = old } or nil
end

M.tools = {
  collab_open = { to = 'org_open', input = open },
  collab_start = { to = 'org_start' },
  collab_list = { to = 'org_list' },
  collab_read = { to = 'org_read', input = with_file({}) },
  collab_edit = { to = 'org_edit', input = edit },
  collab_patch = { to = 'org_patch', input = with_file({ 'hunks' }) },
  collab_subscribe = { to = 'org_subscribe', input = subscription },
  collab_unsubscribe = { to = 'org_unsubscribe', input = subscription },
}

function M.register()
  local ok, migrations = pcall(require, 'straps.migrations')
  if not ok then error('update straps, because this version cannot rewrite saved sessions', 0) end
  local new = vim.trim(require('straps-org.notebook_prompt').text()) .. '\n\n' .. vim.trim(require('straps_collab.collab').goal_prompt())
  migrations.register({
    id = ID, tools = M.tools,
    paragraphs = vim.tbl_map(function(old) return { old = old, new = new } end, require('straps_collab.old_prompts')),
  })
end

return M
