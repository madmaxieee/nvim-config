local M = {}

local utils = require("utils")
local map = utils.safe_keymap_set
local lsp_utils = require("plugins.lsp.utils")
local set_keymaps = require("plugins.lsp.keymaps").set_keymaps

local no_lsp_filetype = {
  ["toggleterm"] = true,
  ["help"] = true,
  ["log"] = true,
  -- from snacks bigfile
  ["bigfile"] = true,
}
-- disable lsp for certain filetypes and in diff mode
---@param client vim.lsp.Client
---@param bufnr number
local function lsp_buf_should_enable(client, bufnr)
  if vim.wo.diff then
    return false
  end
  if no_lsp_filetype[vim.bo[bufnr].filetype] then
    return false
  end
  if not lsp_utils.lsp_should_enable(client.name) then
    return false
  end
  -- lsp specific disable rules
  if client.name == "typos_lsp" then
    if vim.o.readonly or vim.bo[bufnr].filetype == "oil" then
      return false
    end
  end
  return true
end

---@param client vim.lsp.Client
---@param bufnr number
function M.on_attach(client, bufnr)
  set_keymaps(bufnr)

  if client:supports_method("textDocument/inlayHint", bufnr) then
    vim.lsp.inlay_hint.enable(true, { bufnr = bufnr })
  end

  if client:supports_method("textDocument/inlineCompletion", bufnr) then
    vim.lsp.inline_completion.enable(true)
    map("i", "<A-l>", function()
      vim.lsp.inline_completion.get()
    end, { buffer = bufnr, desc = "Accept inline completion" })
  end
end

function M.on_detach(client, bufnr)
  local clients = vim.lsp.get_clients({ bufnr = bufnr })
  if client:supports_method("textDocument/inlineCompletion") then
    vim.lsp.inline_completion.enable(false, { bufnr = bufnr })
    for _, other_client in ipairs(clients) do
      if
        other_client.id ~= client.id
        and other_client:supports_method("textDocument/inlineCompletion")
      then
        vim.lsp.inline_completion.enable(true, { bufnr = bufnr })
        break
      end
    end
  end
end

---@param opts {servers:string[]}
function M.init(opts)
  local servers = opts.servers

  -- do normal on attach/detach work
  vim.api.nvim_create_autocmd("LspAttach", {
    group = vim.api.nvim_create_augroup("lsp.attach", {}),
    callback = function(args)
      local bufnr = args.buf
      local client_id = args.data.client_id
      local client = vim.lsp.get_client_by_id(client_id)
      assert(client)
      M.on_attach(client, bufnr)
    end,
  })
  vim.api.nvim_create_autocmd("LspDetach", {
    group = vim.api.nvim_create_augroup("lsp.detach", {}),
    callback = function(args)
      local bufnr = args.buf
      local client_id = args.data.client_id
      M.on_detach(vim.lsp.get_client_by_id(client_id), bufnr)
    end,
  })

  -- detach lsps from current buffer
  vim.api.nvim_create_user_command("DetachLsp", function()
    vim.diagnostic.reset(nil, 0)
    local clients = vim.lsp.get_clients({ bufnr = 0 })
    vim.schedule(function()
      for _, client in ipairs(clients) do
        vim.lsp.buf_detach_client(0, client.id)
      end
    end)
  end, {})

  -- disable lsp servers per buffer under some conditions
  vim.api.nvim_create_autocmd("LspAttach", {
    group = vim.api.nvim_create_augroup("lsp.disable.buffer", {}),
    callback = function(args)
      local bufnr = args.buf
      local client_id = args.data.client_id
      local client = vim.lsp.get_client_by_id(client_id)
      assert(client)
      if not lsp_buf_should_enable(client, bufnr) then
        vim.schedule(function()
          vim.lsp.buf_detach_client(bufnr, client_id)
          vim.diagnostic.reset(nil, bufnr)
        end)
        return
      end
    end,
  })

  -- enable/disable lsp servers per project with global variable
  vim.api.nvim_create_user_command("LspEnable", function(args)
    if not vim.tbl_contains(servers, args.args) then
      vim.notify(
        ("Unknown LSP server: %s"):format(args.args),
        vim.log.levels.ERROR
      )
      return
    end
    lsp_utils.lsp_enable(args.args)
  end, {
    nargs = 1,
    complete = function()
      return servers
    end,
  })

  vim.api.nvim_create_user_command("LspDisable", function(args)
    if not vim.tbl_contains(servers, args.args) then
      vim.notify(
        ("Unknown LSP server: %s"):format(args.args),
        vim.log.levels.ERROR
      )
      return
    end
    lsp_utils.lsp_disable(args.args)
  end, {
    nargs = 1,
    complete = function()
      return servers
    end,
  })

  vim.api.nvim_create_user_command("CopilotEnable", function()
    lsp_utils.lsp_enable("copilot")
  end, {})

  vim.api.nvim_create_user_command("CopilotDisable", function()
    lsp_utils.lsp_disable("copilot")
  end, {})

  vim.api.nvim_create_autocmd("SessionLoadPost", {
    group = vim.api.nvim_create_augroup("lsp.disable.project", {}),
    callback = function()
      for _, lsp in ipairs(servers) do
        if lsp_utils.lsp_should_enable(lsp) then
          if not vim.lsp.is_enabled(lsp) then
            lsp_utils.lsp_enable(lsp)
          end
        else
          lsp_utils.lsp_disable(lsp)
        end
      end
      vim.diagnostic.reset(nil, 0)
    end,
  })
end

---@alias ServerConfig vim.lsp.Config | fun(): vim.lsp.Config
---@param opts {servers:string[], server_configs:table<string, ServerConfig>}
function M.setup(opts)
  local servers = opts.servers
  local server_configs = opts.server_configs
  local capabilities = require("blink.cmp").get_lsp_capabilities()
  ---@diagnostic disable-next-line: inject-field
  capabilities.offsetEncoding = { "utf-16" }
  vim.lsp.config("*", {
    capabilities = capabilities,
    handlers = {
      ["textDocument/inlayHint"] = lsp_utils.make_inlay_hint_truncator(60),
    },
  })
  for lsp, config in pairs(server_configs) do
    if type(config) == "function" then
      config = config()
    end
    vim.lsp.config(lsp, config)
  end
  -- this reads the default values, since session is likely not loaded yet
  vim.lsp.enable(vim.tbl_filter(lsp_utils.lsp_should_enable, servers))
end

return M
