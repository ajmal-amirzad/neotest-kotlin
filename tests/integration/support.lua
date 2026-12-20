-- Shared helpers for the integration tests (real Gradle and Maven builds).
--
-- The tests are opt-in: `make integration` sets NEOTEST_KOTLIN_INTEGRATION=1.
-- Environment variables choose what runs (CI uses them for its version matrix):
--
--   NEOTEST_KOTLIN_TOOLS     build tools to test: "gradle,maven" (default)
--   NEOTEST_KOTLIN_SUITES    suites: "junit4,junit5,junit6,kotest,regression,mixed" (default: all);
--                            "mixed" needs both tools (a folder with a Gradle and a Maven build)
--   NEOTEST_KOTLIN_GRADLE    Gradle executable (default: gradle on $PATH)
--   NEOTEST_KOTLIN_MAVEN     Maven executable (default: mvn on $PATH)
--   NEOTEST_KOTLIN_SUREFIRE  Surefire version (Surefire 3 needs Maven 3.6.3+)
--   NEOTEST_KOTLIN_KOTLIN    Kotlin version
--   NEOTEST_KOTLIN_KOTEST    Kotest version
--   (defaults: the latest releases, in M.versions below)
--   NEOTEST_KOTLIN_JUNIT4 / _JUNIT5 / _JUNIT6   JUnit versions
--
-- Every test in the sample projects writes its name to `ran.txt` in its
-- module folder, so the checks can tell which tests really ran, not only what
-- the adapter reported.
local h = require("tests.helpers")
local nio = require("nio")
local adapter = require("neotest-kotlin")
local project = require("neotest-kotlin.project")

local M = {}

M.enabled = os.getenv("NEOTEST_KOTLIN_INTEGRATION") == "1"

M.versions = {
  kotlin = os.getenv("NEOTEST_KOTLIN_KOTLIN") or "2.5.0",
  kotest = os.getenv("NEOTEST_KOTLIN_KOTEST") or "6.3.0",
  junit4 = os.getenv("NEOTEST_KOTLIN_JUNIT4") or "4.13.2",
  junit5 = os.getenv("NEOTEST_KOTLIN_JUNIT5") or "5.14.5",
  junit6 = os.getenv("NEOTEST_KOTLIN_JUNIT6") or "6.1.3",
  surefire = os.getenv("NEOTEST_KOTLIN_SUREFIRE") or "3.7.0",
}

---Kotest's major version.
---@return integer
function M.kotest_major()
  return tonumber(M.versions.kotest:match("^(%d+)"))
end

---Does this Kotest read KOTEST_INCLUDE_PATTERN (6.1 and newer)? Older ones
---use the `kotest.filter.tests` regular expression.
---@return boolean
function M.kotest_has_include_pattern()
  local major, minor = M.versions.kotest:match("^(%d+)%.(%d+)")
  major, minor = tonumber(major), tonumber(minor)
  return major > 6 or (major == 6 and minor >= 1)
end

local executables = {
  gradle = os.getenv("NEOTEST_KOTLIN_GRADLE") or "gradle",
  maven = os.getenv("NEOTEST_KOTLIN_MAVEN") or "mvn",
}

---@param list? string comma separated
---@return table<string, boolean>?
local function set_of(list)
  if not list or list == "" then
    return nil
  end
  local set = {}
  for item in list:gmatch("[^,%s]+") do
    set[item] = true
  end
  return set
end

local wanted_tools = set_of(os.getenv("NEOTEST_KOTLIN_TOOLS"))
local wanted_suites = set_of(os.getenv("NEOTEST_KOTLIN_SUITES"))

