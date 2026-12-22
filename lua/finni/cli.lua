---@class finni.cli
local M = {}

local Finni = require("finni.auto")

---@alias finni.cli.MappedFuncs<T> { [P in keyof T]?: {func: T[P], args?: {complete?: string[]|function}, kwargs?: table<string, string[]|function>}; }
---@type finni.cli.MappedFuncs<finni.auto>
local funcs = {
  detach = {
    func = Finni.detach,
    kwargs = {
      reset = { "true", "false" },
      save = { "true", "false" },
    },
  },
  info = {
    func = Finni.info,
    kwargs = {
      with_snapshot = { "true", "false" },
    },
  },
  list = {
    func = Finni.list,
    kwargs = {
      cwd = {},
      project_dir = {},
      project_name = Finni.list_projects,
    },
  },
  list_projects = {
    func = Finni.list_projects,
    kwargs = {
      with_sessions = { "true", "false" },
    },
  },
  log = {
    func = function()
      local logfile = require("finni.util").path.get_stdpath_filename("log", "finni.log")
      vim.cmd.tabnew(logfile)
    end,
  },
  migrate_projects = {
    func = Finni.migrate_projects,
    kwargs = {
      dry_run = { "true", "false" },
      old_root = {},
    },
  },
  load = {
    func = Finni.load,
    args = {
      -- This would need to complete directory paths
      { complete = {}, required = true },
    },
    kwargs = {
      attach = { "true", "false" },
      reset = { "true", "false", "auto" },
      save = { "true", "false" },
      modified = { "true", "false", "auto" },
      autosave_enabled = { "true", "false" },
      autosave_interval = { "true", "false" },
      notify = { "true", "false" },
    },
  },
  reload = {
    func = Finni.reload,
  },
  reset = {
    -- should require bang with unsaved changes?
    func = Finni.reset,
    kwargs = {
      cwd = {},
      notify = { "true", "false" },
      reload = { "true", "false" },
    },
  },
  reset_project = {
    func = Finni.reset_project,
    kwargs = {
      name = Finni.list_projects,
    },
  },
  save = {
    func = Finni.save,
    kwargs = {
      attach = { "true", "false" },
      reset = { "true", "false" },
      modified = { "true", "false", "auto" },
      autosave_enabled = { "true", "false" },
      autosave_interval = { "true", "false" },
      notify = { "true", "false" },
    },
  },
  start = {
    func = Finni.start,
    args = {
      {}, -- This would need path completion, not sure if it's possible to instruct nvim to do this
    },
    kwargs = {
      attach = { "true", "false" },
      reset = { "true", "false", "auto" },
      save = { "true", "false" },
      modified = { "true", "false", "auto" },
      autosave_enabled = { "true", "false" },
      autosave_interval = { "true", "false" },
      notify = { "true", "false" },
    },
  },
  stop = {
    func = Finni.stop,
  },
}

---@param val string
---@return number|boolean|string?
local function to_lua(val)
  if tonumber(val) then
    return tonumber(val)
  elseif val == "true" then
    return true
  elseif val == "false" then
    return false
  elseif val == "nil" then
    return nil
  elseif
    (vim.startswith(val, "'") and vim.endswith(val, "'"))
    or (vim.startswith(val, '"') and vim.endswith(val, '"'))
  then
    return val:sub(2, -2)
  end
  return val
end

---@return {args: (string|number|boolean)[], kwargs: table<string, string|number|boolean>}
local function parse_args(args, skip)
  return vim
    .iter(args) ---@diagnostic disable-line: redundant-parameter
    :skip(skip or 1) -- skip command/subcommand
    :fold({ args = {}, kwargs = {} }, function(acc, v)
      if v:find("=") then
        local slices = vim.split(v, "=", { plain = true })
        local param, val = slices[1], table.concat({ unpack(slices, 2) }, "=")
        acc.kwargs[param] = to_lua(val)
        return acc
      end
      if v ~= "" then
        acc.args[#acc.args + 1] = to_lua(v)
      end
      return acc
    end)
end

---@param arglead string
---@param line string
---@return string[]
function M.complete(arglead, line)
  local words = vim.split(line, "%s+", { trimempty = true })
  if arglead ~= "" then
    -- The argument currently being completed must not count as already present
    words[#words] = nil
  end
  local n = #words

  ---@type string[]
  local matches = {}
  if n == 1 then
    matches = vim.tbl_keys(funcs --[[@as table<string,any>]])
  elseif n > 1 then
    local func = funcs[words[2]] ---@diagnostic disable-line: undefined-field
    if not func or not (func.args or func.kwargs) then
      return matches
    end
    local parsed = parse_args(words, 2)
    local required_arg_cnt = vim
      .iter(func.args or {}) ---@diagnostic disable-line: redundant-parameter
      :fold(0, function(acc, v)
        return acc + (v.required and 1 or 0)
      end)
    if #vim.tbl_keys(parsed.kwargs) == 0 and #parsed.args < #(func.args or {}) then
      local completion = ((func.args or {})[#parsed.args + 1] or {}).complete or {}
      if type(completion) == "function" then
        matches = vim.list_extend(matches, completion())
      else
        matches = vim.list_extend(matches, completion)
      end
    end
    if func.kwargs and #parsed.args >= required_arg_cnt then
      local possible_kwargs = vim.tbl_keys(func.kwargs)
      local parsed_kwargs = vim.tbl_keys(parsed.kwargs)
      for _, kwarg in
        ipairs(vim.tbl_filter(function(v)
          return not vim.list_contains(parsed_kwargs, v)
        end, possible_kwargs))
      do
        local completions = func.kwargs[kwarg]
        if type(completions) == "function" then
          completions = completions()
        end
        if #completions == 0 then
          matches[#matches + 1] = ("%s="):format(kwarg)
        else
          for _, val in ipairs(completions) do
            matches[#matches + 1] = ("%s=%s"):format(kwarg, val)
          end
        end
      end
    end
  end
  if arglead ~= "" then
    -- Lua completion functions have customlist semantics: nvim does not filter by arglead
    matches = vim.tbl_filter(function(m)
      return vim.startswith(m, arglead)
    end, matches)
  end
  table.sort(matches)
  return matches
end

function M.run(params)
  local parsed = parse_args(params.fargs)
  local func = funcs[params.fargs[1]]
  if not func then
    vim.ui.select(M.complete("", "Finni"), {}, function(item)
      if not item then
        return
      end
      func = funcs[item] ---@diagnostic disable-line: undefined-field
      if not func then
        return
      end
      vim.api.nvim_feedkeys(":Finni " .. item, "n", false)
    end)
    return
  end
  local ret
  if func.args then
    -- Put kwargs behind the declared positionals and unpack with explicit
    -- bounds: missing positionals are padded with nil, extra ones dropped.
    local callargs = parsed.args ---@type table<integer, boolean|string|number|table>
    callargs[#func.args + 1] = func.kwargs and parsed.kwargs
    ret = func.func(unpack(callargs, 1, #func.args + 1))
  else
    ret = func.func(func.kwargs and parsed.kwargs)
  end
  if ret then
    vim.notify(vim.inspect(ret))
  end
end

return M
