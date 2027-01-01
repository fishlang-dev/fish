local M = {}

local default_opts = {
  cmd = { "fishc", "lsp" },
  filetypes = { "fsh" },
  root_markers = { "fish.toml", ".git" },
  treesitter = {
    enabled = true,
    url = "https://github.com/fishlang-dev/fish",
    branch = "main",
    location = "editors/tree-sitter-fsh",
    files = { "src/parser.c", "src/scanner.c" },
  },
  lsp = {
    enabled = true,
    on_attach = nil,
    capabilities = nil,
    settings = {},
  },
}

local function merge_opts(opts)
  return vim.tbl_deep_extend("force", {}, default_opts, opts or {})
end

local function register_treesitter(ts_opts)
  if not ts_opts.enabled then
    return
  end

  local ok_parsers, parsers = pcall(require, "nvim-treesitter.parsers")
  if not ok_parsers then
    return
  end

  local install_info = {
    url = ts_opts.url,
    branch = ts_opts.branch,
    location = ts_opts.location,
    files = ts_opts.files,
  }

  -- Classic nvim-treesitter API (`master` branch)
  if type(parsers.get_parser_configs) == "function" then
    local configs = parsers.get_parser_configs()
    configs.fsh = {
      install_info = install_info,
      filetype = "fsh",
    }
    return
  end

  -- Rewritten nvim-treesitter API (`main` branch)
  if type(parsers) == "table" then
    parsers.fsh = {
      install_info = install_info,
      tier = 3,
    }
  end
end

local function setup_lsp(opts)
  if not opts.lsp.enabled then
    return
  end

  local config = {
    cmd = opts.cmd,
    filetypes = opts.filetypes,
    root_markers = opts.root_markers,
    settings = opts.lsp.settings,
  }
  if opts.lsp.on_attach then
    config.on_attach = opts.lsp.on_attach
  end
  if opts.lsp.capabilities then
    config.capabilities = opts.lsp.capabilities
  end

  -- Neovim 0.11+ native LSP config API
  if vim.lsp and type(vim.lsp.config) == "table" and type(vim.lsp.enable) == "function" then
    vim.lsp.config.fishc = config
    vim.lsp.enable("fishc")
    return
  end

  -- Fallback for Neovim 0.10 with nvim-lspconfig
  local ok_lspconfig, lspconfig = pcall(require, "lspconfig")
  local ok_configs, configs = pcall(require, "lspconfig.configs")
  if ok_lspconfig and ok_configs then
    local util = require("lspconfig.util")
    if not configs.fishc then
      configs.fishc = {
        default_config = {
          cmd = opts.cmd,
          filetypes = opts.filetypes,
          root_dir = util.root_pattern(unpack(opts.root_markers)),
          single_file_support = true,
        },
      }
    end
    lspconfig.fishc.setup({
      cmd = opts.cmd,
      filetypes = opts.filetypes,
      on_attach = opts.lsp.on_attach,
      capabilities = opts.lsp.capabilities,
      settings = opts.lsp.settings,
    })
    return
  end

  -- Zero-dependency fallback via vim.lsp.start on FileType
  local group = vim.api.nvim_create_augroup("fsh_lsp", { clear = true })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = opts.filetypes,
    callback = function(ev)
      local root_dir = vim.fs.root(ev.buf, opts.root_markers) or vim.fn.getcwd()
      vim.lsp.start({
        name = "fishc",
        cmd = opts.cmd,
        root_dir = root_dir,
        capabilities = opts.lsp.capabilities,
        on_attach = opts.lsp.on_attach,
        settings = opts.lsp.settings,
      })
    end,
  })
end

function M.setup(opts)
  local merged = merge_opts(opts)

  vim.filetype.add({
    extension = {
      fsh = "fsh",
    },
  })

  register_treesitter(merged.treesitter)
  setup_lsp(merged)
end

return M
