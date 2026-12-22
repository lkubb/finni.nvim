local Config = require("finni.config")
local util = require("finni.util")

local lazy_require = util.lazy_require
local Snapshot = lazy_require("finni.core.snapshot")
local log = lazy_require("finni.log")

---@diagnostic disable-next-line: deprecated
local uv = vim.uv or vim.loop

---@class finni.core.session
local M = {}

---@namespace finni.core

--- All currently attached sessions, in attach order.
--- The single source of truth for session registration: every lookup derives
--- from this list, so the bookkeeping cannot desync. Mutated only by
--- `IdleSession:attach` and `ActiveSession:detach`.
---@type (ActiveSession<Session.TabTarget>|ActiveSession<Session.GlobalTarget>)[]
local registry = {}

---@param session Session<Session.Target>|IdleSession<Session.Target>|ActiveSession<Session.Target>
---@return boolean registered
local function registry_contains(session)
  for _, registered in ipairs(registry) do
    if registered == session then
      return true
    end
  end
  return false
end

---@param session Session<Session.Target>|ActiveSession<Session.Target>
local function registry_remove(session)
  for i, registered in ipairs(registry) do
    if registered == session then
      table.remove(registry, i)
      return
    end
  end
end

---@return ActiveSession<Session.GlobalTarget>? global_session
local function registry_global()
  for _, session in ipairs(registry) do
    if not session.tab_scoped then
      return session --[[@as ActiveSession<Session.GlobalTarget>]]
    end
  end
end

---@param name string
---@return (ActiveSession<Session.TabTarget>|ActiveSession<Session.GlobalTarget>)? named_session
local function registry_by_name(name)
  for _, session in ipairs(registry) do
    if session.name == name then
      return session
    end
  end
end

---@param tabid TabID
---@return ActiveSession<Session.TabTarget>? tab_session
local function registry_by_tab(tabid)
  for _, session in ipairs(registry) do
    if session.tab_scoped and session.tabid == tabid then
      return session --[[@as ActiveSession<Session.TabTarget>]]
    end
  end
end

---@param session_file string
---@param silence_errors? boolean
---@return Snapshot?
local function load_snapshot(session_file, silence_errors)
  local snapshot = util.path.load_json_file(session_file)
  if not snapshot then
    if not silence_errors then
      error(('Could not find session "%s"'):format(session_file))
    end
    return
  end
  return snapshot
end

-- Not sure how assigning Session<T: SessionTarget> is supposed to work with separate definitions.

---@generic T: Session.Target
---@type Session<T> ---@diagnostic disable-line generic-constraint-mismatch
local Session = {} ---@diagnostic disable-line: assign-type-mismatch,missing-fields
---@generic T: Session.Target
---@type PendingSession<T> ---@diagnostic disable-line generic-constraint-mismatch
local PendingSession = {} ---@diagnostic disable-line: assign-type-mismatch,missing-fields
---@generic T: Session.Target
---@type IdleSession<T> ---@diagnostic disable-line generic-constraint-mismatch
local IdleSession = {} ---@diagnostic disable-line: assign-type-mismatch,missing-fields
---@generic T: Session.Target
---@type ActiveSession<T> ---@diagnostic disable-line generic-constraint-mismatch
local ActiveSession = {} ---@diagnostic disable-line: assign-type-mismatch,missing-fields

--- All options that configure a session's behavior and the contents of its snapshots.
--- They can be passed at creation and update time and are forwarded to snapshot
--- creation on every (auto)save.
--- Single source of truth: every site that copies session options between tables
--- derives from this list (together with `M.init_opts`), otherwise newly added
--- options get silently dropped somewhere along the way.
local SESSION_OPTS = {
  -- Session handling
  "autosave_enabled",
  "autosave_interval",
  "autosave_notify",
  "meta",
  -- snapshot.CreateOpts part. These can be defined even when loading to be able
  -- to configure later saves. They currently don't affect loading though.
  "modified",
  "options",
  "buf_filter",
  "tab_buf_filter",
  "changelist",
  "jumps",
  "global_marks",
  "local_marks",
  "command_history",
  "search_history",
  "input_history",
  "expr_history",
  "debug_history",
}

--- Extract session init/update options (+ attach/detach hooks) from a larger
--- option table like SaveOpts/LoadOpts.
---@param opts table Table to extract the options from
---@return Session.InitOptsWithMeta session_opts
function M.init_opts(opts)
  local extracted = {}
  for _, opt in ipairs(SESSION_OPTS) do
    extracted[opt] = opts[opt]
  end
  extracted.on_attach = opts.on_attach
  extracted.on_detach = opts.on_detach
  return extracted
