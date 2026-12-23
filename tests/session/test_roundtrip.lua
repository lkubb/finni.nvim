---@diagnostic disable: need-check-nil, undefined-field
---@using finni.tests
local util = require("finni.util")

---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
---@type finni.tests.fixtures
local fixtures = dofile("tests/fixtures.lua")
local ex = helpers.ex
---@diagnostic disable-next-line: unused
local eq, ok, no, none, some = ex.eq, ex.ok, ex.no, ex.none, ex.some

local T, child = helpers.new_test()
local sess = child.mod("session")
local snapshot = child.mod("core.snapshot")

local SAVE_OPTS =
  { modified = true, local_marks = true, changelist = true, jumps = true, attach = false }

--- Hash all modified-buffer cache files in a state dir by file name.
---@param state_dir string
---@return table<string, string> hashes
local function hash_caches(state_dir)
  local hashes = {}
  for _, f in ipairs(vim.fn.glob(vim.fs.joinpath(state_dir, "modified_buffers", "*"), true, true)) do
    local fh = assert(io.open(f, "rb"))
    -- Undo caches are binary. On nvim <0.12, the Lua->VimL bridge turns
    -- NUL-containing strings into Blobs, which sha256() rejects (E976) -
    -- base64 first to keep it a plain string.
    hashes[vim.fn.fnamemodify(f, ":t")] = vim.fn.sha256(vim.base64.encode(fh:read("*a")))
    fh:close()
  end
  return hashes
end

---@param session_file string
---@return finni.core.Snapshot
local function read_session(session_file)
  return vim.json.decode(assert(util.path.read_file(session_file)))
end

--- Remove fields that are expected to differ between save cycles.
---@param ss finni.core.Snapshot
---@param node any Window layout tree node
local function normalize_win(ss, node)
  if type(node) ~= "table" then
    return
  end
  if node.bufname ~= nil then
    -- Jumplist entries reference buflist indices, whose order is normalized below
    if node.jumps then
      for _, jump in ipairs(node.jumps[1]) do
        jump[1] = ss.buflist[jump[1]] or jump[1]
      end
    end
    -- The alt field is an index into buflist, whose order is normalized below
    if type(node.alt) == "number" then
      node.alt = ss.buflist[node.alt]
    end
    return
  end
  for _, sub in ipairs(node) do
    normalize_win(ss, sub)
  end
end

--- Normalize fields that are expected to differ between save cycles:
--- - Buffer re-creation order after a restore does not match the original
---   bufnr order (eager window buffers and force-restored alternate buffers
---   are created before deferred hidden ones), so the buffers/buflist arrays
---   are sorted and index references resolved to names. The order itself
---   carries no meaning.
---@param ss finni.core.Snapshot
---@return finni.core.Snapshot ss Same table, mutated
local function strip_expected_diffs(ss)
  for _, tab in ipairs(ss.tabs or {}) do
    normalize_win(ss, tab.wins)
  end
  table.sort(ss.buffers, function(a, b)
    if a.name ~= b.name then
      return a.name < b.name
    end
    return a.uuid < b.uuid
  end)
  table.sort(ss.buflist)
  return ss
end

--- Collect differing paths between two nested tables for readable failure output.
---@param a any
---@param b any
---@param path? string
---@param acc? table<string, {first: any, second: any}>
---@return table<string, {first: any, second: any}> diff
local function tbl_diff(a, b, path, acc)
  path = path or ""
  acc = acc or {}
  if type(a) ~= "table" or type(b) ~= "table" then
    if not vim.deep_equal(a, b) then
      acc[path] = { first = a, second = b }
    end
    return acc
  end
  local keys = {}
  for k in pairs(a) do
    keys[k] = true
  end
  for k in pairs(b) do
    keys[k] = true
  end
  for k in pairs(keys) do
    tbl_diff(a[k], b[k], ("%s.%s"):format(path, k), acc)
  end
  return acc
end

--- Build an intricate state: an unmodified visible buffer plus hidden buffers
--- in various states (marks + changelist, modified named, modified unnamed, unloaded).
---@param chld Child
---@param files {visible: string, marks: string, modified: string, unloaded: string}
local function build_state(chld, files)
  chld.go.hidden = true
  -- Hidden buffer with local marks, changelist entries and a non-trivial cursor position
  chld.cmd("edit " .. vim.fn.fnameescape(files.marks))
  chld.type_keys({ "3gg0", "imark<Esc>", "5gg0", "ichange<Esc>" })
  chld.type_keys({ "u", "u" }) -- fully undone: unmodified, but changelist is populated
  eq(chld.bo.modified, false)
  chld.api.nvim_buf_set_mark(0, "m", 2, 1, {})
  chld.api.nvim_buf_set_mark(0, "x", 6, 2, {})
  chld.cmd("normal! 4gg3l")
  -- Hidden named buffer with unsaved modifications (-> .buffer/.undo caches)
  chld.cmd("edit " .. vim.fn.fnameescape(files.modified))
  chld.type_keys({ "ggO", "unsaved change<Esc>" })
  -- Hidden unnamed buffer with modifications
  chld.cmd("enew")
  chld.type_keys({ "i", "unnamed modified<Esc>" })
  -- Unloaded buffer with remembered cursor position, marks and changelist
  -- (these survive :bunload, so the first save can read them live;
  -- the restored instance never has them in memory)
  chld.cmd("edit " .. vim.fn.fnameescape(files.unloaded))
  chld.type_keys({ "5gg0", "ichange<Esc>", "u" })
  eq(chld.bo.modified, false)
  chld.api.nvim_buf_set_mark(0, "u", 3, 1, {})
  chld.cmd("normal! 7gg2l")
  -- Visible, unmodified buffer with window jumplist entries
  chld.cmd("edit " .. vim.fn.fnameescape(files.visible))
  chld.cmd("bunload! " .. vim.fn.fnameescape(files.unloaded))
  chld.type_keys({ "G", "gg", "2j" })
  eq(chld.bo.modified, false)
