-- Native Neovim 0.11+ LSP configuration for fishc (`vim.lsp.enable("fishc")`).
return {
  cmd = { "fishc", "lsp" },
  filetypes = { "fsh" },
  root_markers = { "fish.toml", ".git" },
}
