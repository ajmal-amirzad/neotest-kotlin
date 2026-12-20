-- Kotest (every spec style) through real Gradle and Maven builds.
-- NEOTEST_KOTLIN_KOTEST picks the Kotest version; see support.lua.
--
-- How Maven reports Kotest depends on the versions, so some expectations do too:
--   * Surefire 3 + Kotest 6:          full names ("outer/inner/test")
--   * Surefire 2.22, or 3.6+ with Kotest 5: only each test's own name ("test")
--   * Surefire 3.0 to 3.5 + Kotest 5: no names at all (see the last test)
-- So the Maven project uses Surefire 2.22 for Kotest 4, and for Kotest 5 when
-- the chosen Surefire is older than 3.6 (README, Limitations).
local h = require("tests.helpers")
local it_ = require("tests.integration.support")

local V = it_.versions
local TEST_DIR = "src/test/kotlin/com/example"

local FUN_STYLE = [[
package com.example

import io.kotest.core.spec.style.FunSpec
import io.kotest.matchers.shouldBe

class FunStyleSpec : FunSpec({
    test("top passes") {
        hit("top passes")
        1 shouldBe 1
    }
    context("math") {
        test("adds") {
            hit("adds")
            (1 + 1) shouldBe 2
        }
        context("deeper") {
            test("deep fails") {
                hit("deep fails")
                "a" shouldBe "b"
            }
        }
    }
    xtest("disabled") {
        hit("disabled")
    }
    listOf(1, 2).forEach { n ->
        test("dynamic $n") {
            hit("dynamic $n")
            n shouldBe n
        }
    }
})
]]

local STYLES = [[
package com.example

import io.kotest.core.spec.style.AnnotationSpec
import io.kotest.core.spec.style.BehaviorSpec
import io.kotest.core.spec.style.DescribeSpec
import io.kotest.core.spec.style.ExpectSpec
import io.kotest.core.spec.style.FeatureSpec
import io.kotest.core.spec.style.FreeSpec
import io.kotest.core.spec.style.ShouldSpec
import io.kotest.core.spec.style.StringSpec
import io.kotest.core.spec.style.WordSpec
import io.kotest.matchers.shouldBe

class DescribeStyleSpec : DescribeSpec({
    describe("a calculator") {
        it("adds") {
            hit("describe adds")
            (1 + 1) shouldBe 2
        }
        context("when dividing") {
            it("fails on purpose") {
                hit("fails on purpose")
                (4 / 2) shouldBe 3
            }
        }
    }
})

class BehaviorStyleSpec : BehaviorSpec({
    given("a broomstick") {
        `when`("I sit on it") {
            then("I can fly") {
                hit("I can fly")
                1 shouldBe 1
            }
        }
    }
})

class StringStyleSpec : StringSpec({
    "strings have length" {
        hit("strings have length")
        "abc".length shouldBe 3
    }
    "string fails" {
        hit("string fails")
        "abc".length shouldBe 4
    }
})

class FreeStyleSpec : FreeSpec({
    "outer" - {
        "inner passes" {
            hit("inner passes")
            1 shouldBe 1
        }
    }
})

class WordStyleSpec : WordSpec({
    "a stack" should {
        "push" {
            hit("push")
            1 shouldBe 1
        }
    }
})

class ShouldStyleSpec : ShouldSpec({
    context("numbers") {
        should("compare") {
            hit("compare")
            1 shouldBe 1
        }
    }
})

class ExpectStyleSpec : ExpectSpec({
    context("ctx") {
        expect("expectation") {
            hit("expectation")
            1 shouldBe 1
        }
    }
})

class FeatureStyleSpec : FeatureSpec({
    feature("login") {
        scenario("valid user") {
            hit("valid user")
            1 shouldBe 1
        }
    }
})

class AnnotationStyleSpec : AnnotationSpec() {
    @Test
    fun annotated() {
        hit("annotated")
        1 shouldBe 1
    }

    @Test
    fun annotatedFails() {
        hit("annotated fails")
        1 shouldBe 2
    }
}
]]

-- The same test names in two containers.
local DUPLICATES = [[
package com.example

import io.kotest.core.spec.style.FunSpec
import io.kotest.matchers.shouldBe

class DuplicateNamesSpec : FunSpec({
    context("first") {
        test("works") {
            hit("first works")
        }
        test("breaks") {
            hit("first breaks")
            1 shouldBe 2
        }
    }
    context("second") {
        test("works") {
            hit("second works")
        }
        test("breaks") {
            hit("second breaks")
        }
    }
})
]]

local SOURCES = {
  [TEST_DIR .. "/Ran.kt"] = it_.RAN_HELPER,
  [TEST_DIR .. "/FunStyle.kt"] = FUN_STYLE,
  [TEST_DIR .. "/Styles.kt"] = STYLES,
  [TEST_DIR .. "/Duplicates.kt"] = DUPLICATES,
}

---Is Surefire `version` at least major.minor?
---@param version string
---@param major integer
---@param minor integer
---@return boolean
local function surefire_at_least(version, major, minor)
  local a, b = version:match("^(%d+)%.(%d+)")
  a, b = tonumber(a), tonumber(b)
  return a > major or (a == major and b >= minor)
