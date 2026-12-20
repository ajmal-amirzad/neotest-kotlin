-- JUnit 4, JUnit 5 and JUnit 6 (each with kotlin.test) through real Gradle and
-- Maven builds. See support.lua for the environment variables.
local h = require("tests.helpers")
local it_ = require("tests.integration.support")

local V = it_.versions

-- kotlin.test: mapped to JUnit 4 by kotlin-test-junit, to JUnit 5/6 by kotlin-test-junit5.
local KOTLIN_TEST = [[
package com.example

import kotlin.test.Ignore
import kotlin.test.Test
import kotlin.test.assertEquals

class KotlinTestTest {
    @Test
    fun passes() {
        hit("kt passes")
        assertEquals(2, 1 + 1)
    }

    @Test
    fun `fails with backticks`() {
        hit("kt fails")
        assertEquals(3, 1 + 1, "kotlin.test failure")
    }

    @Ignore
    @Test
    fun ignored() {
        hit("kt ignored")
    }
}
]]

local JUPITER = [[
package com.example

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.BeforeAll
import org.junit.jupiter.api.Disabled
import org.junit.jupiter.api.DisplayName
import org.junit.jupiter.api.Nested
import org.junit.jupiter.api.RepeatedTest
import org.junit.jupiter.api.Test
import org.junit.jupiter.params.ParameterizedTest
import org.junit.jupiter.params.provider.ValueSource

class JupiterTest {
    @Test
    fun plain() {
        hit("plain")
        println("hello from plain")
    }

    @Test
    @DisplayName("a pretty name")
    fun pretty() {
        hit("pretty")
    }

    @ParameterizedTest
    @ValueSource(ints = [1, 2, 3])
    fun param(x: Int) {
        hit("param $x")
        assertEquals(true, x < 3, "param must be below 3")
    }

    @RepeatedTest(2)
    fun repeated() {
        hit("repeated")
    }

    @Disabled
    @Test
    fun disabled() {
        hit("disabled")
    }

    @Nested
    inner class Inner {
        @Test
        fun innerPasses() {
            hit("inner")
        }

        @Nested
        inner class Deeper {
            @Test
            fun deepFails() {
                hit("deeper")
                assertEquals(1, 2, "deep failure")
            }
        }
    }
}

class BrokenSetupTest {
    companion object {
        @JvmStatic
        @BeforeAll
        fun setUp() {
            throw IllegalStateException("setup broke")
        }
    }

    @Test
    fun neverRuns() {
        hit("never")
    }
}
]]

local JUNIT4 = [[
package com.example

import org.junit.Assert.assertEquals
import org.junit.BeforeClass
import org.junit.Ignore
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.Parameterized

class Junit4Test {
    @Test
    fun plain() {
        hit("plain")
        println("hello from plain")
    }

    @Test
    fun `fails with backticks`() {
        hit("j4 fails")
        assertEquals("junit4 failure", 3, 1 + 1)
    }

    @Ignore
    @Test
    fun ignored() {
        hit("j4 ignored")
    }
}

@RunWith(Parameterized::class)
class ParamTest(private val x: Int) {
    companion object {
        @JvmStatic
        @Parameterized.Parameters
        fun data() = listOf(1, 2, 3)
    }

    @Test
    fun belowThree() {
        hit("param $x")
        assertEquals("param must be below 3", true, x < 3)
    }
}

class BrokenSetupTest {
    companion object {
        @JvmStatic
        @BeforeClass
        fun setUp() {
            throw IllegalStateException("setup broke")
        }
    }

    @Test
    fun neverRuns() {
        hit("never")
    }
}
]]

local TEST_DIR = "src/test/kotlin/com/example"

---What each suite needs: sources, dependencies, and the checks.
local SUITES = {
  junit4 = {
    sources = { ["KotlinTestTest.kt"] = KOTLIN_TEST, ["Junit4Test.kt"] = JUNIT4 },
    gradle = {
      dependencies = {
        'testImplementation(kotlin("test-junit"))',
        ('testImplementation("junit:junit:%s")'):format(V.junit4),
      },
      test_task = "useJUnit()",
    },
    maven = {
      dependencies = {
        it_.mvn_dep("org.jetbrains.kotlin", "kotlin-test-junit", "${kotlin.version}", "test"),
        it_.mvn_dep("junit", "junit", V.junit4, "test"),
      },
    },
  },
}

