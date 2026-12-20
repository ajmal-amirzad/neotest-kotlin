-- Line coverage report for lua/neotest-kotlin/*.lua from the hits recorded by
-- tests/coverage/init.lua. Executable lines come from the LuaJIT bytecode.
--   nvim --headless -u NONE -l tests/coverage/report.lua <hits dir> <repo root> [min %]
local jutil = require("jit.util")
local hits_dir, root, minimum = arg[1], arg[2], tonumber(arg[3] or "0")

local function executable_lines(fn, acc)
  local info = jutil.funcinfo(fn)
  for pc = 1, (info.bytecodes or 0) - 1 do
    local line = jutil.funcinfo(fn, pc).currentline
    if line and line > 0 then
      acc[line] = true
    end
  end
  local i = -1
  while true do
    local k = jutil.funck(fn, i)
    if k == nil then
      break
    end
    if type(k) == "proto" then
      executable_lines(k, acc)
    end
    i = i - 1
  end
  return acc
end

local hits = {}
for _, file in ipairs(vim.fn.glob(hits_dir .. "/*.txt", false, true)) do
  for line in io.lines(file) do
    local src, n = line:match("^(.-)\t(%d+)$")
    if src then
      src = vim.fn.fnamemodify(src, ":p")
      hits[src] = hits[src] or {}
      hits[src][tonumber(n)] = true
    end
  end
end

local total, covered = 0, 0
local files = vim.fn.glob(root .. "/lua/neotest-kotlin/*.lua", false, true)
table.sort(files)
for _, file in ipairs(files) do
  file = vim.fn.fnamemodify(file, ":p")
  local source = vim.fn.readfile(file)
  local exec, hit, missed = 0, 0, {}
  for line in pairs(executable_lines(assert(loadfile(file)), {})) do
    local text = source[line] or ""
    -- Bytecode attributes closing tokens to `end` lines, and LuaJIT folds a
    -- `break` into the jump of its `if` (so it never reports the line): ignore both.
    if
      not text:match("^%s*end[%s,%)]*$")
      and not text:match("^%s*[%]})]+[%s,%)]*$")
      and not text:match("^%s*break%s*$")
    then
      exec = exec + 1
      if hits[file] and hits[file][line] then
        hit = hit + 1
      else
        missed[#missed + 1] = line
      end
    end
  end
  table.sort(missed)
  total, covered = total + exec, covered + hit
  print(
    ("%-14s %6.1f%%  %4d/%-4d %s"):format(
      vim.fs.basename(file),
      exec > 0 and 100 * hit / exec or 100,
      hit,
      exec,
      #missed > 0 and ("missed: " .. table.concat(missed, ",")) or ""
    )
  )
end
local percent = total > 0 and 100 * covered / total or 100
print(("%-14s %6.1f%%  %4d/%-4d"):format("TOTAL", percent, covered, total))
if percent < minimum then
  print(("coverage %.1f%% is below the required %.1f%%"):format(percent, minimum))
  os.exit(1)
end
