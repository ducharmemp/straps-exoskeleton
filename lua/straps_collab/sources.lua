local M = {}
local uv = vim.uv or vim.loop
local limit = 256 * 1024

local function check(condition, why)
  if not condition then error('goal source: ' .. why, 0) end
end

local function source_path(root, relative)
  check(type(relative) == 'string' and relative ~= '' and not relative:find('[%c\\:]'), 'invalid relative path')
  for part in (relative .. '/'):gmatch('([^/]*)/') do
    check(part ~= '' and part ~= '.' and part ~= '..', 'invalid relative path')
  end
  return (root == '/' and '' or root) .. '/' .. relative
end

local function same_file(a, b)
  return a and b and a.dev == b.dev and a.ino == b.ino
end

local function disk_bytes(path)
  check(uv.fs_realpath(path) == path, 'missing file or symlink')
  local stat = uv.fs_lstat(path)
  check(stat and stat.type == 'file', 'expected a regular file')
  check(stat.size <= limit, 'file exceeds 256 KiB')
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified then
      local name = vim.api.nvim_buf_get_name(buf)
      check(name ~= path and not same_file(stat, uv.fs_stat(name)), 'save the modified buffer first')
    end
  end
  local fd = uv.fs_open(path, 'r', 0)
  check(fd, 'cannot open file')
  local opened = uv.fs_fstat(fd)
  local bytes = same_file(stat, opened) and uv.fs_read(fd, limit + 1, 0)
  uv.fs_close(fd)
  check(bytes and #bytes == stat.size and uv.fs_realpath(path) == path and same_file(stat, uv.fs_lstat(path)), 'file changed during read')
  check(not bytes:find('\0', 1, true), 'file contains a NUL byte')
  return bytes
end

local function policy(reg)
  local ids = {}
  for _, name in ipairs({ 'tool.read_file', 'hook.confirm', 'fn.capability', 'fn.readonly_policy' }) do
    local entry = reg.get(name)
    ids[name] = entry and entry.identity
  end
  for _, entry in ipairs(reg.hook_entries('hook.before_tool')) do ids[entry.name] = entry.identity end
  for _, entry in ipairs(reg.guard_entries()) do ids[entry.name] = entry.identity end
  return ids
end

local function session_reader(ctx)
  local reg = require('straps.registry')
  local buf, cancel, stamp = ctx.bufnr, ctx.cancelled, nil
  local function current(input)
    check(ctx.bufnr == buf and ctx.cancelled == cancel and type(buf) == 'number' and buf > 0 and vim.api.nvim_buf_is_loaded(buf),
      'session changed')
    check(not cancel or not cancel(), 'cancelled')
    local filter = vim.b[buf].straps_tool_filter
    check(type(filter) ~= 'table' or #filter == 0 or vim.tbl_contains(filter, 'read_file'), 'session does not offer read_file')
    check(reg.is_default('tool.read_file'), 'requires the default read_file')
    check(reg.child_permission('read_file', input, ctx), 'session cannot read the file')
    local now = policy(reg)
    check(not stamp or vim.deep_equal(stamp, now), 'read_file permission policy changed')
    stamp = now
  end
  local function confirm(name, input, inner)
    local allowed, why, source = reg.call('hook.confirm', name, input, inner)
    if not allowed then return false, why, source end
    reg.call_hooks('hook.before_tool', name, input, inner)
    return true
  end
  local function read(path, authorized, authorize_only)
    local input = { path = path }
    local inner = setmetatable({ emit = function() end, batch_preview = false }, { __index = ctx })
    current(input)
    if not authorized then
      local allowed, why, _, discard = reg.gate_tool('read_file', input, inner, { confirm = confirm })
      check(allowed, why or 'read_file denied')
      discard('read from disk for goal source digest')
      check(inner.bufnr == buf and inner.cancelled == cancel, 'session changed')
      current(input)
    end
    if authorize_only then return end
    local bytes = disk_bytes(path)
    local result, ok, withheld = reg.after_guards('read_file', input, bytes, true, inner)
    check(ok and not withheld and result == bytes, 'read_file guard withheld or changed the content')
    current(input)
    return bytes
  end
  return function(path, authorized, authorize_only)
    local previous = reg.set_active_scope(buf)
    local ok, result = pcall(read, path, authorized, authorize_only)
    reg.set_active_scope(previous)
    if not ok then error(result, 0) end
    return result
  end
end

function M.reader(ctx)
  local read = ctx == nil and disk_bytes or session_reader(ctx)
  local authorized, denied, sealed = {}, {}, false
  local function digest(root, relative)
    local path = source_path(root, relative)
    if denied[path] then error(denied[path], 0) end
    check(not sealed or authorized[path], 'source path changed after review')
    local bytes = read(path, authorized[path])
    authorized[path] = true
    return vim.fn.sha256(bytes)
  end
  local function authorize(root, relative)
    local path = source_path(root, relative)
    check(not sealed, 'source reader sealed')
    if ctx then
      local ok, why = pcall(read, path, authorized[path], true)
      if not ok then denied[path] = why; return end
    end
    authorized[path] = true
  end
  local function snapshot_reader()
    local recorded = {}
    local function capture(root, relative)
      local path = source_path(root, relative)
      local hash = digest(root, relative)
      check(not recorded[path] or recorded[path] == hash, 'source changed during review')
      recorded[path] = hash
      return hash
    end
    local function verify()
      for path, hash in pairs(recorded) do
        check(vim.fn.sha256(disk_bytes(path)) == hash, 'source changed during review')
      end
    end
    return capture, verify
  end
  return digest, function() sealed = true end, authorize, snapshot_reader
end

return M
