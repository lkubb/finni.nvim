---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
local ex = helpers.ex
local eq = ex.eq

local T, child = helpers.new_test({ setup = true })
local log = child.mod("log")

T["formatting failure reports the real error"] = function()
  log.error("%s %s", "only_one")
  local msgs = child.filter_log({ level = "error", pattern = "Failed formatting log line" })
  eq(#msgs, 1)
  local msg = assert(msgs[1])
  ex.no_match(msg.message, "%%%(err%)s")
  ex.match(msg.message, "bad argument")
end

return T
