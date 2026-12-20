-- Regression tests through real builds: each case here broke once, or needs
-- a real build to be checked. See support.lua for the environment variables.
local h = require("tests.helpers")
local nio = require("nio")
local adapter = require("neotest-kotlin")
local it_ = require("tests.integration.support")

local V = it_.versions

local GRADLE_JUNIT = {
  ('testImplementation(platform("org.junit:junit-bom:%s"))'):format(V.junit5),
  'testImplementation("org.junit.jupiter:junit-jupiter")',
  'testRuntimeOnly("org.junit.platform:junit-platform-launcher")',
}

local MAVEN_JUNIT = {
  managed = { it_.mvn_dep("org.junit", "junit-bom", V.junit5, "import", "<type>pom</type>") },
  dependencies = { it_.mvn_dep("org.junit.jupiter", "junit-jupiter", nil, "test") },
}

---A small JUnit test class. `fails` makes its one test fail.
---@param class string
---@param name string written to ran.txt
---@param fails? boolean
---@return string
local function junit_class(class, name, fails)
  return ([[
package com.example

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Test

class %s {
    @Test
    fun check() {
        hit("%s")
        assertEquals(1, %s)
    }
}
]]):format(class, name, fails and "2" or "1")
end

---Wait for a TCP port to accept a connection.
---@param port integer
---@return boolean
local function port_open(port)
  local future = nio.control.future()
  local tcp = vim.uv.new_tcp()
  tcp:connect("127.0.0.1", port, function(err)
    tcp:close()
    -- resume the test on the main loop, not in the fast libuv callback
    vim.schedule(function()
      future.set(err == nil)
    end)
  end)
  return future.wait()
end

local gradle, maven
for _, tool in ipairs(it_.tools()) do
  if tool.name == "gradle" then
    gradle = tool
  else
    maven = tool
  end
end

-- ---------------------------------------------------------------------------
-- Gradle
-- ---------------------------------------------------------------------------

if gradle then
  local run, reason = it_.should_run("regression", gradle)

  describe("regressions on gradle", function()
    before_each(function()
      it_.setup_adapter()
    end)

    it_.it(run, reason, "tells apart same-named classes in two modules of a multi-project build", function()
      local root = h.tempdir()
      local module_build = table.concat({
        'plugins { kotlin("jvm") }',
        "repositories { mavenCentral() }",
        "dependencies {",
        "    " .. table.concat(GRADLE_JUNIT, "\n    "),
        "}",
        "tasks.test { useJUnitPlatform() }",
      }, "\n")
      h.tree_on_disk(root, {
        ["settings.gradle.kts"] = 'rootProject.name = "multi"\ninclude("app", "lib")\n',
        ["build.gradle.kts"] = ('plugins { kotlin("jvm") version "%s" apply false }\n'):format(V.kotlin),
        ["app/build.gradle.kts"] = module_build,
        ["lib/build.gradle.kts"] = module_build,
        ["app/src/test/kotlin/com/example/Ran.kt"] = it_.RAN_HELPER,
        ["lib/src/test/kotlin/com/example/Ran.kt"] = it_.RAN_HELPER,
        ["app/src/test/kotlin/com/example/SameTest.kt"] = junit_class("SameTest", "app same"),
        ["lib/src/test/kotlin/com/example/SameTest.kt"] = junit_class("SameTest", "lib same", true),
      })
      local modules = { root .. "/app", root .. "/lib" }

      -- Both modules at once: each class gets its own module's result.
      local result = it_.execute(it_.dir_tree(root), modules)
      local app_result, lib_result
      for id, r in pairs(result.results) do
        if id:match("/app/.*::SameTest::check$") then
          app_result = r
        elseif id:match("/lib/.*::SameTest::check$") then
          lib_result = r
        end
      end
      assert.equal("passed", app_result and app_result.status)
      assert.equal("failed", lib_result and lib_result.status)
      it_.expect_ran(result, { "app same", "lib same" })

      -- One module: only its test runs.
      result = it_.execute(it_.position(root .. "/lib/src/test/kotlin/com/example/SameTest.kt"), modules)
      it_.expect(result, { ["SameTest::check"] = "failed" })
      it_.expect_ran(result, { "lib same" })
    end)

    it_.it(run, reason, "reuses the configuration cache and still reports results", function()
      local root = h.tempdir()
      h.tree_on_disk(root, {
        ["src/test/kotlin/com/example/Ran.kt"] = it_.RAN_HELPER,
        ["src/test/kotlin/com/example/CacheTest.kt"] = junit_class("CacheTest", "cache"),
      })
      it_.gradle_project(root, { dependencies = GRADLE_JUNIT, test_task = "useJUnitPlatform()" })
      local file = root .. "/src/test/kotlin/com/example/CacheTest.kt"
      for attempt = 1, 2 do
        local result = it_.execute(it_.position(file), { root }, { extra_args = { "--configuration-cache" } })
        it_.expect(result, { ["CacheTest::check"] = "passed" })
        it_.expect_ran(result, { "cache" })
        if attempt == 2 then
          assert.truthy(h.read(result.outputs[1]):match("[Rr]eusing configuration cache"), "cache not reused")
        end
      end
    end)

    it_.it(run, reason, "runs tests of a custom test suite with its own task", function()
      local root = h.tempdir()
      h.tree_on_disk(root, {
        ["src/integrationTest/kotlin/com/example/Ran.kt"] = it_.RAN_HELPER,
        ["src/integrationTest/kotlin/com/example/SuiteTest.kt"] = junit_class("SuiteTest", "suite"),
      })
      it_.gradle_project(root, {
        dependencies = {},
        test_task = "useJUnitPlatform()",
        extra = ([[
testing {
    suites {
        register<JvmTestSuite>("integrationTest") {
            useJUnitJupiter("%s")
        }
    }
}
]]):format(V.junit5),
      })
      local file = root .. "/src/integrationTest/kotlin/com/example/SuiteTest.kt"
      local result = it_.execute(it_.position(file), { root })
      assert.truthy(vim.tbl_contains(result.specs[1].command, ":integrationTest"), "task not used")
      it_.expect(result, { ["SuiteTest::check"] = "passed" })
      it_.expect_ran(result, { "suite" })
    end)
  end)
