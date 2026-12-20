local M = {}

M.root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
M.fixtures = M.root .. "/tests/fixtures"

---@param rel string path relative to tests/fixtures
---@return string
function M.fixture(rel)
  return M.fixtures .. "/" .. rel
end

---@param path string
---@return string
function M.read(path)
  -- plain io so it works inside async (nio) tests too
  local f = assert(io.open(path, "rb"))
  local content = f:read("*a"):gsub("\n$", "")
  f:close()
  return content
end

---Parse a fixture file into a neotest tree (synchronously).
---@param path string
---@return neotest.Tree
function M.tree(path)
  local discover = require("neotest-kotlin.discover")
  local Tree = require("neotest.types").Tree
  return Tree.from_list(discover.parse(path, M.read(path)), function(pos)
    return pos.id
  end)
end

---Build a dir tree out of several files.
---@param dir string
---@param files string[]
---@return neotest.Tree
function M.dir_tree(dir, files)
  local discover = require("neotest-kotlin.discover")
  local Tree = require("neotest.types").Tree
  local list = { { type = "dir", id = dir, name = vim.fs.basename(dir), path = dir } }
  for _, f in ipairs(files) do
    list[#list + 1] = discover.parse(f, M.read(f))
  end
  return Tree.from_list(list, function(pos)
    return pos.id
  end)
end

---Create a fresh temporary directory (resolved, without symlinks).
---@return string
function M.tempdir()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  return vim.uv.fs_realpath(dir)
end

---Write `content` to `path`, creating parent directories.
---@param path string
---@param content? string
---@return string path
function M.write(path, content)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "w"))
  f:write(content or "")
  f:close()
  return path
end

---Create files below `root` from a table of relative path -> content.
---@param root string
---@param files table<string, string>
function M.tree_on_disk(root, files)
  for rel, content in pairs(files) do
    M.write(root .. "/" .. rel, content)
  end
end

---Ids (relative to the file) of all positions of a type in a tree.
---@param tree neotest.Tree
---@param type? string
---@return string[]
function M.ids(tree, type)
  local out = {}
  for _, pos in tree:iter() do
    if not type or pos.type == type then
      out[#out + 1] = (pos.id:gsub("^.*%.kt::", ""))
    end
  end
  return out
end

return M
