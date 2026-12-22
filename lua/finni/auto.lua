-- Setup autoloading and autosaving of sessions per project.

-- TODO: Write tests

-- TODO: Better swapfile handling, see https://github.com/neovim/neovim/issues/5086
-- Refs:
--   https://old.reddit.com/r/neovim/comments/1hkpgar/a_per_project_shadafile/
--   https://github.com/psych3r/vim-remembers/blob/master/plugin/remembers.vim#L86
--   https://github.com/jedrzejboczar/possession.nvim
--   https://github.com/rmagatti/auto-session
--   https://github.com/folke/persistence.nvim
--   https://github.com/olimorris/persisted.nvim
--   https://github.com/Shatur/neovim-session-manager
--   https://github.com/echasnovski/mini.sessions

local Config = require("finni.config")
local util = require("finni.util")

local lazy_require = util.lazy_require
local Session = lazy_require("finni.core.session")
local Snapshot = lazy_require("finni.core.snapshot")
local log = lazy_require("finni.log")

-- Monitor the currently active branch and check if we need to reload when it changes
---@type string?
local last_head
-- When an autosession is active, the augroup that monitors for changes (git branch, global cwd)
-- to automatically save and reload when necessary
---@type integer?
local monitor_group

---@class finni.auto
local M = {}

---@namespace finni.auto
---@using finni.core

---@generic T: Session.Target
---@param session ActiveSession<T>
---@return TypeGuard<ActiveAutosession<T>>
local function is_autosession(session)
  return not not (session.meta and session.meta.autosession)
end

--- Return the autosession context if there is an attached session and it's an autosession.
---@generic T: Session.Target
---@return ActiveAutosession<T>?
---@return AutosessionContext?
local function current_autosession()
  local cur = Session.get_global()
  if not cur or not is_autosession(cur) then
    return
  end
  ---@cast cur.meta -nil
  return cur, cur.meta.autosession
end

--- Merge save/load opts for passing into core funcs.
--- `opts` is intended to be `(SaveOpts|LoadOpts) & PassthroughOpts` - emmylua 0.24+
--- cannot match intersection types against any generic constraint, hence none.
---@generic T
---@param opts? T Opts passed to the function
---@param cur ActiveAutosession<Session.Target>|AutosessionContext Autosession to operate on
---@param defaults? T Call-specific defaults
---@param forced? table<string, any> Call-specific forced params
---@return T - nil merged Merged opts
local function core_opts(opts, cur, defaults, forced)
  cur = (cur.meta and cur.meta.autosession) or cur
  return vim.tbl_extend(
    "force",
    Config.autosession.config --[[@as table]],
    defaults --[[@as table]] or {},
    cur.config --[[@as table]],
    opts --[[@as table]] or {},
    forced or {},
    { meta = { autosession = cur } }
  )
end

--- Use configured builders to derive the autosession spec.
---@param cwd string CWD the context is derived for
---@return AutosessionContext? ctx Autosession spec
local function get_ctx(cwd)
  local spec = Config.autosession.spec(cwd)
  if not spec then
    return spec
  end
  if not spec.project.data_dir or spec.project.data_dir == "" then
    spec.project.data_dir = util.path.join(
      util.path.get_session_dir(Config.autosession.dir),
      util.path.escape(spec.project.name)
    )
  elseif not util.path.is_absolute(spec.project.data_dir) then
    spec.project.data_dir =
      util.path.join(util.path.get_session_dir(Config.autosession.dir), spec.project.data_dir)
  end
  ---@cast spec AutosessionContext
  spec.cwd = cwd
  return spec
end

--- Get the currently valid autosession context, either from the active
--- autosession or the one that would be rendered from the current working directory.
---@return AutosessionContext?
local function current_ctx()
  local _, cur = current_autosession()
  if cur then
    return cur
  end
  return get_ctx(util.auto.cwd())
end

--- Ensure `project` is specified, either by returning the
--- value or the default one rendered from active session/cwd.
--- If nothing yields a value, errors.
---@return string project_name
local function project_default()
  local curctx = current_ctx()
  if curctx then
    return curctx.project.name
  end
  error("Finni: No project specified, could not derive current one")
end

