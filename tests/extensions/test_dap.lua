---@diagnostic disable: need-check-nil, undefined-field
---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
local ex = helpers.ex
local eq = ex.eq

local sess ---@module "finni.session"

local function reset()
  sess.detach()
  sess.delete("dap", { silence_errors = true })
end

local T, child = helpers.new_test({ config = { extensions = { dap = {} } } }, {
  hooks = { post_case = reset },
})
sess = child.mod("session")

T["breakpoints roundtrip"] = function()
  child.cmd("edit tests/files/alpha.txt")
  child.lua_func(function()
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    require("dap").set_breakpoint()
  end)
  sess.save("dap")
  child.restart()
  sess.load("dap")
  local bps = child.lua_func(function()
    local out = {}
    for bufnr, buf_bps in pairs(require("dap.breakpoints").get()) do
      out[vim.fn.fnamemodify(vim.api.nvim_buf_get_name(bufnr), ":t")] = vim.tbl_map(function(b)
        return b.line
      end, buf_bps)
    end
    return out
  end)
  eq(bps, { ["alpha.txt"] = { 3 } })
end

T["on_post_load restores the window when restoring a breakpoint fails"] = function()
  child.cmd("edit tests/files/alpha.txt")
  local res = child.lua_func(function()
    local orig_buf = vim.api.nvim_get_current_buf()
    ---@diagnostic disable-next-line: duplicate-set-field
    require("dap").set_breakpoint = function()
      error("boom")
    end
    local ok = pcall(require("finni.extensions.dap").on_post_load, {
      breakpoints = {
        ---@diagnostic disable-next-line: missing-fields
        { filename = vim.fn.fnamemodify("tests/files/bravo.txt", ":p"), line = 1 } --[[@as finni.extensions.dap.Breakpoint]],
      },
    })
    return { ok = ok, cur = vim.api.nvim_get_current_buf(), orig = orig_buf }
  end)
  eq(res.ok, false)
  eq(res.cur, res.orig)
end

return T
