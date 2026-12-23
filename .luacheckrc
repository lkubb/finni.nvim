max_comment_line_length = false
codes = true

exclude_files = {
  "**/_meta/",
  "tests/",
}

ignore = {
  "212", -- Unused argument
  "631", -- Line is too long
  "122", -- Setting a readonly global
  "542", -- Empty if branch
}

read_globals = {
  "vim",
}

-- Neovim embeds LuaJIT (the default `max` would miss its globals
-- and accept ones from Lua 5.2+)
std = "luajit"
