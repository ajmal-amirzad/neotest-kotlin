---Turn the tests selected in neotest into Gradle or Maven commands.
---
---Overview:
---  1. `targets` lists what to run: one target per test, Kotest block or class.
---  2. `build` groups the targets by build (a folder may hold several builds).
---  3. `gradle` / `maven` turn one group into a command ("invocation").
---
---Selecting tests:
---  * JUnit / kotlin.test: Gradle `--tests Class.method`, Maven `-Dtest=Class#method`.
---  * Kotest: the build tool can only select whole spec classes, so the spec is
---    selected there and Kotest itself is told which test inside it to run
---    (see "Kotest filters" below).
local config = require("neotest-kotlin.config")
local log = require("neotest-kotlin.log")
local project = require("neotest-kotlin.project")
local util = require("neotest-kotlin.util")

local M = {}

-- ---------------------------------------------------------------------------
-- Targets
-- ---------------------------------------------------------------------------

---Something to run: a whole class, one test method, or one Kotest block.
---@class neotest-kotlin.Target
---@field file string
---@field class string JVM binary class name (com.example.Outer$Inner)
---@field framework "junit"|"kotest"
---@field spec_style? string Kotest spec style (FunSpec, ...)
---@field method? string test method (JUnit, Kotest AnnotationSpec)
---@field kotest_path? string[] Kotest block names from the spec down to the block
---@field kotest_patterns? (string|false)[] per name: Lua pattern if the name has `$templates`, else false
---@field nested_classes? string[] JUnit class targets: JVM names of the @Nested classes inside

---@param node neotest.Tree
---@return neotest-kotlin.Target?
local function target_of(node)
  local pos = node:data()
  local kt = pos.kt
  if not kt or not kt.class then
    return nil
  end
  local target = { file = pos.path, class = kt.class, framework = kt.framework, spec_style = kt.spec_style }
  if kt.kind == "method" then
    target.method = kt.method
  elseif kt.kind == "kotest" then
    target.kotest_path = kt.kotest_path
    target.kotest_patterns = kt.kotest_patterns
  elseif kt.kind == "class" and kt.framework == "junit" then
    -- Surefire 2.x skips inner classes unless they are named in -Dtest.
    target.nested_classes = {}
    for _, child in node:iter_nodes() do
      local child_kt = child:data().kt
      if child_kt and child_kt.kind == "class" and child_kt.class ~= kt.class then
        table.insert(target.nested_classes, child_kt.class)
      end
    end
  end
  return target
end

