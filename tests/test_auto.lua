---@diagnostic disable: need-check-nil
---@using finni.tests
local util = require("finni.util")

---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
---@type finni.tests.fixtures
local fixtures = dofile("tests/fixtures.lua")
local ex = helpers.ex
---@diagnostic disable-next-line: unused
local eq, ok, no, none, some, match = ex.eq, ex.ok, ex.no, ex.none, ex.some, ex.match

local session_data, project_dir, project_name = fixtures.autosession("basic")
local T ---@type table
local child ---@type finni.tests.Child

-- gitsigns HEAD is not loaded on nvim <0.11 (see scripts/minimal_init.lua)
local has_gitsigns = vim.fn.has("nvim-0.11") == 1

T, child = helpers.new_test({
  setup_plugins = has_gitsigns and {
    gitsigns = {},
  } or {},
  job_opts = {
    cwd = project_dir,
  },
}, {
  hooks = {
    pre_case = function()
      session_data, project_dir, project_name = fixtures.autosession("basic")
      child.restart()
    end,
  },
})
local auto = child.mod("auto")

local function switch_or_create(branch, cwd)
  if vim.system({ "git", "switch", branch }, { cwd = cwd or project_dir }):wait().code > 0 then
    util.git({ "switch", "-c", branch }, { cwd = cwd or project_dir })
  end
end

