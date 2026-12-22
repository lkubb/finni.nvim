---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
local ex = helpers.ex
local eq, some = ex.eq, ex.some

local T, child = helpers.new_test({ setup = true })
local session = child.mod("session")

--- Open the load prompt with instrumented `vim.ui.select` and `load_json_file`,
--- returning the formatted items and the JSON files that were parsed.
---@param dir string Session dir override
---@return string[] formatted
---@return string[] parsed
local function capture_prompt(dir)
  return child.lua_func(function(dir_)
    local items_fmt = {} ---@type string[]
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.ui.select = function(items, sopts, _)
      items_fmt = vim.tbl_map(sopts.format_item, items)
    end
    local util = require("finni.util")
    local orig = util.path.load_json_file
    local parsed = {}
    util.path.load_json_file = function(p)
      parsed[#parsed + 1] = p
      return orig(p)
    end
    require("finni.session").load(nil, { dir = dir_ })
    util.path.load_json_file = orig
    return items_fmt, parsed
  end, dir)
end

T["load prompt shows the cwd from the meta sidecar"] = function()
  session.save("mysess", { notify = false, dir = "promptmeta" })
  local meta = child.lua_func(function()
    local util = require("finni.util")
    local _, state_dir = util.path.get_session_paths("mysess", "promptmeta")
    return util.path.load_json_file(util.path.get_session_meta_file(state_dir))
  end)
  eq(meta.tab_scoped, false)
  some(meta.cwd)
  local formatted, parsed = capture_prompt("promptmeta")
  eq(#formatted, 1)
  ex.match(formatted[1], "^mysess %[.+%]$")
  -- Only the sidecars may be parsed, not the full snapshots
  for _, p in ipairs(parsed) do
    ex.match(p, "meta%.json$")
  end
end

T["load prompt parses the snapshot when the sidecar is missing"] = function()
  session.save("oldsess", { notify = false, dir = "promptfallback" })
  child.lua_func(function()
    local util = require("finni.util")
    local _, state_dir = util.path.get_session_paths("oldsess", "promptfallback")
    util.path.delete_file(util.path.get_session_meta_file(state_dir))
  end)
  local formatted = capture_prompt("promptfallback")
  eq(#formatted, 1)
  ex.match(formatted[1], "^oldsess %[.+%]$")
end

return T
