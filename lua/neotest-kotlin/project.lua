---Find the Gradle or Maven build a file belongs to, and facts about it: the
---module, the build root, the command to run, the Gradle task and the
---Kotest version.
---
---Terms:
---  build root - where the build is run from (has settings.gradle(.kts), or
---               the top pom.xml of a Maven multi-module project)
---  module     - the nearest folder above a file with a build file
---               (build.gradle(.kts) or pom.xml); may be the root itself
local config = require("neotest-kotlin.config")
local log = require("neotest-kotlin.log")
local util = require("neotest-kotlin.util")

local M = {}

local GRADLE_BUILD_FILES = { "build.gradle.kts", "build.gradle" }
local GRADLE_SETTINGS_FILES = { "settings.gradle.kts", "settings.gradle" }
local GRADLE_WRAPPER = util.is_windows and { "gradlew.bat", "gradlew" } or { "gradlew" }
local MAVEN_WRAPPER = util.is_windows and { "mvnw.cmd", "mvnw" } or { "mvnw" }

---Results of module_for, by folder. `false` means "no build found".
---@type table<string, neotest-kotlin.Module|false>
local module_cache = {}

---Results of kotest_version, by module. `false` means "not found".
---@type table<string, integer|false>
local kotest_version_cache = {}

---Forget everything cached (called by setup()).
function M.clear_cache()
  module_cache = {}
  kotest_version_cache = {}
end

---@class neotest-kotlin.Module
---@field tool "gradle"|"maven"
---@field root string root of the build
---@field dir string folder of the module
---@field rel string module folder relative to the root ("" for the root module)

---@param dir string
---@return boolean
local function has_gradle_build(dir)
  return util.find_child(dir, GRADLE_BUILD_FILES) ~= nil
end

---@param dir string
---@return boolean
local function has_gradle_settings(dir)
  return util.find_child(dir, GRADLE_SETTINGS_FILES) ~= nil
end

---@param dir string
---@return boolean
local function has_pom(dir)
  return util.is_file(util.join(dir, "pom.xml"))
end

---Searches upwards stop at the home folder and the file system root.
---@param dir string
---@return boolean
local function is_home_or_fs_root(dir)
  return dir == vim.uv.os_homedir() or vim.fs.dirname(dir) == dir
end

---The first folder from `start` upwards for which `test` is true.
---@param start string
---@param test fun(dir: string): boolean
---@return string?
local function find_upwards(start, test)
  for dir in util.ancestors(start) do
    if test(dir) then
      return dir
    end
    if is_home_or_fs_root(dir) then
      return nil
    end
  end
end

---@param dir string
---@param root string
---@param tool "gradle"|"maven"
---@return neotest-kotlin.Module
local function new_module(dir, root, tool)
  return { tool = tool, root = root, dir = dir, rel = util.relative(dir, root) }
end

---The Gradle module and build root for a folder.
---@param start string
---@return neotest-kotlin.Module?
local function gradle_module(start)
  local module_dir = find_upwards(start, function(dir)
    return has_gradle_build(dir) or has_gradle_settings(dir)
  end)
  if not module_dir then
    return nil
  end

  -- The build root is the nearest folder with a settings file. Builds without
  -- one: the top-most folder with a wrapper, or else the module itself.
  local root = find_upwards(module_dir, has_gradle_settings)
  if not root then
    for dir in util.ancestors(module_dir) do
      if util.find_child(dir, GRADLE_WRAPPER) then
        root = dir -- keep going: the top-most one wins
      end
      if is_home_or_fs_root(dir) then
        break
      end
    end
  end
  return new_module(module_dir, root or module_dir, "gradle")
end

---The Maven module and build root for a folder.
---@param start string
---@return neotest-kotlin.Module?
local function maven_module(start)
  local module_dir = find_upwards(start, has_pom)
  if not module_dir then
    return nil
  end

  -- The root is the folder with `.mvn/` (Maven's marker for the top of a
  -- multi-module project). Without one: go up while the parent has a pom.xml.
  local root = module_dir
  for dir in util.ancestors(module_dir) do
    if util.is_dir(util.join(dir, ".mvn")) and has_pom(dir) then
      root = dir
      break
    end
    if not has_pom(dir) or is_home_or_fs_root(dir) then
      break
    end
    root = dir
  end
  return new_module(module_dir, root, "maven")
end