T["Autosession on load works"] = function()
  child.with({ autosession = true }, function(autochild)
    none(autochild.filter_log({ level = "error" }))
    autochild.screen_contains("Lorem ipsum")
    eq(#autochild.api.nvim_list_bufs(), 2)
  end)
end

T["Autosession bootstrap works when the plugin is sourced after startup"] = function()
  -- Simulates lazy-loading: VimEnter has already fired when plugin/finni.lua runs
  child.lua_func(function()
    vim.g.finni_autosession = true
    vim.cmd.source(vim.fs.joinpath(vim.g.finni_root, "plugin", "finni.lua"))
  end)
  none(child.filter_log({ level = "error" }))
  child.screen_contains("Lorem ipsum")
  eq(#child.api.nvim_list_bufs(), 2)
  eq(
    child.lua_func(function()
      return vim.t.finni_cmdheight_tracker
    end),
    child.o.cmdheight
  )
end

T["Autosession monitoring git branch works"] = function()
  if not has_gitsigns then
    MiniTest.skip("Branch monitoring requires gitsigns, whose HEAD requires nvim 0.11+")
  end
  auto.start()
  child.screen_contains("Lorem ipsum")
  vim.uv.sleep(1000) -- need to wait for gitsigns to synchronize
  switch_or_create("newbranchsession")
  child.screen_misses("Lorem ipsum")
  eq(auto.info().autosession_config.name, "newbranchsession")
end

T["Autosession monitoring global working dir works"] = function()
  -- create other project - need .git file to avoid resolving to finni.nvim project
  util.path.write_file(util.path.join(vim.fn.fnamemodify(project_dir, ":h"), "auto_cd", ".git"), "")
  auto.start()
  child.screen_contains("Lorem ipsum")
  child.cmd("cd ../auto_cd")
  child.screen_misses("Lorem ipsum")
  local info = auto.info().autosession_config
  eq(info.name, "default")
  eq(info.project.name, project_name:gsub("/basic/", "/auto_cd/"))
end

T["Directory change renders the autosession spec only once"] = function()
  -- Rendering the spec spawns git synchronously; DirChangedPre's lookahead
  -- render must be reused by the DirChanged reload.
  util.path.write_file(util.path.join(vim.fn.fnamemodify(project_dir, ":h"), "auto_cd", ".git"), "")
  auto.start()
  child.screen_contains("Lorem ipsum")
  child.lua_func(function()
    local config = require("finni.config")
    local orig = config.autosession.spec
    vim.g._spec_renders = 0
    config.autosession.spec = function(...)
      vim.g._spec_renders = vim.g._spec_renders + 1
      return orig(...)
    end
  end)
  child.cmd("cd ../auto_cd")
  child.screen_misses("Lorem ipsum")
  eq(auto.info().autosession_config.name, "default")
  eq(child.g._spec_renders, 1)
end

T["explicit_ctx()"] = MiniTest.new_set()

T["explicit_ctx()"]["with project name"] = function()
  child.cmd("cd ..")
  local ctx = auto.explicit_ctx("default", project_name)
  ok(ctx) ---@cast ctx -?
  eq(ctx.name, "default")
  eq(ctx.project.name, project_name)
end

T["explicit_ctx()"]["in current project"] = function()
  local ctx = auto.explicit_ctx("default")
  ok(ctx) ---@cast ctx -?
  eq(ctx.name, "default")
  eq(ctx.project.name, project_name)
end

T["explicit_ctx()"]["detects expectation mismatch"] = function()
  switch_or_create("newbranch")
  local ctx = auto.explicit_ctx("default", project_name)
  no(ctx)
  some(child.filter_log({ level = "error", pattern = "resolved to session `newbranch` instead" }))
end

T["start()"] = function()
  eq(#child.api.nvim_list_bufs(), 1)
  auto.start()
  none(child.filter_log({ level = "error" }))
  child.screen_contains("Lorem ipsum")
  eq(#child.api.nvim_list_bufs(), 2)
  local info = auto.info().autosession_config
  eq(info.project.name, project_name)
  eq(info.name, "default")
end

T["start() in a subdirectory without a session attaches once"] = function()
  -- No saved session (new-session branch) and cwd below the project root:
  -- creating the session changes the cwd to the root, which fires DirChanged
  -- and must not trigger another load.
  util.path.delete_file(session_data)
  util.path.mkdir(util.path.join(project_dir, "sub"))
  child.lua_func(function()
    require("finni.config").setup()
    require("finni.config").session.on_attach = function()
      vim.g.attach_cnt = (vim.g.attach_cnt or 0) + 1
    end
  end)
  child.cmd("cd sub")
  auto.start()
  none(child.filter_log({ level = "error" }))
  eq(child.g.attach_cnt, 1)
  eq(auto.info().autosession_config.name, "default")
end

T["rapid consecutive loads register a single gitsigns watcher"] = function()
  if not has_gitsigns then
    MiniTest.skip("Requires gitsigns, whose HEAD requires nvim 0.11+")
  end
  -- The watcher registration is deferred by 500ms; a quick second load
  -- must invalidate the first (stale) registration closure.
  auto.load()
  auto.load()
  local function watcher_cnt()
    return #child.api.nvim_get_autocmds({
      group = "FinniHooks",
      event = "User",
      pattern = "GitSignsUpdate",
    })
  end
  child.wait(function()
    return watcher_cnt() > 0
  end, 2000, "GitSigns watcher was never registered")
  -- Allow a possible straggler registration to fire before counting
  vim.uv.sleep(600)
  child.poke_eventloop()
  eq(watcher_cnt(), 1)
end

T["migrate_projects reports failed renames as errors"] = function()
  -- Old-layout project dir whose session points at the real (existing) project
  local old_root = vim.fn.tempname()
  util.path.mkdir(util.path.join(old_root, "oldproj"))
  util.path.write_json_file(
    util.path.join(old_root, "oldproj", "default.json"),
    { global = { cwd = project_dir } }
  )
  -- Ensure the rename target's parent dir is missing so os.rename fails
  util.path.rmdir(
    vim.fn.fnamemodify((vim.env.XDG_DATA_HOME or ".test/env/data") .. "/nvim/finni", ":p"),
    { recursive = true }
  )
  local ret = child.lua_func(function(root)
    return require("finni.auto").migrate_projects({ dry_run = false, old_root = root })
  end, old_root)
  eq(#ret.migrated, 0)
  eq(#ret.errors, 1)
  match(ret.errors[1].msg or "", "o such file")
end

T["migrate_projects leaves dot entries alone"] = function()
  -- .state/.context hold shared state, they must never be treated as
  -- (session-less, and thus deletable) projects
  local old_root = vim.fn.tempname()
  util.path.write_file(util.path.join(old_root, ".state", "proj", "marker"), "keep me")
  util.path.write_file(util.path.join(old_root, ".context", "marker"), "keep me")
  local ret = child.lua_func(function(root)
    return require("finni.auto").migrate_projects({ dry_run = false, old_root = root })
  end, old_root)
  eq(#ret.empty, 0)
  eq(#ret.errors, 0)
  ok(util.path.exists(util.path.join(old_root, ".state", "proj", "marker")))
  ok(util.path.exists(util.path.join(old_root, ".context", "marker")))
end

T["migrate_projects moves session state dirs along"] = function()
  local old_root = vim.fn.tempname()
  util.path.mkdir(util.path.join(old_root, "oldproj"))
  util.path.write_json_file(
    util.path.join(old_root, "oldproj", "feat_x.json"),
    { global = { cwd = project_dir } }
  )
  util.path.write_file(
    util.path.join(old_root, "oldproj", "feat_x", "modified_buffers", "u.buffer"),
    "unsaved content"
  )
  local finni_dir =
    vim.fn.fnamemodify((vim.env.XDG_DATA_HOME or ".test/env/data") .. "/nvim/finni", ":p")
  util.path.rmdir(finni_dir, { recursive = true })
  util.path.mkdir(finni_dir)
  local ret = child.lua_func(function(root)
    return require("finni.auto").migrate_projects({ dry_run = false, old_root = root })
  end, old_root)
  eq(#ret.errors, 0)
  eq(#ret.migrated, 1)
  local new_dir = ret.migrated[1].new_dir
  -- The session file is renamed to the new escaped form and its state dir follows
  ok(util.path.exists(util.path.join(new_dir, "feat%2Fx.json")))
  ok(
    util.path.exists(util.path.join(new_dir, ".state", "feat%2Fx", "modified_buffers", "u.buffer"))
  )
  no(util.path.exists(util.path.join(new_dir, "feat_x")))
end

T["reset()"] = function()
  eq(#child.api.nvim_list_bufs(), 1)
  auto.start()
  child.screen_contains("Lorem ipsum")
  eq(#child.api.nvim_list_bufs(), 2)
  auto.reset()
  eq(#child.api.nvim_list_bufs(), 1)
  no(util.path.exists(session_data))
  local info = auto.info().autosession_config
  eq(info.project.name, project_name)
  eq(info.name, "default")
end

T["info()"] = function()
  auto.start()
  child.screen_contains("Lorem ipsum")
  local info = auto.info()
  ok(info.is_autosession)
  some(info.autosession_config)
  eq(info.autosession_config.name, "default")
  eq(info.autosession_config.project.name, project_name)
  none(info.autosession_data)
  info = auto.info({ with_snapshot = true })
  ok(info.is_autosession)
  some(info.autosession_config)
  eq(info.autosession_config.name, "default")
  eq(info.autosession_config.project.name, project_name)
  some(info.autosession_data)
end

return T
