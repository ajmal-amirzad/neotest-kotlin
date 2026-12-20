-- Minimal init for running the test-suite headless:
--   nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedDirectory tests/spec {minimal_init = 'tests/minimal_init.lua', sequential = true}"
--
-- Dependencies (plenary.nvim, nvim-nio, neotest) are looked up in
-- $NEOTEST_KOTLIN_DEPS, the lazy.nvim plugin directory, or cloned into
-- .tests/deps. The tree-sitter `kotlin` parser must be available
-- (nvim-treesitter's `:TSInstall kotlin`, or a parser on the runtimepath).
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local deps = {
  { name = "plenary.nvim", url = "https://github.com/nvim-lua/plenary.nvim" },
  { name = "nvim-nio", url = "https://github.com/nvim-neotest/nvim-nio" },
  { name = "neotest", url = "https://github.com/nvim-neotest/neotest" },
}

local search = {
  os.getenv("NEOTEST_KOTLIN_DEPS"),
  vim.fn.stdpath("data") .. "/lazy",
  root .. "/.tests/deps",
}

vim.opt.runtimepath:prepend(root)

for _, dep in ipairs(deps) do
  local found
  for _, dir in ipairs(search) do
    if dir and vim.uv.fs_stat(dir .. "/" .. dep.name) then
      found = dir .. "/" .. dep.name
      break
    end
  end
  if not found then
    found = root .. "/.tests/deps/" .. dep.name
    vim.fn.system({ "git", "clone", "--depth=1", dep.url, found })
  end
  vim.opt.runtimepath:append(found)
end

-- Tree-sitter parsers installed by nvim-treesitter (new and old layouts).
for _, dir in ipairs({
  vim.fn.stdpath("data") .. "/site",
  vim.fn.stdpath("data") .. "/lazy/nvim-treesitter",
  root .. "/.tests/parsers",
}) do
  if vim.uv.fs_stat(dir) then
    vim.opt.runtimepath:append(dir)
  end
end

vim.cmd("runtime plugin/plenary.vim")
vim.o.swapfile = false