---The build module a file or folder belongs to.
---@param path string
---@return neotest-kotlin.Module?
function M.module_for(path)
  local start = util.is_dir(path) and path or util.dirname(path)
  if module_cache[start] ~= nil then
    return module_cache[start] or nil
  end

  local module
  local tool = config.options.build_tool
  if tool == "maven" then
    module = maven_module(start)
  elseif tool == "gradle" then
    module = gradle_module(start)
  else
    local gradle, maven = gradle_module(start), maven_module(start)
    if gradle and maven then
      -- Both found: use the build whose module is closest to the file.
      module = #gradle.dir >= #maven.dir and gradle or maven
    else
      module = gradle or maven
    end
  end

  module_cache[start] = module or false
  if module then
    log.debug("module for", start, ":", module.tool, "module", module.dir, "in build", module.root)
  else
    log.debug("no Gradle or Maven build found above", start)
  end
  return module
end

---The build root for a folder.
---@param dir string
---@return string?
function M.root(dir)
  local module = M.module_for(dir)
  return module and module.root or nil
end

-- ---------------------------------------------------------------------------
-- Commands
-- ---------------------------------------------------------------------------

---The command from a user setting: a string, a list, or a function that gets
---the build root and returns either.
---@param root string
---@param setting string|string[]|fun(root: string): string|string[]
---@return string[]
local function command_from_setting(root, setting)
  if type(setting) == "function" then
    local result = setting(root)
    return type(result) == "string" and { result } or result
  elseif type(setting) == "string" then
    return { setting }
  end
  return vim.deepcopy(setting)
end

---The Gradle command: the setting, else the nearest wrapper (`gradlew`)
---above the module, else `gradle` from $PATH.
---@param module neotest-kotlin.Module
---@return string[]
function M.gradle_command(module)
  local setting = config.options.gradle.command
  if setting ~= nil then
    return command_from_setting(module.root, setting)
  end
  -- The wrapper normally sits in the root, but it may also sit higher up
  -- (a build nested inside a bigger checkout).
  local wrapper_dir = find_upwards(module.dir, function(dir)
    return util.find_child(dir, GRADLE_WRAPPER) ~= nil
  end)
  return { wrapper_dir and util.find_child(wrapper_dir, GRADLE_WRAPPER) or "gradle" }
end

---The Maven command: the setting, else a wrapper (`mvnw`) between the
---module and the build root, else `mvn` from $PATH.
---@param module neotest-kotlin.Module
---@return string[]
function M.maven_command(module)
  local setting = config.options.maven.command
  if setting ~= nil then
    return command_from_setting(module.root, setting)
  end
  for dir in util.ancestors(module.dir) do
    local wrapper = util.find_child(dir, MAVEN_WRAPPER)
    if wrapper then
      return { wrapper }
    end
    if dir == module.root or is_home_or_fs_root(dir) then
      break
    end
  end
  return { "mvn" }
end

-- ---------------------------------------------------------------------------
-- Gradle tasks
-- ---------------------------------------------------------------------------

---Gradle project path of a module, from its folder: "a/b" -> ":a:b".
---(Builds that move projects to other folders in settings.gradle are not
---supported.)
---@param module neotest-kotlin.Module
---@return string
function M.gradle_project_path(module)
  if module.rel == "" then
    return ""
  end
  return ":" .. module.rel:gsub("/", ":")
end

---The source set of a file: "test", "jvmTest", "integrationTest", ...
---The last `/src/<name>/` in the path counts, so projects inside a folder
---called `src` still work.
---@param path string
---@return string?
function M.source_set(path)
  return util.slashes(path):match(".*/src/([^/]+)/")
end

---@class neotest-kotlin.TaskContext
---@field module neotest-kotlin.Module
---@field source_set? string
---@field path string

---The Gradle task that runs the tests of a file.
---@param module neotest-kotlin.Module
---@param path string
---@return string
function M.gradle_task(module, path)
  local source_set = M.source_set(path)

  local setting = config.options.gradle.task
  if type(setting) == "function" then
    local task = setting({ module = module, source_set = source_set, path = path })
    if task then
      return task
    end
  elseif type(setting) == "string" then
    return setting
  end

  if not source_set or source_set == "test" then
    return "test"
  end
  -- Kotlin Multiplatform: run common and JVM tests on the JVM target.
  if source_set == "commonTest" or source_set == "jvmTest" then
    return "jvmTest"
  end
  -- Android unit tests.
  if source_set == "androidUnitTest" or source_set == "androidTest" then
    return "testDebugUnitTest"
  end
  -- JVM test suites and custom source sets: the task has the same name.
  if source_set:match("[Tt]est") then
    return source_set
  end
  return "test"
