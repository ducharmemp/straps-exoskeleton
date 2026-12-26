local M = {}

function M.check()
  vim.health.start("straps_collab")
  local ok, registry = pcall(require, "straps.registry")
  if not ok then
    vim.health.error("Straps is missing from runtimepath")
    return
  end
  local found, org = pcall(require, "straps-org")
  if not found then vim.health.error("straps-org is missing from runtimepath; notebooks and goals need it")
  elseif not org.ensure then vim.health.error("straps-org is too old; update it") end
  if registry.get("tool.collab_goal_status") then vim.health.ok("goal tools registered")
  else vim.health.warn("goal tools are not registered; run setup()") end
  local notebooks, renaming = require("straps_collab.collab").problems()
  if notebooks then vim.health.error(notebooks)
  elseif registry.get("tool.org_start") then vim.health.ok("notebook tools registered")
  else vim.health.warn("notebook tools are not registered; run setup()") end
  if renaming then vim.health.warn(renaming) end
  local models, provider = require("straps_collab").reviewer_models()
  vim.health.info("reviewer provider: " .. (provider or "the session's provider"))
  for _, name in ipairs(provider and { provider } or { "anthropic", "openai", "llamacpp" }) do
    if models[name] == "session" then vim.health.info(name .. " reviewer model: the session's model")
    elseif models[name] then vim.health.ok(name .. " reviewer model: " .. models[name])
    else vim.health.warn("assessment." .. name .. ".model is unset; goal reviews are unavailable with " .. name) end
  end
  if found then vim.health.info("notebook directory: " .. require("straps-org.share").root()) end
  if found and org.other_plugin and org.other_plugin() then
    vim.health.warn("orgmode.nvim is installed. It and straps-org both act on Org files", { "Remove orgmode.nvim, then restart" })
  end
end

return M
