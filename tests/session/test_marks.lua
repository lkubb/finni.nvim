---@diagnostic disable: need-check-nil, undefined-field
---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
local ex = helpers.ex
---@diagnostic disable-next-line: unused
local eq, ok, no, none, some, contains, match, no_match =
  ex.eq, ex.ok, ex.no, ex.none, ex.some, ex.contains, ex.match, ex.no_match

local sess ---@module "finni.session"

local function reset()
  sess.detach()
  sess.delete("test_session", { silence_errors = true })
end

local T, child = helpers.new_test(nil, {
  hooks = { post_case = reset },
})
sess = child.mod("session")

---@param opts? finni.session.SaveOpts
---@param load_opts? finni.session.LoadOpts
---@param tab? boolean
local function reload(opts, load_opts, tab)
  (tab and sess.save_tab or sess.save)("test_session", opts)
  child.restart()
  sess.load("test_session", load_opts)
  child.wait(function()
    return not child.mod("core.snapshot").is_loading()
  end)
end

T["local_marks"] = function()
  child.cmd("edit tests/files/alpha.txt")
  child.api.nvim_buf_set_mark(0, "m", 1, 2, {})
  child.api.nvim_buf_set_mark(0, "x", 4, 3, {})
  child.cmd("edit tests/files/bravo.txt")
  child.api.nvim_buf_set_mark(0, "m", 3, 1, {})
  child.api.nvim_buf_set_mark(0, "x", 5, 3, {})

  -- Ensure local marks are persisted
  reload({ local_marks = true })
  child.cmd("edit tests/files/alpha.txt")
  none(child.filter_log({ level = "warn" }))
  eq(child.api.nvim_buf_get_mark(0, "m"), { 1, 2 })
  eq(child.api.nvim_buf_get_mark(0, "x"), { 4, 3 })
  child.cmd("edit tests/files/bravo.txt")
  none(child.filter_log({ level = "warn" }))
  eq(child.api.nvim_buf_get_mark(0, "m"), { 3, 1 })
  eq(child.api.nvim_buf_get_mark(0, "x"), { 5, 3 })

  -- Ensure local marks are cleared/overridden
  child.restart()
  child.cmd("edit tests/files/alpha.txt")
  child.api.nvim_buf_set_mark(0, "m", 2, 2, {})
  child.api.nvim_buf_set_mark(0, "y", 3, 2, {})
  sess.load("test_session")
  child.cmd("edit tests/files/alpha.txt")
  none(child.filter_log({ level = "warn" }))
  eq(child.api.nvim_buf_get_mark(0, "m"), { 1, 2 })
  eq(child.api.nvim_buf_get_mark(0, "y"), { 0, 0 })
end

T["global_marks restore does not wipe numbered marks"] = function()
  child.cmd("edit tests/files/alpha.txt")
  child.api.nvim_buf_set_mark(0, "M", 4, 2, {})
  sess.save("test_session", { global_marks = true })
  -- Numbered marks are nvim's own exit-position history ('0 = position at last
  -- exit, shifted on every quit). They are intentionally never saved in a
  -- session, so the restore cleanup must leave them alone.
  -- Inject one via shada (like nvim itself does at startup), which makes it
  -- file-based and thus unaffected by the buffer wipe of the reset load.
  child.lua_func(function()
    local shada = require("finni.util.shada").new()
    shada:add_gmark("5", vim.fn.fnamemodify("tests/files/bravo.txt", ":p"), 6, 1)
    shada:read()
  end)
  local mark = child.api.nvim_get_mark("5", {})
  eq({ mark[1], mark[2] }, { 6, 1 })
  sess.load("test_session")
  mark = child.api.nvim_get_mark("5", {})
  eq({ mark[1], mark[2] }, { 6, 1 })
end

T["global_marks enabled via config are persisted"] = function()
  child.with({ config = { session = { global_marks = true } } }, function(chld)
    chld.cmd("edit tests/files/alpha.txt")
    chld.api.nvim_buf_set_mark(0, "M", 4, 2, {})
    chld.lua_func(function()
      require("finni.session").save("test_session", { notify = false })
    end)
    chld.restart()
    chld.lua_func(function()
      require("finni.session").load("test_session")
    end)
    local mark = chld.api.nvim_get_mark("M", {})
    eq({ mark[1], mark[2] }, { 4, 2 })
    chld.lua_func(function()
      require("finni.session").delete("test_session", { silence_errors = true })
    end)
  end)
end

T["global_marks 'auto' does not force-enable"] = function()
  child.cmd("edit tests/files/alpha.txt")
  child.api.nvim_buf_set_mark(0, "M", 4, 2, {})
  -- "auto" means "defer to the config", whose default leaves global marks disabled
  reload({ global_marks = "auto" })
  eq(child.api.nvim_get_mark("M", {}), { 0, 0, 0, "" })
end

T["global_marks"] = function()
  child.cmd("edit tests/files/alpha.txt")
  child.api.nvim_buf_set_mark(0, "M", 1, 2, {})
  child.api.nvim_buf_set_mark(0, "X", 4, 3, {})

  -- Ensure global marks are persisted
  reload({ global_marks = true })
  none(child.filter_log({ level = "warn" }))
  local mark = child.api.nvim_get_mark("M", {})
  eq(vim.fn.fnamemodify(mark[4], ":t"), "alpha.txt")
  eq({ mark[1], mark[2] }, { 1, 2 })
  mark = child.api.nvim_get_mark("X", {})
  eq(vim.fn.fnamemodify(mark[4], ":t"), "alpha.txt")
  eq({ mark[1], mark[2] }, { 4, 3 })

  -- Ensure global marks are cleared/overridden
  child.restart()
  child.cmd("edit tests/files/alpha.txt")
  child.api.nvim_buf_set_mark(0, "M", 2, 2, {})
  child.api.nvim_buf_set_mark(0, "Y", 3, 2, {})
  vim.uv.sleep(1000) -- need to wait after setting the above marks, otherwise M is reset for some reason
  sess.load("test_session")
  none(child.filter_log({ level = "warn" }))
  mark = child.api.nvim_get_mark("M", {})
  eq({ mark[1], mark[2] }, { 1, 2 })
  eq(vim.fn.fnamemodify(mark[4], ":t"), "alpha.txt")
  eq(child.api.nvim_get_mark("Y", {}), { 0, 0, 0, "" })
end

return T
