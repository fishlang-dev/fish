if vim.g.loaded_fsh then
  return
end
vim.g.loaded_fsh = true

vim.filetype.add({
  extension = {
    fsh = "fsh",
  },
})

if vim.g.fsh_auto_setup ~= false then
  require("fsh").setup()
end
