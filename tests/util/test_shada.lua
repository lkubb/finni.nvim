---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
local ex = helpers.ex
local eq, ok = ex.eq, ex.ok

local T, child = helpers.new_test({ setup = true })

T["from_file round-trips and header() reports the timestamp"] = function()
  local header = child.lua_func(function()
    local shada = require("finni.util.shada")
    local path = shada.new():write()
    return shada.from_file(path):header()
  end)
  ok(header) ---@cast header -?
  ---@diagnostic disable-next-line: undefined-field
  eq(header.generator, "finni")
  -- The entry tuple is [type, timestamp, len, data]; the type of a header is 1
  ok(header.time > 1)
end

T["from_file errors on a missing path"] = function()
  local ok_, err = child.lua_func(function()
    return pcall(require("finni.util.shada").from_file, "/nonexistent/finni.shada")
  end)
  eq(ok_, false)
  ex.match(err, "does not exist")
end

return T
