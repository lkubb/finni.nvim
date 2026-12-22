-- This module defines a similar interface to resession, which allows manual
-- and interactive session management.

local Config = require("finni.config")
local Session = require("finni.core.session")
local util = require("finni.util")

--- Interactive API, (mostly) compatible with stevearc/resession.nvim.
---@class finni.session
local M = {}

---@namespace finni.session
---@using finni.core

--- Derive or ask user for session save file name
---@generic Opts
---@param tab_scoped? boolean #
---@param callback fun(name?: string, opts?: Opts)
---@param opts? Opts
--- Whether the saving session is a tab-scoped one. Defaults to false.
---@return string? session_name #
local function get_save_name(tab_scoped, callback, opts)
  local current
  if tab_scoped then
    current = Session.get_tabid()
  else
    current = Session.get_global()
  end
  if current then
    return current.name
  end
  vim.ui.input({ prompt = "Session name" }, function(selected)
    if selected then
      callback(selected, opts)
    end
  end)
end

--- Check if a session with this configuration is already attached and return it if so
---@generic T: Session.Target
---@overload fun(name: string, opts: DirParam, tabid: TabID, session_file: string?, state_dir: string?, context_dir: string?): ActiveSession<Session.TabTarget>?
---@overload fun(name: string, opts: DirParam, tabid: true, session_file: string?, state_dir: string?, context_dir: string?): ActiveSession<Session.TabTarget>?
---@overload fun(name: string, opts: DirParam, tabid: false, session_file: string?, state_dir: string?, context_dir: string?): ActiveSession<T>?
---@overload fun(name: string, opts: DirParam, tabid: nil, session_file: string?, state_dir: string?, context_dir: string?): ActiveSession<Session.GlobalTarget>?
---@param name string Name of the session to find
---@param opts DirParam Session dir override
---@param tabid? TabID|false
--- Pass expected tab ID or `true` to filter for any tab session.
--- Pass `nil` for a global session.
--- Pass `false` for either.
---@param session_file? string Session file (snapshot) path to match against
---@param state_dir? string Session-associated data path to match against
---@param context_dir? string Context-associated data path to match against
---@return ActiveSession<T>? matching_active_session #
local function find_attached(name, opts, tabid, session_file, state_dir, context_dir)
  local attached = Session.get_named(name)
  if not attached then
    return
  end
  if not (session_file and state_dir and context_dir) then
    session_file, state_dir, context_dir =
      util.path.get_session_paths(name, opts.dir or Config.session.dir)
  end
  if
    (tabid == false or (tabid == true and not not attached.tabid) or attached.tabid == tabid)
    and attached.session_file == session_file
    and attached.state_dir == state_dir
    and attached.context_dir == context_dir
  then
    return attached
  end
end

--- Get a session with the specified configuration. If a session with this configuration
--- (name + session_file + state_dir + tabid) exists, update its other options and return it,
--- otherwise create a new one.
---@generic T: Session.Target
---@overload fun(name: string, opts: Session.InitOptsWithMeta & DirParam, tabid: nil): IdleSession<Session.GlobalTarget>|ActiveSession<Session.GlobalTarget>, TypeGuard<ActiveSession<Session.GlobalTarget>>
---@overload fun(name: string, opts: Session.InitOptsWithMeta & DirParam, tabid: TabID): IdleSession<Session.TabTarget>|ActiveSession<Session.TabTarget>, TypeGuard<ActiveSession<Session.TabTarget>>
---@param name string Name of session to get/create
---@param opts Session.InitOptsWithMeta & DirParam
---@param tabid? TabID Target tab number of session, if any
---@return IdleSession<T>|ActiveSession<T> session
---@return TypeGuard<ActiveSession<T>> is_attached Whether we referenced an already attached session.
-- Note: TypeGuard does not work this way! It's only applied to the first *argument*.
local function get_session(name, opts, tabid)
  local session_file, state_dir, context_dir =
    util.path.get_session_paths(name, opts.dir or Config.session.dir)
  local session_opts = Session.init_opts(opts)
  local attached =
    find_attached(name, { dir = opts.dir }, tabid, session_file, state_dir, context_dir)
  if attached then
    attached:update(session_opts)
    return attached, true
  end
  return Session.create_new(name, session_file, state_dir, context_dir, session_opts, tabid), false
end

