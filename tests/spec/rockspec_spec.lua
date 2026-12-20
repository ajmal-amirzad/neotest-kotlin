local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

local function load_rockspec()
  local files = vim.fn.glob(root .. "/rockspec/*.rockspec", false, true)
  assert.equal(1, #files, "expected exactly one rockspec in rockspec/")
  local env = {}
  local chunk = assert(loadfile(files[1]))
  setfenv(chunk, env)
  chunk()
  return env, files[1]
end

describe("rockspec", function()
  it("is not in the top folder, where lazy.nvim would build the plugin with luarocks", function()
    -- lazy.nvim scans only the plugin's top folder for these suffixes
    for name in vim.fs.dir(root) do
      for _, suffix in ipairs({ "scm-1.rockspec", "git-1.rockspec", "dev-1.rockspec" }) do
        assert.is_false(vim.endswith(name, suffix), name .. " in the top folder breaks lazy.nvim installs")
      end
    end
  end)

  it("is named after its package and version", function()
    local spec, file = load_rockspec()
    assert.equal(spec.package .. "-" .. spec.version .. ".rockspec", vim.fs.basename(file))
  end)

  it("lists every Lua module", function()
    local spec = load_rockspec()
    local expected = {}
    for _, path in ipairs(vim.fn.glob(root .. "/lua/neotest-kotlin/*.lua", false, true)) do
      local name = vim.fs.basename(path):gsub("%.lua$", "")
      local module = name == "init" and "neotest-kotlin" or ("neotest-kotlin." .. name)
      expected[module] = "lua/neotest-kotlin/" .. name .. ".lua"
    end
    assert.same(expected, spec.build.modules)
  end)

  it("ships the Gradle init script and the help file", function()
    local spec = load_rockspec()
    assert.same({ "doc", "scripts" }, spec.build.copy_directories)
    assert.is_true(vim.uv.fs_stat(root .. "/scripts/neotest-kotlin.init.gradle") ~= nil)
    assert.is_true(vim.uv.fs_stat(root .. "/doc/neotest-kotlin.txt") ~= nil)
  end)
end)