--- Get the session object associated with the autosession context.
---@param ctx AutosessionContext
---@param opts? LoadOpts
---@return IdleSession<Session.GlobalTarget>
local function get_autosess(ctx, opts)
  opts = opts or {}
  local session_file, state_dir, context_dir =
    util.path.get_autosession_paths(ctx.name, ctx.project.data_dir)

  return Session.create_new(ctx.name, session_file, state_dir, context_dir, Session.init_opts(opts))
end

--- Get the autosession configuration for an explicit project/session name pair.
--- Note: Can fail if a directory can map to multiple sessions (e.g. with Git branches)
--- and its current state does not correspond to the session.
---@param session string Name of the session
---@param project? string Name of the project. If unspecified, defaults to current one
---@param opts? finni.SideEffects.SilenceErrors
---@return AutosessionContext?
function M.explicit_ctx(session, project, opts)
  opts = opts or {}
  local msg = opts.silence_errors and log.debug or log.error
  if not project then
    local ok
    ok, project = pcall(project_default)
    if not ok then
      msg(project)
      return
    end
  end
  local project_dir = util.path.get_autosession_project_dir(project, Config.autosession.dir)
  if not util.path.exists(project_dir) then
    msg("Explicit project not found: `%s`", project)
    return
  end
  local session_file = util.path.get_autosession_file(session, project_dir)
  if not util.path.exists(session_file) then
    msg("Explicit session not found: `%s`", session)
    return
  end
  local data = util.path.load_json_file(session_file) ---@type finni.core.Snapshot
  local cwd = data.global.cwd
  local ctx = get_ctx(cwd)
  if not ctx then
    msg("Failed to resolve autosession `%s` in project `%s`", session, project)
    return
  end
  if ctx.project.name ~= project then
    -- TODO: Consider moving it if target does not exist?
    msg(
      "Failed to resolve `%s@%s`: Data exists, but associated dir `%s` resolved to project `%s` instead",
      project,
      session,
      cwd,
      ctx.project.name
    )
    return
  end
  if ctx.name ~= session then
    msg(
      "Failed to resolve `%s@%s`: Data exists, but associated dir `%s` resolved to session `%s` instead. "
        .. "If this is a branch-associated session, ensure you have checked it out.",
      project,
      session,
      cwd,
      ctx.name
    )
    return
  end
  return ctx
end

---@type fun(autosession: AutosessionContext?)
local monitor

--- Save the currently active autosession.
---@param opts? SaveOpts & PassthroughOpts
function M.save(opts)
  local cur = current_autosession()
  if not cur then
    return
  end
  opts = core_opts(opts, cur, { attach = true, notify = false })
  -- TODO: Update the session config?
  if not cur:save(opts) then
    -- We attempted to save the session while a snapshot was being restored
    return
  end
  if not opts.attach then
    -- The session was just saved explicitly, don't autosave over it
    cur:detach("save", vim.tbl_extend("force", opts --[[@as table]], { save = false }))
  end
end

--- Detach from the currently active autosession.
--- If autosave is enabled, save it. Optionally close **everything**.
---@param opts? Session.DetachOpts & PassthroughOpts
function M.detach(opts)
  local cur = current_autosession()
  if not cur then
    return
  end
  cur:detach("request", opts or {})
end

-- Guards against re-entrant loads: side effects of loading (e.g.
-- nvim_set_current_dir firing DirChanged pre-attach) must not trigger another.
local load_running = false

--- Load an autosession.
---@param autosession? AutosessionContext|string #
--- The autosession table as rendered by `get_ctx` or cwd to pass to it
---@param opts? LoadOpts
function M.load(autosession, opts)
  if load_running then
    log.debug("Skipping re-entrant autosession load")
    return
  end
  load_running = true
  util.try_finally(M._load, function()
    load_running = false
  end, autosession, opts)
end

