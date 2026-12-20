---Small file, path and list helpers.
---
---Everything here must also work in "fast" contexts (libuv callbacks, where
---most vim.fn functions are not allowed), so it uses vim.uv, vim.fs and io.
local M = {}

M.is_windows = vim.fn.has("win32") == 1

local sep = M.is_windows and "\\" or "/"
M.sep = sep

---Join path parts with the platform's separator.
---@param ... string
---@return string
function M.join(...)
  return table.concat({ ... }, sep)
end

---Normalize separators to "/" (used for pattern matching on paths).
---@param path string
---@return string
function M.slashes(path)
  return (path:gsub("\\", "/"))
end

---@param path string
---@return string
function M.dirname(path)
  return vim.fs.dirname(path)
end

---@param path string
---@return string
function M.basename(path)
  return vim.fs.basename(path)
end

---@param path string
---@return boolean
function M.exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

---@param path string
---@return boolean
function M.is_file(path)
  local stat = vim.uv.fs_stat(path)
  return stat ~= nil and stat.type == "file"
end

---@param path string
---@return boolean
function M.is_dir(path)
  local stat = vim.uv.fs_stat(path)
  return stat ~= nil and stat.type == "directory"
end

---Was `path` modified at or after `since`? File systems that only store whole
---seconds (HFS+, ext3, ...) count any modification within the same second.
---@param path string
---@param since number seconds, as returned by `now()`
---@return boolean
function M.modified_since(path, since)
  local stat = vim.uv.fs_stat(path)
  if not stat then
    return false
  end
  local mtime = stat.mtime
  if mtime.sec + mtime.nsec / 1e9 >= since then
    return true
  end
  return mtime.nsec == 0 and mtime.sec >= math.floor(since)
end

---Current wall clock time with sub-second precision (comparable to mtimes).
---@return number seconds
function M.now()
  local sec, usec = vim.uv.gettimeofday()
  return sec + usec / 1e6
end

---Read a whole file, returning nil on failure.
---@param path string
---@return string?
function M.read(path)
  local fd = io.open(path, "rb")
  if not fd then
    return nil
  end
  local data = fd:read("*a")
  fd:close()
  return data
end

---@param path string
---@param data string
function M.write(path, data)
  local fd = assert(io.open(path, "wb"))
  fd:write(data)
  fd:close()
end

---The first of `names` that exists in `dir`, e.g. the first build file found.
---@param dir string
---@param names string[]
---@return string? path
function M.find_child(dir, names)
  for _, name in ipairs(names) do
    local p = M.join(dir, name)
    if M.exists(p) then
      return p
    end
  end
end

---Iterate over `dir` and the folders above it, up to the file system root:
---  for d in util.ancestors("/a/b") do ... end  -- "/a/b", "/a", "/"
---@param dir string
---@return fun(): string?
function M.ancestors(dir)
  local current = dir
  local done = false
  return function()
    if done or not current then
      return nil
    end
    local result = current
    local parent = vim.fs.dirname(current)
    if parent == current or parent == nil or parent == "" then
      done = true
    else
      current = parent
    end
    return result
  end
end

---Is `path` equal to or inside `dir`?
---@param path string
---@param dir string
---@return boolean
function M.is_within(path, dir)
  path = M.slashes(path)
  dir = M.slashes(dir):gsub("/$", "")
  return path == dir or path:sub(1, #dir + 1) == dir .. "/"
end

---`path` relative to `dir` ("" when equal). Returned unchanged if `path` is
---not inside `dir`.
---@param path string
---@param dir string
---@return string
function M.relative(path, dir)
  path = M.slashes(path)
  dir = M.slashes(dir):gsub("/$", "")
  if path == dir then
    return ""
  end
  if path:sub(1, #dir + 1) == dir .. "/" then
    return path:sub(#dir + 2)
  end
  return path
end

local temp_dir
local temp_counter = 0

---Unique temporary file path. Safe to call from fast/async contexts (unlike
---`vim.fn.tempname()`). Files live in Neovim's own temp directory when it is
---known, so they are removed when Neovim exits.
---@param suffix? string
---@return string
function M.tempname(suffix)
  if not temp_dir then
    local ok, nvim_tmp = pcall(vim.fn.tempname)
    if ok and nvim_tmp then
      temp_dir = vim.fs.dirname(nvim_tmp)
    else
      temp_dir = vim.uv.os_tmpdir()
    end
  end
  -- pid + counter keep names unique within this Neovim; the hrtime part
  -- avoids clashes with files left over from an earlier Neovim with the same pid.
  temp_counter = temp_counter + 1
  return ("%s%sneotest-kotlin-%d-%d%s"):format(
    temp_dir,
    sep,
    vim.uv.os_getpid(),
    temp_counter + vim.uv.hrtime() % 1000000000,
    suffix or ""
  )
end

-- Resolve the temp directory eagerly when loaded on the main loop.
pcall(M.tempname)

---A temporary file path that is the same every time for the same `key`
---(within this Neovim). Not safe in fast contexts (uses `vim.fn.sha256`).
---@param key string
---@param suffix? string
---@return string
function M.stable_tempname(key, suffix)
  M.tempname() -- resolves the temp directory
  -- Neovim 0.10 passes a string with a NUL byte to vim.fn as a Blob, which
  -- sha256() rejects (E976), so NUL bytes are written out first.
  local hash = vim.fn.sha256((key:gsub("%z", "\\0"))):sub(1, 16)
  return ("%s%sneotest-kotlin-%s%s"):format(temp_dir, sep, hash, suffix or "")
end

---Escape Lua pattern special characters, so `s` matches literally.
---@param s string
---@return string
function M.pattern_escape(s)
  return (s:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"))
end

---Is `value` in the list?
---@param list table
---@param value any
---@return boolean
function M.contains(list, value)
  for _, v in ipairs(list) do
    if v == value then
      return true
    end
  end
  return false
end

---The list without duplicates, keeping the first of each in order.
---@generic T
---@param list T[]
---@return T[]
function M.uniq(list)
  local seen, out = {}, {}
  for _, v in ipairs(list) do
    if not seen[v] then
      seen[v] = true
      out[#out + 1] = v
    end
  end
  return out
end

return M