end

-- ---------------------------------------------------------------------------
-- Maven
-- ---------------------------------------------------------------------------

if maven then
  local run, reason = it_.should_run("regression", maven)

  describe("regressions on maven", function()
    before_each(function()
      it_.setup_adapter()
    end)

    it_.it(run, reason, "builds upstream modules and tells apart same-named classes", function()
      local root = h.tempdir()
      it_.maven_project(root, { artifact = "parent", packaging = "pom", modules = { "core", "app" } })
      it_.maven_project(root .. "/core", vim.tbl_extend("force", MAVEN_JUNIT, { artifact = "core", parent = "parent" }))
      local app = vim.deepcopy(MAVEN_JUNIT)
      table.insert(app.dependencies, it_.mvn_dep("com.example", "core", "1.0"))
      app.artifact, app.parent = "app", "parent"
      it_.maven_project(root .. "/app", app)
      h.tree_on_disk(root, {
        ["core/src/main/kotlin/com/example/Calc.kt"] = "package com.example\n\nfun answer() = 42\n",
        ["core/src/test/kotlin/com/example/Ran.kt"] = it_.RAN_HELPER,
        ["app/src/test/kotlin/com/example/Ran.kt"] = it_.RAN_HELPER,
        ["core/src/test/kotlin/com/example/SameTest.kt"] = junit_class("SameTest", "core same", true),
        -- uses core's main code, so core must be built first (-am)
        ["app/src/test/kotlin/com/example/SameTest.kt"] = junit_class("SameTest", "app same"):gsub(
          "assertEquals%(1, 1%)",
          "assertEquals(42, answer())"
        ),
      })
      local modules = { root .. "/core", root .. "/app" }

      local result = it_.execute(it_.position(root .. "/app/src/test/kotlin/com/example/SameTest.kt"), modules)
      assert.truthy(vim.tbl_contains(result.specs[1].command, "-am"), "-am missing")
      it_.expect(result, { ["SameTest::check"] = "passed" })
      -- -Dtest selects classes by name in every module the build runs, so
      -- with -am the same-named class in core runs (and fails) too. That must
      -- not stop app's test from running or give app core's result.
      it_.expect_ran(result, { "app same", "core same" })

      -- Both modules through the test folders of both.
      local Tree = require("neotest.types").Tree
      local list = { { type = "dir", id = root .. "/x", name = "x", path = root .. "/x" } }
      for _, module in ipairs({ "core", "app" }) do
        list[#list + 1] =
          adapter.discover_positions(root .. "/" .. module .. "/src/test/kotlin/com/example/SameTest.kt"):to_list()
      end
      result = it_.execute(
        Tree.from_list(list, function(pos)
          return pos.id
        end),
        modules
      )
      local statuses = {}
      for id, r in pairs(result.results) do
        local module = id:match("/(%a+)/src/test/.*::SameTest::check$")
        if module then
          statuses[module] = r.status
        end
      end
      assert.same({ core = "failed", app = "passed" }, statuses)
    end)

    it_.it(run, reason, "finds reports of a whole-project run on a fresh checkout", function()
      local root = h.tempdir()
      it_.maven_project(root, MAVEN_JUNIT)
      h.tree_on_disk(root, {
        ["src/test/kotlin/com/example/Ran.kt"] = it_.RAN_HELPER,
        ["src/test/kotlin/com/example/WholeTest.kt"] = junit_class("WholeTest", "whole", true),
      })
      assert.is_nil(vim.uv.fs_stat(root .. "/target"))
      local result = it_.execute(it_.dir_tree(root), { root })
      it_.expect(result, { ["WholeTest::check"] = "failed" })
      it_.expect_ran(result, { "whole" })
    end)

    it_.it(run, reason, "runs Failsafe integration tests (*IT) in the verify phase", function()
      local root = h.tempdir()
      local opts = vim.deepcopy(MAVEN_JUNIT)
      opts.plugins = {
        "      <plugin><groupId>org.apache.maven.plugins</groupId><artifactId>maven-failsafe-plugin</artifactId>",
        "        <version>" .. V.surefire .. "</version>",
        "        <executions><execution><goals><goal>integration-test</goal><goal>verify</goal></goals></execution></executions>",
        "      </plugin>",
      }
      it_.maven_project(root, opts)
      h.tree_on_disk(root, {
        ["src/test/kotlin/com/example/Ran.kt"] = it_.RAN_HELPER,
        ["src/test/kotlin/com/example/CalcIT.kt"] = junit_class("CalcIT", "it", true),
      })
      local result = it_.execute(it_.position(root .. "/src/test/kotlin/com/example/CalcIT.kt"), { root })
      assert.truthy(vim.tbl_contains(result.specs[1].command, "verify"), "verify phase not used")
      it_.expect(result, { ["CalcIT::check"] = "failed" })
      it_.expect_ran(result, { "it" })
    end)
  end)
end

-- ---------------------------------------------------------------------------
-- Both tools
-- ---------------------------------------------------------------------------

for _, tool in ipairs(it_.tools()) do
  local run, reason = it_.should_run("regression", tool)

  ---A one-module project for `tool` with the given test sources.
  local function simple_project(sources)
    local root = h.tempdir()
    sources["src/test/kotlin/com/example/Ran.kt"] = it_.RAN_HELPER
    h.tree_on_disk(root, sources)
    if tool.name == "gradle" then
      it_.gradle_project(root, { dependencies = GRADLE_JUNIT, test_task = "useJUnitPlatform()" })
    else
      it_.maven_project(root, MAVEN_JUNIT)
    end
    return root
  end

  describe("regressions on " .. tool.name, function()
    before_each(function()
      it_.setup_adapter()
    end)

    it_.it(run, reason, "shows compiler errors on the right line, also through a symlinked path", function()
      local real = simple_project({
        ["src/test/kotlin/com/example/BrokenTest.kt"] = table.concat({
          "package com.example",
          "",
          "import org.junit.jupiter.api.Test",
          "",
          "class BrokenTest {",
          "    @Test",
          "    fun t() = undefinedFunction()",
          "}",
        }, "\n"),
      })
      local link = h.tempdir() .. "/linked"
      assert(vim.uv.fs_symlink(real, link))
      local file = link .. "/src/test/kotlin/com/example/BrokenTest.kt"
      local result = it_.execute(it_.position(file), { link })
      local file_result = result.results[file]
      assert.equal("failed", file_result and file_result.status, "no file result")
      assert.equal(6, file_result.errors[1].line)
      local test_result = it_.result(result.results, "BrokenTest::t")
      assert.equal("failed", test_result.status)
      assert.truthy(test_result.short:match("Compilation failed"), test_result.short)
    end)

    it_.it(run, reason, "doesn't show results of an earlier run after a compile error", function()
      local root = simple_project({
        ["src/test/kotlin/com/example/StaleTest.kt"] = junit_class("StaleTest", "stale", true),
      })
      local file = root .. "/src/test/kotlin/com/example/StaleTest.kt"
      local result = it_.execute(it_.position(file), { root })
      it_.expect(result, { ["StaleTest::check"] = "failed" })

      -- Break the code: the old failure must not come back as this run's result.
      h.write(file, h.read(file):gsub('hit%("stale"%)', "hit(undefinedName)"))
      result = it_.execute(it_.position(file), { root })
      local test_result = it_.result(result.results, "StaleTest::check")
      assert.equal("failed", test_result.status)
      assert.truthy(test_result.short:match("Compilation failed"), test_result.short)
      it_.expect_ran(result, {})
    end)

    it_.it(run, reason, "starts a test JVM that waits for the debugger", function()
      local root = simple_project({
        ["src/test/kotlin/com/example/DebugTest.kt"] = junit_class("DebugTest", "debug"),
      })
      local tree = it_.position(root .. "/src/test/kotlin/com/example/DebugTest.kt", "DebugTest::check")
      assert.is_false(port_open(5005), "port 5005 is already in use; stop what uses it first")
      local spec = adapter.build_spec({ tree = tree, strategy = "dap" })
      local job = spec.context.background
      local ok, err = pcall(function()
        assert.equal("attach", spec.strategy.request)
        assert.equal(5005, spec.strategy.port)
        assert.is_true(job.ready.is_set() and job.ready.wait(), "the JVM never waited for a debugger")
        assert.is_true(port_open(5005), "nothing listens on port 5005")
      end)
      vim.fn.jobstop(job.job)
      job.finished.wait()
      nio.scheduler()
      if not ok then
        local console = vim.uv.fs_stat(spec.context.console) and h.read(spec.context.console) or "(no output)"
        error(
          tostring(err)
            .. "\nbuild output (last 40 lines):\n"
            .. table.concat(vim.list_slice(vim.split(console, "\n"), math.max(1, #vim.split(console, "\n") - 40)), "\n")
        )
      end
    end)
  end)
end

-- A folder with a Gradle and a Maven build: one command each, and each build
-- only answers for its own tests.
if gradle and maven then
  local run_gradle, reason_gradle = it_.should_run("mixed", gradle)
  local run_maven, reason_maven = it_.should_run("mixed", maven)
  describe("regressions on gradle and maven", function()
    before_each(function()
      it_.setup_adapter()
    end)

    it_.it(
      run_gradle and run_maven,
      reason_gradle or reason_maven,
      "runs a folder holding a Gradle and a Maven build",
      function()
        local parent = h.tempdir()
        local g, m = parent .. "/gradle-build", parent .. "/maven-build"
        h.tree_on_disk(g, {
          ["src/test/kotlin/com/example/Ran.kt"] = it_.RAN_HELPER,
          ["src/test/kotlin/com/example/GradleSideTest.kt"] = junit_class("GradleSideTest", "gradle side"),
        })
        it_.gradle_project(g, { dependencies = GRADLE_JUNIT, test_task = "useJUnitPlatform()" })
        h.tree_on_disk(m, {
          ["src/test/kotlin/com/example/Ran.kt"] = it_.RAN_HELPER,
          ["src/test/kotlin/com/example/MavenSideTest.kt"] = junit_class("MavenSideTest", "maven side", true),
        })
        it_.maven_project(m, MAVEN_JUNIT)
        local result = it_.execute(it_.dir_tree(parent), { g, m })
        assert.equal(2, #result.specs)
        it_.expect(result, { ["GradleSideTest::check"] = "passed", ["MavenSideTest::check"] = "failed" })
        it_.expect_ran(result, { "gradle side", "maven side" })
      end
    )
  end)
end