end

-- ---------------------------------------------------------------------------
-- Kotest version
-- ---------------------------------------------------------------------------

---Build files that may mention the Kotest version, per folder.
local VERSION_FILES = {
  "build.gradle.kts",
  "build.gradle",
  "pom.xml",
  "gradle.properties",
  "gradle/libs.versions.toml",
  "buildSrc/build.gradle.kts",
}

---Versions mentioned on the Kotest lines of one file, as { major, minor }
---(minor is nil when only the major number could be read).
---
---Versions may also be indirect: a version catalog reference
---(`version.ref = "kotest"`) or a property (`${kotest.version}`), defined
---elsewhere. Referenced names are remembered in `references` (shared across
---files) and looked up in this file.
---@param content string
---@param references table<string, boolean>
---@return integer[][]
local function kotest_versions_in(content, references)
  local versions = {}
  for line in content:gmatch("[^\n]+") do
    if line:lower():find("kotest") then
      local major, minor = line:match("[\"':=>%s]v?(%d+)%.(%d+)[%.%d]*[%-%w]*[\"'<%s]")
      if not major then
        major, minor = line:match("[\"':=>]v?(%d+)%.(%d+)")
      end
      if major then
        versions[#versions + 1] = { tonumber(major), tonumber(minor) }
      end
      local catalog_ref = line:match("version%.ref%s*=%s*[\"']([%w%-_%.]+)[\"']")
      if catalog_ref then
        references[catalog_ref] = true
      end
      local property = line:match("%${([%w%._%-]+)}")
      if property then
        references[property] = true
      end
    end
  end
  -- `kotest = "5.9.1"` (catalog / properties) or <kotest.version>5.9.1</...> (pom)
  for name in pairs(references) do
    local escaped = util.pattern_escape(name)
    local major, minor = content:match("\n%s*" .. escaped .. "%s*=%s*[\"'](%d+)%.(%d*)")
    if not major then
      major, minor = content:match("<" .. escaped .. ">%s*(%d+)%.(%d*)")
    end
    if major then
      versions[#versions + 1] = { tonumber(major), tonumber(minor) }
    end
  end
  return versions
end

---Reads a `kotest.version` setting: `5`, or a string such as `"6.0"`.
---@param setting integer|string
---@return integer?, integer?
local function version_setting(setting)
  if type(setting) == "number" then
    return math.floor(setting), nil
  end
  local major, minor = tostring(setting):match("^%s*(%d+)%.?(%d*)")
  return tonumber(major), tonumber(minor)
end

---The Kotest version a module uses, read from its build files (and the
---root's): major and minor number. The minor number matters because Kotest
---6.0 still filters tests like Kotest 5 (see command.lua). Returns nil when
---no version can be found, and a nil minor when only the major one is known.
---@param module neotest-kotlin.Module
---@return integer? major
---@return integer? minor
function M.kotest_version(module)
  if config.options.kotest.version then
    return version_setting(config.options.kotest.version)
  end
  local key = module.root .. "|" .. module.dir
  if kotest_version_cache[key] ~= nil then
    local cached = kotest_version_cache[key]
    if not cached then
      return nil
    end
    return cached[1], cached[2]
  end

  local found = {}
  local references = {}
  for _, dir in ipairs(util.uniq({ module.dir, module.root })) do
    for _, name in ipairs(VERSION_FILES) do
      local content = util.read(util.join(dir, name))
      if content then
        vim.list_extend(found, kotest_versions_in(content, references))
      end
    end
  end

  -- The newest version mentioned wins.
  local best
  for _, version in ipairs(found) do
    local major, minor = version[1], version[2]
    -- Ignore unrelated numbers on Kotest lines (e.g. a plugin's own version).
    if major >= 3 and major <= 20 then
      local newer = not best or major > best[1] or (major == best[1] and (minor or -1) > (best[2] or -1))
      if newer then
        best = { major, minor }
      end
    end
  end

  kotest_version_cache[key] = best or false
  log.debug(
    "kotest version for",
    module.dir,
    ":",
    best and table.concat(best, ".") or "unknown (assuming 6)",
    "from",
    found
  )
  if not best then
    return nil
  end
  return best[1], best[2]
end

return M