---@private
---@param autosession? AutosessionContext|string
---@param opts? LoadOpts
function M._load(autosession, opts)
  if type(autosession) == "string" then
    autosession = get_ctx(autosession)
  end
  monitor(autosession)
  if not autosession then
    return
  end

  local load_opts = core_opts(opts, autosession, { attach = true, reset = true })
  -- We only allow global autosessions at the moment, which would be reset when reset == "auto"
  load_opts.reset = not not load_opts.reset
  ---@cast load_opts LoadOptsParsed & PassthroughOpts
  log.debug(
    "Loading autosession `%s` with opts %s.\nData: %s",
    autosession.name,
    load_opts,
    autosession
  )

  local session_file, state_dir, context_dir =
    util.path.get_autosession_paths(autosession.name, autosession.project.data_dir)

  local session
  if util.path.exists(session_file) then
    local snapshot
    session, snapshot =
      Session.from_snapshot(autosession.name, session_file, state_dir, context_dir, load_opts)
    if not session or not snapshot then
      -- This is an edge case, we made sure the file existed and the call above would usually error
      log.error(
        "Failed loading autosession `%s` in project `%s`. Consider deleting the saved snapshot at `%s`.",
        autosession.name,
        autosession.project.name,
        session_file
      )
      return
    end
    if load_opts.reset then
      Session.detach_all("load", load_opts)
    else
      Session.detach(Session.target.global, "load", load_opts)
    end
    session = session:restore(load_opts, snapshot)
  else
    if not load_opts.attach then
      -- The autosession is used to setup a default view instead of session persistence,
      -- but the referenced session does not exist.
      log.error(
        "Could not find autosession `%s` in project `%s`, cannot start a new one because attach was set to false. "
          .. "Ensure the session file exists if you configure autloading sessions without attaching after.",
        autosession.name,
        autosession.project.name
      )
      return
    end
    if load_opts.reset then
      Session.detach_all("load", { save = load_opts.save, reset = true })
      -- This would usually be done by snapshot restoration, but we're not restoring anything now
      require("finni.core.layout").close_everything()
    else
      Session.detach(Session.target.global, "load", { save = load_opts.save })
    end
    -- The session did not exist, need to save to initialize an empty one.
    -- First, change cwd to workspace root since we're saving/restoring cwd.
    -- No need to suppress DirChangedPre/DirChanged handling below because
    -- we already detached an active session and the new directory matches the session.
    vim.api.nvim_set_current_dir(autosession.root)
    session = Session.create_new(
      autosession.name,
      session_file,
      state_dir,
      context_dir,
      Session.init_opts(load_opts)
    )
  end
  session = session:attach() -- luacheck: ignore
end

--- Load an existing autosession by project name and session name.
--- Note: This can fail, e.g. when an autosession is associated
--- with a git branch and the worktree has checked out
--- a different one.
---@param session string Name of the session to load
---@param project? string Name of the project. If unspecified, defaults to current one
---@param opts? LoadOpts
function M.switch(session, project, opts)
  -- TODO: If we can safely switch branch, try to do so instead of failing.
  local ctx = M.explicit_ctx(session, project)
  if not ctx then
    -- opts = opts or {}
    -- (opts.silence_errors and log.debug or log.error)(
    --   "Could not find requested session/project combination (%s, %s)",
    --   session,
    --   project
    -- )
    return
  end
  return M.load(ctx, opts)
end

--- If an autosession is active, save it and detach.
--- Then try to start a new one.
---@param rendered? AutosessionContext|false #
--- Precomputed context for the current working directory (`false` for a disabled one),
--- to avoid rendering (and spawning git) again when the caller already did.
local function reload(rendered)
  log.trace("Reload called. Checking if we need to reload")
  local autosession ---@type AutosessionContext?
  if rendered ~= nil then
    autosession = rendered or nil
  else
    autosession = get_ctx(util.auto.cwd())
  end
  local cur = current_autosession() or nil
  ---@cast cur ActiveAutosession<Session.Target>?
  if not autosession then
    if cur then
      log.trace("Reload check result: New context disables active autosession")
      cur:detach("auto_reload", { reset = true })
    else
      log.trace(
        "Reload check result: No active autosession, new context is disabled as well. Nothing to do."
      )
    end
    return
  end
  if
    cur
    and assert(cur.meta).autosession.project.name == autosession.project.name
    and cur.name == autosession.name
  then
    log.trace(
      "Reload check result: Not reloading because new context has same project and session name as active session"
    )
    return
  end
  log.trace("Reloading. Current session:\n%s\nNew session:\n%s", cur or "nil", autosession)
  -- FIXME: This could be the whole call. Currently, this doesn't reconfigure monitoring when
  --      disabling an autosession. Need to think about the semantics.
  M.load(autosession)
end

--- If an autosession is active, save it and detach.
--- Then try to start a new one.
function M.reload()
  return reload()
end

--- Remove all monitoring hooks.
local function stop_monitoring()
  if monitor_group then
    vim.api.nvim_clear_autocmds({ group = monitor_group })
    monitor_group = nil
  end
  last_head = nil
  -- TODO: Should we remove buffer context?
