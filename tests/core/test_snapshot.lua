---@using finni.tests
---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
local eq, ne, ok, no, match, none, some =
  helpers.ex.eq,
  helpers.ex.ne,
  helpers.ex.ok,
  helpers.ex.no,
  helpers.ex.match,
  helpers.ex.none,
  helpers.ex.some

local T, child = helpers.new_test({ setup = true })

local snapshot = child.mod("core.snapshot")

T["Basic snapshot works"] = function()
  -- Setup state
  child.cmd("edit .gitignore | balt README.md | call bufadd('not_listed')")
  child.type_keys("2j4l")

  local ss = child.get_snapshot()
  local buf = ss:buf("gitignore")
  local balt = ss:buf("README")
  local tab = ss:tab()
  local win = ss:win()

  -- Verify no error was logged
  none(child.filter_log({ level = "error" }))
  -- But verify that logging has been setup correctly
  some(child.filter_log())

  -- Verify global data consistency
  eq(ss.global.cwd, vim.fn.getcwd())
  eq(ss.global.height, win.height + tab.options.cmdheight)
  eq(ss.global.width, win.width)
  eq(#ss.buffers, 2)
  eq(#ss.tabs, 1)
  eq(#ss:wins(), 1)
  no(tab.cwd, win.cwd)
  ne(buf.uuid, balt.uuid)

  -- Verify visible buffer consistency
  ok(buf.in_win == true, buf.loaded == true, buf.uuid, buf.options, buf.last_pos)
  ok(buf.options.buflisted == true, buf.options.modifiable == true, buf.options.readonly == false)
  no(buf.changelist, buf.marks, win.jumps) -- opt-in

  -- Verify alternate buffer
  no(balt.in_win, balt.loaded)
  eq(win.alt, ss:bufno(balt.name))

  -- Verify view
  ok(tab.current, win.current)
  eq(buf.last_pos, { 1, 0 }) -- only updated when buffer leaves window
  eq(win.cursor, { 3, 4 })
  match(win.bufname, "%.gitignore$")
  eq(win.bufuuid, buf.uuid)

  -- Restore in same instance with reset and ensure we reproduce the same snapshot
  snapshot.restore(ss, { reset = true })
  buf.last_pos = win.cursor -- buffer has left window, so it's updated by now
  eq(child.get_snapshot(), ss)

  -- Also test that restoration after restart reproduces the same state
  child.restart()
  snapshot.restore(ss)
  eq(child.get_snapshot(), ss)
  none(child.filter_log({ level = "error" }))

  -- Also test that restoration in VimEnter reproduces the same state
  child.with({
    init = {
      function(data)
        vim.api.nvim_create_autocmd("VimEnter", {
          nested = true,
          once = true,
          callback = function()
            require("finni.core.snapshot").restore(data)
          end,
        })
      end,
      ss,
    },
  }, function(init_child)
    eq(init_child.get_snapshot(), ss)
    none(init_child.filter_log({ level = "error" }))
  end)
end

T["Restore survives buffers with unparsable modelines"] = function()
  -- Modeline processing runs inside bufload and is not an autocmd, so `'eventignore'`
  -- does not suppress its errors (here E518: nvim parses `#}` as an option name).
  -- A single broken buffer must not abort the whole restoration.
  local tmp = vim.fn.tempname() .. ".jinja"
  vim.fn.writefile({ "some content" }, tmp)
  child.cmd("edit " .. vim.fn.fnameescape(tmp) .. " | split .gitignore")
  local ss = child.get_snapshot()
  eq(#ss:wins(), 2)

  child.restart()
  vim.fn.writefile({ "{#- vim: ft=jinja #}", "some content" }, tmp)
  snapshot.restore(ss)
  some(child.filter_log({ level = "error", pattern = "Failed to load buffer" }))

  local restored = child.get_snapshot()
  eq(#restored:wins(), 2)
  restored:buf("%.jinja$")
  restored:buf("gitignore")
end

--- Create files for and setup a child state with one visible and one hidden (listed, loaded) buffer.
---@param suffix string Unique suffix for the created temp files
---@return string visible
---@return string hidden
local function setup_hidden_buf_state(suffix)
  local visible = vim.fn.tempname() .. suffix .. "_visible.txt"
  local hidden = vim.fn.tempname() .. suffix .. "_hidden.txt"
  vim.fn.writefile({ "content of " .. visible }, visible)
  vim.fn.writefile({ "content of " .. hidden }, hidden)
  child.lua_func(function(vis, hid) ---@diagnostic disable-line: redefined-local
    vim.cmd.edit(vis)
    vim.cmd.badd(hid)
    vim.fn.bufload(vim.fn.bufadd(hid))
  end, visible, hidden)
  return visible, hidden
end

T["Superseding a load cancels stale deferred restores"] = function()
  -- Deferred (hidden buffer) restores of a previous load must not fire after a newer
  -- load has started: they would resurrect wiped buffers with stale snapshot data
  -- and reset the loading state mid-restoration (allowing autosave to overwrite the
  -- session file with a half-restored layout).
  local file_a, file_x = setup_hidden_buf_state("a")
  local ss_a = child.get_snapshot()
  eq(ss_a:buf(vim.pesc(file_x)).in_win, false)
  child.cmd("%bwipeout!")
  local file_b, file_y = setup_hidden_buf_state("b")
  local ss_b = child.get_snapshot()

  child.restart()
  -- Ensure only the scheduled timers can trigger deferred restores
  child.go.eventignore = "CursorHold,CursorHoldI"
  snapshot.restore(ss_a, { reset = true })
  snapshot.restore(ss_b, { reset = true })
  -- B's hidden buffer is still pending
  ok(snapshot.is_loading())
  child.wait(function()
    return not snapshot.is_loading()
  end, 2000, "Timeout waiting for snapshot restoration to finish")
  -- Wait past A's original restore_soon timeout
  vim.uv.sleep(700)
  child.poke_eventloop()
  none(child.filter_bufs(vim.pesc(file_a)))
  none(child.filter_bufs(vim.pesc(file_x)))
  some(child.filter_bufs(vim.pesc(file_b)))
  some(child.filter_bufs(vim.pesc(file_y)))
  none(child.filter_log({ level = "error" }))
end

T["Failing restore cancels its scheduled restores"] = function()
  local _, file_x = setup_hidden_buf_state("err")
  local ss = child.get_snapshot()
  eq(ss:buf(vim.pesc(file_x)).in_win, false)

  child.restart()
  child.go.eventignore = "CursorHold,CursorHoldI"
  -- The tcd call during restoration runs after hidden buffers have been scheduled
  ss:tab().cwd = "/nonexistent/finni-test-dir"
  local restored = pcall(snapshot.restore, ss, { reset = true })
  no(restored)
  no(snapshot.is_loading())
  -- Wait past the restore_soon timeout, the cancelled buffer must not appear
  vim.uv.sleep(700)
  child.poke_eventloop()
  none(child.filter_bufs(vim.pesc(file_x)))
  -- A subsequent clean load works without scheduling conflicts
  ss:tab().cwd = nil
  snapshot.restore(ss, { reset = true })
  child.wait(function()
    return not snapshot.is_loading()
  end, 2000, "Timeout waiting for snapshot restoration to finish")
  some(child.filter_bufs(vim.pesc(file_x)))
  none(child.filter_log({ level = "error", pattern = "twice" }))
end

return T
