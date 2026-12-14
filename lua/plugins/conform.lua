local rumdl_args = {
  -- enable markdown table formatting
  "--config",
  "MD060.enabled=true",
  -- don't format URLs as <https://example.com>
  "--config",
  "MD034.enabled=false",
}

-- prettierd for projects configured for prettier, oxfmt otherwise
local function prettier_or_oxfmt()
  return { "prettierd_project", "oxfmt", stop_after_first = true }
end

---@type LazySpec
return {
  {
    "stevearc/conform.nvim",
    event = { "BufWritePre" },
    cmd = { "ConformInfo" },
    opts = {
      formatters_by_ft = {
        -- external
        -- keep-sorted start
        bp = { "bpfmt" },
        d2 = { "d2" },
        fennel = { "fnlfmt" },
        fish = { "fish_indent" },
        java = { "google-java-format" },
        just = { "just" },
        nix = { "nixfmt" },
        -- keep-sorted end

        -- mason
        -- keep-sorted start
        css = prettier_or_oxfmt(),
        graphql = prettier_or_oxfmt(),
        html = prettier_or_oxfmt(),
        javascript = prettier_or_oxfmt(),
        javascriptreact = prettier_or_oxfmt(),
        json = prettier_or_oxfmt(),
        json5 = prettier_or_oxfmt(),
        jsonc = prettier_or_oxfmt(),
        kdl = { "kdlfmt" },
        less = prettier_or_oxfmt(),
        lua = { "stylua" },
        markdown = { "rumdl" },
        mdx = { "prettierd" },
        python = { "ruff_organize_imports", "ruff_format" },
        scss = prettier_or_oxfmt(),
        svelte = { "prettierd" },
        typescript = prettier_or_oxfmt(),
        typescriptreact = prettier_or_oxfmt(),
        typst = { "typstyle" },
        vue = prettier_or_oxfmt(),
        yaml = prettier_or_oxfmt(),
        -- keep-sorted end

        -- other
        ["_"] = { lsp_format = "last" },
        ["*"] = { "keep-sorted" },
      },

      formatters = {
        -- keep-sorted start group_start_regex=['.+ = function\(\)', '.+ = \{'] by_regex=\w+
        bpfmt = function()
          if vim.env.ANDROID_BUILD_TOP then
            return {
              command = ("%s/prebuilts/build-tools/linux-x86/bin/bpfmt"):format(
                vim.env.ANDROID_BUILD_TOP
              ),
            }
          else
            return {}
          end
        end,
        ["google-java-format"] = function()
          if vim.env.ANDROID_BUILD_TOP then
            return { prepend_args = { "--aosp" } }
          else
            return {}
          end
        end,
        oxfmt = {
          -- without a project config, use the global default from nix-config
          prepend_args = function(self, ctx)
            if self:cwd(ctx) then
              return {}
            end
            local default_config = vim.fs.joinpath(
              vim.env.XDG_CONFIG_HOME or vim.fs.normalize("~/.config"),
              "oxfmt/oxfmtrc.json"
            )
            if vim.uv.fs_stat(default_config) then
              return { "-c", default_config }
            end
            return {}
          end,
        },
        prettierd_project = {
          inherit = "prettierd",
          -- only run when a prettier config is found
          require_cwd = true,
        },
        rumdl = {
          prepend_args = rumdl_args,
        },
        rumdl_enforce_line_length = {
          inherit = "rumdl",
          prepend_args = function(_, ctx)
            local args = vim.deepcopy(rumdl_args)
            vim.list_extend(args, {
              "--config",
              "MD013.line-length="
                .. (vim.b[ctx.buf].rumdl_line_length or "80"),
              "--config",
              "MD013.reflow=true",
            })
            return args
          end,
        },
        -- keep-sorted end
      },

      format_after_save = function(bufnr)
        if vim.g.DisableAutoFormat or vim.b[bufnr].DisableAutoFormat then
          return
        end
        local file_path = vim.api.nvim_buf_get_name(bufnr)
        local file_name = vim.fs.basename(file_path)
        if file_name == "lazy-lock.json" then
          return
        end
        return {}
      end,
    },

    init = function()
      vim.api.nvim_create_user_command("FormatDisable", function(args)
        if args.bang then
          -- FormatDisable! will disable formatting just for this buffer
          vim.b.DisableAutoFormat = true
        else
          vim.g.DisableAutoFormat = true
        end
      end, {
        desc = "Disable autoformat on save",
        bang = true,
      })
      vim.api.nvim_create_user_command("FormatEnable", function()
        vim.b.DisableAutoFormat = false
        vim.g.DisableAutoFormat = false
      end, {
        desc = "Re-enable autoformat on save",
      })

      vim.api.nvim_create_user_command("Format", function(args)
        local range = nil
        if args.count ~= -1 then
          local end_line =
            vim.api.nvim_buf_get_lines(0, args.line2 - 1, args.line2, true)[1]
          range = {
            start = { args.line1, 0 },
            ["end"] = { args.line2, end_line:len() },
          }
        end
        require("conform").format({
          async = true,
          range = range,
        })
      end, { range = true })

      vim.api.nvim_create_user_command("RumdlEnforceLineLength", function(opts)
        if opts.args ~= "" and not opts.args:match("^[1-9]%d*$") then
          vim.notify(
            "Line length must be a positive integer",
            vim.log.levels.ERROR
          )
          return
        end

        local line_length = opts.args ~= "" and opts.args or "80"
        vim.b.rumdl_line_length = line_length
        require("conform").format({
          formatters = { "rumdl_enforce_line_length" },
          async = true,
        })
      end, {
        nargs = "?",
        desc = "Format Markdown with rumdl line length enforcement",
      })

      vim.cmd.cabbrev("F", "Format")
    end,
  },

  {
    "williamboman/mason.nvim",
    opts = {
      ensure_installed = {
        "google-java-format",
        "kdlfmt",
        "oxfmt",
        "prettierd",
        "ruff",
        "rumdl",
        "stylua",
        "typstyle",
      },
    },
    opts_extend = { "ensure_installed" },
  },
}