--- Save the current global or tabpage state to a named session.
---@param name string Name of the session
---@param opts? SaveOpts & PassthroughOpts
---@param target_tabpage? TabID Only save this tabpage (instead of everything)
local function save(name, opts, target_tabpage)
  ---@type SaveOpts & PassthroughOpts
  opts = vim.tbl_extend("keep", opts --[[@as table]] or {}, {
    notify = true,
    attach = true,
  })
  local session, attached = get_session(name, opts, target_tabpage)
  if not session:save(opts) then
    return
  end
  -- Detach behavior differences to Resession:
  --   * For tabpage save, Resession always detaches the global session + a session with the same name here, (re-)attaches afterwards.
  --   * For global save, Resession always detaches all tabpage ones and attaches/detaches the global one afterwards.
  -- We use the same handling for both types:
  --   * With attach=true, we only detach any session with the same name if it's not saved to the same file/of the same type. We also leave the other type untouched.
  --   * With attach=false, we only detach any session with the same name if is saved to the same file and of the same type.
  -- In essence, we allow both session types to coexist here and avoid detaching and then reattaching the same session since we have autosave behavior.
  -- We also don't detach when the current session is saved to another directory with the same name, e.g. as a backup.
  -- (Resession allows coexistence only when loading a global session with reset=false while a tabpage one is attached, but detaches the tabpage one if the global one is saved).
  -- TODO: Improve the handling of simultaneous session types.
  if attached ~= opts.attach then
    local existing = Session.get_named(name)
    if existing then
      -- The session was just saved under a possibly different configuration,
      -- a detach autosave would overwrite that state
      existing:detach("save", vim.tbl_extend("force", opts --[[@as table]], { save = false }))
    end
  end
  if opts.attach then
    -- written for type checking, otherwise just session:attach()
    session = session:attach() -- luacheck: ignore
  end
end

--- Save the current global state to disk
---@param name? string #
--- Name of the global session to save.
--- If not provided, takes name of attached one or prompts user.
---@param opts? SaveOpts & PassthroughOpts
function M.save(name, opts)
  name = name or get_save_name(false, M.save, opts)
  if not name then
    return
  end
  save(name, opts)
end

--- Save the state of the current tabpage to disk
---@param name? string #
--- Name of the tabpage session to save.
--- If not provided, takes name of attached one in current tabpage or prompts user.
---@param opts? SaveOpts & PassthroughOpts
function M.save_tab(name, opts)
  name = name or get_save_name(true, M.save_tab, opts)
  if not name then
    return
  end
  save(name, opts, vim.api.nvim_get_current_tabpage())
end

--- Save all currently attached sessions to disk
M.save_all = Session.save_all

--- Prompt user for name of session to load from session dir
---@generic Opts
---@param callback fun(name?: string, opts?: Opts)
---@param opts? LoadOpts & PassthroughOpts
---@return string?
local function get_load_name(callback, opts)
  local sessions = M.list({ dir = opts and opts.dir or nil })
  if vim.tbl_isempty(sessions) then
    vim.notify("No saved sessions", vim.log.levels.WARN)
    return
  end
  local select_opts = { kind = "resession_load", prompt = "Load session" }
  if Config.load.detail then
    ---@type table<string, {cwd?: string, tab_scoped?: boolean}?>
    local session_meta = {}
    for _, session_name in ipairs(sessions) do
      local filename, state_dir =
        util.path.get_session_paths(session_name, opts and opts.dir or Config.session.dir)
      ---@type {cwd?: string, tab_scoped?: boolean}?
      local meta = util.path.load_json_file(util.path.get_session_meta_file(state_dir))
      if not meta then
        -- Sessions saved before the meta sidecar existed: parse the full snapshot
        local data = util.path.load_json_file(filename) ---@type Snapshot?
        if data then
          meta = {
            tab_scoped = data.tab_scoped,
            cwd = data.tab_scoped and assert(assert(data.tabs[1]).cwd) or data.global.cwd,
          }
        end
      end
      session_meta[session_name] = meta
    end
    select_opts.format_item = function(session_name)
      local meta = session_meta[session_name]
      local formatted = session_name
      if meta and meta.cwd then
        if meta.tab_scoped then
          formatted = formatted .. (" (tab) [%s]"):format(util.path.shorten_path(meta.cwd))
        else
          formatted = formatted .. (" [%s]"):format(util.path.shorten_path(meta.cwd))
        end
      end
      return formatted
    end
  end
  vim.ui.select(sessions, select_opts, function(selected)
    if selected then
      callback(selected, opts)
    end
  end)
end

