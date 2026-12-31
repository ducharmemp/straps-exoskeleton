local M = {}
local uv = vim.uv or vim.loop
local sources = require('straps_collab.sources')

local sections = {
  ['* Scope and exclusions'] = 'scope', ['* Requirements'] = 'requirement',
  ['* Checks'] = 'check', ['* Sources'] = 'source', ['* Evidence references'] = 'evidence',
}

local function revision(fields)
  local encoded = {}
  for i, text in ipairs(fields) do encoded[i] = #text .. ':' .. text end
  return vim.fn.sha256(table.concat(encoded))
end

local header_problems = {
  { 'duplicate_title', 'the notebook has more than one #+TITLE: line' },
  { 'duplicate_project', 'the notebook has more than one #+PROJECT: line' },
  { 'project_directory', '#+PROJECT: must hold a canonical absolute project directory' },
  { 'title', 'the notebook needs a nonblank #+TITLE: line, with TITLE in upper case' },
  { 'project', 'the notebook needs a #+PROJECT: line, with PROJECT in upper case' },
}

local function parse(lines)
  local goal = { scope = {}, rows = {}, order = {}, errors = {}, header = {} }
  local seen, section = {}, nil
  local paths = {}
  local function problem(n, message)
    table.insert(goal.errors, ('line %d: %s'):format(n, message))
  end
  for n, line in ipairs(lines) do
    if line:match('^#%+TITLE:') then
      if goal.title then
        problem(n, 'duplicate title')
        goal.header.duplicate_title = true
      end
      goal.title = vim.trim(line:sub(9))
    elseif line:match('^#%+PROJECT:') then
      if goal.root then
        problem(n, 'duplicate project')
        goal.header.duplicate_project = true
      end
      local root = line:match('^#%+PROJECT: *(.*)$')
      local stat = root:sub(1, 1) == '/' and not root:find('%c') and uv.fs_realpath(root) == root and uv.fs_stat(root)
      if not stat or stat.type ~= 'directory' then
        problem(n, 'expected a canonical absolute project directory')
        goal.header.project_directory = true
      end
      goal.root = root
    elseif line:match('^%*%s') then
      section = sections[line]
      if section then
        if seen[section] then problem(n, 'duplicate ' .. line) end
        seen[section] = true
      end
    elseif section == 'scope' then
      table.insert(goal.scope, line)
    elseif section and line:find('%S') then
      local id, text = line:match('^%- (R[1-9]%d*):(.*)$')
      local stamp
      if not id and section == 'evidence' then
        id, stamp, text = line:match('^%- (R[1-9]%d*)@([0-9a-f]+):(.*)$')
      end
      if not id or (stamp and #stamp ~= 64) then
        problem(n, 'malformed ' .. section .. ' row or continuation')
      else
        local row = goal.rows[id]
        if not row then
          row = { id = id, refs = {}, sources = {} }
          goal.rows[id] = row
          table.insert(goal.order, row)
        end
        text = vim.trim(text)
        if section == 'evidence' then
          if text == '' then problem(n, id .. ': blank reference')
          else table.insert(row.refs, { line = n, stamp = stamp, text = text }) end
        elseif section == 'source' then
          if text == '' then problem(n, id .. ': blank source')
          elseif row.sources[text] then problem(n, id .. ': duplicate source')
          else
            row.sources[text] = true
            paths[text] = true
          end
        elseif row[section] then
          problem(n, id .. ': duplicate ' .. section)
        else
          row[section] = text
        end
      end
    end
  end
  if not goal.title or goal.title == '' then
    table.insert(goal.errors, 'missing or blank title')
    goal.header.title = true
  end
  goal.header.project = goal.root == nil
  if not seen.scope then table.insert(goal.errors, 'missing * Scope and exclusions') end
  if not seen.requirement then table.insert(goal.errors, 'missing * Requirements') end
  if not seen.check then table.insert(goal.errors, 'missing * Checks') end
  if vim.tbl_count(paths) > 32 then table.insert(goal.errors, 'more than 32 distinct source paths') end
  if #goal.order == 0 then table.insert(goal.errors, 'no requirement IDs') end
  return goal
end

function M.header(lines)
  local goal = parse(lines)
  for _, problem in ipairs(header_problems) do
    if goal.header[problem[1]] then return goal.title, goal.root, { key = problem[1], message = problem[2] } end
  end
  return goal.title, goal.root
end

function M.authorize(lines, selected, authorize, outcome, project)
  local goal = parse(lines)
  if outcome then
    assert(goal.title == outcome and goal.root == project and project and vim.uv.fs_realpath(project) == project,
      'goal outcome or project changed')
  end
  if not goal.root or #goal.errors > 0 then return end
  local seen = {}
  for _, row in ipairs(goal.order) do
    if (selected == nil or selected == row.id) and row.requirement and row.requirement ~= '' and row.check and row.check ~= '' then
      for _, path in ipairs(vim.tbl_keys(row.sources)) do
        if not seen[path] then
          seen[path] = true
          pcall(authorize, goal.root, path)
        end
      end
    end
  end
end
local function current_revision(goal, row, read, cache)
  local fields = { row.id, goal.title, goal.scope, row.requirement, row.check, goal.root }
  local paths = vim.tbl_keys(row.sources)
  table.sort(paths)
  for _, path in ipairs(paths) do
    if not goal.root then return nil, 'missing #+PROJECT:' end
    if not cache[path] then cache[path] = { pcall(read, goal.root, path) } end
    local ok, digest = unpack(cache[path])
    if not ok then return nil, tostring(digest) end
    table.insert(fields, path)
    table.insert(fields, digest)
  end
  return revision(fields)
end

local function assess(lines, selected, read)
  local goal = parse(lines)
  local cache = {}
  if read == nil then read = sources.reader(nil) end
  goal.scope = #goal.scope > 0 and table.concat(goal.scope, '\n') .. '\n' or ''
  for _, row in ipairs(goal.order) do
    if #goal.errors == 0 and (not selected or selected == row.id)
      and row.requirement and row.requirement ~= '' and row.check and row.check ~= '' then
      row.current, row.unavailable = current_revision(goal, row, read, cache)
    end
    for _, ref in ipairs(row.refs) do
      if not row.requirement then ref.state = 'orphan'
      elseif not row.current then ref.state = 'unassessed'
      elseif not ref.stamp then ref.state = 'unstamped'
      elseif ref.stamp == row.current then ref.state = 'matching'
      else ref.state = 'stale' end
    end
  end
  return goal
end

function M.snapshot(lines, read)
  local goal = assess(lines, nil, read)
  local result = { title = goal.title, project = goal.root, scope = goal.scope, requirements = {}, incomplete = goal.errors[1] }
  if #goal.order == 0 then result.incomplete = result.incomplete or 'add requirements and checks' end
  for _, row in ipairs(goal.order) do
    if row.unavailable then error('collab_goal_finish: ' .. row.id .. ': sources unavailable: ' .. row.unavailable, 0) end
    if not row.current then result.incomplete = result.incomplete or 'incomplete requirement or check for ' .. row.id end
    table.insert(result.requirements, { id = row.id, requirement = row.requirement, check = row.check, revision = row.current })
  end
  return result
end

function M.review_packet(lines, id, read)
  assert(type(id) == 'string' and id:match('^R[1-9]%d*$'), 'collab_goal_review: expected an ID such as R1')
  local goal = assess(lines, id, read)
  if #goal.errors > 0 then error('collab_goal_review: ' .. goal.errors[1], 0) end
  local row = assert(goal.rows[id], 'collab_goal_review: unknown ID ' .. id)
  if row.unavailable then error('collab_goal_review: ' .. id .. ': sources unavailable: ' .. row.unavailable, 0) end
  assert(row.current, 'collab_goal_review: incomplete requirement or check for ' .. id)
  local result = {
    id = id, title = goal.title, scope = goal.scope, requirement = row.requirement, check = row.check,
    revision = row.current, evidence = {}, stale = 0, unstamped = 0,
  }
  for _, ref in ipairs(row.refs) do
    if ref.state == 'matching' then
      table.insert(result.evidence, { line = ref.line, text = ref.text })
    else
      result[ref.state] = result[ref.state] + 1
    end
  end
  return result, goal.root
end

function M.review(lines, id, read)
  local result = M.review_packet(lines, id, read)
  return vim.json.encode(result)
end

function M.status(lines, read)
  local goal = assess(lines, nil, read)
  local out = { 'A match does not verify execution, results or changes to unlisted sources.' }
  vim.list_extend(out, goal.errors)
  for _, row in ipairs(goal.order) do
    local id = row.id
    if not row.requirement and row.check then table.insert(out, id .. ': orphan check') end
    if not row.requirement or row.requirement == '' then table.insert(out, id .. ': incomplete requirement') end
    if not row.check or row.check == '' then table.insert(out, id .. ': incomplete check') end
    if not next(row.sources) then table.insert(out, id .. ': sources untracked') end
    if row.unavailable then table.insert(out, id .. ': sources unavailable: ' .. row.unavailable) end
    if row.current then table.insert(out, id .. '@' .. row.current) end
    if #row.refs == 0 then table.insert(out, id .. ': missing evidence') end
    for _, ref in ipairs(row.refs) do
      table.insert(out, ('%s line %d: %s: %s'):format(id, ref.line, ref.state, ref.text))
    end
  end
  return table.concat(out, '\n')
end

return M
