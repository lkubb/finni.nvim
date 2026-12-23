-- Add current directory to 'runtimepath' to be able to use 'lua' files
local this_file = debug.getinfo(1, "S").source:sub(2)
vim.g.finni_root = this_file:match("(.*)/scripts/minimal_init%.lua") or vim.fn.getcwd()
vim.opt.rtp:append(vim.g.finni_root)
-- vim.cmd([[let &rtp.=','.getcwd()]])

vim.o.swapfile = false
vim.bo.swapfile = false

vim.go.splitright = true
vim.go.splitbelow = true

-- Set by the mise `test` task (unique per invocation), fallback for direct runs
local test_dir = vim.env.FINNI_TEST_DIR or vim.fs.joinpath(vim.g.finni_root, ".test")

if vim.env.FINNI_DEBUG then
  vim.go.verbose = vim.env.FINNI_DEBUG == "1" and 10 or tonumber(vim.env.FINNI_DEBUG)
  vim.go.verbosefile = vim.fs.joinpath(test_dir, "verbose_log_" .. tostring(vim.fn.getpid()))
end

-- Set up 'mini.test' only when calling headless Neovim (like with `make test`)
if #vim.api.nvim_list_uis() == 0 then
  -- Add 'mini.nvim' to 'runtimepath' to be able to use 'mini.test'
  -- Assumed that 'mini.nvim' is stored in 'deps/mini.nvim'
  local deps = {
    "fzf-lua",
    "mini.nvim",
    "neogit",
    "nvim-dap",
    "plenary.nvim",
    "snacks.nvim",
    "telescope.nvim",
    "oil.nvim",
  }
  -- gitsigns HEAD requires nvim 0.12 (and hard-breaks on 0.10 via the
  -- 0.11+ vim.validate signature). Users on old nvim pair finni with
  -- older gitsigns releases, which tracking HEAD cannot represent.
  if vim.fn.has("nvim-0.11") == 1 then
    deps[#deps + 1] = "gitsigns.nvim"
  end
  vim
    .iter(deps) ---@diagnostic disable-line: redundant-parameter
    :each(function(dep)
      vim.opt.rtp:append(vim.fs.joinpath(vim.g.finni_root, "deps", dep))
    end)

  -- Set up 'mini.test'
  require("mini.test").setup()
end

local init_file = vim.fs.joinpath(test_dir, "nvim_init.lua")
local function _logerr(msg)
  local fconf = require("finni.config")
  if not fconf.log then
    vim.g.finni_config = vim.g.finni_config
      or {
        log = {
          handler = function(rend)
            local l = vim.g._LOG or {}
            l[#l + 1] = rend
            vim.g._LOG = l
          end,
          level = "trace",
        },
      }
    fconf.setup()
  end
  require("finni.log").error(msg)
end

-- Allow to inject lua code that is run during nvim initialization.
-- Necessary to test autosession behavior and snapshot restoration in VimEnter.
if vim.uv.fs_stat(init_file) then
  local init_func_builder = loadfile(init_file)
  if init_func_builder then
    local ok, init_func = pcall(init_func_builder)
    if not ok then
      ---@cast init_func string
      _logerr(init_func)
      return
    end
    ---@cast init_func -string
    local _ok, err = pcall(init_func)
    if not _ok then
      ---@cast err string
      _logerr(err)
      return
    end
  end
end
