local h = require("tests.helpers")
local util = require("neotest-kotlin.util")

describe("util", function()
  it("inspects the file system", function()
    local dir = h.tempdir()
    local file = h.write(dir .. "/a/b.txt", "hello")
    assert.is_true(util.exists(file))
    assert.is_true(util.is_file(file))
    assert.is_false(util.is_dir(file))
    assert.is_true(util.is_dir(dir .. "/a"))
    assert.is_false(util.is_file(dir .. "/a"))
    assert.is_false(util.exists(dir .. "/missing"))
  end)

  it("compares modification times precisely", function()
    local file = h.write(h.tempdir() .. "/f.txt", "x")
    vim.uv.fs_utime(file, 100.5, 100.5)
    assert.is_true(util.modified_since(file, 100.25))
    assert.is_false(util.modified_since(file, 100.75))
    -- whole-second file systems: same second counts as fresh
    vim.uv.fs_utime(file, 100, 100)
    assert.is_true(util.modified_since(file, 100.75))
    assert.is_false(util.modified_since(file, 101.5))
    assert.is_false(util.modified_since(file .. ".missing", 0))
    local before = util.now()
    assert.is_true(util.now() >= before)
    assert.is_true(before > 1e9)
  end)

  it("reads and writes files", function()
    local file = h.tempdir() .. "/f.txt"
    util.write(file, "content\n")
    assert.equal("content\n", util.read(file))
    assert.is_nil(util.read(file .. ".missing"))
  end)

  it("finds the first existing child", function()
    local dir = h.tempdir()
    h.write(dir .. "/second")
    assert.equal(dir .. "/second", util.find_child(dir, { "first", "second" }))
    assert.is_nil(util.find_child(dir, { "none" }))
  end)

  it("walks ancestors up to the file system root", function()
    local seen = {}
    for dir in util.ancestors("/a/b/c") do
      seen[#seen + 1] = dir
    end
    assert.same({ "/a/b/c", "/a/b", "/a", "/" }, seen)
  end)

  it("handles relative paths", function()
    assert.is_true(util.is_within("/a/b/c", "/a/b"))
    assert.is_true(util.is_within("/a/b", "/a/b/"))
    assert.is_false(util.is_within("/a/bc", "/a/b"))
    assert.equal("c/d", util.relative("/a/b/c/d", "/a/b"))
    assert.equal("", util.relative("/a/b", "/a/b"))
    assert.equal("/x/y", util.relative("/x/y", "/a/b"))
    assert.equal("a/b", util.slashes("a\\b"))
    assert.equal("/a" .. util.sep .. "b", util.join("/a", "b"))
    assert.equal("/a", util.dirname("/a/b"))
    assert.equal("b", util.basename("/a/b"))
  end)

  it("escapes Lua patterns", function()
    local s = "a.b*c(d)[e]%f-g+h?i^j$"
    assert.truthy(s:match("^" .. util.pattern_escape(s) .. "$"))
    assert.is_nil(("aXb"):match(util.pattern_escape("a.b")))
  end)

  it("has list helpers", function()
    assert.is_true(util.contains({ 1, 2 }, 2))
    assert.is_false(util.contains({ 1, 2 }, 3))
    assert.same({ "a", "b", "c" }, util.uniq({ "a", "b", "a", "c", "b" }))
  end)

  it("creates unique temp names", function()
    local a, b = util.tempname(), util.tempname(".jsonl")
    assert.are_not.equal(a, b)
    assert.truthy(b:match("%.jsonl$"))
    assert.is_true(util.is_dir(util.dirname(a)))
  end)

  it("makes stable temp names, also for keys with NUL bytes", function()
    local a = util.stable_tempname("root\ncmd", ".jsonl")
    assert.equal(a, util.stable_tempname("root\ncmd", ".jsonl"))
    assert.are_not.equal(a, util.stable_tempname("root\nother", ".jsonl"))
    assert.truthy(a:match("%.jsonl$"))
    -- Neovim 0.10 rejects strings with NUL bytes in sha256() (E976)
    local nul = util.stable_tempname("a\0b")
    assert.equal(nul, util.stable_tempname("a\0b"))
    assert.are_not.equal(nul, util.stable_tempname("a\0c"))
  end)

  it("falls back to the OS temp dir when tempname() is unavailable", function()
    local orig = vim.fn.tempname
    vim.fn.tempname = function()
      error("E5560: must not be called in a fast event context")
    end
    package.loaded["neotest-kotlin.util"] = nil
    local fresh = require("neotest-kotlin.util")
    vim.fn.tempname = orig
    package.loaded["neotest-kotlin.util"] = util
    assert.equal(vim.uv.os_tmpdir(), fresh.dirname(fresh.tempname()))
  end)
end)
