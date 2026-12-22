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

T["autosave_enabled saves when detaching"] = function()
  child.cmd("edit LICENSE")
  sess.save("test_session", { attach = true, autosave_enabled = true })
  child.cmd("edit Makefile")
  sess.detach()
  child.restart()
  sess.load("test_session")
  match(child.api.nvim_buf_get_name(0), "Makefile$")
end

T["autosave_enabled saves when force-quitting"] = function()
  child.cmd("edit LICENSE")
  sess.save("test_session", { attach = true, autosave_enabled = true, modified = true })
  child.cmd("edit Makefile")
  child.type_keys("ihello world<Esc>")
  pcall(child.cmd, "qa!")
  child.restart()
  sess.load("test_session")
  match(child.api.nvim_buf_get_name(0), "Makefile$")
  match(child.get_buftext(), "hello world")
end

T["save passes snapshot content options to the session"] = function()
  child.cmd("edit LICENSE")
  sess.save(
    "test_session",
    { attach = true, local_marks = true, jumps = true, changelist = true, search_history = true }
  )
  local info = child.lua_func(function()
    return require("finni.core.session").get_named("test_session"):info()
  end)
  eq(info.local_marks, true)
  eq(info.jumps, true)
  eq(info.changelist, true)
  eq(info.search_history, true)
end

T["autosave preserves snapshot content options"] = function()
  child.cmd("edit LICENSE")
  child.api.nvim_buf_set_mark(0, "m", 3, 2, {})
  sess.save(
    "test_session",
    { attach = true, autosave_enabled = true, local_marks = true, changelist = true }
  )
  -- The detach autosave must honor the content options passed when attaching,
  -- otherwise it overwrites the session file without e.g. the saved marks
  child.cmd("edit Makefile")
  sess.detach()
  child.restart()
  sess.load("test_session")
  child.cmd("edit LICENSE")
  eq(child.api.nvim_buf_get_mark(0, "m"), { 3, 2 })
end

-- Test for :qa with modifications, not yet implemented in finni

-- T["autosave_enabled allows to leave with modifications without bang"] = function()
--   child.cmd("edit LICENSE")
--   sess.save("test_session", { attach = true, autosave_enabled = true, modified = true })
--   child.cmd("edit Makefile")
--   child.type_keys("ihello world<Esc>")
--   local _, msg = pcall(child.cmd, "qa")
--   match(msg or "", "Invalid channel") -- ensure child has quit
--   child.restart()
--   sess.load("test_session")
--   match(child.api.nvim_buf_get_name(0), "Makefile$")
--   match(child.get_buftext(), "hello world")
-- end

return T