---The build tools to test, as { name, executable } pairs.
---@return {name: "gradle"|"maven", exe: string}[]
function M.tools()
  local tools = {}
  for _, name in ipairs({ "gradle", "maven" }) do
    if not wanted_tools or wanted_tools[name] then
      tools[#tools + 1] = { name = name, exe = executables[name] }
    end
  end
  return tools
end

---Should this suite and tool run? Returns false and a reason when not.
---@param suite string
---@param tool {name: string, exe: string}
---@return boolean, string?
function M.should_run(suite, tool)
  if not M.enabled then
    return false, "set NEOTEST_KOTLIN_INTEGRATION=1"
  end
  if wanted_suites and not wanted_suites[suite] then
    return false, "suite not selected"
  end
  if vim.fn.executable(tool.exe) ~= 1 then
    return false, tool.exe .. " not found"
  end
  return true
end

local TIMEOUT_MS = 20 * 60 * 1000

---Run an async test body. Builds can take minutes, longer than nio.tests allows.
local function async(fn)
  return function()
    local done, ok, err = false, nil, nil
    nio.run(fn, function(success, e)
      done, ok, err = true, success, e
    end)
    vim.wait(TIMEOUT_MS, function()
      return done
    end, 100)
    assert(done, "integration test timed out")
    assert(ok, err)
  end
end

---`it` when `run` is true, otherwise a pending test that says why.
---@param run boolean
---@param reason? string
---@param name string
---@param fn function
function M.it(run, reason, name, fn)
  if run then
    it(name, async(fn))
  else
    pending(("%s (%s)"):format(name, reason or "skipped"))
  end
end

---Configure the adapter to use the tools under test.
function M.setup_adapter(opts)
  adapter(vim.tbl_deep_extend("force", {
    gradle = { command = { executables.gradle } },
    maven = { command = { executables.maven } },
  }, opts or {}))
  project.clear_cache()
end

-- ---------------------------------------------------------------------------
-- Sample projects
-- ---------------------------------------------------------------------------

---Kotlin helper used by every test in the sample projects.
M.RAN_HELPER = [[
package com.example

fun hit(name: String) {
    java.io.File("ran.txt").appendText(name + "\n")
}
]]

---Write a Gradle project.
---@param root string
---@param opts {dependencies: string[], test_task: string, extra?: string, settings?: string}
function M.gradle_project(root, opts)
  h.tree_on_disk(root, {
    ["settings.gradle.kts"] = opts.settings or 'rootProject.name = "it"\n',
    ["build.gradle.kts"] = table.concat({
      ('plugins { kotlin("jvm") version "%s" }'):format(M.versions.kotlin),
      "repositories { mavenCentral() }",
      "dependencies {",
      "    " .. table.concat(opts.dependencies, "\n    "),
      "}",
      "tasks.test { " .. opts.test_task .. " }",
      opts.extra or "",
    }, "\n"),
  })
end

---A Maven <dependency> element.
---@param group string
---@param artifact string
---@param version? string
---@param scope? string
---@param extra? string e.g. "<type>pom</type>"
---@return string
function M.mvn_dep(group, artifact, version, scope, extra)
  return ("<dependency><groupId>%s</groupId><artifactId>%s</artifactId>%s%s%s</dependency>"):format(
    group,
    artifact,
    version and ("<version>" .. version .. "</version>") or "",
    scope and ("<scope>" .. scope .. "</scope>") or "",
    extra or ""
  )
end

---Write a Maven project (or module).
---@param root string
---@param opts {dependencies: string[], managed?: string[], surefire?: string, artifact?: string, parent?: string, modules?: string[], plugins?: string[], packaging?: string}
function M.maven_project(root, opts)
  local lines = {
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<project xmlns="http://maven.apache.org/POM/4.0.0">',
    "  <modelVersion>4.0.0</modelVersion>",
  }
  if opts.parent then
    vim.list_extend(lines, {
      "  <parent><groupId>com.example</groupId><artifactId>"
        .. opts.parent
        .. "</artifactId><version>1.0</version></parent>",
    })
  end
  vim.list_extend(lines, {
    "  <groupId>com.example</groupId>",
    "  <artifactId>" .. (opts.artifact or "it") .. "</artifactId>",
    "  <version>1.0</version>",
  })
  if opts.packaging then
    lines[#lines + 1] = "  <packaging>" .. opts.packaging .. "</packaging>"
  end
  if opts.modules then
    lines[#lines + 1] = "  <modules>"
    for _, module in ipairs(opts.modules) do
      lines[#lines + 1] = "    <module>" .. module .. "</module>"
    end
    lines[#lines + 1] = "  </modules>"
  end
  vim.list_extend(lines, {
    "  <properties>",
    "    <kotlin.version>" .. M.versions.kotlin .. "</kotlin.version>",
    "    <kotest.version>" .. M.versions.kotest .. "</kotest.version>",
    "    <project.build.sourceEncoding>UTF-8</project.build.sourceEncoding>",
    "  </properties>",
  })
  if opts.managed then
    lines[#lines + 1] = "  <dependencyManagement><dependencies>"
    vim.list_extend(lines, opts.managed)
    lines[#lines + 1] = "  </dependencies></dependencyManagement>"
  end
  lines[#lines + 1] = "  <dependencies>"
  lines[#lines + 1] = "    " .. M.mvn_dep("org.jetbrains.kotlin", "kotlin-stdlib", "${kotlin.version}")
  for _, dep in ipairs(opts.dependencies or {}) do
    lines[#lines + 1] = "    " .. dep
  end
  lines[#lines + 1] = "  </dependencies>"
  if opts.packaging ~= "pom" then
    vim.list_extend(lines, {
      "  <build>",
      "    <sourceDirectory>src/main/kotlin</sourceDirectory>",
      "    <testSourceDirectory>src/test/kotlin</testSourceDirectory>",
      "    <plugins>",
      "      <plugin><groupId>org.jetbrains.kotlin</groupId><artifactId>kotlin-maven-plugin</artifactId>",
      "        <version>${kotlin.version}</version>",
      "        <configuration><jvmTarget>17</jvmTarget></configuration>",
      "        <executions>",
      "          <execution><id>compile</id><goals><goal>compile</goal></goals></execution>",
      "          <execution><id>test-compile</id><goals><goal>test-compile</goal></goals></execution>",
      "        </executions>",
      "      </plugin>",
      "      <plugin><groupId>org.apache.maven.plugins</groupId><artifactId>maven-surefire-plugin</artifactId>",
      "        <version>" .. (opts.surefire or M.versions.surefire) .. "</version></plugin>",
    })
    vim.list_extend(lines, opts.plugins or {})
    vim.list_extend(lines, { "    </plugins>", "  </build>" })
  end
  lines[#lines + 1] = "</project>"
  h.write(root .. "/pom.xml", table.concat(lines, "\n") .. "\n")
end

-- ---------------------------------------------------------------------------
-- Running
-- ---------------------------------------------------------------------------

---Run a command from an async test and wait for it.
---@param spec neotest.RunSpec
---@return integer code, string output_path
function M.run(spec)
  local future = nio.control.future()
  vim.system(spec.command, { cwd = spec.cwd, env = spec.env, text = true }, function(r)
    -- resume the test on the main loop, not in the fast libuv callback
    vim.schedule(function()
      future.set(r)
    end)
  end)
  local r = future.wait()
  local out = vim.fn.tempname()
  h.write(out, (r.stdout or "") .. (r.stderr or ""))
  return r.code, out
end

---A tree for a folder: every test file below it.
---@param dir string
---@return neotest.Tree
function M.dir_tree(dir)
  local Tree = require("neotest.types").Tree
  local list = { { type = "dir", id = dir, name = vim.fs.basename(dir), path = dir } }
  local files = vim.fs.find(function(name)
    return vim.endswith(name, ".kt")
  end, { path = dir, type = "file", limit = math.huge })
  table.sort(files)
  for _, file in ipairs(files) do
    if adapter.is_test_file(file) then
      local file_tree = adapter.discover_positions(file)
      if file_tree and #file_tree:children() > 0 then
        list[#list + 1] = file_tree:to_list()
      end
    end
  end
  return Tree.from_list(list, function(pos)
    return pos.id
  end)
end

---The tree of one position: `file` alone, or the position whose id ends
---with `suffix` inside it.
---@param file string
---@param suffix? string e.g. "CalcTest::adds"
---@return neotest.Tree
function M.position(file, suffix)
  local tree = adapter.discover_positions(file)
  if not suffix then
    return tree
  end
  for _, node in tree:iter_nodes() do
    if vim.endswith(node:data().id, "::" .. suffix) then
      return node
    end
  end
  error("no position " .. suffix .. " in " .. file)
end

---@class neotest-kotlin.it.Run
---@field results table<string, neotest.Result>
---@field ran table<string, boolean> names written to ran.txt
---@field specs neotest.RunSpec[]
---@field outputs string[] console output files

---Run a tree through the adapter, like neotest does, and collect what ran.
---@param tree neotest.Tree
---@param module_dirs string[] folders whose ran.txt to reset and read
---@param opts? {extra_args?: string[]}
---@return neotest-kotlin.it.Run
function M.execute(tree, module_dirs, opts)
  opts = opts or {}
  for _, dir in ipairs(module_dirs) do
    os.remove(dir .. "/ran.txt")
  end
  local specs = adapter.build_spec({ tree = tree, extra_args = opts.extra_args })
  assert(specs, "no run spec")
  if specs.command then
    specs = { specs }
  end
  local results, outputs = {}, {}
  for _, spec in ipairs(specs) do
    local code, out = M.run(spec)
    outputs[#outputs + 1] = out
    for id, result in pairs(adapter.results(spec, { code = code, output = out }, tree)) do
      results[id] = result
    end
  end
  local ran = {}
  for _, dir in ipairs(module_dirs) do
    -- no ran.txt: nothing ran in that module (e.g. it didn't compile)
    local content = vim.uv.fs_stat(dir .. "/ran.txt") and h.read(dir .. "/ran.txt") or ""
    for name in content:gmatch("[^\n]+") do
      ran[name] = true
    end
  end
  -- adapter.results may finish in a libuv callback: get back to the main loop
  -- so the test can call vim.fn functions again.
  nio.scheduler()
  return { results = results, ran = ran, specs = specs, outputs = outputs }
end

-- ---------------------------------------------------------------------------
-- Checks
-- ---------------------------------------------------------------------------

---0-based line of the first line containing `snippet`.
---@param file string
---@param snippet string
---@return integer
function M.line_of(file, snippet)
  local n = 0
  for line in (h.read(file) .. "\n"):gmatch("([^\n]*)\n") do
    if line:find(snippet, 1, true) then
      return n
    end
    n = n + 1
  end
  error(("%q not found in %s"):format(snippet, file))
end

---The result whose id ends with "::" .. suffix.
---@param results table<string, neotest.Result>
---@param suffix string
---@return neotest.Result?, string? id
function M.result(results, suffix)
  for id, result in pairs(results) do
    if vim.endswith(id, "::" .. suffix) then
      return result, id
    end
  end
end

---@param run neotest-kotlin.it.Run
---@return string
local function describe_run(run)
  local lines = { "results:" }
  local ids = vim.tbl_keys(run.results)
  table.sort(ids)
  for _, id in ipairs(ids) do
    local r = run.results[id]
    lines[#lines + 1] = ("  %s = %s (%s)"):format(id:gsub("^.*/", ""), r.status, (r.short or ""):gsub("\n", " "))
  end
  local ran = vim.tbl_keys(run.ran)
  table.sort(ran)
  lines[#lines + 1] = "ran: " .. table.concat(ran, ", ")
  lines[#lines + 1] = "output: " .. table.concat(run.outputs, " ")
  return table.concat(lines, "\n")
end

---Check results. `expected` maps id suffixes to a status, or to
---{ "failed", line = <0-based line> } for a test that must fail on its own
---assertion at that line, or { "skipped", short = <Lua pattern> }.
---@param run neotest-kotlin.it.Run
---@param expected table<string, string|table>
function M.expect(run, expected)
  for suffix, want in pairs(expected) do
    if type(want) == "string" then
      want = { want }
    end
    local result = M.result(run.results, suffix)
    local context = suffix .. "\n" .. describe_run(run)
    assert(result, "no result for " .. context)
    assert.equal(want[1], result.status, context)
    if want[1] == "failed" then
      local short = result.short or ""
      assert.is_nil(short:match("build failed"), "build failure for " .. context)
      assert.is_nil(short:match("Compilation failed"), "compile failure for " .. context)
      assert.is_true(#(result.errors or {}) > 0, "no error for " .. context)
    end
    if want.line then
      assert.equal(want.line, result.errors[1].line, "error line for " .. context)
    end
    if want.short then
      assert.truthy((result.short or ""):match(want.short), "message for " .. context)
    end
  end
end

---Check that exactly these test names ran (from ran.txt).
---@param run neotest-kotlin.it.Run
---@param names string[]
function M.expect_ran(run, names)
  local got = vim.tbl_keys(run.ran)
  table.sort(got)
  local want = vim.deepcopy(names)
  table.sort(want)
  assert.same(want, got, "tests that ran\n" .. describe_run(run))
end

---Check that no result exists for these id suffixes.
---@param run neotest-kotlin.it.Run
---@param suffixes string[]
function M.expect_no_result(run, suffixes)
  for _, suffix in ipairs(suffixes) do
    assert.is_nil(M.result(run.results, suffix), "unexpected result for " .. suffix .. "\n" .. describe_run(run))
  end
end

return M
