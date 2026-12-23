---@diagnostic disable: need-check-nil, undefined-field
---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
local ex = helpers.ex
---@diagnostic disable-next-line: unused
local eq, ok, no, none, some = ex.eq, ex.ok, ex.no, ex.none, ex.some

local sess ---@module "finni.session"

local function reset()
  sess.detach()
  sess.delete("test_session", { silence_errors = true })
end

local T, child = helpers.new_test(nil, {
  hooks = { post_case = reset },
})
sess = child.mod("session")

T["winfixheight window keeps its height when the layout is scaled"] = function()
  child.o.lines = 20
  child.cmd("edit tests/files/alpha.txt")
  child.fn.setloclist(0, {}, " ", {
    title = "locl",
    items = { { filename = "tests/files/alpha.txt", lnum = 1, text = "x" } },
  })
  child.cmd("lopen")
  child.cmd("wincmd x") -- move the loclist window above its file window
  -- A third window gives nvim a non-fixed window to take space from on resizes
  child.cmd("botright split tests/files/bravo.txt")
  local locwin = child.fn.win_getid(1)
  child.api.nvim_win_set_height(locwin, 5)
  eq(child.fn.getwininfo(locwin)[1].loclist, 1)
  eq(child.api.nvim_win_get_height(locwin), 5)
  eq(child.api.nvim_get_option_value("winfixheight", { win = locwin }), true)

  sess.save("test_session")
  child.restart()
  child.o.lines = 40
  sess.load("test_session")
  child.wait(function()
    return not child.mod("core.snapshot").is_loading()
  end)
  locwin = child.fn.win_getid(1)
  eq(child.fn.getwininfo(locwin)[1].loclist, 1)
  eq(child.api.nvim_get_option_value("winfixheight", { win = locwin }), true)
  -- Fixed-height windows must not be scaled to the new terminal size
  eq(child.api.nvim_win_get_height(locwin), 5)
end

T["tab session saved from another tab restores its layout intact"] = function()
  child.cmd("edit tests/files/bravo.txt") -- lower bufnr than alpha.txt
  child.cmd("split tests/files/alpha.txt") -- top: bravo.txt, bottom: alpha.txt (splitbelow is set)
  sess.save_tab("test_session")
  child.cmd("tabnew")
  child.cmd("edit tests/files/echo.txt")
  sess.save_all() -- saves the attached tab session while another tab is focused
  child.cmd("tabprev")
  local prenames = {}
  for i = 1, 2 do
    local bufnr = child.api.nvim_win_get_buf(child.fn.win_getid(i))
    prenames[i] = vim.fn.fnamemodify(child.api.nvim_buf_get_name(bufnr), ":t")
  end
  eq(prenames, { "bravo.txt", "alpha.txt" })
  child.restart()
  sess.load("test_session")
  child.wait(function()
    return not child.mod("core.snapshot").is_loading()
  end)
  eq(#child.api.nvim_tabpage_list_wins(0), 2)
  local names = {}
  for i = 1, 2 do
    local bufnr = child.api.nvim_win_get_buf(child.fn.win_getid(i))
    names[i] = vim.fn.fnamemodify(child.api.nvim_buf_get_name(bufnr), ":t")
  end
  eq(names, { "bravo.txt", "alpha.txt" })
end

return T