end

---The Surefire version the Kotest project uses on Maven.
---@return string
local function kotest_surefire()
  local kotest = it_.kotest_major()
  if kotest >= 6 or (kotest == 5 and surefire_at_least(V.surefire, 3, 6)) then
    return V.surefire
  end
  return "2.22.2"
end

---Write the Kotest sample project for a tool.
---@param root string
---@param tool "gradle"|"maven"
---@param surefire? string
local function write_project(root, tool, surefire)
  h.tree_on_disk(root, SOURCES)
  if tool == "gradle" then
    it_.gradle_project(root, {
      dependencies = {
        ('testImplementation(platform("org.junit:junit-bom:%s"))'):format(V.junit5),
        ('testImplementation("io.kotest:kotest-runner-junit5-jvm:%s")'):format(V.kotest),
        ('testImplementation("io.kotest:kotest-assertions-core-jvm:%s")'):format(V.kotest),
        'testRuntimeOnly("org.junit.platform:junit-platform-launcher")',
      },
      test_task = "useJUnitPlatform()",
    })
  else
    it_.maven_project(root, {
      managed = { it_.mvn_dep("org.junit", "junit-bom", V.junit5, "import", "<type>pom</type>") },
      dependencies = {
        it_.mvn_dep("io.kotest", "kotest-runner-junit5-jvm", "${kotest.version}", "test"),
        it_.mvn_dep("io.kotest", "kotest-assertions-core-jvm", "${kotest.version}", "test"),
      },
      surefire = surefire or kotest_surefire(),
    })
  end
end

