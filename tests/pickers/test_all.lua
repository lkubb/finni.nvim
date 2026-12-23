---@using finni.tests
local util = require("finni.util")

---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
---@type finni.tests.fixtures
local fixtures = dofile("tests/fixtures.lua")
local ex = helpers.ex
local eq, ok, none = ex.eq, ex.ok, ex.none

-- The pickers display `~`-shortened project paths truncated to the column
-- width (which the unique per-run dir name can exceed), so only assert on a
-- stable prefix of the projects dir as a readiness probe
local projects_marker = vim.pesc(".test/")

local T, child = helpers.new_test(nil, { n_retry = 2 })

local pickers = {
  fzf_lua = child.mod("pickers.fzf_lua"),
  mini_pick = child.mod("pickers.mini_pick", true), -- mini.pick blocks until it returns
  snacks = child.mod("pickers.snacks"),
  telescope = child.mod("pickers.telescope"),
}

getmetatable(T).opts.parametrize = vim
  .iter(vim.tbl_keys(pickers)) ---@diagnostic disable-line: redundant-parameter
  :map(function(v)
    return { v }
  end)
  :totable()

local function get_picker(picker)
  if picker == "telescope" then
    if vim.fn.has("nvim-0.11") == 0 then
      MiniTest.skip("Telescope requires nvim 0.11+")
    end
  end
  return pickers[picker]
end

