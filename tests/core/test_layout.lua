---@diagnostic disable: access-invisible, duplicate-set-field

---@type finni.tests.helpers
local helpers = dofile("tests/helpers.lua")
local eq = helpers.ex.eq

local T, child = helpers.new_test()
local layout = child.mod("core.layout")

T["Returns nested structure"] = function()
  layout.get_win_info = function(_tabnr, winid)
    return { win = winid }
  end
  local ret = layout.add_win_info_to_layout(0, {
    "col",
    {
      { "leaf", 1 },
      { "leaf", 2 },
    },
    ---@diagnostic disable-next-line: missing-parameter
  })
  eq({
    "col",
    {
      { "leaf", { win = 1 } },
      { "leaf", { win = 2 } },
    },
  }, ret)
end

T["close_everything survives cascading buffer wipes"] = function()
  child.lua_func(function()
    -- Three listed buffers; wiping the first also wipes the last via autocmd
    -- (like plugin cleanup handlers or finni's own deferred restoration do),
    -- invalidating an id in close_everything's pre-collected buffer list
    local first = vim.fn.bufadd("cascade_first")
    vim.bo[first].buflisted = true
    local mid = vim.fn.bufadd("cascade_mid")
    vim.bo[mid].buflisted = true
    local last = vim.fn.bufadd("cascade_last")
    vim.bo[last].buflisted = true
    vim.api.nvim_create_autocmd("BufWipeout", {
      buffer = first,
      callback = function()
        vim.api.nvim_buf_delete(last, { force = true })
      end,
    })
  end)
  layout.close_everything()
  -- Only the replacement scratch buffer survives
  eq(#child.api.nvim_list_bufs(), 1)
end

T["Compacts structure when buffers are skipped"] = function()
  layout.get_win_info = function(_tabnr, winid)
    -- dev note: It's faster to define `wins` in the mocked function than dumping the upval
    ---@type table<integer, integer|false>
    local wins = {
      1,
      false,
      3,
    }
    return wins[winid]
  end
  local ret = layout.add_win_info_to_layout(0, {
    "col",
    {
      { "leaf", 1 },
      { "leaf", 2 },
      { "leaf", 3 },
    },
    ---@diagnostic disable-next-line: missing-parameter
  })
  eq({
    "col",
    {
      { "leaf", 1 },
      { "leaf", 3 },
    },
  }, ret)
end

return T