end

-- Deferred monitor setup captures session-specific state. Recreating the
-- augroup does not change its id, so stale closures are detected by generation.
local monitor_generation = 0

--- Create hooks that:
--- 1. When the session is associated with a git repo and gitsigns is available,
---    save/detach/reload active autosession on branch changes.
--- 2. When the global CWD changes, save/detach/reload active autosession.
---@param autosession? AutosessionContext Active autosession that should be monitored
function monitor(autosession)
  monitor_generation = monitor_generation + 1
  local generation = monitor_generation
  monitor_group = vim.api.nvim_create_augroup("FinniHooks", { clear = true })

  ---@type boolean?
  local gitsigns_in_sync = false
  local autosession_head = autosession
    and autosession.project.repo
    and autosession.project.repo.branch
  last_head = nil

  if not autosession then
    -- If we're not inside an autosession currently, just set it later so it's
    -- in sync with gitsigns
    gitsigns_in_sync = nil
  ---@diagnostic disable-next-line: unnecessary-if
  elseif vim.g.gitsigns_head then
    if vim.g.gitsigns_head == "" then
      log.debug("vim.g.gitsigns_head is empty string, this is likely an empty repo")
    elseif not autosession_head then
      log.debug("vim.g.gitsigns_head is set, while the loading autosession does not have a branch")
    -- if we're here, autosession_head is defined and thus project.repo is as well
    ---@diagnostic disable-next-line: need-check-nil
    elseif vim.g.gitsigns_head ~= autosession.project.repo.branch then
      log.debug("vim.g.gitsigns_head does not match autosession branch")
    else
      last_head = vim.g.gitsigns_head
      gitsigns_in_sync = true
    end
  elseif autosession_head then
    log.debug(
      "vim.g.gitsigns_head is not set, while the loading autosession has a branch. Either gitsigns is not enabled or needs to catch up still"
    )
  else
    gitsigns_in_sync = true
  end

  local check_sync = function()
    if not gitsigns_in_sync then
      if gitsigns_in_sync == nil then
        -- We don't have an active session, just follow gitsigns' lead
        autosession_head = vim.g.gitsigns_head
      elseif autosession_head ~= vim.g.gitsigns_head then
        -- gitsigns does not assign this in 'detached' state (e.g. bare repo with worktree)
        -- and assigns an empty string when it's an empty repo.
        -- In either case, we don't want to react here. This means worktrees are not watched for branch changes.
        return
      end
      gitsigns_in_sync = true
      last_head = autosession_head
      log.debug("Gitsigns branch monitoring now active")
    end
    return true
  end

  -- This deferred logic must not run when monitoring was stopped or
  -- reconfigured (a later monitor() call superseded this closure) in the meantime.
  local function is_current()
    return monitor_group ~= nil and generation == monitor_generation
  end

  -- Integrate with GitSigns to watch current branch, but not immediately after start
  -- to avoid race conditions
  vim.defer_fn(function()
    if not is_current() then
      return
    end
    -- If we were not in sync when starting monitoring, try again. We're skipping
    -- the events GitSigns dispatches during startup, but it doesn't send any updates
    -- until something changes, which means if the first change is a branch change,
    -- we would miss it and stay out of sync.
    if not gitsigns_in_sync and not check_sync() then
      -- If we're here, we still couldn't sync. Try one last time later.
      vim.defer_fn(function()
        if is_current() then
          check_sync()
        end
      end, 1000)
    end
    vim.api.nvim_create_autocmd("User", {
      pattern = "GitSignsUpdate",
      callback = function()
        if not gitsigns_in_sync and not check_sync() then
          return
        end
        if last_head ~= vim.g.gitsigns_head then
          log.trace(
            "Reloading project, switched from branch `%s` to branch `%s`",
            last_head or "nil",
            vim.g.gitsigns_head or "nil"
          )
          -- TODO: If we're autoclosing a session with buffer changes, they might get lost
          --       if not saving modifications. Ask before? :)
          M.reload()
        end
        last_head = vim.g.gitsigns_head
      end,
      group = monitor_group,
    })
  end, 500)

  -- The DirChangedPre handler renders the context of the new directory for lookahead.
  -- Remember that render so the subsequent DirChanged reload doesn't repeat it
  -- (each render spawns a synchronous git subprocess in git repos).
  ---@type {cwd: string, ctx: AutosessionContext|false}?
  local lookahead_cache

  vim.api.nvim_create_autocmd("DirChangedPre", {
    pattern = "global",
    callback = function()
      log.trace(
        "DirChangedPre: Global directory is going to change, checking if we need to detach before"
      )
      -- FIXME: This should detach non-autosessions as well
      local cur = Session.get_global()
      if not cur or not is_autosession(cur) or Snapshot.is_loading() then
        -- We don't need to detach if we don't have an active session or
        -- if we're in the process of loading one
        return
      end
      ---@cast cur ActiveAutosession<Session.Target>
      ---@diagnostic disable-next-line: undefined-field
      local new_cwd = vim.fn.fnamemodify(vim.v.event.directory, ":p")
      local lookahead = get_ctx(new_cwd)
      lookahead_cache = { cwd = new_cwd, ctx = lookahead or false }
      if
        not lookahead
        or assert(cur.meta).autosession.project.name ~= lookahead.project.name
        or cur.name ~= lookahead.name
      then
        log.trace(
          "DirChangedPre: Need to detach because session is going to change. Current session:\n%s\nNew session:\n%s",
          cur,
          lookahead or "nil"
        )
        -- We're going to switch/disable the active autosession.
        -- Ensure we detach before the global cwd is changed, otherwise
        -- we would override the current session's intended cwd with the new one.
        cur:detach("auto_dirchange", { reset = true })
      end
    end,
    group = monitor_group,
  })
  vim.api.nvim_create_autocmd("DirChanged", {
    pattern = "global",
    callback = function()
      local cached = lookahead_cache
      lookahead_cache = nil
      if not Snapshot.is_loading() then
        log.trace("DirChanged: trying reload")
        if cached and cached.cwd == util.auto.cwd() then
          reload(cached.ctx)
        else
          reload()
        end
      end
    end,
    group = monitor_group,
  })