end

---@generic T: Session.Target
function Session.new(name, session_file, state_dir, context_dir, opts, tabid, needs_restore)
  if tabid == true then
    ---@diagnostic disable-next-line: unnecessary-assert
    assert(needs_restore, "tabid must not be `true` unless needs_restore is set as well")
  end
  ---@type Session.Config
  local config = {
    -- Session.Config native part
    session_file = session_file,
    state_dir = state_dir,
    context_dir = context_dir,
    -- We need to query defaults for these values during load since we cannot
    -- dynamically reconfigure them easily
    autosave_enabled = util.opts.coalesce("autosave_enabled", false, opts, Config.session) --[[@as boolean]],
    autosave_interval = opts.autosave_interval or Config.session.autosave_interval,
    -- internals
    name = name,
    tabid = tabid ~= true and tabid or nil,
    tab_scoped = not not tabid,
    needs_restore = needs_restore,
    _on_attach = {},
    _on_detach = {},
  }
  for _, opt in ipairs(SESSION_OPTS) do
    -- The nil-guard keeps the autosave defaults above from being clobbered
    if opts[opt] ~= nil then
      config[opt] = opts[opt] ---@diagnostic disable-line: no-unknown
    end
  end
  ---@type PendingSession<T>|IdleSession<T>
  local self
  if needs_restore then ---@diagnostic disable-line: unnecessary-if
    self = setmetatable(config --[[@as table]], {
      __index = PendingSession,
    })
  else
    self = setmetatable(config --[[@as table]], {
      __index = IdleSession,
    })
  end
  if opts.on_attach then
    self:add_hook("attach", opts.on_attach)
  end
  if Config.session.on_attach then
    self:add_hook("attach", Config.session.on_attach)
  end
  if opts.on_detach then
    self:add_hook("detach", opts.on_detach)
  end
  if Config.session.on_detach then
    self:add_hook("detach", Config.session.on_detach)
  end
  -- emmylua cannot unify the opaque generic T with the overloads' expanded target union
  return self ---@diagnostic disable-line: return-type-mismatch
end

function Session.from_snapshot(name, session_file, state_dir, context_dir, opts)
  local snapshot = load_snapshot(session_file, opts.silence_errors)
  if not snapshot then
    return
  end
  local session_opts = M.init_opts(opts)
  -- `snapshot.tab_scoped or nil` tripped up emmylua
  if snapshot.tab_scoped then
    return Session.new(name, session_file, state_dir, context_dir, session_opts, true, true),
      snapshot
  end
  return Session.new(name, session_file, state_dir, context_dir, session_opts, nil, true), snapshot
end

