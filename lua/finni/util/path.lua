---@class finni.util.path
local M = {}

---@diagnostic disable-next-line: deprecated
local uv = vim.uv or vim.loop
local tohex = require("bit").tohex

local uname = assert(uv.os_uname())

---@type boolean
M.is_windows = uname.version:match("Windows")

---@type boolean
M.is_mac = uname.sysname == "Darwin"

---@type string
M.sep = M.is_windows and "\\" or "/"

--- Automatic uv error propagation and handle closing.
--- Note: With `ignore`, the first return can actually be nil despite the
--- annotation - only use it when discarding the return values.
---@param handle? integer|uv.luv_dir_t
---@param opts? {is_dir?: boolean, ignore?: string[]}
---@return fun<T1, T>(arg: T1, ...: T...): std.NotNull<T1>, T...
local function uverr(handle, opts)
  opts = opts or {}
  return function(...)
    if
      select(1, ...) == nil
      and (not opts.ignore or not vim.tbl_contains(opts.ignore, select(3, ...)))
    then
      if handle then
        (opts.is_dir and uv.fs_closedir or uv.fs_close)(handle) ---@diagnostic disable-line: param-type-mismatch, missing-parameter
      end
      error(select(2, ...), 2)
    end
    return ...
  end
end

--- Normalize a path by making it absolute and ensuring a trailing /
---@param path string Path to normalize
---@return string normalized_path #
function M.norm(path)
  -- vim.fs.normalize does more than we want, I think
  -- Unsure if we should normalize Windows paths to /.
  path = vim.fn.fnamemodify(path, ":p")
  path = path:sub(-1) ~= M.sep and path .. M.sep or path
  return path
end

--- Check if any of a variable number of paths exists
---@param ... string Paths to check
---@return boolean any_exists #
function M.any_exists(...)
  for _, name in ipairs({ ... }) do
    if M.exists(name) then
      return true
    end
  end
  return false
end

--- Check if a path exists
---@param filepath string Path to check
---@return boolean exists #
---@return uv.fs_stat.result? stat #
function M.exists(filepath)
  local stat = uv.fs_stat(filepath)
  local exists = stat ~= nil and stat.type ~= nil
  return exists, exists and stat or nil
end

--- Join a variable number of path segments into a relative path specific to the OS
---@param ... string Path segments to join
---@return string joined_path #
function M.join(...)
  return table.concat({ ... }, M.sep)
end

--- Check whether a path is contained in a directory
---@param dir string Root dir to check
---@param path string Path to check
---@return boolean is_subpath #
function M.is_subpath(dir, path)
  if dir:sub(-1) ~= M.sep then
    dir = dir .. M.sep
  end
  return string.sub(path, 0, string.len(dir)) == dir
end

---Check whether a path is absolute.
---@param path string
---@return boolean
function M.is_absolute(path)
  if vim.fn.has("nvim-0.11") == 1 then
    return vim.fn.isabsolutepath(path) == 1
  end
  if M.is_windows then
    return path:sub(2, 2) == ":"
  end
  return path:sub(1, 1) == "/"
end

--- Given a path, replace $HOME with ~ if present.
---@param path string Path to shorten
---@return string shortened_path #
function M.shorten_path(path)
  local home = os.getenv("HOME")
  if not home then
    return path
  end
  local idx, chars = string.find(path, vim.pesc(M.norm(home)))
  if idx == 1 then
    ---@cast chars integer
    return "~" .. M.sep .. string.sub(path, idx + chars)
  else
    return path
  end
end

--- Get a path relative to a standard path
---@param stdpath "cache"|"config"|"data"|"log"|"run"|"state" Name of the stdpath
---@param ... string Path segments to append to the stdpath in OS-specific format
---@return string
function M.get_stdpath_filename(stdpath, ...)
  ---@diagnostic disable-next-line: param-type-mismatch
  local ok, dir = pcall(vim.fn.stdpath, stdpath)
  if not ok then
    if stdpath == "log" then
      return M.get_stdpath_filename("cache", ...)
    elseif stdpath == "state" then
      return M.get_stdpath_filename("data", ...)
    else
      error(dir)
    end
  end
  ---@cast dir string
  return M.join(dir, ...)