for _, suite in ipairs({ "junit5", "junit6" }) do
  local junit = V[suite]
  SUITES[suite] = {
    sources = { ["KotlinTestTest.kt"] = KOTLIN_TEST, ["JupiterTest.kt"] = JUPITER },
    gradle = {
      dependencies = {
        ('testImplementation(platform("org.junit:junit-bom:%s"))'):format(junit),
        'testImplementation(kotlin("test-junit5"))',
        'testImplementation("org.junit.jupiter:junit-jupiter")',
        'testRuntimeOnly("org.junit.platform:junit-platform-launcher")',
      },
      test_task = "useJUnitPlatform()",
    },
    maven = {
      managed = { it_.mvn_dep("org.junit", "junit-bom", junit, "import", "<type>pom</type>") },
      dependencies = {
        it_.mvn_dep("org.jetbrains.kotlin", "kotlin-test-junit5", "${kotlin.version}", "test"),
        it_.mvn_dep("org.junit.jupiter", "junit-jupiter", nil, "test"),
      },
    },
  }
end

---Results every suite shares: the kotlin.test class.
---@param dir string
local function kotlin_test_expectations(dir)
  local file = dir .. "/" .. TEST_DIR .. "/KotlinTestTest.kt"
  return {
    ["KotlinTestTest::passes"] = "passed",
    ["KotlinTestTest::fails with backticks"] = { "failed", line = it_.line_of(file, "assertEquals(3, 1 + 1") },
    ["KotlinTestTest::ignored"] = "skipped",
  }
end

