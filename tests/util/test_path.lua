---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
local ex = helpers.ex
local eq = ex.eq

local T, child = helpers.new_test({ setup = true })

--- Create files with staggered mtimes and return the dir.
---@return string
local function make_files()
  return child.lua_func(function()
    local dir = vim.fs.joinpath(vim.fn.stdpath("run"), "finni_ls_test")
    vim.fn.mkdir(dir, "p")
    for i, mtime in ipairs({ 100, 300, 200, 500, 400 }) do
      local f = vim.fs.joinpath(dir, "file" .. i)
      local fd = assert(vim.uv.fs_open(f, "w", 420))
      vim.uv.fs_write(fd, "x")
      vim.uv.fs_close(fd)
      assert(vim.uv.fs_utime(f, mtime, mtime))
    end
    return dir
  end)
end

T["ls orders by modification_time with one stat per entry"] = function()
  local dir = make_files()
  local res = child.lua_func(function(dir_)
    local stats = 0
    local orig = vim.uv.fs_stat
    vim.uv.fs_stat = function(...)
      stats = stats + 1
      return orig(...)
    end
    local listed = require("finni.util").try_finally(function()
      return require("finni.util.path").ls(dir_, nil, "modification_time")
    end, function()
      vim.uv.fs_stat = orig
    end)
    return { listed = listed, stats = stats }
  end, dir)
  eq(res.listed, { "file4", "file5", "file2", "file3", "file1" })
  eq(res.stats, 5)
end

T["ls orders by filename and creation_time"] = function()
  local dir = make_files()
  local path = child.mod("util.path")
  eq(path.ls(dir, nil, "filename"), { "file1", "file2", "file3", "file4", "file5" })
  eq(#path.ls(dir, nil, "creation_time"), 5)
end

return T