T["Manual picker works"] = function(picker)
  picker = get_picker(picker)
  local sess_data = fixtures.session("basic", true)
  picker.manual_picker()
  child.screen_contains("Finni Manual Sessions", "basic")
  -- Other than with fzf_lua (external process), this fails with "E31: No such mapping" for some reason,
  -- but the session is still loaded.
  pcall(child.type_keys, 100, "<CR>")
  none(child.filter_log({ level = "error" }))
  child.screen_misses("Finni Manual Sessions")
  child.screen_contains("Lorem ipsum")
  local bufs = child.api.nvim_list_bufs()
  eq(#bufs, 2)
  child.restart()
  picker.manual_picker()
  child.screen_contains("Finni Manual Sessions")
  ok((util.path.exists(sess_data)))
  child.type_keys("<M-d>")
  child.wait(function()
    return not util.path.exists(sess_data)
  end, nil, "Session was not deleted")
end

T["Manual picker respects call overrides"] = function(picker)
  picker = get_picker(picker)
  local sess_data = fixtures.session("basic", true)
  local old_sess_dir = vim.fn.fnamemodify(sess_data, ":h")
  local new_sess_dir = util.path.join(vim.fn.fnamemodify(old_sess_dir, ":h"), "foobar")
  MiniTest.finally(function()
    util.path.rmdir(new_sess_dir, { recursive = true })
  end)
  util.path.mv(old_sess_dir, new_sess_dir)
  sess_data = util.path.join(new_sess_dir, vim.fn.fnamemodify(sess_data, ":t"))
  picker.manual_picker({ dir = "foobar" })
  child.screen_contains("Finni Manual Sessions", "basic")
  ok((util.path.exists(sess_data)))
  child.type_keys("<M-d>")
  child.wait(function()
    return not util.path.exists(sess_data)
  end, nil, "Session was not deleted")
end

T["Manual picker respects default overrides"] = function(picker)
  picker = get_picker(picker)
  local sess_data = fixtures.session("basic", true)
  local old_sess_dir = vim.fn.fnamemodify(sess_data, ":h")
  local new_sess_dir = util.path.join(vim.fn.fnamemodify(old_sess_dir, ":h"), "foobar")
  MiniTest.finally(function()
    util.path.rmdir(new_sess_dir, { recursive = true })
  end)
  util.path.mv(old_sess_dir, new_sess_dir)
  sess_data = util.path.join(new_sess_dir, vim.fn.fnamemodify(sess_data, ":t"))
  picker.setup({ dir = "foobar" })
  picker.manual_picker()
  child.screen_contains("Finni Manual Sessions", "basic")
  ok((util.path.exists(sess_data)))
  child.type_keys("<M-d>")
  child.wait(function()
    return not util.path.exists(sess_data)
  end, nil, "Session was not deleted")
end

T["All autosessions picker works"] = function(picker)
  picker = get_picker(picker)
  local sess_data = fixtures.autosession("basic")
  picker.auto_all_picker()
  child.screen_contains("Finni Autosessions", projects_marker)
  pcall(child.type_keys, 100, "<CR>")
  none(child.filter_log({ level = "error" }))
  child.screen_misses("Finni Autosessions")
  child.screen_contains("Lorem ipsum")
  local bufs = child.api.nvim_list_bufs()
  eq(#bufs, 2)
  child.restart()
  picker.auto_all_picker()
  child.screen_contains("Finni Autosessions")
  ok((util.path.exists(sess_data)))
  child.type_keys("<M-d>")
  child.wait(function()
    return not util.path.exists(sess_data)
  end, nil, "Session was not deleted")
end

T["Autosession in project picker works"] = function(picker)
  picker = get_picker(picker)
  local sess_data, project_dir, project_name = fixtures.autosession("basic")
  child.cmd("cd " .. vim.fn.fnameescape(project_dir))
  picker.auto_picker()
  none(child.filter_log({ level = "error" }))
  child.screen_contains(
    { vim.pesc("Autosessions [" .. project_name:sub(1, 4)), "basic/]" },
    "default"
  )
  pcall(child.type_keys, 100, "<CR>")
  none(child.filter_log({ level = "error" }))
  child.screen_misses({ vim.pesc("Autosessions [" .. project_name:sub(1, 4)), "basic/]" })
  child.screen_contains("Lorem ipsum")
  local bufs = child.api.nvim_list_bufs()
  eq(#bufs, 2)
  child.restart()
  child.cmd("cd " .. vim.fn.fnameescape(project_dir))
  picker.auto_picker()
  none(child.filter_log({ level = "error" }))
  child.screen_contains({ vim.pesc("Autosessions [" .. project_name:sub(1, 4)), "basic/]" })
  ok((util.path.exists(sess_data)))
  child.type_keys("<M-d>")
  child.wait(function()
    return not util.path.exists(sess_data)
  end, nil, "Session was not deleted")
  child.type_keys("<C-^>")
  child.screen_contains(
    "Finni Autosession Projects",
    { vim.pesc(project_name:sub(1, 20)), vim.pesc(project_name:sub(-20)) }
  )
end

--- Count loaded prompt buffers on the child.
---@return integer
local function loaded_prompt_bufs()
  return child.lua_func(function()
    local cnt = 0
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "prompt" then
        cnt = cnt + 1
      end
    end
    return cnt
  end)
end

T["Project picker works"] = function(picker)
  picker = get_picker(picker)
  local sess_data, _, project_name = fixtures.autosession("basic")
  picker.project_picker()
  none(child.filter_log({ level = "error" }))
  child.screen_contains(
    "Finni Autosession Projects",
    { vim.pesc(project_name:sub(1, 20)), vim.pesc(project_name:sub(-20)) }
  )
  local wins_before = #child.api.nvim_list_wins()
  local prompts_before = loaded_prompt_bufs()
  pcall(child.type_keys, 100, "<CR>")
  none(child.filter_log({ level = "error" }))
  -- recent nightly versions start the picker with `i` as input for some reason, temp workaround
  -- TODO: Remove this
  child.type_keys("<BS>")
  child.screen_contains(
    { vim.pesc("Autosessions [" .. project_name:sub(1, 4)), "basic/]" },
    "default"
  )
  -- The project picker must have been closed, not stay open under the auto picker
  child.wait(function()
    return #child.api.nvim_list_wins() == wins_before
  end, nil, "Picker windows stacked after selecting a project")
  child.wait(function()
    return loaded_prompt_bufs() == prompts_before
  end, nil, "Project picker prompt buffer leaked after selecting a project")
  child.type_keys(5, "<C-^>")
  child.screen_contains("Finni Autosession Projects")
  ok((util.path.exists(sess_data)))
  child.type_keys(5, "<M-d>")
  child.wait(function()
    return not util.path.exists(sess_data)
      and not util.path.exists(vim.fn.fnamemodify(sess_data, ":h"))
  end, nil, "Project was not deleted")
end

T["Telescope command passes theme opts and project_name"] = function(picker)
  if picker ~= "telescope" then
    return
  end
  if vim.fn.has("nvim-0.11") == 0 then
    MiniTest.skip("Telescope requires nvim 0.11+")
  end
  local _, _, project_name = fixtures.autosession("basic")
  child.cmd(("Telescope finni auto theme=dropdown project_name=%s"):format(project_name))
  none(child.filter_log({ level = "error" }))
  child.screen_contains(
    { vim.pesc("Autosessions [" .. project_name:sub(1, 4)), "basic/]" },
    "default"
  )
  eq(
    child.lua_func(function()
      local pkr =
        require("telescope.actions.state").get_current_picker(vim.api.nvim_get_current_buf())
      ---@diagnostic disable-next-line: redundant-return-value
      return pkr.layout_strategy ---@type string
    end),
    "center"
  )
end

T["fzf-lua selection survives separator chars in project paths"] = function(picker)
  if picker ~= "fzf_lua" then
    return
  end
  picker = get_picker(picker)
  local _, project_dir = fixtures.autosession("basic", "we) | ird: proj")
  picker.auto_all_picker()
  -- The weird name part may lie beyond the displayed path's truncation point,
  -- so this only ensures entries are listed. Filtering matches full entries.
  child.screen_contains("Finni Autosessions", projects_marker)
  -- Narrow the matches down to the session of the weird project before accepting
  child.type_keys("ird")
  pcall(child.type_keys, 100, "<CR>")
  none(child.filter_log({ level = "error" }))
  child.screen_contains("Lorem ipsum")
  eq(#child.api.nvim_list_bufs(), 2)
  child.restart()
  child.cmd("cd " .. vim.fn.fnameescape(project_dir))
  picker.auto_picker()
  child.screen_contains("default")
  pcall(child.type_keys, 100, "<CR>")
  none(child.filter_log({ level = "error" }))
  child.screen_contains("Lorem ipsum")
end

T["fzf-lua delete acts on all selected entries"] = function(picker)
  if picker ~= "fzf_lua" then
    return
  end
  picker = get_picker(picker)
  local sess_data = fixtures.session("basic", true)
  local sess_data2 = (sess_data:gsub("basic%.json$", "other.json"))
  assert(vim.uv.fs_copyfile(sess_data, sess_data2))
  picker.manual_picker({ raw = { manual = { fzf_opts = { ["--multi"] = true } } } })
  child.screen_contains("Finni Manual Sessions", "basic", "other")
  -- Tab-mark both entries, then delete
  child.type_keys("<Tab><Tab>")
  child.type_keys("<M-d>")
  child.wait(function()
    return not util.path.exists(sess_data) and not util.path.exists(sess_data2)
  end, nil, "Not all selected sessions were deleted")
end

T["Pickers are registered"] = function(picker)
  fixtures.autosession("basic")
  local cmd
  local needs_setup = true
  if picker == "snacks" then
    return -- Snacks does not provide an Ex command
  elseif picker == "mini_pick" then
    cmd = "Pick finni_auto_all"
  elseif picker == "fzf_lua" then
    cmd = "FzfLua finni_auto_all"
  elseif picker == "telescope" then
    if vim.fn.has("nvim-0.11") == 0 then
      MiniTest.skip("Telescope requires nvim 0.11+")
    end
    cmd = "Telescope finni auto_all"
    needs_setup = false
  end
  if needs_setup then
    pickers[picker].setup({}, true)
  end
  if picker == "mini_pick" then
    child.lua("require('mini.pick').setup()")
    child.lua_notify(("vim.cmd('%s')"):format(cmd))
  else
    child.cmd(cmd)
  end
  child.screen_contains("Finni Autosessions", projects_marker)
end

return T
