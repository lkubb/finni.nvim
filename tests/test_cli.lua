---@diagnostic disable: need-check-nil, undefined-field
---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
local ex = helpers.ex
---@diagnostic disable-next-line: unused
local eq, ok, no, none, some = ex.eq, ex.ok, ex.no, ex.none, ex.some

local T, child = helpers.new_test()

--- Run `:Finni <fargs>` with the subcommand's target function mocked,
--- returning the recorded calls.
---@param target string Name of the finni.auto function to mock
---@param fargs string[][] Fargs for each invocation
---@return {n: integer, [integer]: any}[] calls
local function run_mocked(target, fargs)
  return child.lua_func(function(tgt, all_fargs)
    -- Patch before finni.cli captures the function reference on require
    assert(not package.loaded["finni.cli"], "finni.cli must not be loaded yet")
    local calls = {}
    require("finni.auto")[tgt] = function(...)
      calls[#calls + 1] = { n = select("#", ...), ... }
    end
    local cli = require("finni.cli")
    for _, args in ipairs(all_fargs) do
      cli.run({ fargs = args })
    end
    return calls
  end, target, fargs)
end

T["kwargs don't shift into positional arguments"] = function()
  local calls = run_mocked("load", {
    { "load", "reset=true" },
    { "load", "mysess", "reset=true" },
    { "load", "mysess" },
  })
  eq(calls[1], { n = 2, nil, { reset = true } })
  eq(calls[2], { n = 2, "mysess", { reset = true } })
  eq(calls[3], { n = 2, "mysess", {} })
end

---@param arglead string
---@param line string
---@return string[]
local function complete(arglead, line)
  return child.lua_func(function(a, l)
    return require("finni.cli").complete(a, l)
  end, arglead, line) or {}
end

T["completion"] = MiniTest.new_set()

T["completion"]["filters subcommands by arglead"] = function()
  eq(complete("l", "Finni l"), { "list", "list_projects", "load", "log" })
  eq(complete("stop", "Finni stop"), { "stop" })
end

T["completion"]["lists all subcommands after the command"] = function()
  local matches = complete("", "Finni ")
  eq(#matches, 13)
  ex.contains(matches, "load", "save", "detach")
end

T["completion"]["filters kwargs by arglead"] = function()
  eq(complete("att", "Finni save att"), { "attach=false", "attach=true" })
  eq(complete("attach=t", "Finni save attach=t"), { "attach=true" })
end

T["completion"]["excludes kwargs that are already present"] = function()
  local matches = complete("", "Finni save attach=true ")
  some(matches)
  for _, m in ipairs(matches) do
    no(vim.startswith(m, "attach="))
  end
  ex.contains(matches, "reset=true", "notify=false")
end

T["completion"]["withholds kwargs until required positionals are given"] = function()
  eq(complete("", "Finni load "), {})
  eq(complete("att", "Finni load att"), {})
  eq(complete("att", "Finni load mysess att"), { "attach=false", "attach=true" })
end

T["completion"]["returns nothing for unknown subcommands"] = function()
  eq(complete("", "Finni bogus "), {})
end

return T