end

--- Start Finni:
--- 1. If the current working directory has an associated project and session,
---    closes everything and loads that session.
--- 2. In any case, start monitoring for directory or branch changes.
---@param cwd? string #
--- Working directory to switch to before starting autosession. Defaults to nvim's process' cwd.
---@param opts? LoadOpts
function M.start(cwd, opts)
  M.load(cwd or util.auto.cwd(), opts)
end

--- Stop Finni:
--- 1. If we're inside an active autosession, save it and detach.
---    Keep buffers/windows/tabs etc. by default.
--- 2. In any case, stop monitoring for directory or branch changes.
function M.stop()
  stop_monitoring()
  M.detach({ reset = false })
end

--- Delete a specific autosession.
---@param session string Session to delete
---@param project? string Project name of session to delete. If unspecified, defaults to current one.
---@param opts? finni.SideEffects.Notify & finni.SideEffects.SilenceErrors
function M.delete(session, project, opts)
  opts = opts or {}
  project = project or project_default() -- crashes outside project - fix?
  -- Try to get the context, outcome can depend on the state of the directory.
  local ctx = M.explicit_ctx(session, project, { silence_errors = true })
  if ctx then
    -- Opening nvim in the session's directory yields the correct autosession.
    -- Autosession might be active, so handle it like reset.
    return M.reset({ notify = opts.notify, silence_errors = opts.silence_errors, cwd = ctx.root })
  end
  -- Fallback: We might be trying to delete a session associated with a
  -- state that's not reachable at the moment (different or deleted git branch, for example).
  local project_dir = util.path.get_autosession_project_dir(project, Config.autosession.dir)
  local session_file, state_dir, context_dir = util.path.get_autosession_paths(session, project_dir)

  if not util.path.exists(session_file) then
    (opts.silence_errors and log.debug or log.error)(
      "Failed to delete session `%s` in project `%s`: File at `%s` does not exist",
      session,
      project,
      session_file
    )
    return
  end
  local sess = Session.create_new(session, session_file, state_dir, context_dir, {})
  sess:delete({ notify = opts.notify, silence_errors = opts.silence_errors })
end