end

--- Try to read a file and return its contents on success.
--- Does not error if it does not exist, returns nil instead.
--- Other errors are propagated.
---@param filepath string Path to read
---@return string? file_contents #
function M.read_file(filepath)
  if not M.exists(filepath) then
    return nil
  end
  local fd = uverr()(uv.fs_open(filepath, "r", 420)) -- 0644
  local stat = uverr(fd)(uv.fs_fstat(fd))
  local content = uverr(fd)(uv.fs_read(fd, stat.size))
  uv.fs_close(fd)
  if #content < stat.size then
    error(("Failed reading '%s', output was less than expected size"):format(filepath))
  end
  return content
end

--- Calculate the sha256 hexdigest of a file on disk.
--- Returns nil if reading the file fails.
---@param file string Path to the file to hash
---@return string? sha256_hexdigest Hexdigest of the file, if successful
function M.sha256(file)
  local contents = M.read_file(file)
  if not contents then
    return
  end
  return vim.fn.sha256(contents)
end

---Read a file and return a list of its lines.
---@param file string Path to read. Must exist, otherwise an error is raised.
---@return string[] file_lines #
function M.read_lines(file)
  local lines = {}
  for line in io.lines(file) do
    lines[#lines + 1] = line
  end
  return lines
end

--- Try to load a file and return its JSON-decoded contents on success
---@param filepath string Path to read
---@return any? loaded_json #
function M.load_json_file(filepath)
  local content = M.read_file(filepath)
  if content then
    return vim.json.decode(content, { luanil = { object = true } })
  end
end

--- Create a directory, including parents
---@param dirname string Path of the directory to create
---@param perms? integer #
---   Permissions to use for the final directory.
---   Intermediate ones are created with the default permissions.
---   Defaults to 493 (== 0o755)
function M.mkdir(dirname, perms)
  if not perms then
    perms = 493 -- 0755
  end
  if not M.exists(dirname) then
    local parent = vim.fn.fnamemodify(dirname, ":h")
    if not M.exists(parent) then
      M.mkdir(parent)
    end
    uverr(nil, { ignore = { "EEXIST" } })(uv.fs_mkdir(dirname, perms))
  end
end

---@generic T
---@param dir string Directory to list
---@param predicate? fun(entry: { name: string, type: string }, dir: string, depth: integer): T?, boolean? #
---   Function to map list results to return value.
---   If unspecified, returns a list of file names.
---@param order_by? "filename"|"creation_time"|"modification_time"|fun(a: [string, T], b: [string, T]): boolean #
---   Order the returned list in some fashion.
---   If a function is passed, it receives a tuple of [full_path, predicate_return].
---@return T[] mapped_matches #
function M.ls(dir, predicate, order_by)
  predicate = predicate
    or function(entry, _, _)
      return entry.type == "file" and entry.name
    end
  ---@type "filename"|"creation_time"|"modification_time"|fun(a: [string, T], b: [string, T]): boolean
  order_by = order_by or "filename"

  local dirs = { { dir, 0 } } ---@type [string, integer][]
  local visited = {} ---@type table<string, true?>
  local ret = {} ---@type [string, T][]

  local function ls_inner(dir_inner, depth)
    visited[dir_inner] = true
    local fd = uverr()(uv.fs_opendir(dir_inner, nil, 256))
    local entries = uv.fs_readdir(fd)
    while entries do
      for _, entry in ipairs(entries) do
        local res, recurse = predicate(entry, dir_inner, depth)
        -- emmylua cannot resolve the generic T here and assumes res is always nil
        if res then ---@diagnostic disable-line: unnecessary-if
          ret[#ret + 1] = { M.join(dir_inner, entry.name), res }
        end
        if entry.type == "directory" and recurse then
          local dir_path = M.join(dir_inner, entry.name)
          if not visited[dir_path] then
            dirs[#dirs + 1] = { dir_path, depth + 1 }
          end
        end
      end
      entries = uv.fs_readdir(fd)
    end
    uv.fs_closedir(fd)
  end

  while #dirs > 0 do
    for i, idir in ipairs(dirs) do
      ls_inner(unpack(idir))
      dirs[i] = nil
    end
  end

  -- Order options
  if order_by == "filename" then
    -- Sort by filename
    table.sort(ret, function(a, b)
      return a[1] < b[1]
    end)
  elseif order_by == "modification_time" or order_by == "creation_time" then
    -- Sort in descending order (most recent first).
    -- Stat each entry once up front instead of inside the comparator.
    local key = order_by == "modification_time" and "mtime" or "birthtime"
    local times = {} ---@type table<string, integer>
    for _, entry in ipairs(ret) do
      local stat = uv.fs_stat(entry[1])
      times[entry[1]] = stat and stat[key].sec or 0
    end
    table.sort(ret, function(a, b)
      return times[a[1]] > times[b[1]]
    end)
  elseif type(order_by) == "function" then
    table.sort(ret, order_by)
  end
  return vim
    .iter(ret) ---@diagnostic disable-line: redundant-parameter
    :map(function(v)
      return v[2]
    end)
    :totable()
end

--- Write a file (synchronously). Currently performs no error checking.
---@param filename string Path of the file to write
---@param contents string Contents to write
function M.write_file(filename, contents)
  M.mkdir(vim.fn.fnamemodify(filename, ":h"))
  local fd = uverr()(uv.fs_open(filename, "w", 420)) -- 0644
  local written = uverr(fd)(uv.fs_write(fd, contents))
  uv.fs_close(fd)
  if written < #contents then
    error(("Wrote less than expected, only %s of %s bytes"):format(written, #contents))
  end
end

--- Write a file atomically (and synchronously).
---@param filename string Path of the file to write
---@param contents string Contents to write
function M.write_atomic(filename, contents)
  M.mkdir(vim.fn.fnamemodify(filename, ":h"))
  local template = filename .. ".XXXXXX"
  local fd, path = uverr()(uv.fs_mkstemp(template))
  local written = uverr(fd)(uv.fs_write(fd, contents))
  uv.fs_close(fd)
  if written < #contents then
    M.delete_file(path)
    error(
      ("Failure writing data to temp file at '%s'. Written: %s Expected: %s"):format(
        path,
        written,
        #contents
      )
    )
  end
  local res, err = uv.fs_rename(path, filename)
  if not res then
    M.delete_file(path)
    error(("Failure renaming temp file at '%s' to '%s': %s"):format(path, filename, err))
  end
end

--- Ensure a file is absent
---@param filename string Path of the file to ensure is absent
---@return boolean? existed_and_deleted #
function M.delete_file(filename)
  if M.exists(filename) then
    return (uv.fs_unlink(filename))
  end
end

--- Delete a directory, optionally recursively
---@param dirname string Path of the directory to delete
---@param opts {recursive?: boolean} Optionally delete recursively
function M.rmdir(dirname, opts)
  local exists, stat = M.exists(dirname)
  if exists then
    opts = opts or {}
    if vim.fn.has("nvim-0.11") > 0 then
      vim.fs.rm(dirname, opts)
    else
      -- polyfill for 0.10
      local function rm(path, typ)
        local rm_fn
        if typ == "directory" then
          if opts.recursive then
            for file, ftyp in vim.fs.dir(path) do
              rm(M.join(path, file), ftyp)
            end
          else
            error(("%s is a directory"):format(path))
          end
          rm_fn = uv.fs_rmdir
        else
          rm_fn = uv.fs_unlink
        end
        uverr(nil, { ignore = { "ENOENT" } })(rm_fn(path))
      end
      rm(dirname, assert(stat).type)
    end
    return true
  end
end

--- Move a **file** to a new location.
---@param path string Path of file to move.
---@param target string Path to move file to.
---@param force boolean? Replace target file. Defaults to false.
function M.mv(path, target, force)
  if not force and M.exists(target) then
    error(("Target '%s' exists, set force to override"):format(target))
  end
  uverr()(uv.fs_rename(path, target))
end

--- Dump a lua variable to a JSON-encoded file (synchronously)
---@param filename string Path of the file to dump to
---@param obj any Data to dump
function M.write_json_file(filename, obj)
  ---@diagnostic disable-next-line: param-type-mismatch
  M.write_atomic(filename, vim.json.encode(obj))
end

--- Get the path to the directory that stores session files.
---@param dirname string Name of the session directory
---@return string absolute_session_dir #
function M.get_session_dir(dirname)
  return M.get_stdpath_filename("data", dirname)
end

--- Session dirs whose on-disk layout has been ensured during this run already.
---@type table<string, true?>
local layout_migrated = {}

--- One-shot migration of a session dir from the legacy flat layout
--- (`<name>.json` + `<name>/` + `__state/`) to the namespaced one
--- (`<name>.json` + `.state/<name>/` + `.context/`).
--- `M.escape` always percent-encodes a leading dot, so no session name can
--- collide with the dot-prefixed directories (the legacy layout allowed a
--- session named `__state` to collide with the shared context dir).
---@param session_dir string Directory holding session files
local function migrate_layout(session_dir)
  if layout_migrated[session_dir] then
    return
  end
  layout_migrated[session_dir] = true
  if not M.exists(session_dir) then
    return
  end
  local log = require("finni.log")
  local old_context = M.join(session_dir, "__state")
  if M.exists(old_context) then
    -- os.rename signals failure via `nil, errmsg` returns instead of raising
    local ok, err = os.rename(old_context, M.join(session_dir, ".context"))
    if ok then
      log.info("Migrated shared context dir in `%s` to the new layout", session_dir)
    else
      log.error("Failed to migrate shared context dir `%s`: %s", old_context, err)
    end
  end
  for name, typ in vim.fs.dir(session_dir) do
    -- A sibling `<name>.json` marks a directory as a legacy session state dir.
    -- This protects unrelated directories (e.g. autosession project dirs when
    -- `session.dir == autosession.dir`); orphaned state dirs of sessions that
    -- were deleted out-of-band stay behind.
    if
      typ == "directory"
      and name:sub(1, 1) ~= "."
      and M.exists(M.join(session_dir, name .. ".json"))
    then
      M.mkdir(M.join(session_dir, ".state"))
      local old = M.join(session_dir, name)
      local ok, err = os.rename(old, M.join(session_dir, ".state", name))
      if ok then
        log.info("Migrated session state dir `%s` to the new layout", old)
      else
        log.error("Failed to migrate session state dir `%s`: %s", old, err)
      end
    end
  end
end

--- Get the path to the file that stores a saved session.
---@param name string Name of the session
---@param dirname string Name of the session directory
---@return string session_file #
function M.get_session_file(name, dirname)
  local filename = ("%s.json"):format(M.escape(name))
  return M.join(M.get_session_dir(dirname), filename)
end

--- Get the path to the lightweight session metadata file inside a session's state dir.
--- It carries just what listings need, so they don't have to parse full snapshots.
---@param state_dir string Session state directory
---@return string meta_file #
function M.get_session_meta_file(state_dir)
  return M.join(state_dir, "meta.json")
end

--- Get the path to the directory that holds session-associated files
--- like modified buffer contents and corresponding undo history.
--- It lives under the session dir's `.state/` namespace, which session
--- names can never collide with.
---@param name string Name of the session
---@param dirname string Name of the session directory
---@return string state_dir #
function M.get_session_state_dir(name, dirname)
  local session_dir = M.get_session_dir(dirname)
  migrate_layout(session_dir)
  return M.join(session_dir, ".state", M.escape(name))
end

--- Get both session-related paths (session data filename and state directory) in one swoop.
--- Session-associated state lives in `.state/<name>/`, data shared between all sessions
--- in the dir in `.context/` - both outside the namespace reachable by session names.
---@param name string Name of the session
---@param dirname string Name of the session directory
---@return string session_file #
---@return string state_dir #
---@return string context_dir #
function M.get_session_paths(name, dirname)
  local session_name = M.escape(name)
  local session_dir = M.get_session_dir(dirname)
  migrate_layout(session_dir)
  local filename = ("%s.json"):format(session_name)
  return M.join(session_dir, filename),
    M.join(session_dir, ".state", session_name),
    M.join(session_dir, ".context")
end

--- Get the path to the file that stores a saved autosession.
---@param name string Name of the session
---@param dir string Absolute path of the directory to save sessions in
---@return string session_file #
function M.get_autosession_file(name, dir)
  local filename = ("%s.json"):format(M.escape(name))
  return M.join(dir, filename)
end

--- Get the path to the project sessions dir
---@param project_name string Name of the project
---@param dir string Absolute path of the directory to save projects in
---@return string project_dir #
function M.get_autosession_project_dir(project_name, dir)
  return M.join(M.get_session_dir(dir), M.escape(project_name))
end

--- Get all session-related paths (session data filename, state directory and project state dir) in one swoop.
--- Session-associated state lives in `.state/<name>/`, data shared between all sessions
--- of the project in `.context/` - both outside the namespace reachable by session names.
---@param name string Name of the session
---@param dir string Absolute path of the directory to save sessions in
---@return string session_file #
---@return string state_dir #
---@return string context_dir #
function M.get_autosession_paths(name, dir)
  local session_name = M.escape(name)
  migrate_layout(dir)
  local filename = ("%s.json"):format(session_name)
  return M.join(dir, filename), M.join(dir, ".state", session_name), M.join(dir, ".context")
end

---@param char string Single-byte (!) single character to turn into its hexadecimal representation
---@return string percent_hex #
---   %XX-encoded representation of `char`
local function char_to_percent(char)
  return "%" .. tohex(char:byte(), 2):upper()
end

-- By default, escape / (Unix pathsep), all characters forbidden on Windows,
-- the `%` itself (necessary for the encoding to be reversible), all control characters
-- to avoid filename display issues, the tilde to not make the impression of
-- being a special/backup file and somewhat arbitrarily the backtick, single quote,
-- whitespace and plus sign as well as all control characters.
local escape_chars = [[/\|<>:*?"%%~`' +%c]]

--- Escape select characters in a string by percent-encoding their hex value.
--- If the first character is a dot, always encodes it to avoid creating hidden files.
--- Important: Only supports single-byte characters for substitution. Does not normalize CR/LF.
---@param str string String to escape
---@param chrs? string Inner content of a Lua character group. Matches are escaped by percent-encoding them. Defaults to ``/\|<>:*?"%%'` +~%c``.
---@return string escaped #
function M.escape(str, chrs)
  local first = ""
  if str:sub(1, 1) == "." then
    first = "%2E"
    str = str:sub(2)
  end
  return first .. (str:gsub("([" .. (chrs or escape_chars) .. "])", char_to_percent))
end

---@param hex string Byte in hexadecimal notation to turn into a raw character
---@return string char #
local function hex_to_char(hex)
  return string.char((assert(tonumber(hex, 16), ("Failed decoding hex value of '%s'"):format(hex))))
end

--- Decode a `%XX`-encoded string into its original form.
---@param str string Encoded string
---@return string raw #
function M.unescape(str)
  return (str:gsub("%%([A-F0-9][A-F0-9])", hex_to_char))
end

return M
