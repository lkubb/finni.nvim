---@diagnostic disable: need-check-nil, undefined-field
---@using finni.tests
local util = require("finni.util")

---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
local ex = helpers.ex
---@diagnostic disable-next-line: unused
local eq, ok, no, none, some, match = ex.eq, ex.ok, ex.no, ex.none, ex.some, ex.match

local T, child = helpers.new_test()
local sess = child.mod("session")

--- Resolve the session paths through the actual helper (layout-agnostic).
---@param name string
---@return string session_file
---@return string state_dir
---@return string context_dir
local function session_paths(name)
  local paths = child.lua_func(function(n)
    return { require("finni.util").path.get_session_paths(n, "session") }
  end, name)
  return paths[1], paths[2], paths[3]
end

---@param path string
---@param content string
local function write_marker(path, content)
  util.path.write_file(path, content)
end

T["deleting a session named __state leaves shared data intact"] = function()
  -- Another session whose data must survive
  child.cmd("edit tests/files/alpha.txt")
  sess.save("other_session", { attach = false, notify = false })
  local other_file = session_paths("other_session")
  ok(util.path.exists(other_file))
  -- Extensions/hooks may store shared data in the context dir
  local _, _, context_dir = session_paths("whatever")
  local marker = vim.fs.joinpath(context_dir, "shared_marker")
  write_marker(marker, "precious shared data")
  -- A session named like the (former) shared dir, with state on disk
  child.cmd("edit tests/files/bravo.txt")
  child.type_keys({ "i", "unsaved<Esc>" })
  sess.save("__state", { attach = false, notify = false, modified = true })
  sess.delete("__state", { notify = false })
  -- Deleting it must not take the shared data or other sessions with it
  ok(util.path.exists(marker))
  ok(util.path.exists(other_file))
  sess.delete("other_session", { silence_errors = true, notify = false })
end

T["legacy layout is migrated on first access"] = function()
  -- Create a session with state through the current code...
  child.cmd("edit tests/files/alpha.txt")
  child.type_keys({ "i", "unsaved change<Esc>" })
  sess.save("legacy", { attach = false, notify = false, modified = true })
  local session_file, state_dir, context_dir = session_paths("legacy")
  local dir = vim.fs.dirname(session_file)
  ok(util.path.exists(vim.fs.joinpath(state_dir, "modified_buffers")))
  -- ...then rearrange it on disk into the legacy flat layout
  assert(os.rename(state_dir, vim.fs.joinpath(dir, "legacy")))
  util.path.rmdir(vim.fs.joinpath(dir, ".state"), { recursive = true })
  util.path.rmdir(vim.fs.joinpath(dir, ".context"), { recursive = true })
  write_marker(vim.fs.joinpath(dir, "__state", "shared_marker"), "shared")

  -- A fresh instance migrates the dir on first access and loads the session intact
  child.restart()
  sess.load("legacy")
  match(child.get_buftext(), "unsaved change")
  ok(util.path.exists(vim.fs.joinpath(state_dir, "modified_buffers")))
  no(util.path.exists(vim.fs.joinpath(dir, "legacy")))
  ok(util.path.exists(vim.fs.joinpath(context_dir, "shared_marker")))
  no(util.path.exists(vim.fs.joinpath(dir, "__state")))
  sess.delete("legacy", { silence_errors = true, notify = false })
end

return T