end

-- Field-agnostic stability smoke test: a save/load/save cycle during which no
-- buffer is entered must reproduce the identical session file and leave the
-- modified-buffer caches untouched. This intentionally does not enumerate
-- saved fields - any passthrough gap for not-fully-restored buffers shows up
-- as a diff, including for fields added in the future.
T["Round-trip save stability"] = MiniTest.new_set()

T["Round-trip save stability"]["manual session"] = function()
  local session_file = vim.fn.fnamemodify(
    (vim.env.XDG_DATA_HOME or ".test/env/data") .. "/nvim/session/roundtrip.json",
    ":p"
  )
  local state_dir = vim.fn.fnamemodify(
    (vim.env.XDG_DATA_HOME or ".test/env/data") .. "/nvim/session/.state/roundtrip",
    ":p"
  )
  sess.delete("roundtrip", { silence_errors = true })

  build_state(child, {
    visible = "tests/files/echo.txt",
    marks = "tests/files/alpha.txt",
    modified = "tests/files/bravo.txt",
    unloaded = "tests/files/foxtrot.txt",
  })
  sess.save("roundtrip", SAVE_OPTS)
  none(child.filter_log({ level = "error" }))
  local first = strip_expected_diffs(read_session(session_file))
  local first_caches = hash_caches(state_dir)
  eq(vim.tbl_count(first_caches), 4) -- 2 modified buffers x (.buffer + .undo)

  -- "Exit nvim", start fresh, load, do NOT enter any buffer, save + detach
  child.restart()
  sess.load("roundtrip")
  child.wait(function()
    return not snapshot.is_loading()
  end, 2000, "Timeout waiting for snapshot restoration to finish")
  sess.save("roundtrip", SAVE_OPTS)
  sess.detach()
  none(child.filter_log({ level = "error" }))

  eq(tbl_diff(first, strip_expected_diffs(read_session(session_file))), {})
  eq(hash_caches(state_dir), first_caches)
  sess.delete("roundtrip", { silence_errors = true })
end

T["Round-trip save stability"]["autosession"] = function()
  local project_dir = fixtures.project("basic")
  local project_name = util.auto.workspace_project_map(project_dir .. "/")
  local data_dir = vim.fn.fnamemodify(
    (vim.env.XDG_DATA_HOME or ".test/env/data") .. "/nvim/finni/" .. util.path.escape(project_name),
    ":p"
  )
  util.path.rmdir(data_dir, { recursive = true })
  for _, f in ipairs({ "marks.txt", "mod.txt", "unloaded.txt" }) do
    local lines = {}
    for i = 1, 10 do
      lines[i] = ("line %d of %s"):format(i, f)
    end
    vim.fn.writefile(lines, vim.fs.joinpath(project_dir, f))
  end
  local session_file = vim.fs.joinpath(data_dir, "default.json")
  local state_dir = vim.fs.joinpath(data_dir, ".state", "default")
  local ovrr = {
    autosession = true,
    config = {
      autosession = {
        config = {
          modified = true,
          local_marks = true,
          changelist = true,
          jumps = true,
          -- The detach on quit only saves when autosave is enabled
          autosave_enabled = true,
        },
      },
    },
    job_opts = { cwd = project_dir },
  }

  -- First instance: no session exists yet, a fresh autosession is attached at startup
  child.with(ovrr, function(chld)
    build_state(chld, {
      visible = "tests/files/echo.txt",
      marks = "marks.txt",
      modified = "mod.txt",
      unloaded = "unloaded.txt",
    })
    none(chld.filter_log({ level = "error" }))
    -- Quitting autosaves via the VimLeavePre detach
    pcall(chld.cmd, "qa!")
  end)
  local first = strip_expected_diffs(read_session(session_file))
  local first_caches = hash_caches(state_dir)
  eq(vim.tbl_count(first_caches), 4)

  -- Second instance: the session is restored during startup (VimEnter),
  -- no buffer is entered, quitting saves + detaches
  child.with(ovrr, function(chld)
    chld.wait(function()
      return chld.lua_func(function()
        return require("finni.core.session").get_current() ~= nil
      end)
    end, 2000, "Timeout waiting for autosession to attach")
    chld.wait(function()
      return not chld.mod("core.snapshot").is_loading()
    end, 2000, "Timeout waiting for snapshot restoration to finish")
    none(chld.filter_log({ level = "error" }))
    pcall(chld.cmd, "qa!")
  end)

  eq(tbl_diff(first, strip_expected_diffs(read_session(session_file))), {})
  eq(hash_caches(state_dir), first_caches)
end

return T
