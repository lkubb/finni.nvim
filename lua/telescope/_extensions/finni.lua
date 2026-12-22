local tele = require("finni.pickers.telescope")

--- Telescope invokes exports with a single table of telescope-style opts
--- (theme already applied, `key=value` args from `:Telescope finni <picker> ...`).
--- Translate that into the Finni picker API: Finni-specific keys are extracted,
--- everything else is passed below `raw.<picker>`.
---@param picker fun(opts?: table)
---@param typ string
---@param extract_project? boolean Pass an extracted `project_name` as second argument
---@return fun(topts?: table)
local function adapt(picker, typ, extract_project)
  return function(topts)
    topts = topts or {}
    local opts = { raw = { [typ] = topts } }
    if topts.dir ~= nil then
      opts.dir = topts.dir
      topts.dir = nil
    end
    if extract_project then
      local project_name = topts.project_name
      topts.project_name = nil
      ---@diagnostic disable-next-line: redundant-parameter
      return picker(opts, project_name)
    end
    return picker(opts)
  end
end

return require("telescope").register_extension({
  setup = tele.setup, ---@diagnostic disable-line: duplicate-set-field
  exports = {
    manual = adapt(tele.manual_picker, "manual"),
    auto_all = adapt(tele.auto_all_picker, "auto_all"),
    auto = adapt(tele.auto_picker, "auto", true),
    project = adapt(tele.project_picker, "project"),
  },
})