--- Delete the currently active autosession. Close **everything**.
--- Attempt to start a new autosession (optionally).
---@param opts? ResetOpts
function M.reset(opts)
  ---@type ResetOpts
  opts = opts or {}
  ---@type Session<Session.Target>?
  local session
  if opts.cwd then
    local ctx = get_ctx((opts.cwd ~= true and opts.cwd) or util.auto.cwd())
    if not ctx then
      vim.notify(
        ("Failed to reset autosession! Passed path `%s` is not associated with one."):format(
          opts.cwd
        ),
        vim.log.levels.ERROR
      )
      return
    end
    local cur_sess, cur_ctx = current_autosession()
    if cur_ctx and cur_ctx.name == ctx.name and cur_ctx.project.name == ctx.project.name then
      -- Account for referenced autosession being active
      session = cur_sess
    else
      session = get_autosess(ctx)
    end
  else
    session = current_autosession()
  end
  if not session then
    return
  end
  if session:is_attached() then
    -- Inline cast instead of @cast: reassigning a flow-narrowed variable trips
    -- up emmylua 0.24+, which checks against the narrowed type
    session = (session --[[@as ActiveSession<Session.Target>]]):detach(
      "delete",
      { reset = true, save = false }
    )
  else
    opts.reload = false
  end
  session:delete({ notify = opts.notify, silence_errors = true })
  if opts.reload ~= false then
    M.reload()
  end
end

--- Get the name of the currently active project.
---@return string?
function M.current_project()
  local curctx = current_ctx()
  if curctx then
    return curctx.project.name
  end
end