function Session:add_hook(event, hook)
  local key = "_on_" .. event
  self[key][#self[key] + 1] = hook
  return self
end

function Session:update(opts)
  local update_autosave = false
  vim
    .iter(SESSION_OPTS) ---@diagnostic disable-line: redundant-parameter
    :each(function(attr)
      if opts[attr] ~= nil and self[attr] ~= opts[attr] then
        self[attr] = opts[attr]
        if attr == "autosave_enabled" or attr == "autosave_interval" then
          update_autosave = true
        end
      end
    end)
  if opts.on_attach then
    self._on_attach = {}
    self:add_hook("attach", opts.on_attach)
    if Config.session.on_attach then
      self:add_hook("attach", Config.session.on_attach)
    end
  end
  if opts.on_detach then
    self._on_detach = {}
    self:add_hook("detach", opts.on_detach)
    if Config.session.on_detach then
      self:add_hook("detach", Config.session.on_detach)
    end
  end
  if update_autosave and self:is_attached() then
    ---@cast self ActiveSession<Session.Target>
    self:_setup_autosave()
  end
end

function Session:restore(opts, snapshot)
  opts = opts or {}
  snapshot = snapshot or load_snapshot(self.session_file, opts.silence_errors)
  if not snapshot then
    -- The snapshot does not exist, errors were silenced, it might be fine to begin using it
    return self, false
  end
  log.trace("Loading session `%s`. Data: %s", self.name, snapshot)
  local load_opts = vim.tbl_extend(
    "keep",
    self:opts() --[[@as table]],
    opts --[[@as table]],
    { attach = false, reset = "auto" }
  )
  local tabid = Snapshot.restore_as(self.name, snapshot, load_opts)
  if self.tab_scoped then
    self.tabid = assert(tabid, "Restored session defined as tab-scoped, but did not receive tabid")
  else
    assert(not tabid, "Restored session defined as global, but received tabid")
  end
  return self, true
end

function PendingSession:restore(opts, snapshot)
  self.needs_restore = nil
  local self_idle = setmetatable(self, { __index = IdleSession })
  return self_idle:restore(opts, snapshot)
end

function Session:is_attached()
  -- Identity-based: only the exact registered instance counts as attached
  return registry_contains(self)
end

function Session:opts()
  local opts = {
    -- Paths, as information for hooks
    session_file = self.session_file,
    state_dir = self.state_dir,
    context_dir = self.context_dir,
  }
  for _, opt in ipairs(SESSION_OPTS) do
    opts[opt] = self[opt] ---@diagnostic disable-line: no-unknown
  end
  return opts
end

function Session:info()
  return vim.tbl_extend("error", self:opts(), {
    name = self.name,
    tabid = self.tabid,
    tab_scoped = self.tab_scoped,
  }) --[[@as ActiveSessionInfo]]
end

function Session:delete(opts)
  opts = opts or {}
  if util.path.delete_file(self.session_file) then
    util.path.rmdir(self.state_dir, { recursive = true })
    if opts.notify ~= false then
      vim.notify(('Deleted session "%s"'):format(self.name))
    end
  elseif not opts.silence_errors then
    error(('No session "%s"'):format(self.session_file))
  end
end

---@generic T: Session.Target
function IdleSession:attach()
  -- Enforce the registration invariants (unique name, one global session, one
  -- session per tab) explicitly. Callers detach beforehand, so a displacement
  -- means a caller bug - warn and displace safely instead of leaking the old
  -- session. The displaced session must not autosave: the new session's
  -- snapshot has usually been restored already, saving the displaced one now
  -- would overwrite its file with the new session's state.
  for _, registered in ipairs(M.get_all()) do
    if
      registered ~= self
      and (
        registered.name == self.name
        or (not registered.tab_scoped and not self.tab_scoped)
        or (registered.tab_scoped and self.tab_scoped and registered.tabid == self.tabid)
      )
    then
      log.warn(
        "Attaching session `%s` displaces already attached session `%s`. This is likely a bug.",
        self.name,
        registered.name
      )
      registered:detach("displaced", { save = false, reset = false })
    end
  end
  self = setmetatable(self, { __index = ActiveSession })
  ---@cast self ActiveSession<T>
  -- emmylua cannot unify the opaque generic T with the expanded target union
  registry[#registry + 1] = self ---@diagnostic disable-line: assign-type-mismatch
  for _, hook in ipairs(self._on_attach) do
    local res, msg = pcall(hook, self)
    if not res then
      log.error("Failed running attach hook: %s", msg)
    end
  end
  self:_setup_autosave()
  return self
end

function ActiveSession:_setup_autosave()
  if self._timer then
    self._timer:stop()
    self._timer:close()
    self._timer = nil
  end
  if self.autosave_enabled then
    self._timer = assert(uv.new_timer(), "Failed creating autosave timer")
    self._timer:start(
      self.autosave_interval * 1000,
      self.autosave_interval * 1000,
      vim.schedule_wrap(function()
        -- Re-check we're still attached in case the timer fired right before detaching
        if self:is_attached() then
          self:autosave()
        end
      end)
    )
  end
end

function ActiveSession:attach()
  return self
end

function IdleSession:save(opts)
  ---@type Session.KnownHookOpts.SideEffects
  local default_hook_opts = { attach = true, reset = false }
  ---@diagnostic disable-next-line: assign-type-mismatch
  ---@type Session.Init.Paths & Session.Init.Autosave & Session.Init.Meta & snapshot.CreateOpts & Session.KnownHookOpts & PassthroughOpts
  local save_opts = vim.tbl_extend(
    "keep",
    self:opts() --[[@as table]],
    opts --[[@as table]] or {},
    default_hook_opts --[[@as table]]
  )
  if
    not Snapshot.save_as(
      self.name,
      save_opts,
      self.tabid,
      save_opts.session_file,
      save_opts.state_dir,
      save_opts.context_dir
    )
  then
    return false
  end
  if save_opts.notify ~= false then
    vim.notify(('Saved session "%s"'):format(self.name))
  end
  return true
end

function ActiveSession:autosave(opts, force)
  if not (force or self.autosave_enabled) then
    return
  end
  opts = opts or {}
  local notify = util.opts.coalesce(
    "autosave_notify",
    true,
    { autosave_notify = opts.notify },
    opts,
    self,
    Config.session
  )
  local save_opts = vim.tbl_extend("keep", { notify = notify }, opts --[[@as table]])
  self:save(save_opts)
end

function ActiveSession:detach(reason, opts)
  if not self:is_attached() then
    -- Idempotent: stale references and re-entrant calls are harmless no-ops
    return self
  end
  reason = reason or "request"
  -- Operate on a copy: these opts are mutated below and callers share one table
  -- across whole detach loops - the first session's save decision would stick
  -- to all following ones (and leak into subsequent restore opts) otherwise.
  opts = vim.tbl_extend("force", {}, opts --[[@as table]] or {})
  assert(opts.reset ~= "auto", "reset='auto' must be resolved by the caller")

  -- Deregister FIRST: everything after this point can re-enter (the tabclose
  -- below fires TabClosedPre synchronously) or throw. Getters, autocmd handlers
  -- and timer callbacks must not observe a half-detached session.
  registry_remove(self)
  if self._timer then
    self._timer:stop()
    self._timer:close()
    self._timer = nil
  end
  for _, hook in ipairs(self._on_detach) do
    local res, opts_or_msg = pcall(hook, self, reason, opts)
    if not res then
      log.error("Failed running detach hook: %s", opts_or_msg)
    elseif type(opts_or_msg) == "table" then
      opts = opts_or_msg
    elseif opts_or_msg ~= nil then
      -- The contract allows hooks to return new opts or nil. Anything else must
      -- not break the detach (autosave + deregistration would never happen).
      log.warn("Ignoring invalid detach hook return value (expected table or nil): %s", opts_or_msg)
    end
  end
  -- The reason is purely informational (for hooks); saving is controlled
  -- exclusively via the save/notify opts
  if opts.save == nil then
    opts.save = self.autosave_enabled
  end
  if opts.save then
    self:autosave({ notify = opts.notify }, true)
  end
  if opts.reset then
    if self.tab_scoped then
      ---@cast self ActiveSession<Session.TabTarget>
      if vim.api.nvim_tabpage_is_valid(self.tabid) then
        if #vim.api.nvim_list_tabpages() == 1 then
          -- tabclose cannot close the last tabpage (E784), resetting in place
          -- is the equivalent intent
          require("finni.core.layout").close_everything()
        else
          local ok, err =
            pcall(vim.cmd.tabclose, { vim.api.nvim_tabpage_get_number(self.tabid), bang = true })
          if not ok then
            log.warn("Failed closing the session's tabpage: %s", err)
          end
        end
      end
      -- TODO: Consider unloading associated buffers? (cave: should happen even on tab_closed)
    else
      ---@cast self ActiveSession<Session.GlobalTarget>
      -- TODO: Everything except tabs with associated sessions?
      require("finni.core.layout").close_everything()
    end
  end
  if self.tab_scoped then
    ---@cast self ActiveSession<Session.TabTarget>
    self.tabid = nil
  end
  return setmetatable(self, { __index = IdleSession })
end

--- Detaching a session that is not attached is a no-op.
function IdleSession:detach()
  return self
end

PendingSession = vim.tbl_extend("keep", PendingSession, Session) ---@diagnostic disable-line: assign-type-mismatch
IdleSession = vim.tbl_extend("keep", IdleSession, Session) ---@diagnostic disable-line: assign-type-mismatch
ActiveSession = vim.tbl_extend("keep", ActiveSession, IdleSession) ---@diagnostic disable-line: assign-type-mismatch

--- Prune tabpage sessions with invalid tab IDs.
--- Note: Shouldn't usually be necessary because
---   - on nvim <0.12, we're pruning on TabClosed
---   - on nvim >=0.12, we're autodetaching on TabClosedPre
local function prune_tabpage_sessions()
  -- Iterate a snapshot, detach mutates the registry
  for _, session in ipairs(vim.list_slice(registry)) do
    if session.tab_scoped and not vim.api.nvim_tabpage_is_valid(session.tabid) then
      -- The tabpage is gone, so its state cannot be snapshotted anymore
      session:detach("tab_closed", { save = false })
    end
  end
end

--- Detach all sessions (global + tab-scoped).
---@param reason Session.DetachReasonBuiltin|string Reason to pass to detach handlers.
---@param opts Session.DetachOpts & PassthroughOpts
---@return boolean detached Whether we detached from any session
function M.detach_all(reason, opts)
  local detached = false
  for _, session in ipairs(M.get_all()) do
    session:detach(reason, opts)
    detached = true
  end
  return detached
end

---@generic T: Session.Target
---@overload fun(name: string, session_file: string, state_dir: string, context_dir: string, opts: Session.InitOptsWithMeta): IdleSession<Session.GlobalTarget>
---@overload fun(name: string, session_file: string, state_dir: string, context_dir: string, opts: Session.InitOptsWithMeta, tabid: nil): IdleSession<Session.GlobalTarget>
---@overload fun(name: string, session_file: string, state_dir: string, context_dir: string, opts: Session.InitOptsWithMeta, tabid: TabID): IdleSession<Session.TabTarget>
---@param name string
---@param session_file string
---@param state_dir string
---@param context_dir string
---@param opts Session.InitOptsWithMeta
---@param tabid? TabID
---@return IdleSession<T>
function M.create_new(name, session_file, state_dir, context_dir, opts, tabid)
  -- help emmylua resolve to the proper type with this conditional
  if tabid then
    return Session.new(name, session_file, state_dir, context_dir, opts, tabid)
  end
  ---@diagnostic disable-next-line: return-type-mismatch
  return Session.new(name, session_file, state_dir, context_dir, opts)
end

---@generic T: Session.Target
---@param name string
---@param session_file string
---@param state_dir string
---@param context_dir string
---@param opts Session.InitOptsWithMeta & finni.SideEffects.SilenceErrors
---@return PendingSession<T>?
---@return Snapshot?
function M.from_snapshot(name, session_file, state_dir, context_dir, opts)
  return Session.from_snapshot(name, session_file, state_dir, context_dir, opts)
end

---@generic T: Session.Target
---@return ActiveSession<T>[]
function M.get_all()
  prune_tabpage_sessions()
  local global = registry_global()
  ---@type ActiveSession<T>[]
  local res = global and { global } or {}
  for _, session in ipairs(registry) do
    if session.tab_scoped then
      res[#res + 1] = session
    end
  end
  return res
end

---@return table<TabID, ActiveSession<Session.TabTarget>>
function M.get_tabs()
  prune_tabpage_sessions()
  local res = {} ---@type table<TabID, ActiveSession<Session.TabTarget>>
  for _, session in ipairs(registry) do
    if session.tab_scoped then
      res[session.tabid] = session --[[@as ActiveSession<Session.TabTarget>]]
    end
  end
  return res
end

---@generic T: Session.Target
---@param name string The session name to get
---@return ActiveSession<T>?
function M.get_named(name)
  ---@diagnostic disable-next-line: return-type-mismatch
  return registry_by_name(name)
end

---@param tabid? TabID #
---    Tab number the session is associated with. Empty for current tab.
---@return ActiveSession<Session.TabTarget>?
function M.get_tabid(tabid)
  prune_tabpage_sessions()
  return registry_by_tab(tabid or vim.api.nvim_get_current_tabpage())
end

---@return ActiveSession<Session.GlobalTarget>? global_session #
function M.get_global()
  return registry_global()
end

---@generic T: Session.Target
---@return ActiveSession<T>? active_session #
function M.get_active()
  ---@diagnostic disable-next-line: return-type-mismatch
  return M.get_tabid() or registry_global()
end

---@param opts? finni.SideEffects.Notify & PassthroughOpts
---@param is_autosave boolean
local function save_all(opts, is_autosave)
  -- Difference to Resession:
  -- Resession only saves either the global session or all tabpage-scoped ones.
  -- However, it keeps tabpage-scoped sessions active when a global one is attached with reset=false.
  -- TODO: Improve the handling of simultaneous session types.
  for _, session in ipairs(M.get_all()) do
    if is_autosave then
      session:autosave(opts)
    else
      session:save(opts)
    end
  end
end

--- Trigger an autosave for all attached sessions, respecting session-specific
--- `autosave_enabled` configuration. Mostly for internal use.
---@param opts? finni.SideEffects.Notify & PassthroughOpts
function M.autosave(opts)
  save_all(opts, true)
end

--- Save all currently attached sessions to disk
---@param opts? finni.SideEffects.Notify & PassthroughOpts
function M.save_all(opts)
  save_all(opts, false)
end

--- Get the name of the current session
---@return string? current_name #
function M.get_current()
  local session = M.get_active()
  return session and session.name
end

--- Get data/config remembered from attaching the currently active session
---@return ActiveSessionInfo? info #
function M.get_current_data()
  local session = M.get_active()
  return session and session:info()
end

--- Addressing scopes for session operations. Distinct from session names by type,
--- so they can never collide with them (strings always mean session names).
--- Sentinels are compared by their `scope` tag, not by identity, so literal
--- tables like `{ scope = "global" }` are equivalent.
---@type table<"global"|"active"|"active_tab"|"all_tabs", Session.TargetSentinel>
M.target = {
  global = { scope = "global" },
  active = { scope = "active" },
  active_tab = { scope = "active_tab" },
  all_tabs = { scope = "all_tabs" },
}

--- Check whether a target spec is a scope sentinel.
---@param target table
---@return boolean is_sentinel
local function is_sentinel(target)
  ---@diagnostic disable-next-line: undefined-field
  return type(target.scope) == "string" and M.target[target.scope] ~= nil
end

--- Resolve a target spec to the matching attached sessions.
---@param target? Session.TargetSpec #
---   Scope sentinel (see `M.target`), session name, tabid or a list of these.
---   If unspecified, resolves to all attached sessions.
---@return ActiveSession<Session.Target>[] resolved #
---   Freshly allocated, deduplicated list of matching attached sessions
local function resolve(target)
  if target == nil then
    return M.get_all()
  end
  local target_type = type(target)
  if target_type == "string" then
    local named = M.get_named(target)
    return named and { named } or {}
  elseif target_type == "number" then
    local tab = M.get_tabid(target)
    return tab and { tab } or {}
  elseif target_type == "table" then
    if is_sentinel(target) then
      local scope = target.scope
      if scope == "global" then
        local global = M.get_global()
        return global and { global } or {}
      elseif scope == "active" then
        local active = M.get_tabid() or M.get_global()
        return active and { active } or {}
      elseif scope == "active_tab" then
        local tab = M.get_tabid()
        return tab and { tab } or {}
      end
      return vim.tbl_values(M.get_tabs())
    end
    local seen = {} ---@type table<table, true?>
    local resolved = {}
    for _, sub in ipairs(target) do
      for _, session in ipairs(resolve(sub)) do
        if not seen[session] then
          seen[session] = true
          resolved[#resolved + 1] = session
        end
      end
    end
    return resolved
  end
  log.error("Invalid session target: `%s`", target)
  return {}
end

--- Detach from the sessions matching the target (or all active sessions if unspecified).
---@param target? Session.TargetSpec #
---   The scope (see `M.target`)/session name/tabid to detach from, or a list of these.
---   If unspecified, detaches all sessions.
---@param reason? Session.DetachReasonBuiltin|string #
---   Pass a custom reason to detach handlers. Defaults to `request`.
---@param opts? Session.DetachOpts & PassthroughOpts
---@return boolean detached Whether we detached from any session
function M.detach(target, reason, opts)
  reason = reason or "request"
  opts = opts or {}
  if target == nil then
    return M.detach_all(reason, opts)
  end
  local resolved = resolve(target)
  for _, session in ipairs(resolved) do
    session:detach(reason, opts)
  end
  return #resolved > 0
end

local autosave_group
function M.setup()
  autosave_group = vim.api.nvim_create_augroup("FinniAutosave", { clear = true })
  -- TODO: Optionally use ExitPre instead to be able to skip unsaved changes dialog when modified=true?

  -- vim.api.nvim_create_autocmd("ExitPre", {
  --   group = autosave_group,
  --   callback = function()
  --     M.detach(nil, "quit", { reset = true })
  --   end,
  -- })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = autosave_group,
    callback = function()
      -- Trigger detach, which in turn triggers autosave for sessions that have it enabled.
      M.detach(nil, "quit", { notify = false })
    end,
  })

  if vim.fn.has("nvim-0.12") == 1 then
    -- On nvim 0.12+, use TabClosedPre event to react to a tab closing,
    -- which should allow us to save the session before exiting (Note: layout is locked).
    vim.api.nvim_create_autocmd("TabClosedPre", {
      group = autosave_group,
      callback = function()
        -- current tabpage is set to closed one, even if it was not active
        local sess = registry_by_tab(vim.api.nvim_get_current_tabpage())
        if sess then
          sess:detach("tab_closed", {})
        end
      end,
    })
  else
    -- On nvim <0.12, we can only react to a tab already being closed.
    -- Best we can do is forget about the invalid session.
    vim.api.nvim_create_autocmd("TabClosed", {
      group = autosave_group,
      callback = vim.schedule_wrap(prune_tabpage_sessions),
    })
  end
end

return M