---What to run for a position in the tree, and the files involved.
---
---A test or namespace becomes one target. A file or folder runs every
---top-level class in its files.
---@param tree neotest.Tree
---@return neotest-kotlin.Target[] targets, string[] files
function M.targets(tree)
  local pos = tree:data()
  local targets, files = {}, {}

  if pos.type == "test" or pos.type == "namespace" then
    local target = target_of(tree)
    if target then
      targets[1] = target
      files[1] = pos.path
    end
    return targets, files
  end

  for _, node in tree:iter_nodes() do
    local file_pos = node:data()
    if file_pos.type == "file" then
      files[#files + 1] = file_pos.path
      for _, class_node in ipairs(node:children()) do
        local target = target_of(class_node)
        if target then
          targets[#targets + 1] = target
        end
      end
    end
  end
  return targets, files
end

-- ---------------------------------------------------------------------------
-- Kotest filters
--
-- Kotest 6.1 and newer read the KOTEST_INCLUDE_PATTERN environment variable:
--   com.example.CalcSpec.outer -- inner -- test     (several: separated by ";")
--
-- Kotest 4, 5 and 6.0 read the `kotest.filter.tests` system property: one
-- regular expression that Kotest matches against the full path of *every*
-- container and test ("outer", "outer -- inner", "outer -- inner -- test"). A
-- block only runs if its own path and all its parents' paths match, so the
-- expression must accept each parent path as well as everything below the
-- selected block. Kotest 6.0 puts the spec in front of that path
-- ("com.example.CalcSpec/outer -- inner"); 4 and 5 don't.
--
-- Kotest splits the property on "," into several expressions, so the
-- expression must never contain a comma.
-- ---------------------------------------------------------------------------

---KOTEST_INCLUDE_PATTERN (Kotest 6.1+) for a target: `pkg.Spec.outer -- inner -- test`.
---Names with string templates (`"adds $x"`) can't be matched exactly, so the
---path stops before the first one and its parent block runs instead.
---@param target neotest-kotlin.Target
---@return string
function M.kotest_include_pattern(target)
  local names = {}
  if target.method then
    names[1] = target.method
  else
    for i, name in ipairs(target.kotest_path or {}) do
      local has_template = target.kotest_patterns and target.kotest_patterns[i]
      if has_template then
        break
      end
      names[#names + 1] = name
    end
  end
  if #names == 0 then
    return target.class
  end
  return target.class .. "." .. table.concat(names, " -- ")
end

---Regular expression for one Kotest block name, for `kotest.filter.tests`.
---
---Kotest replaces every `*` in the filter with `.*?` before using it, so a
---literal `*` must never appear: it is written as `.` (any character) instead.
---It also splits the filter on ",", so a comma is written as `.` too.
---@param name string
---@param has_template string|false|nil the name contains `$x` / `${...}`
---@return string
local function filter_tests_name_regex(name, has_template)
  local regex
  if has_template then
    -- Keep the literal text, turn each template into a wildcard: mark the
    -- templates with \0, replace special characters by ".", then \0 by "*".
    regex = name:gsub("%$%b{}", "\0"):gsub("%$[%a_][%w_]*", "\0")
    regex = regex:gsub("[%.%[%]{}()<>+%-=!?^$|\\,*]", "."):gsub("%z", "*")
  else
    regex = name:gsub("[%[%]{}()<>+%-=!?^$|\\]", "\\%0"):gsub("[%*,]", ".")
  end
  -- Kotest may name a block "Given: x" (BehaviorSpec), "context x" (ShouldSpec
  -- on Kotest 6) or "x should" (WordSpec).
  return "([A-Za-z]+: |context |should )?" .. regex .. "( should| when| with)?"
end

---Regular expression for a spec's name followed by "/" (Kotest 6.0 paths).
---@param class string
---@return string
local function spec_prefix_regex(class)
  return (class:gsub("[%.%[%]{}()<>+%-=!?^$|\\]", "\\%0")) .. "/"
end

---`kotest.filter.tests` value for Kotest 4/5/6.0, or nil when a whole spec runs.
---@param targets neotest-kotlin.Target[]
---@param with_spec? boolean put the spec's name in front of each path (Kotest 6.0)
---@return string?
function M.kotest_filter_tests(targets, with_spec)
  local alternatives = {}
  for _, target in ipairs(targets) do
    if target.framework == "kotest" then
      local names, templates = {}, {}
      if target.method then
        names = { target.method }
      else
        names = target.kotest_path or {}
        templates = target.kotest_patterns or {}
      end
      if #names == 0 then
        return nil -- a whole spec: no filter
      end

      -- One alternative per parent path, plus the full path followed by
      -- anything below it: "a", "a -- b", "a -- b( -- ..*)?"
      local prefix = with_spec and spec_prefix_regex(target.class) or ""
      local parts = {}
      for i, name in ipairs(names) do
        parts[#parts + 1] = filter_tests_name_regex(name, templates[i])
        local path = prefix .. table.concat(parts, " -- ")
        if i == #names then
          path = path .. "( -- ..*)?"
        end
        alternatives[#alternatives + 1] = path
      end
    end
  end
  if #alternatives == 0 then
    return nil
  end
  return "(" .. table.concat(util.uniq(alternatives), "|") .. ")"
end

---Does any target select less than a whole Kotest spec?
---@param targets neotest-kotlin.Target[]
---@return boolean
local function selects_inside_kotest_spec(targets)
  for _, target in ipairs(targets) do
    local has_path = target.kotest_path and #target.kotest_path > 0
    if target.framework == "kotest" and (target.method or has_path) then
      return true
    end
  end
  return false
end

---@class neotest-kotlin.KotestFilters
---@field include_pattern? string KOTEST_INCLUDE_PATTERN (Kotest 6.1+)
---@field filter_tests? string kotest.filter.tests (Kotest 4, 5 and 6.0)

---The Kotest filters needed for the targets. Kotest 6.1+ is assumed when the
---version can't be found in the build files (or only "6" is known).
---@param targets neotest-kotlin.Target[]
---@param module neotest-kotlin.Module
---@return neotest-kotlin.KotestFilters
local function kotest_filters(targets, module)
  if not selects_inside_kotest_spec(targets) then
    return {}
  end
  local major, minor = project.kotest_version(module)
  if major and major < 6 then
    return { filter_tests = M.kotest_filter_tests(targets) }
  end
  if major == 6 and minor == 0 then
    -- KOTEST_INCLUDE_PATTERN arrived in 6.1; 6.0 paths start with the spec.
    return { filter_tests = M.kotest_filter_tests(targets, true) }
  end
  local patterns = {}
  for _, target in ipairs(targets) do
    if target.framework == "kotest" then
      patterns[#patterns + 1] = M.kotest_include_pattern(target)
    end
  end
  return { include_pattern = table.concat(util.uniq(patterns), ";") }
end

-- ---------------------------------------------------------------------------
-- Invocations
-- ---------------------------------------------------------------------------

---Everything needed to run one build and read its results afterwards.
---@class neotest-kotlin.Invocation
---@field tool "gradle"|"maven"
---@field root string build root (working directory)
---@field command string[]
---@field env table<string, string>
---@field modules neotest-kotlin.Module[]
---@field files string[] test files in this run
---@field results_file? string Gradle: JSON lines written by the init script
---@field report_dirs string[] JUnit XML report folders to read
---@field report_root? string search for Surefire/Failsafe report folders below this folder after the run
---@field tasks? string[] Gradle tasks

---A group of targets that belong to the same build.
---@class neotest-kotlin.Group
---@field root string
---@field tool "gradle"|"maven"
---@field modules neotest-kotlin.Module[]
---@field targets neotest-kotlin.Target[]
---@field files string[]

---The `env` setting can be a table or a function that returns one.
---@param env any
---@return table<string, string>
local function configured_env(env)
  if type(env) == "function" then
    env = env()
  end
  return vim.deepcopy(env or {})
end

---Is the run for the whole build (the build root folder itself)?
---@param pos neotest.Position
---@param group neotest-kotlin.Group
---@return boolean
local function is_whole_build(pos, group)
  return pos.type == "dir" and util.slashes(pos.path) == util.slashes(group.root)
end

-- ---------------------------------------------------------------------------
-- Gradle
-- ---------------------------------------------------------------------------

local INIT_SCRIPT = "neotest-kotlin.init.gradle"

---Where the Gradle init script shipped with the plugin can be, given the path
---of this file:
---  1. a git checkout (lazy.nvim, packer, ...): `<plugin>/scripts/`;
---  2. the runtimepath (rocks.nvim adds installed rocks to it);
---  3. a luarocks tree: Lua files are installed to `<tree>/share/lua/5.1/` and
---     the `scripts` folder to `<tree>/lib/luarocks/rocks-5.1/<rock>/<version>/`.
---@param source string absolute path of this file
---@return string[]
function M.init_script_candidates(source)
  local module_dir = vim.fn.fnamemodify(source, ":p:h") -- .../lua/neotest-kotlin
  local two_up = vim.fn.fnamemodify(module_dir, ":h:h") -- git: <plugin>; rock: <tree>/share/lua

  local candidates = { util.join(two_up, "scripts", INIT_SCRIPT) }
  vim.list_extend(candidates, vim.api.nvim_get_runtime_file("scripts/" .. INIT_SCRIPT, true))
  if vim.fs.basename(two_up) == "lua" then
    local tree = vim.fn.fnamemodify(two_up, ":h:h")
    local pattern = util.join(tree, "lib", "luarocks", "rocks-*", "*", "*", "scripts", INIT_SCRIPT)
    vim.list_extend(candidates, vim.fn.glob(pattern, false, true))
  end
  return candidates
end

---Path of the Gradle init script (the `gradle.init_script` setting wins).
---@return string
function M.init_script()
  if config.options.gradle.init_script then
    return config.options.gradle.init_script
  end
  local candidates = M.init_script_candidates(debug.getinfo(1, "S").source:sub(2))
  for _, path in ipairs(candidates) do
    if util.is_file(path) then
      log.trace("gradle init script:", path)
      return path
    end
  end
  log.error("gradle init script not found in", candidates)
  error("neotest-kotlin: cannot find " .. INIT_SCRIPT .. ", looked in:\n" .. table.concat(candidates, "\n"))
end

---Gradle tasks to run, e.g. `:app:test` and `:app:integrationTest`.
---@param pos neotest.Position
---@param group neotest-kotlin.Group
---@return string[]
local function gradle_tasks(pos, group)
  local first = group.modules[1]
  if is_whole_build(pos, group) then
    -- An unqualified task name (`test`) runs in every project of the build.
    return { project.gradle_task(first, group.files[1] or pos.path) }
  end

  local tasks = {}
  for _, file in ipairs(group.files) do
    local module = project.module_for(file)
    if module then
      tasks[#tasks + 1] = project.gradle_project_path(module) .. ":" .. project.gradle_task(module, file)
    end
  end
  if #tasks == 0 then
    -- A folder without test files: run the test task of its modules.
    for _, module in ipairs(group.modules) do
      tasks[#tasks + 1] = project.gradle_project_path(module) .. ":" .. project.gradle_task(module, pos.path)
    end
  end
  return util.uniq(tasks)
end

---`--tests` filters: `Class.method` for JUnit tests, the class for everything
---else (Kotest specs are always selected whole, see "Kotest filters").
---@param targets neotest-kotlin.Target[]
---@return string[] arguments
local function gradle_test_filters(targets)
  local filters = {}
  for _, target in ipairs(targets) do
    if target.framework == "junit" and target.method then
      filters[#filters + 1] = target.class .. "." .. target.method
    else
      filters[#filters + 1] = target.class
    end
  end
  local args = {}
  for _, filter in ipairs(util.uniq(filters)) do
    vim.list_extend(args, { "--tests", filter })
  end
  return args
end

---Does the folder being run contain every module of the group? Then the
---module tasks run without filters.
---@param pos neotest.Position
---@param group neotest-kotlin.Group
---@return boolean
local function covers_whole_modules(pos, group)
  if pos.type ~= "dir" then
    return false
  end
  for _, module in ipairs(group.modules) do
    if not util.is_within(module.dir, pos.path) then
      return false
    end
  end
  return true
end

---Gradle command for one build.
---
---The init script (`-I`) writes each test result to `results_file`, makes
---test tasks always run, and passes `-PneotestKotlinSysProp.<name>=` and
---`-PneotestKotlinEnv.<name>=` on to the test JVM as system properties and
---environment variables (used for the Kotest filters).
---
---`results_file` is the same for the same build and command: project
---properties are part of Gradle's configuration cache key, so a new path on
---every run would stop Gradle from ever reusing the cache.
---@param pos neotest.Position root of the run
---@param group neotest-kotlin.Group
---@param opts {debug: boolean}
---@return neotest-kotlin.Invocation
function M.gradle(pos, group, opts)
  local first = group.modules[1]
  local cmd = project.gradle_command(first)
  vim.list_extend(cmd, {
    "--console=plain",
    "--continue", -- keep running other test tasks after a failure
    "-I",
    M.init_script(),
  })

  local tasks = gradle_tasks(pos, group)
  vim.list_extend(cmd, tasks)

  local runs_everything = is_whole_build(pos, group) or covers_whole_modules(pos, group)
  if not runs_everything then
    vim.list_extend(cmd, gradle_test_filters(group.targets))
    local kotest = kotest_filters(group.targets, first)
    if kotest.include_pattern then
      cmd[#cmd + 1] = "-PneotestKotlinEnv.KOTEST_INCLUDE_PATTERN=" .. kotest.include_pattern
    end
    if kotest.filter_tests then
      cmd[#cmd + 1] = "-PneotestKotlinSysProp.kotest.filter.tests=" .. kotest.filter_tests
    end
  end

  if opts.debug then
    cmd[#cmd + 1] = "--debug-jvm"
  end
  local user_args = config.options.gradle.args or {}
  local key = table.concat(vim.list_extend({ group.root }, vim.list_extend(vim.list_extend({}, cmd), user_args)), "\n")
  local results_file = util.stable_tempname(key, ".jsonl")
  cmd[#cmd + 1] = "-PneotestKotlinOutput=" .. results_file
  vim.list_extend(cmd, user_args) -- last, as the user wrote them

  -- JUnit XML reports, used only if the init script did not run.
  local report_dirs = {}
  for _, module in ipairs(group.modules) do
    for _, task in ipairs(tasks) do
      local task_name = task:match("([^:]+)$")
      report_dirs[#report_dirs + 1] = util.join(module.dir, "build", "test-results", task_name)
    end
  end

  return {
    tool = "gradle",
    root = group.root,
    command = cmd,
    env = configured_env(config.options.env),
    modules = group.modules,
    files = group.files,
    results_file = results_file,
    report_dirs = util.uniq(report_dirs),
    tasks = tasks,
  }
end

-- ---------------------------------------------------------------------------
-- Maven
-- ---------------------------------------------------------------------------

---Integration test classes run by the Failsafe plugin (default names).
---@param class string
---@return boolean
local function is_failsafe_class(class)
  local simple = class:match("([^%.%$]+)$") or class
  return simple:match("IT$") ~= nil or simple:match("ITCase$") ~= nil or simple:match("^IT") ~= nil
end

---Surefire/Failsafe test selectors: `Class#method1+method2` or `Class`.
---
---A whole JUnit class also names its @Nested classes (`Outer,Outer$Inner`):
---Surefire 3 runs them anyway, but Surefire 2.x skips inner classes unless
---they are named.
---@param targets neotest-kotlin.Target[]
---@return string[] selectors
local function maven_test_selectors(targets)
  local classes = {} -- in first-seen order
  local methods = {} -- class -> method names
  local whole_class = {} -- class -> true when the whole class runs
  local nested = {} -- class -> its nested classes
  for _, target in ipairs(targets) do
    if not methods[target.class] then
      classes[#classes + 1] = target.class
      methods[target.class] = {}
    end
    if target.framework == "junit" and target.method then
      table.insert(methods[target.class], target.method)
    else
      whole_class[target.class] = true
      nested[target.class] = target.nested_classes
    end
  end

  local selectors = {}
  for _, class in ipairs(classes) do
    if whole_class[class] or #methods[class] == 0 then
      selectors[#selectors + 1] = class
      vim.list_extend(selectors, nested[class] or {})
    else
      selectors[#selectors + 1] = class .. "#" .. table.concat(util.uniq(methods[class]), "+")
    end
  end
  return util.uniq(selectors)
end

---`-pl <modules> -am`: build only the tested modules (and, with `-am`, the
---modules they depend on).
---@param group neotest-kotlin.Group
---@return string[] arguments
local function maven_module_args(group)
  local module_paths = {}
  for _, module in ipairs(group.modules) do
    if module.rel ~= "" then -- "" is the root module
      module_paths[#module_paths + 1] = module.rel
    end
  end
  module_paths = util.uniq(module_paths)
  if #module_paths == 0 then
    return {}
  end
  local args = { "-pl", table.concat(module_paths, ",") }
  if config.options.maven.also_make ~= false then
    args[#args + 1] = "-am"
  end
  return args
end

---Maven command for one build.
---@param pos neotest.Position root of the run
---@param group neotest-kotlin.Group
---@param opts {debug: boolean}
---@return neotest-kotlin.Invocation
function M.maven(pos, group, opts)
  local first = group.modules[1]
  local env = configured_env(config.options.env)
  local whole_build = is_whole_build(pos, group)

  local uses_failsafe = false
  for _, target in ipairs(group.targets) do
    uses_failsafe = uses_failsafe or is_failsafe_class(target.class)
  end

  local cmd = project.maven_command(first)
  -- Failsafe (integration tests) runs in the `verify` phase, Surefire in `test`.
  cmd[#cmd + 1] = uses_failsafe and "verify" or "test"
  -- Keep going after failing tests, like Gradle's --continue: otherwise a
  -- failure in one module (e.g. an upstream module built with -am) stops the
  -- build before the other modules' tests run. Failures are read from the
  -- reports, not from the exit code.
  cmd[#cmd + 1] = "-Dmaven.test.failure.ignore=true"
  -- Surefire/Failsafe 2.x cut stack traces down to frames of the test class
  -- by default, which drops the line of a failing assertion inside a Kotest
  -- block (a lambda, so another class). The full trace gives the right line.
  cmd[#cmd + 1] = "-DtrimStackTrace=false"

  if not whole_build then
    vim.list_extend(cmd, maven_module_args(group))

    local selectors = maven_test_selectors(group.targets)
    if #selectors > 0 then
      local selector = table.concat(selectors, ",")
      cmd[#cmd + 1] = "-Dtest=" .. selector
      if uses_failsafe then
        cmd[#cmd + 1] = "-Dit.test=" .. selector
      end
    end
    -- Modules built with -am have no matching tests; that must not fail the
    -- build. Surefire >= 2.22 / 3.x, older Surefire, and Failsafe respectively:
    vim.list_extend(cmd, {
      "-Dsurefire.failIfNoSpecifiedTests=false",
      "-DfailIfNoTests=false",
      "-Dit.failIfNoSpecifiedTests=false",
    })

    -- Surefire passes environment variables on to the test JVM.
    local kotest = kotest_filters(group.targets, first)
    if kotest.include_pattern then
      env.KOTEST_INCLUDE_PATTERN = kotest.include_pattern
    end
    if kotest.filter_tests then
      cmd[#cmd + 1] = "-Dkotest.filter.tests=" .. kotest.filter_tests
    end
  end

  if opts.debug then
    local agent = "-agentlib:jdwp=transport=dt_socket,server=y,suspend=y,address=" .. config.options.dap.port
    cmd[#cmd + 1] = "-Dmaven.surefire.debug=" .. agent
    cmd[#cmd + 1] = "-Dmaven.failsafe.debug=" .. agent
    cmd[#cmd + 1] = "-DforkCount=1" -- one test JVM to attach to
  end
  vim.list_extend(cmd, config.options.maven.args or {})

  -- Where the JUnit XML reports will be. For a whole-build run the module
  -- folders are only searched after the build (`report_root`), because the
  -- report folders may not exist yet.
  local report_dirs = {}
  if not whole_build then
    local module_dirs = {}
    for _, module in ipairs(group.modules) do
      module_dirs[#module_dirs + 1] = module.dir
    end
    for _, dir in ipairs(util.uniq(module_dirs)) do
      report_dirs[#report_dirs + 1] = util.join(dir, "target", "surefire-reports")
      report_dirs[#report_dirs + 1] = util.join(dir, "target", "failsafe-reports")
    end
  end

  return {
    tool = "maven",
    root = group.root,
    command = cmd,
    env = env,
    modules = group.modules,
    files = group.files,
    report_dirs = report_dirs,
    report_root = whole_build and group.root or nil,
  }
end

-- ---------------------------------------------------------------------------
-- Entry point
-- ---------------------------------------------------------------------------

---One invocation per build touched by the tree.
---@param tree neotest.Tree
---@param opts {debug: boolean}
---@return neotest-kotlin.Invocation[]
function M.build(tree, opts)
  local pos = tree:data()
  local targets, files = M.targets(tree)

  ---@type table<string, neotest-kotlin.Group>
  local groups = {}
  local order = {} -- group keys in first-seen order, so commands are stable
  local seen_modules = {}

  ---@param module neotest-kotlin.Module
  ---@return neotest-kotlin.Group
  local function group_for(module)
    local key = module.tool .. "|" .. module.root
    local group = groups[key]
    if not group then
      group = { root = module.root, tool = module.tool, modules = {}, targets = {}, files = {} }
      groups[key] = group
      seen_modules[key] = {}
      order[#order + 1] = key
    end
    if not seen_modules[key][module.dir] then
      seen_modules[key][module.dir] = true
      group.modules[#group.modules + 1] = module
    end
    return group
  end

  for _, file in ipairs(files) do
    local module = project.module_for(file)
    if module then
      table.insert(group_for(module).files, file)
    end
  end
  for _, target in ipairs(targets) do
    local module = project.module_for(target.file)
    if module then
      table.insert(group_for(module).targets, target)
    end
  end
  -- A folder without test files still runs its module's tests.
  if #order == 0 and pos.type == "dir" then
    local module = project.module_for(pos.path)
    if module then
      group_for(module)
    end
  end

  local invocations = {}
  for _, key in ipairs(order) do
    local group = groups[key]
    if #group.targets > 0 or pos.type == "dir" then
      local build_command = group.tool == "gradle" and M.gradle or M.maven
      invocations[#invocations + 1] = build_command(pos, group, opts)
    end
  end
  return invocations
end

return M