--- Remove all autosessions associated with a project.
--- If the target is the active project, reset current session as well and close **everything**.
---@param opts? ResetProjectOpts
function M.reset_project(opts)
  opts = opts or {}
  local name = opts.name
  local project_dir
  local _, cur = current_autosession()
  if not name then
    if not cur then
      return
    end
    name = cur.project.name
    project_dir = cur.project.data_dir
  end
  if not project_dir then
    local finni_dir = util.path.get_session_dir(Config.autosession.dir)
    project_dir = util.path.join(finni_dir, util.path.escape(name))
  end
  if not util.path.exists(project_dir) then
    return
  end

  local expected_parent = util.path.get_stdpath_filename("data", Config.autosession.dir)
  if not opts.force then
    -- sanity check before recursively deleting
    assert(
      project_dir:sub(1, #expected_parent) == expected_parent,
      (
        "Rendered project data dir (`%s`) is not in Finni's autosession data dir (`%s`), "
        .. "refusing to recursively delete directory. Pass force=true to skip this check"
      ):format(project_dir, expected_parent)
    )
  end

  local resetting_active = false
  -- If we're resetting the active project, ensure we detach from the active session before deleting the data
  if cur and project_dir == cur.project.data_dir then
    M.reset({ reload = false })
    resetting_active = true
  end

  util.path.rmdir(project_dir, { recursive = true })

  if opts.notify ~= false then
    vim.notify(
      ("Reset project `%s` (dir: `%s`)"):format(name, project_dir),
      vim.log.levels.INFO,
      Config.log.notify_opts
    )
  end

  if resetting_active then
    M.reload()
  end
end

--- List autosessions associated with a project.
---@param opts? ListOpts #
--- Specify the project to list.
--- If unspecified, lists active project, if available.
---@return string[] session_names #
--- List of known sessions associated with project
function M.list(opts)
  opts = opts or {}
  local project_dir = opts.project_dir
  if not project_dir and opts.project_name then
    project_dir = util.path.get_autosession_project_dir(opts.project_name, Config.autosession.dir)
  end
  if not (project_dir or opts.cwd) then
    local _, cur = current_autosession()
    if cur then
      project_dir = cur.project.data_dir
    end
  end
  if not project_dir then
    local rendered = get_ctx(opts.cwd or util.auto.cwd())
    if not rendered then
      return {}
    end
    project_dir = rendered.project.data_dir
  end
  if not util.path.exists(project_dir) then
    return {}
  end
  return util.path.ls(project_dir, function(entry)
    if entry.type ~= "file" then
      return
    end
    local encoded = entry.name:match("^(.+)%.json$")
    return encoded and util.path.unescape(encoded) or nil
  end, Config.load.order)
end

--- List all known projects.
---@overload fun(): string[]
---@overload fun(opts: {with_sessions: true}): table<string, string[]>
---@param opts? ListProjectOpts
---@return string[]|table<string, string[]>
function M.list_projects(opts)
  opts = opts or {}
  local projects_dir = util.path.get_stdpath_filename("data", Config.autosession.dir)
  local res = util.path.ls(projects_dir, function(entry, dir)
    -- Dot entries can never be escaped project names (a leading dot is always
    -- percent-encoded), they are reserved for shared state (.state/.context)
    if entry.type ~= "directory" or entry.name:sub(1, 1) == "." then
      return
    end
    local project_name = util.path.unescape(entry.name)
    return opts.with_sessions and { project_name, util.path.join(dir, entry.name) } or project_name
  end, Config.load.order)
  if opts.with_sessions then
    return vim
      .iter(res) ---@diagnostic disable-line: redundant-parameter
      :fold({}, function(acc, v)
        acc[v[1]] = M.list({ project_dir = v[2] })
        return acc
      end)
  end
  return res
end

--- Dev helper currently (beware: unstable/inefficient).
--- When changing the mapping from workspace to project name, all previously
--- saved states would be lost. This tries to migrate state data to the new mapping,
--- cleans projects whose cwd does not exist anymore or which are disabled
--- Caution! This does not account for projects with multiple associated directories/sessions!
--- Checks the first session's cwd/enabled state only!
---@param opts? MigrateProjectsOpts #
--- Options for migration. You need to pass `{dry_run = false}`
--- for this function to have an effect.
---@return table<"broken"|"missing"|"skipped"|"migrated"|"deactivated"|"duplicate"|"empty"|"errors", table[]> migration_result #
function M.migrate_projects(opts)
  opts = opts or {}
  opts.dry_run = opts.dry_run ~= false
  if not opts.old_root or opts.old_root == "" then
    opts.old_root = util.path.get_session_dir(Config.autosession.dir)
  elseif not util.path.is_absolute(opts.old_root) then
    opts.old_root = util.path.get_session_dir(opts.old_root)
  end

  local ret = {
    broken = {},
    missing = {},
    skipped = {},
    migrated = {},
    deactivated = {},
    duplicate = {},
    empty = {},
    errors = {},
  }

  local function rm(dir, scope, root)
    local ok, msg
    if not opts.dry_run then
      ok, msg = pcall(util.path.rmdir, dir, { recursive = true })
    end
    if opts.dry_run or ok then
      table.insert(ret[scope], { root = root, old_dir = dir })
    else
      table.insert(ret.errors, { type = scope, root = root, old_dir = dir, msg = msg })
    end
  end

  local function mv(old, new, root, new_name)
    local res = false
    if util.path.exists(new) then
      table.insert(ret.errors, {
        type = "migration",
        root = root,
        old_dir = old,
        new_dir = new,
        msg = "Target project exists, cannot merge",
      })
      -- rm(old, "duplicate", root)
    else
      local ok, msg
      if not opts.dry_run then
        -- os.rename signals failure via `nil, errmsg` returns instead of raising
        ok, msg = os.rename(old, new)
      end
      if opts.dry_run or ok then
        res = true
        table.insert(ret.migrated, {
          root = root,
          new_name = new_name,
          old_dir = old,
          new_dir = new,
        })
      else
        table.insert(ret.errors, {
          type = "migration",
          root = root,
          new_name = new_name,
          old_dir = old,
          new_dir = new,
          msg = msg,
        })
      end
    end
    return res
  end

  local function mv_session(dir, name, old, new)
    local src, tgt = util.path.join(dir, old), util.path.join(dir, new)
    if util.path.exists(tgt) then
      table.insert(ret.errors, {
        type = "session_migration",
        root = dir,
        old_file = old,
        new_file = new,
        msg = "Target session exists",
      })
      return
    end
    local ok, msg
    if not opts.dry_run then
      -- os.rename signals failure via `nil, errmsg` returns instead of raising
      ok, msg = os.rename(src, tgt)
    end
    if opts.dry_run or ok then
      if not opts.dry_run then
        -- Move the session's state dir along with the file, otherwise it gets orphaned.
        -- The project might still be in the legacy flat layout (state dir as a
        -- direct sibling of the session file), account for both.
        local old_base, new_base = old:gsub("%.json$", ""), new:gsub("%.json$", "")
        local state_src = util.path.join(dir, ".state", old_base)
        if not util.path.exists(state_src) then
          -- The project might still use the legacy flat layout
          state_src = util.path.join(dir, old_base)
        end
        if util.path.exists(state_src) then
          util.path.mkdir(util.path.join(dir, ".state"))
          local sok, smsg = os.rename(state_src, util.path.join(dir, ".state", new_base))
          if not sok then
            table.insert(ret.errors, {
              type = "session_migration",
              root = dir,
              old_file = state_src,
              new_file = util.path.join(dir, ".state", new_base),
              msg = smsg,
            })
          end
        end
      end
      ret.migrated[#ret.migrated].sessions = ret.migrated[#ret.migrated].sessions or {}
      ret.migrated[#ret.migrated].sessions[#ret.migrated[#ret.migrated].sessions + 1] =
        { name = name, old = old, new = new }
    else
      table.insert(ret.errors, {
        type = "session_migration",
        root = dir,
        old_file = old,
        new_file = new,
        msg = msg,
      })
    end
  end

  for name, typ in vim.fs.dir(opts.old_root) do
    -- Dot entries hold shared state (.state/.context), never projects. Without
    -- this check they would be treated as session-less projects and deleted.
    if typ == "directory" and name:sub(1, 1) ~= "." then
      local project_dir = util.path.join(opts.old_root, name)
      ---@param entry { name: string, type: string  }
      ---@return [string, string, string]?
      local pred = function(entry, _)
        if entry.type ~= "file" then
          return
        end
        local serialized_name = entry.name:match("^(.*)%.json$")
        if not serialized_name then
          return
        end
        local deserialized_name = serialized_name:gsub("^([a-z]+_)", function(v)
          return vim.tbl_contains({ "feat_", "fix_", "renovate_" }, v) and (v:gsub("_$", "/")) or v
        end)
        return {
          deserialized_name,
          serialized_name .. ".json",
          util.path.escape(deserialized_name) .. ".json",
        }
      end
      local save_files = util.path.ls(project_dir, pred) ---@type [string, string, string][]
      if #save_files == 1 and save_files[1][1] == "" then
        save_files = {}
      end
      if save_files[1] then
        local save_contents =
          util.path.load_json_file(util.path.join(project_dir, save_files[1][2]))
        local cwd = save_contents.global.cwd
        if not cwd or cwd == "" or not util.path.is_absolute(cwd) then
          rm(project_dir, "broken", cwd)
        elseif util.path.exists(cwd) then
          local ctx = get_ctx(cwd)
          if ctx then
            if ctx.project.data_dir ~= project_dir then
              if mv(project_dir, ctx.project.data_dir, cwd, ctx.project.name) then
                for _, session in ipairs(save_files) do
                  if session[2] ~= session[3] then
                    mv_session(
                      opts.dry_run and project_dir or ctx.project.data_dir,
                      unpack(session)
                    )
                  elseif session[1] == "" then
                    rm(
                      util.path.join(opts.dry_run and project_dir or ctx.project.data_dir, ".json"),
                      "broken",
                      cwd
                    )
                  end
                end
              end
            else
              table.insert(ret.skipped, { root = cwd, name = ctx.project.name })
            end
          else
            -- FIXME: This would delete related sessions, not sure if sensible for a broader application
            rm(project_dir, "deactivated", cwd)
          end
        else
          rm(project_dir, "missing", cwd)
        end
      else
        rm(project_dir, "empty")
      end
    end
  end
  return ret
end

--- Return information about the currently active session.
--- Includes autosession information, if it is an autosession.
---@param opts {with_snapshot?: boolean}?
---@return ActiveAutosessionInfo? active_info #
--- Information about the active session, even if not an autosession.
--- Always includes snapshot configuration, session meta config and
--- whether it is an autosession. For autosessions, also includes
--- autosession config.
function M.info(opts)
  local cur = Session.get_global()
  if not cur then
    return
  end
  opts = opts or {}
  local core_info = cur:info()
  local is_auto = false
  local autosession_config, autosession_data
  if cur and is_autosession(cur) then
    ---@cast cur ActiveAutosession<Session.Target>
    is_auto = true
    autosession_config = assert(cur.meta).autosession
    autosession_data = opts.with_snapshot
      and util.path.load_json_file(
        util.path.get_autosession_file(cur.name, autosession_config.project.data_dir)
      )
  end
  ---@type ActiveAutosessionInfo
  local res = vim.tbl_extend("error", core_info, {
    is_autosession = is_auto,
    autosession_config = autosession_config,
    autosession_data = autosession_data,
  })
  return res
end

return util.lazy_setup_wrapper(M)
