local T = MiniTest.new_set()
local eq = MiniTest.expect.equality

T["al buffers get line comments for gcc"] = function()
  vim.cmd("filetype plugin on")
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(buf)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "    Message('x');" })
  vim.bo[buf].filetype = "al"
  eq(vim.bo[buf].commentstring, "// %s")
  vim.cmd("normal gcc")
  eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "    // Message('x');" })
end

return T
