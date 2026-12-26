local M = { straps = os.getenv('STRAPS_ROOT') or os.getenv('STRAPS_TEST_RTP'), org = os.getenv('STRAPS_ORG_ROOT') }

M.is_ready = (M.straps or '') ~= '' and (M.org or '') ~= ''

function M.load()
  for _, root in ipairs({ M.straps, M.org }) do
    vim.opt.rtp:prepend(root)
    package.path = root .. '/lua/?.lua;' .. root .. '/lua/?/init.lua;' .. package.path
  end
end

function M.use_folder(path) require('straps-org.config').setup({ notebooks = path }) end

function M.start(name, session) return require('straps-org.share').start({ name = name }, session) end

return M