for _, tool in ipairs(it_.tools()) do
  local run, reason = it_.should_run("kotest", tool)
  -- Only each test's own name is reported (Surefire 2.22, or Kotest 5).
  local leaf_names_only = tool.name == "maven" and (it_.kotest_major() < 6 or kotest_surefire():match("^2%.") ~= nil)

  describe(("kotest %s on %s"):format(V.kotest, tool.name), function()
    local root

    local function project_dir()
      if not root then
        root = h.tempdir()
        write_project(root, tool.name)
      end
      return root
    end

    local function file(name)
      return project_dir() .. "/" .. TEST_DIR .. "/" .. name
    end

    before_each(function()
      it_.setup_adapter()
    end)

    it_.it(run, reason, "runs every spec style in the folder and maps each result", function()
      local dir = project_dir()
      local result = it_.execute(it_.dir_tree(dir .. "/src/test/kotlin"), { dir })
      local fun, styles, dups = file("FunStyle.kt"), file("Styles.kt"), file("Duplicates.kt")
      local expected = {
        ["FunStyleSpec::top passes"] = "passed",
        ["FunStyleSpec::math::adds"] = "passed",
        ["FunStyleSpec::math::deeper::deep fails"] = { "failed", line = it_.line_of(fun, '"a" shouldBe "b"') },
        ["FunStyleSpec::disabled"] = "skipped",
        ["FunStyleSpec::dynamic $n"] = "passed",
        ["DescribeStyleSpec::a calculator::adds"] = "passed",
        ["DescribeStyleSpec::a calculator::when dividing::fails on purpose"] = {
          "failed",
          line = it_.line_of(styles, "(4 / 2) shouldBe 3"),
        },
        ["BehaviorStyleSpec::a broomstick::I sit on it::I can fly"] = "passed",
        ["StringStyleSpec::strings have length"] = "passed",
        ["StringStyleSpec::string fails"] = { "failed", line = it_.line_of(styles, '"abc".length shouldBe 4') },
        ["FreeStyleSpec::outer::inner passes"] = "passed",
        ["WordStyleSpec::a stack::push"] = "passed",
        ["ShouldStyleSpec::numbers::compare"] = "passed",
        ["ExpectStyleSpec::ctx::expectation"] = "passed",
        ["FeatureStyleSpec::login::valid user"] = "passed",
        ["AnnotationStyleSpec::annotated"] = "passed",
        ["AnnotationStyleSpec::annotatedFails"] = { "failed", line = it_.line_of(styles, "1 shouldBe 2") },
        -- Same names in two containers: told apart by their full names, or,
        -- with only own names reported, a failure by its stack trace line.
        ["DuplicateNamesSpec::first::breaks"] = { "failed", line = it_.line_of(dups, "1 shouldBe 2") },
      }
      if leaf_names_only then
        -- "works" and the passing "breaks" can't be told apart by name alone.
        local not_reported = { "skipped", short = "Not reported" }
        expected["DuplicateNamesSpec::first::works"] = not_reported
        expected["DuplicateNamesSpec::second::works"] = not_reported
        expected["DuplicateNamesSpec::second::breaks"] = not_reported
      else
        expected["DuplicateNamesSpec::first::works"] = "passed"
        expected["DuplicateNamesSpec::second::works"] = "passed"
        expected["DuplicateNamesSpec::second::breaks"] = "passed"
      end
      it_.expect(result, expected)
      it_.expect_ran(result, {
        "top passes",
        "adds",
        "deep fails",
        "dynamic 1",
        "dynamic 2",
        "describe adds",
        "fails on purpose",
        "I can fly",
        "strings have length",
        "string fails",
        "inner passes",
        "push",
        "compare",
        "expectation",
        "valid user",
        "annotated",
        "annotated fails",
        "first works",
        "first breaks",
        "second works",
        "second breaks",
      })
    end)

    it_.it(run, reason, "runs a single nested test", function()
      local dir = project_dir()
      local result = it_.execute(it_.position(file("FunStyle.kt"), "FunStyleSpec::math::deeper::deep fails"), { dir })
      it_.expect(result, {
        ["FunStyleSpec::math::deeper::deep fails"] = {
          "failed",
          line = it_.line_of(file("FunStyle.kt"), '"a" shouldBe "b"'),
        },
      })
      it_.expect_ran(result, { "deep fails" })
    end)

    it_.it(run, reason, "runs a container and only its tests", function()
      local dir = project_dir()
      local result = it_.execute(it_.position(file("FunStyle.kt"), "FunStyleSpec::math"), { dir })
      it_.expect(result, {
        ["FunStyleSpec::math::adds"] = "passed",
        ["FunStyleSpec::math::deeper::deep fails"] = "failed",
      })
      it_.expect_no_result(result, { "FunStyleSpec::top passes" })
      it_.expect_ran(result, { "adds", "deep fails" })
    end)

    it_.it(run, reason, "runs a test with a template name", function()
      local dir = project_dir()
      local result = it_.execute(it_.position(file("FunStyle.kt"), "FunStyleSpec::dynamic $n"), { dir })
      it_.expect(result, { ["FunStyleSpec::dynamic $n"] = "passed" })
      if it_.kotest_has_include_pattern() then
        -- KOTEST_INCLUDE_PATTERN can't match "dynamic $n", so the whole spec runs.
        it_.expect_ran(result, { "top passes", "adds", "deep fails", "dynamic 1", "dynamic 2" })
      else
        -- The kotest.filter.tests regex turns "$n" into a wildcard.
        it_.expect_ran(result, { "dynamic 1", "dynamic 2" })
      end
    end)

    it_.it(run, reason, "runs one test with the same name as another", function()
      local dir = project_dir()
      local result = it_.execute(it_.position(file("Duplicates.kt"), "DuplicateNamesSpec::second::works"), { dir })
      -- Only one test ran, so even a bare "works" is unambiguous.
      it_.expect(result, { ["DuplicateNamesSpec::second::works"] = "passed" })
      it_.expect_ran(result, { "second works" })
    end)

    -- One test of every other spec style, each run on its own.
    local singles = {
      { "Styles.kt", "DescribeStyleSpec::a calculator::adds", "describe adds" },
      { "Styles.kt", "BehaviorStyleSpec::a broomstick::I sit on it::I can fly", "I can fly" },
      { "Styles.kt", "StringStyleSpec::strings have length", "strings have length" },
      { "Styles.kt", "FreeStyleSpec::outer::inner passes", "inner passes" },
      { "Styles.kt", "WordStyleSpec::a stack::push", "push" },
      { "Styles.kt", "ShouldStyleSpec::numbers::compare", "compare" },
      { "Styles.kt", "ExpectStyleSpec::ctx::expectation", "expectation" },
      { "Styles.kt", "FeatureStyleSpec::login::valid user", "valid user" },
      { "Styles.kt", "AnnotationStyleSpec::annotated", "annotated" },
    }
    for _, single in ipairs(singles) do
      local file_name, id, ran_name = single[1], single[2], single[3]
      it_.it(run, reason, "runs a single test: " .. id, function()
        local dir = project_dir()
        local result = it_.execute(it_.position(file(file_name), id), { dir })
        it_.expect(result, { [id] = "passed" })
        it_.expect_ran(result, { ran_name })
      end)
    end

    -- Kotest 5 with Surefire 3.0 to 3.5 reports tests without names (README,
    -- Limitations); 3.5.4 to 3.5.6 also put them under their container's
    -- name. Failures are still placed by their stack trace line; passed tests
    -- can't be placed and say why. 3.5.6 is the last version that does this.
    if tool.name == "maven" and it_.kotest_major() == 5 then
      local surefire3 = V.surefire:match("^3%.") ~= nil
      it_.it(
        run and surefire3,
        surefire3 and reason or "needs Surefire 3 (Maven 3.6.3+)",
        "with Surefire 3.5, places Kotest 5 failures and explains missing results",
        function()
          local dir = h.tempdir()
          write_project(dir, "maven", "3.5.6")
          local fun = dir .. "/" .. TEST_DIR .. "/FunStyle.kt"
          local result = it_.execute(it_.position(fun), { dir })
          it_.expect(result, {
            ["FunStyleSpec::math::deeper::deep fails"] = { "failed", line = it_.line_of(fun, '"a" shouldBe "b"') },
            ["FunStyleSpec::top passes"] = { "skipped", short = "Surefire 3%.6 or newer" },
          })
          it_.expect_ran(result, { "top passes", "adds", "deep fails", "dynamic 1", "dynamic 2" })
        end
      )
    end
  end)
end
