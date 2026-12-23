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
  child.cmd("edit tests/files/alpha.txt")
  sess.save("test_session", { attach = true, autosave_enabled = true })
  child.cmd("edit tests/files/bravo.txt")
  sess.detach()
  child.restart()
  sess.load("test_session")
  match(child.api.nvim_buf_get_name(0), "bravo.txt$")
end

T["autosave_enabled saves when force-quitting"] = function()
  child.cmd("edit tests/files/alpha.txt")
  sess.save("test_session", { attach = true, autosave_enabled = true, modified = true })
  child.cmd("edit tests/files/bravo.txt")
  child.type_keys("ihello world<Esc>")
  pcall(child.cmd, "qa!")
  child.restart()
  sess.load("test_session")
  match(child.api.nvim_buf_get_name(0), "bravo.txt$")
  match(child.get_buftext(), "hello world")
end

T["save passes snapshot content options to the session"] = function()
  child.cmd("edit tests/files/alpha.txt")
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
  child.cmd("edit tests/files/alpha.txt")
  child.api.nvim_buf_set_mark(0, "m", 3, 2, {})
  sess.save(
    "test_session",
    { attach = true, autosave_enabled = true, local_marks = true, changelist = true }
  )
  -- The detach autosave must honor the content options passed when attaching,
  -- otherwise it overwrites the session file without e.g. the saved marks
  child.cmd("edit tests/files/bravo.txt")
  sess.detach()
  child.restart()
  sess.load("test_session")
  child.cmd("edit tests/files/alpha.txt")
  eq(child.api.nvim_buf_get_mark(0, "m"), { 3, 2 })
end

T["unchanged state skips snapshot and shada writes"] = function()
  child.cmd("edit tests/files/alpha.txt")
  child.lua_func(function()
    local util = require("finni.util")
    local orig = util.path.write_atomic
    vim.g._snapshot_writes = 0
    ---@diagnostic disable-next-line: duplicate-set-field
    util.path.write_atomic = function(p, c)
      if p:find("test_session%.json$") then
        vim.g._snapshot_writes = vim.g._snapshot_writes + 1
        local cs = vim.g._snapshot_contents or {}
        cs[#cs + 1] = c
        vim.g._snapshot_contents = cs
      end
      return orig(p, c)
    end
  end)
  local get_shada_mtime = function()
    return child.lua_func(function()
      local util = require("finni.util")
      local _, state_dir =
        util.path.get_session_paths("test_session", require("finni.config").session.dir)
      local stat = assert(vim.uv.fs_stat(util.path.join(state_dir, "shada")))
      return { stat.mtime.sec, stat.mtime.nsec }
    end)
  end
  sess.save("test_session", { attach = true, command_history = true })
  eq(child.g._snapshot_writes, 1)
  local shada_mtime = get_shada_mtime()
  -- Nothing changed: neither file may be rewritten
  sess.save("test_session", { attach = true, command_history = true })
  local contents = child.g._snapshot_contents
  if #contents > 1 then
    -- Surface what changed between the two writes
    eq(contents[2], contents[1])
  end
  eq(child.g._snapshot_writes, 1)
  eq(get_shada_mtime(), shada_mtime)
  -- Changed state is written again
  child.cmd("edit tests/files/bravo.txt")
  child.fn.histadd(":", "echo 'something new'")
  sess.save("test_session", { attach = true, command_history = true })
  eq(child.g._snapshot_writes, 2)
  ex.ne(get_shada_mtime(), shada_mtime)
end

-- Test for :qa with modifications, not yet implemented in finni

-- T["autosave_enabled allows to leave with modifications without bang"] = function()
--   child.cmd("edit tests/files/alpha.txt")
--   sess.save("test_session", { attach = true, autosave_enabled = true, modified = true })
--   child.cmd("edit tests/files/bravo.txt")
--   child.type_keys("ihello world<Esc>")
--   local _, msg = pcall(child.cmd, "qa")
--   match(msg or "", "Invalid channel") -- ensure child has quit
--   child.restart()
--   sess.load("test_session")
--   match(child.api.nvim_buf_get_name(0), "bravo.txt$")
--   match(child.get_buftext(), "hello world")
-- end

return T