for _, tool in ipairs(it_.tools()) do
  for _, suite_name in ipairs({ "junit4", "junit5", "junit6" }) do
    local suite = SUITES[suite_name]
    local run, reason = it_.should_run(suite_name, tool)

    describe(("%s on %s"):format(suite_name, tool.name), function()
      local root

      ---Create the sample project once per suite and tool.
      local function project_dir()
        if root then
          return root
        end
        root = h.tempdir()
        local files = { ["src/test/kotlin/com/example/Ran.kt"] = it_.RAN_HELPER }
        for name, source in pairs(suite.sources) do
          files[TEST_DIR .. "/" .. name] = source
        end
        h.tree_on_disk(root, files)
        if tool.name == "gradle" then
          it_.gradle_project(root, suite.gradle)
        else
          it_.maven_project(root, suite.maven)
        end
        return root
      end

      local function file(name)
        return project_dir() .. "/" .. TEST_DIR .. "/" .. name
      end

      before_each(function()
        it_.setup_adapter()
      end)

      it_.it(run, reason, "runs every test in the folder and maps each result", function()
        local dir = project_dir()
        local result = it_.execute(it_.dir_tree(dir .. "/src/test/kotlin"), { dir })
        local expected = kotlin_test_expectations(dir)

        if suite_name == "junit4" then
          local j4 = file("Junit4Test.kt")
          expected["Junit4Test::plain"] = "passed"
          expected["Junit4Test::fails with backticks"] =
            { "failed", line = it_.line_of(j4, 'assertEquals("junit4 failure"') }
          expected["Junit4Test::ignored"] = "skipped"
          expected["ParamTest::belowThree"] = { "failed", line = it_.line_of(j4, 'assertEquals("param must be') }
          expected["BrokenSetupTest::neverRuns"] = { "failed", short = "setup broke" }
          it_.expect(result, expected)
          it_.expect_ran(result, { "kt passes", "kt fails", "plain", "j4 fails", "param 1", "param 2", "param 3" })
          assert.truthy(h.read(it_.result(result.results, "Junit4Test::plain").output):match("hello from plain"))
        else
          local jupiter = file("JupiterTest.kt")
          expected["JupiterTest::plain"] = "passed"
          expected["JupiterTest::pretty"] = "passed"
          expected["JupiterTest::param"] = { "failed", line = it_.line_of(jupiter, "assertEquals(true, x < 3") }
          expected["JupiterTest::repeated"] = "passed"
          expected["JupiterTest::disabled"] = "skipped"
          expected["JupiterTest::Inner::innerPasses"] = "passed"
          expected["JupiterTest::Inner::Deeper::deepFails"] =
            { "failed", line = it_.line_of(jupiter, 'assertEquals(1, 2, "deep failure")') }
          expected["BrokenSetupTest::neverRuns"] = { "failed", short = "setup broke" }
          it_.expect(result, expected)
          it_.expect_ran(result, {
            "kt passes",
            "kt fails",
            "plain",
            "pretty",
            "param 1",
            "param 2",
            "param 3",
            "repeated",
            "inner",
            "deeper",
          })
          assert.truthy(h.read(it_.result(result.results, "JupiterTest::plain").output):match("hello from plain"))
        end
      end)

      it_.it(run, reason, "runs a single kotlin.test method with a backtick name", function()
        local dir = project_dir()
        local result =
          it_.execute(it_.position(file("KotlinTestTest.kt"), "KotlinTestTest::fails with backticks"), { dir })
        it_.expect(result, {
          ["KotlinTestTest::fails with backticks"] = {
            "failed",
            line = it_.line_of(file("KotlinTestTest.kt"), "assertEquals(3, 1 + 1"),
          },
        })
        it_.expect_ran(result, { "kt fails" })
      end)

      if suite_name == "junit4" then
        it_.it(run, reason, "runs a single JUnit 4 method", function()
          local dir = project_dir()
          local result = it_.execute(it_.position(file("Junit4Test.kt"), "Junit4Test::plain"), { dir })
          it_.expect(result, { ["Junit4Test::plain"] = "passed" })
          it_.expect_ran(result, { "plain" })
        end)

        it_.it(run, reason, "runs every case of a Parameterized class", function()
          local dir = project_dir()
          local result = it_.execute(it_.position(file("Junit4Test.kt"), "ParamTest"), { dir })
          it_.expect(result, {
            ["ParamTest::belowThree"] = {
              "failed",
              line = it_.line_of(file("Junit4Test.kt"), 'assertEquals("param must be'),
            },
          })
          it_.expect_ran(result, { "param 1", "param 2", "param 3" })
        end)
      else
        it_.it(run, reason, "runs a single method with a @DisplayName", function()
          local dir = project_dir()
          local result = it_.execute(it_.position(file("JupiterTest.kt"), "JupiterTest::pretty"), { dir })
          it_.expect(result, { ["JupiterTest::pretty"] = "passed" })
          it_.expect_ran(result, { "pretty" })
        end)

        it_.it(run, reason, "runs a @Nested class with its nested classes", function()
          local dir = project_dir()
          local result = it_.execute(it_.position(file("JupiterTest.kt"), "JupiterTest::Inner"), { dir })
          it_.expect(result, {
            ["JupiterTest::Inner::innerPasses"] = "passed",
            ["JupiterTest::Inner::Deeper::deepFails"] = {
              "failed",
              line = it_.line_of(file("JupiterTest.kt"), 'assertEquals(1, 2, "deep failure")'),
            },
          })
          it_.expect_ran(result, { "inner", "deeper" })
        end)

        it_.it(run, reason, "runs a single test of a nested class", function()
          local dir = project_dir()
          local result =
            it_.execute(it_.position(file("JupiterTest.kt"), "JupiterTest::Inner::Deeper::deepFails"), { dir })
          it_.expect(result, { ["JupiterTest::Inner::Deeper::deepFails"] = "failed" })
          it_.expect_ran(result, { "deeper" })
        end)

        it_.it(run, reason, "runs a parameterized method and reports the failing case", function()
          local dir = project_dir()
          local result = it_.execute(it_.position(file("JupiterTest.kt"), "JupiterTest::param"), { dir })
          it_.expect(result, {
            ["JupiterTest::param"] = {
              "failed",
              line = it_.line_of(file("JupiterTest.kt"), "assertEquals(true, x < 3"),
            },
          })
          it_.expect_ran(result, { "param 1", "param 2", "param 3" })
        end)
      end
    end)
  end
end
