# Fish Lang for Neovim

Neovim plugin for Fish Lang (`.fsh`): filetype detection, `fishc lsp` setup, tree-sitter parser
registration, and queries for syntax highlighting, indentation, text objects, locals, and folding.

The filetype and tree-sitter language are named `fsh` so they do not conflict with the `fish` shell.

## Requirements

- Neovim 0.10 or newer (0.11+ uses `vim.lsp.config` and `lsp/fishc.lua` natively)
- `fishc` on `PATH` (or configured via `cmd`)
- Optional: [nvim-treesitter](https://github.com/nvim-treesitter/nvim-treesitter) for tree-sitter
  highlighting, indentation, and folding, and
  [nvim-treesitter-textobjects](https://github.com/nvim-treesitter/nvim-treesitter-textobjects) for
  text objects

## Installation

### lazy.nvim

Install directly from a local checkout or from GitHub (setting `dir` or `rtp` to `editors/neovim`):

```lua
{
  dir = "/path/to/fish/editors/neovim",
  ft = { "fsh" },
  config = function()
    require("fsh").setup({
      -- Optional: override the fishc binary
      -- cmd = { "/path/to/fishc", "lsp" },
    })
  end,
}
```

### vim.pack (Neovim 0.12+)

```lua
vim.pack.add({ "https://github.com/fishlang-dev/fish" })
-- Add editors/neovim to runtimepath when using the monorepo directly:
vim.opt.rtp:append(vim.fn.stdpath("data") .. "/site/pack/core/opt/fish/editors/neovim")
```

### Manual / runtimepath

```lua
vim.opt.rtp:append("/path/to/fish/editors/neovim")
```

The plugin auto-configures `.fsh` filetype detection, tree-sitter parser registration, and
`fishc lsp` on startup. Set `vim.g.fsh_auto_setup = false` before loading if you prefer to call
`require("fsh").setup(...)` yourself.

## Tree-sitter parser

After installing the plugin with `nvim-treesitter`, install the `fsh` parser:

```vim
:TSInstall fsh
```

The bundled queries under `queries/fsh/` (`highlights.scm`, `indents.scm`, `textobjects.scm`,
`locals.scm`, `folds.scm`) are picked up automatically from Neovim's runtimepath.
