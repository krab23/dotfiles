-- Offline OS-aware DAP path resolution regressions.
-- Run through tests/nvim.sh with -u NONE.
local dap_paths = dofile(vim.env.DOTFILES_ROOT .. "/nvim/lua/dap_paths.lua")

local function assert_eq(actual, expected, label)
  assert(actual == expected, string.format("%s: expected %q, got %q", label, tostring(expected), tostring(actual)))
end

-- venv_python
assert_eq(
  dap_paths.venv_python("/home/user/proj/.venv", { is_win = false }),
  "/home/user/proj/.venv/bin/python",
  "posix venv"
)
assert_eq(
  dap_paths.venv_python("/home/user/proj/.venv/", { is_win = false }),
  "/home/user/proj/.venv/bin/python",
  "posix venv trailing slash"
)
assert_eq(
  dap_paths.venv_python("C:/Users/me/proj/.venv", { is_win = true }),
  "C:/Users/me/proj/.venv/Scripts/python.exe",
  "windows venv"
)
assert_eq(
  dap_paths.venv_python([[C:\Users\me\proj\.venv\]], { is_win = true }),
  "C:/Users/me/proj/.venv/Scripts/python.exe",
  "windows venv trailing backslash"
)

-- codelldb_command
assert_eq(
  dap_paths.codelldb_command("/mason", { is_win = false }),
  "/mason/bin/codelldb",
  "posix codelldb"
)
assert_eq(
  dap_paths.codelldb_command("C:/mason", {
    is_win = true,
    is_executable = function(p)
      return p == "C:/mason/packages/codelldb/extension/adapter/codelldb.exe"
    end,
  }),
  "C:/mason/packages/codelldb/extension/adapter/codelldb.exe",
  "windows codelldb native exe"
)
assert_eq(
  dap_paths.codelldb_command("C:/mason", {
    is_win = true,
    is_executable = function() return false end,
  }),
  "C:/mason/bin/codelldb.cmd",
  "windows codelldb cmd fallback"
)

-- debugpy_python
assert_eq(
  dap_paths.debugpy_python("/mason", { is_win = false }),
  "/mason/packages/debugpy/venv/bin/python",
  "posix debugpy"
)
assert_eq(
  dap_paths.debugpy_python("C:/mason", { is_win = true }),
  "C:/mason/packages/debugpy/venv/Scripts/python.exe",
  "windows debugpy"
)

-- python_path priority (POSIX)
assert_eq(
  dap_paths.python_path({
    is_win = false,
    virtual_env = "/envs/active",
    cwd = "/work/app",
    is_executable = function() return true end,
    exepath = function(name) return "/usr/bin/" .. name end,
  }),
  "/envs/active/bin/python",
  "posix VIRTUAL_ENV priority"
)
assert_eq(
  dap_paths.python_path({
    is_win = false,
    virtual_env = "",
    cwd = "/work/app",
    is_executable = function(p) return p == "/work/app/.venv/bin/python" end,
    exepath = function(name) return "/usr/bin/" .. name end,
  }),
  "/work/app/.venv/bin/python",
  "posix project .venv priority"
)
assert_eq(
  dap_paths.python_path({
    is_win = false,
    virtual_env = "",
    cwd = "/work/app",
    is_executable = function() return false end,
    exepath = function(name)
      if name == "python3" then return "/usr/bin/python3" end
      if name == "python" then return "/usr/bin/python" end
      return ""
    end,
  }),
  "/usr/bin/python3",
  "posix prefers python3 over python"
)

-- python_path priority (Windows)
assert_eq(
  dap_paths.python_path({
    is_win = true,
    virtual_env = "C:/envs/active",
    cwd = "C:/work/app",
    is_executable = function() return true end,
    exepath = function(name) return "C:/bin/" .. name .. ".exe" end,
  }),
  "C:/envs/active/Scripts/python.exe",
  "windows VIRTUAL_ENV priority"
)
assert_eq(
  dap_paths.python_path({
    is_win = true,
    virtual_env = "",
    cwd = "C:/work/app",
    is_executable = function(p) return p == "C:/work/app/.venv/Scripts/python.exe" end,
    exepath = function(name) return "C:/bin/" .. name .. ".exe" end,
  }),
  "C:/work/app/.venv/Scripts/python.exe",
  "windows project .venv priority"
)
assert_eq(
  dap_paths.python_path({
    is_win = true,
    virtual_env = "",
    cwd = "C:/work/app",
    is_executable = function() return false end,
    exepath = function(name)
      if name == "python3" then return "C:/WindowsApps/python3.exe" end
      if name == "python" then return "C:/Users/me/.local/bin/python.exe" end
      return ""
    end,
  }),
  "C:/Users/me/.local/bin/python.exe",
  "windows prefers python over python3"
)
assert_eq(
  dap_paths.python_path({
    is_win = true,
    virtual_env = "",
    cwd = "C:/work/app",
    is_executable = function() return false end,
    exepath = function() return "" end,
  }),
  "python",
  "windows final fallback"
)

print("DAP path checks passed.")