--- Load a session from disk.
---
--- Note: The default value of `opts.reset = "auto"` resets when loading a normal session,
--- but _not_ when loading a tab-scoped session.
---@param name? string #
--- Name of the session to load from session dir.
--- If not provided, prompts user.
---@param opts? LoadOpts & PassthroughOpts #
function M.load(name, opts)
  name = name or get_load_name(M.load, opts)
  if not name then
    return
  end
  opts = vim.tbl_extend("keep", opts --[[@as table]] or {}, {
    reset = "auto",
    attach = true,
  })
  local session_file, state_dir, context_dir =
    util.path.get_session_paths(name, opts.dir or Config.session.dir)
  local session, snapshot = Session.from_snapshot(name, session_file, state_dir, context_dir, opts)
  if not session then
    return
  end
  if opts.reset == "auto" then
    opts.reset = not session.tab_scoped
  end
  ---@cast opts LoadOptsParsed & PassthroughOpts
  -- If we're going to possibly switch sessions, detach _before_ loading a new session.
  -- This is in contrast to resession, which does this implicitly after loading the new one.
  -- We need to do it eagerly because autosave is baked into the detach logic.
  -- TODO: Consider optionally keeping persistent tab sessions
  if opts.reset == true then
    -- We're going to close everything, detach both global and all tab scoped sessions.
    -- Autosave would not be triggered otherwise.
    for _, attached in ipairs(Session.get_all()) do
      attached:detach("load", opts)
    end
    -- Possible leftovers will be closed in snapshot restoration
  elseif opts.attach and not session.tab_scoped then
    -- Difference to Resession:
    -- If we're loading a new global session, detach a previous one.
    -- This means we're keeping a global session and tabpage-scoped ones at the same time.
    -- Resession always detaches a global session, even when only loading a tabpage-scoped one.
    -- It does not however detach all tabpage-scoped ones when loading a global one without reset.
    -- TODO: Think about implications and the general interplay between global and tab-scoped sessions.
    local current_global = Session.get_global()
    if current_global then
      current_global:detach("load", opts)
    end
  end
  -- Ensure we don't have an existing session named the same as the new one.
  -- TODO: Consider erroring instead? This is somewhat undefined since detaching
  --       after loading the same session's file might have triggered autosave,
  --       but the loaded contents are from before the save.
  --       Seems like implicit, but expected behavior? It might desync modified buffers though.
  local name_clash = Session.get_named(name)
  if name_clash then
    name_clash:detach("load", opts)
  end
  local restored_session = session:restore(opts, snapshot)
  if opts.attach then
    restored_session:attach()
  end
end

--- Detach from the sessions matching the target (or all active sessions if unspecified).
M.detach = Session.detach

--- Session addressing scopes, e.g. for `detach`. See `finni.core.session.target`.
M.target = Session.target

--- List all available saved sessions in session dir
---@param opts? DirParam
---@return string[] sessions_in_dir #
function M.list(opts)
  ---@type ListOpts
  opts = opts or {}
  local session_dir = util.path.get_session_dir(opts.dir or Config.session.dir)
  if not util.path.exists(session_dir) then
    return {}
  end
  return util.path.ls(session_dir, function(entry)
    if entry.type ~= "file" then
      return
    end
    local encoded = entry.name:match("^(.+)%.json$")
    return encoded and util.path.unescape(encoded) or nil
  end, Config.load.order)
end

--- Ask user for session name to delete
---@param opts DirParam
---@return string? session_name #
local function get_delete_name(opts)
  local sessions = M.list({ dir = opts.dir })
  if vim.tbl_isempty(sessions) then
    vim.notify("No saved sessions", vim.log.levels.WARN)
    return
  end
  vim.ui.select(
    sessions,
    { kind = "resession_delete", prompt = "Delete session" },
    function(selected)
      if selected then
        M.delete(selected, { dir = opts.dir })
      end
    end
  )
end

--- Delete a saved session from session dir
---@param name? string #
--- Name of the session. If not provided, prompts user
---@param opts? DeleteOpts & PassthroughOpts
function M.delete(name, opts)
  ---@type DeleteOpts & PassthroughOpts
  opts = opts or {}
  name = name or get_delete_name({ dir = opts.dir })
  if not name then
    return
  end
  local session ---@type Session<Session.Target>
  local active_session = find_attached(name, { dir = opts.dir }, false)
  if active_session then
    -- Saving a session that is being deleted would just recreate its file
    session = active_session:detach(
      "delete",
      vim.tbl_extend("force", opts --[[@as table]], { save = false })
    )
  else
    local session_file, state_dir, context_dir =
      util.path.get_session_paths(name, opts.dir or Config.session.dir)
    session = Session.create_new(name, session_file, state_dir, context_dir, {}, nil)
  end
  session:delete({ notify = opts.notify, silence_errors = opts.silence_errors })
end

return util.lazy_setup_wrapper(M)
