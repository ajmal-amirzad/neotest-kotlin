-- Test init that records which lines of lua/neotest-kotlin/ run (used by `make coverage`).
-- Every test process writes its hits to $NEOTEST_KOTLIN_COVERAGE/<pid>.txt on exit.
local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
dofile(here .. "/../minimal_init.lua")

local out_dir = assert(os.getenv("NEOTEST_KOTLIN_COVERAGE"), "NEOTEST_KOTLIN_COVERAGE is not set")
local hits = {}

-- LuaJIT hooks are global, so code running inside nio coroutines is counted too.
debug.sethook(function(_, line)
  local src = debug.getinfo(2, "S").source
  if src:find("/lua/neotest%-kotlin/") then
    local lines = hits[src]
    if not lines then
      lines = {}
      hits[src] = lines
    end
    lines[line] = true
  end
end, "l")

vim.api.nvim_create_autocmd("VimLeavePre", {
  callback = function()
    local f = assert(io.open(("%s/%d.txt"):format(out_dir, vim.uv.os_getpid()), "w"))
    for src, lines in pairs(hits) do
      for line in pairs(lines) do
        f:write(src:sub(2), "\t", line, "\n")
      end
    end
    f:close()
  end,
})
