local M = {}

function M.check()
  vim.health.start("straps_collab")
  local ok, registry = pcall(require, "straps.registry")
  if not ok then
    vim.health.error("Straps is missing from runtimepath")
    return
  end
  if registry.get("tool.collab_start") then vim.health.ok("collaboration tools registered")
  else vim.health.warn("collaboration tools are not registered; run setup()") end
  local models, provider = require("straps_collab").reviewer_models()
  vim.health.info("reviewer provider: " .. (provider or "the session's provider"))
  for _, name in ipairs(provider and { provider } or { "anthropic", "openai", "llamacpp" }) do
    if models[name] == "session" then vim.health.info(name .. " reviewer model: the session's model")
    elseif models[name] then vim.health.ok(name .. " reviewer model: " .. models[name])
    else vim.health.warn("assessment." .. name .. ".model is unset; goal reviews are unavailable with " .. name) end
  end
  vim.health.info("notebook directory: " .. vim.fn.stdpath("data") .. "/straps/collab")
  vim.health.info("orgmode.nvim is optional")
end

return M
