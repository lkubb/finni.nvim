---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
local ex = helpers.ex
local eq = ex.eq

local T, child = helpers.new_test({ setup = true })
local opts = child.mod("util.opts")

T["option scope lookups are memoized"] = function()
  child.lua_func(function()
    vim.g._scope_calls = 0
    local orig = vim.api.nvim_get_option_info2
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.api.nvim_get_option_info2 = function(...)
      vim.g._scope_calls = vim.g._scope_calls + 1
      return orig(...)
    end
  end)
  local optlist = { "hlsearch", "winfixheight", "shiftwidth" }
  local globals = opts.get_global(optlist)
  eq(globals, { hlsearch = true })
  eq(child.g._scope_calls, 3)
  eq(opts.get_win(child.api.nvim_get_current_win(), optlist), { winfixheight = false })
  eq(opts.get_buf(0, optlist), { shiftwidth = 8 })
  opts.restore_global(globals)
  opts.restore_win(child.api.nvim_get_current_win(), { winfixheight = false })
  opts.restore_buf(0, { shiftwidth = 8 })
  eq(child.g._scope_calls, 3)
end

return T
