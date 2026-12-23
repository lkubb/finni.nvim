local util = require("finni.util")

local uv = vim.uv

local function copy_recursive(src, dst)
  local stat = assert(uv.fs_stat(src), "Source does not exist: " .. src)

  if stat.type == "link" then
    local target = assert(uv.fs_readlink(src))
    assert(uv.fs_symlink(target, dst))
    return
  end

  if stat.type ~= "directory" then
    ---@diagnostic disable-next-line: unnecessary-assert
    assert(uv.fs_copyfile(src, dst, { excl = true }))
    return
  end

  util.path.mkdir(dst)

  local req = assert(uv.fs_scandir(src))
  while true do
    local name = uv.fs_scandir_next(req)
    if not name then
      break
    end
    local src_child = util.path.join(src, name)
    local dst_child = util.path.join(dst, name)
    copy_recursive(src_child, dst_child)
  end
end

---@param s string
---@param chars string
---@return string
local function rstrip(s, chars)
  return s:match("^(.-)[" .. chars .. "]*$") or s
end

---@class finni.tests.fixtures
local M = {}

local PROJECTS_SRC = "tests/files/projects/"
local SESSIONS_SRC = "tests/files/sessions/"
-- Both are set by the mise `test` task (unique per invocation), fallbacks for direct runs
local PROJECTS = (os.getenv("FINNI_TEST_DIR") or ".test") .. "/projects"
local DATA_DIR = (os.getenv("XDG_DATA_HOME") or ".test/env/data") .. "/nvim"

--- Directory fixture projects are copied into. Exposed for assertions on displayed paths.
M.projects_dir = PROJECTS

--- Copy a fixture project to a temp path
---@param name string Name of the fixture project
---@param dst_name? string Name of the project workdir. Defaults to `name`.
---@return string project_path Project workdir
function M.project(name, dst_name)
  local dst = util.path.norm(util.path.join(PROJECTS, dst_name or name))
  if util.path.exists(util.path.join(dst, ".git")) then
    util.git({ "reset", "--hard", "HEAD" }, { cwd = dst })
    util.git({ "switch", "main" }, { cwd = dst })
    util.git({ "reset", "--hard", "clean" }, { cwd = dst })
    util.git({ "clean", "-ffd" }, { cwd = dst })
  else
    local src = util.path.join(PROJECTS_SRC, name)
    util.path.rmdir(dst, { recursive = true })
    copy_recursive(src, dst)
    util.git({ "-c", "init.defaultBranch=main", "init" }, { cwd = dst })
    util.git({ "add", "." }, { cwd = dst })
    util.git({
      "-c",
      "commit.gpgsign=false",
      "-c",
      "user.email=finni@te.st",
      "-c",
      "user.name=finni-test",
      "commit",
      "--no-verify",
      "-m",
      "initcomm",
    }, { cwd = dst })
    util.git({
      "-c",
      "tag.gpgsign=false",
      "-c",
      "user.email=finni@te.st",
      "-c",
      "user.name=finni-test",
      "tag",
      "clean",
    }, { cwd = dst })
  end
  uv.sleep(10) -- ensures that this project is recognized correctly (sometimes there's a race condition)
  return rstrip(dst, "/")
end

--- Copy a fixture project to a temp path and create a manual session for it
---@param name string Name of the fixture project
---@return string session_path Session data file path
---@return string project_path Project workdir
function M.session(name, clean)
  local project_dir = M.project(name)
  local src = util.path.join(SESSIONS_SRC, name .. ".json")
  local data = vim.json.decode(
    (assert(util.path.read_file(src)):gsub("%$%{PROJECT%}", rstrip(project_dir, "/")))
  )
  local dst = DATA_DIR .. "/session/" .. name .. ".json"
  if clean then
    util.path.rmdir(vim.fn.fnamemodify(dst, ":h"), { recursive = true })
  end
  util.path.write_json_file(dst, data)
  return vim.fn.fnamemodify(dst, ":p"), project_dir
end

--- Copy a fixture project to a temp path and create an autosession for it
---@param name string Name of the fixture project
---@param dst_name? string Name of the project workdir. Defaults to `name`.
---@return string session_path Session data file path
---@return string project_path Project workdir
---@return string project_name Finni project name
function M.autosession(name, dst_name)
  local project_dir = M.project(name, dst_name)
  local project_name = util.auto.workspace_project_map(rstrip(project_dir, "/") .. "/")
  local src = util.path.join(SESSIONS_SRC, name .. ".json")
  local data = vim.json.decode(
    (assert(util.path.read_file(src)):gsub("%$%{PROJECT%}", rstrip(project_dir, "/")))
  )
  local dst = DATA_DIR .. "/finni/" .. util.path.escape(project_name) .. "/default.json"
  util.path.write_json_file(dst, data)
  return vim.fn.fnamemodify(dst, ":p"), project_dir, project_name
end

return M
