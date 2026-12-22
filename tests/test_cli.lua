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

return T
