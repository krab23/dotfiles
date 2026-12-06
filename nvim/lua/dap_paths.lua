local M = {}

local function normalize_base(path, win)
  local normalized = win and path:gsub("\\", "/") or path
  return (normalized:gsub("/+$", ""))
end

local function is_windows(opts)
  if opts and opts.is_win ~= nil then
    return opts.is_win
  end
  return vim.fn.has("win32") == 1
end

function M.venv_python(venv_dir, opts)
  local win = is_windows(opts)
  local base = normalize_base(venv_dir, win)
  if win then
    return vim.fs.joinpath(base, "Scripts", "python.exe")
  end
  return vim.fs.joinpath(base, "bin", "python")
end

function M.codelldb_command(mason_root, opts)
  local win = is_windows(opts)
  local base = normalize_base(mason_root, win)
  if win then
    local is_executable = (opts and opts.is_executable)
      or function(path) return vim.fn.executable(path) == 1 end
    local exe = vim.fs.joinpath(base, "packages", "codelldb", "extension", "adapter", "codelldb.exe")
    if is_executable(exe) then
      return exe
    end
    return vim.fs.joinpath(base, "bin", "codelldb.cmd")
  end
  return vim.fs.joinpath(base, "bin", "codelldb")
end

function M.debugpy_python(mason_root, opts)
  local win = is_windows(opts)
  local base = normalize_base(mason_root, win)
  return M.venv_python(vim.fs.joinpath(base, "packages", "debugpy", "venv"), opts)
end

function M.python_path(opts)
  local win = is_windows(opts)
  local is_executable = (opts and opts.is_executable)
    or function(path) return vim.fn.executable(path) == 1 end
  local exepath = (opts and opts.exepath) or vim.fn.exepath
  local cwd = (opts and opts.cwd) or vim.fn.getcwd()

  local venv
  if opts and opts.virtual_env ~= nil then
    venv = opts.virtual_env
  else
    venv = vim.env.VIRTUAL_ENV
  end

  if venv and venv ~= vim.NIL and venv ~= "" then
    return M.venv_python(venv, { is_win = win })
  end

  local project_python = M.venv_python(vim.fs.joinpath(normalize_base(cwd, win), ".venv"), { is_win = win })
  if is_executable(project_python) then
    return project_python
  end

  local candidates = win and { "python", "python3" } or { "python3", "python" }
  for _, name in ipairs(candidates) do
    local resolved = exepath(name)
    if resolved and resolved ~= "" then
      return resolved
    end
  end

  return "python"
end

return M
