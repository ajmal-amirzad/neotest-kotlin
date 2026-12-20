local h = require("tests.helpers")
local reports = require("neotest-kotlin.reports")
local results = require("neotest-kotlin.results")

local dir = h.fixture("gradle/app/src/test/kotlin/com/example")

describe("results from Gradle events", function()
  local calc = dir .. "/CalcTest.kt"
  local funspec = dir .. "/FunSpecTest.kt"
  local behavior = dir .. "/BehaviorTest.kt"
  local tree = h.dir_tree(dir, { behavior, calc, funspec })
  local events = reports.parse_gradle(h.read(h.fixture("reports/gradle-events.jsonl")))
  local res = results.build(tree, events, { build_failed = false, tool = "Gradle" })

  local function status(id)
    return res[id] and res[id].status
  end

  it("maps JUnit methods, nested classes and parameterized tests", function()
    assert.equal("passed", status(calc .. "::CalcTest::adds"))
    assert.equal("failed", status(calc .. "::CalcTest::fails with backticks"))
    assert.equal("passed", status(calc .. "::CalcTest::displayNamed"))
    assert.equal("passed", status(calc .. "::CalcTest::Inner::innerPasses"))
    assert.equal("failed", status(calc .. "::CalcTest::Inner::Deeper::deepFails"))
    -- one failing invocation fails the parameterized test
    assert.equal("failed", status(calc .. "::CalcTest::param"))
  end)

  it("reports error lines from the stack trace", function()
    local r = res[calc .. "::CalcTest::Inner::Deeper::deepFails"]
    assert.equal("boom", r.errors[1].message)
    assert.equal(38, r.errors[1].line)
    local p = res[calc .. "::CalcTest::param"]
    assert.truthy(p.errors[1].message:match("^%[3%] 3: "))
  end)

  it("maps nested kotest tests including BehaviorSpec prefixes", function()
    assert.equal("passed", status(funspec .. "::FunSpecTest::top passes"))
    assert.equal("failed", status(funspec .. "::FunSpecTest::top fails"))
    assert.equal("passed", status(funspec .. "::FunSpecTest::a context::nested passes"))
    assert.equal("failed", status(funspec .. "::FunSpecTest::a context::deeper::deep fails"))
    assert.equal("skipped", status(funspec .. "::FunSpecTest::disabled"))
    assert.equal("passed", status(behavior .. "::BehaviorTest::a broomstick::I sit on it::I should be able to fly"))
    assert.equal("failed", status(behavior .. "::BehaviorTest::a broomstick::I throw it away::it should come back"))
  end)

  it("writes per-test output files", function()
    local r = res[calc .. "::CalcTest::Inner::Deeper::deepFails"]
    assert.truthy(r.output)
    local content = h.read(r.output)
    assert.truthy(content:match("IllegalStateException: boom"))
  end)

  it("only reports positions inside the run tree", function()
    local sub = tree:get_key(funspec .. "::FunSpecTest::a context")
    local sub_res = results.build(sub, events, { build_failed = false, tool = "Gradle" })
    assert.is_nil(sub_res[funspec .. "::FunSpecTest::top fails"])
    assert.equal("failed", sub_res[funspec .. "::FunSpecTest::a context::deeper::deep fails"].status)
  end)
end)

describe("results from Maven reports", function()
  local mdir = h.fixture("maven/core/src/test/kotlin/com/example")
  local funspec = mdir .. "/FunSpecTest.kt"
  local tree = h.tree(funspec)
  local events = reports.parse_junit_xml(h.read(h.fixture("reports/surefire-kotest.xml")))
  local res = results.build(tree, events, { build_failed = false, tool = "Maven" })

  it("splits flattened kotest paths", function()
    assert.equal("failed", res[funspec .. "::FunSpecTest::a context::deeper::deep fails"].status)
    assert.equal("passed", res[funspec .. "::FunSpecTest::a context::nested passes"].status)
    assert.equal("skipped", res[funspec .. "::FunSpecTest::disabled"].status)
  end)

  it("marks unreported tests as skipped", function()
    -- DotSpec is not matched by Surefire's default includes
    assert.equal("skipped", res[funspec .. "::DotSpec::ver 1.2 ctx::other"].status)
  end)
end)

describe("results edge cases", function()
  local calc = dir .. "/CalcTest.kt"
  local tree = h.tree(calc)

  it("fails every test when the build fails before running tests", function()
    local res = results.build(tree, {}, {
      build_failed = true,
      tool = "Gradle",
      compile_errors = { [calc] = { { line = 3, message = "Unresolved reference" } } },
    })
    assert.equal("failed", res[calc .. "::CalcTest::adds"].status)
    assert.same({}, res[calc .. "::CalcTest::adds"].errors)
    assert.equal("failed", res[calc].status)
    assert.equal(3, res[calc].errors[1].line)
  end)

  it("propagates class level failures to unreported tests", function()
    local events = {
      {
        class = "com.example.CalcTest",
        segments = {},
        display_segments = {},
        status = "failed",
        suite = true,
        errors = { { message = "init failed", stacktrace = "x\n\tat com.example.CalcTest.<init>(CalcTest.kt:12)" } },
      },
    }
    local res = results.build(tree, events, { build_failed = false, tool = "Gradle" })
    assert.equal("failed", res[calc .. "::CalcTest"].status)
    assert.equal(11, res[calc .. "::CalcTest"].errors[1].line)
    assert.equal("failed", res[calc .. "::CalcTest::adds"].status)
    assert.equal("failed", res[calc .. "::CalcTest::Inner::innerPasses"].status)
  end)

  it("matches kotest name variants", function()
    local pos = { name = "a broomstick", kt = { kotest_patterns = { false } } }
    assert.is_true(results.kotest_name_matches("Given: a broomstick", pos))
    assert.is_true(results.kotest_name_matches("a broomstick should", pos))
    assert.is_true(results.kotest_name_matches("A Broomstick", pos))
    assert.is_false(results.kotest_name_matches("a broom", pos))
    -- ShouldSpec on Kotest 6 puts the keyword and a space in front
    local compare = { name = "compare", kt = { kotest_patterns = { false } } }
    assert.is_true(results.kotest_name_matches("should compare", compare))
    assert.is_true(results.kotest_name_matches("context compare", compare))
    assert.is_false(results.kotest_name_matches("shouldn't compare", compare))
    local interpolated = { name = "test $x", kt = { kotest_patterns = { "^test .-$" } } }
    assert.is_true(results.kotest_name_matches("test 42", interpolated))
  end)

  it("extracts method names from reported names", function()
    assert.equal("adds", results.method_name("adds()"))
    assert.equal("param", results.method_name("param(int)[1]"))
    assert.equal("param", results.method_name("param{int}[3]")) -- Surefire 2.x
    assert.equal("both", results.method_name("both{int, String}[12]"))
    assert.equal("j4", results.method_name("j4[0]"))
    assert.equal("with spaces", results.method_name("with spaces()"))
  end)
end)

describe("results matching edge cases", function()
  local junit = h.fixture("discovery/JUnitStyles.kt")
  local kotest = h.fixture("discovery/KotestStyles.kt")

  local function event(class, segments, status, extra)
    return vim.tbl_extend("force", {
      class = class,
      segments = segments,
      display_segments = segments,
      status = status,
      errors = {},
      suite = false,
    }, extra or {})
  end

  it("matches @DisplayName and dotted nested class names", function()
    local tree = h.tree(junit)
    local res = results.build(tree, {
      event("com.example.junit.JupiterClass", { "pretty name" }, "passed"),
      event("com.example.junit.JupiterClass.Inner", { "inInner" }, "failed", {
        output = "printed",
        errors = { { message = "no trace" } },
      }),
      -- JUnit 4 parameterized: "[0]" container below the class
      event("com.example.junit.KotlinTestClass", { "[0]", "plain[0]" }, "passed"),
      -- unknown methods of a known class are class level failures
      event("com.example.junit.KotlinTestClass", { "removedMethod()" }, "failed", {
        errors = { { message = "gone" } },
      }),
      -- unknown classes are ignored
      event("com.example.junit.Unknown", { "x" }, "failed"),
    }, { build_failed = false, tool = "Gradle" })
    assert.equal("passed", res[junit .. "::JupiterClass::ugly"].status)
    local inner = res[junit .. "::JupiterClass::Inner::inInner"]
    assert.equal("failed", inner.status)
    -- without a stack trace the error points at the test
    assert.equal(42, inner.errors[1].line)
    assert.truthy(h.read(inner.output):match("printed"))
    assert.equal("passed", res[junit .. "::KotlinTestClass::plain"].status)
    assert.equal("removedMethod(): gone", res[junit .. "::KotlinTestClass"].errors[1].message)
  end)

  it("falls back to the leaf name when only leaves are reported", function()
    local tree = h.tree(kotest)
    local res = results.build(tree, {
      event("com.example.kotest.Describe", { "deep" }, "failed"),
      -- an unmatched failure is a class level failure
      event("com.example.kotest.Fun", { "nothing like this" }, "failed", { errors = { { message = "spec failed" } } }),
      -- unmatched passes are ignored
      event("com.example.kotest.Fun", { "nothing either" }, "passed"),
    }, { build_failed = false, tool = "Maven" })
    assert.equal("failed", res[kotest .. "::Describe::thing::ctx::deep"].status)
    assert.equal("failed", res[kotest .. "::Fun"].status)
    assert.equal("failed", res[kotest .. "::Fun::a test"].status)
    -- the reported name is kept as context
    assert.equal("nothing like this: spec failed", res[kotest .. "::Fun::a test"].errors[1].message)
  end)

  it("places unnamed Kotest 5 failures from Surefire 3 by their stack trace line", function()
    local spec = h.fixture("maven/core/src/test/kotlin/com/example/FunSpecTest.kt")
    local tree = h.tree(spec)
    local function failure(line)
      return {
        {
          message = "boom",
          stacktrace = ("at com.example.FunSpecTest$1.invokeSuspend(FunSpecTest.kt:%d)"):format(line),
        },
      }
    end
    local res = results.build(tree, {
      event("com.example.FunSpecTest", { "" }, "failed", { errors = failure(12) }), -- inside "deep fails"
      event("com.example.FunSpecTest", { "" }, "failed", { errors = failure(11) }), -- the "deeper" container line
      event("com.example.FunSpecTest", { "" }, "passed"), -- can't be placed
      -- neither can these: they must not fail the whole class
      event("com.example.FunSpecTest", { "" }, "failed", { errors = { { message = "no frame" } } }),
      event("com.example.FunSpecTest", { "" }, "failed", { errors = failure(30) }),
    }, { build_failed = false, tool = "Maven" })
    local base = spec .. "::FunSpecTest"
    assert.equal("failed", res[base .. "::a context::deeper::deep fails"].status)
    assert.equal(11, res[base .. "::a context::deeper::deep fails"].errors[1].line)
    assert.is_nil(res[base])
    local top = res[base .. "::top passes"]
    assert.equal("skipped", top.status)
    assert.truthy(top.short:match("Surefire 3%.6 or newer"))
  end)

  it("finds the spec of a Kotest 5 test reported under its container's name", function()
    -- Surefire 3.5.4 to 3.5.6 write classname="<container>" for Kotest 5 tests;
    -- the report's <testsuite name> still names the spec.
    local spec = h.fixture("maven/core/src/test/kotlin/com/example/FunSpecTest.kt")
    local xml = table.concat({
      '<?xml version="1.0" encoding="UTF-8"?>',
      '<testsuite version="3.0.2" name="com.example.FunSpecTest" tests="2" failures="1">',
      '  <testcase name="" classname="com.example.FunSpecTest" time="0.01"/>',
      '  <testcase name="" classname="deeper" time="0.01">',
      '    <failure message="boom"><![CDATA[boom',
      "\tat com.example.FunSpecTest$1.invokeSuspend(FunSpecTest.kt:12)]]></failure>",
      "  </testcase>",
      "</testsuite>",
    }, "\n")
    local events = reports.parse_junit_xml(xml)
    assert.equal("com.example.FunSpecTest", events[2].report_class)
    local res = results.build(h.tree(spec), events, { build_failed = false, tool = "Maven" })
    local deep = res[spec .. "::FunSpecTest::a context::deeper::deep fails"]
    assert.equal("failed", deep.status)
    assert.equal(11, deep.errors[1].line)
  end)

  it("places a failure whose own name is shared by several tests by its stack trace line", function()
    -- Surefire 2.x reports only each Kotest test's own name.
    local dir = h.tempdir()
    local spec = dir .. "/src/test/kotlin/DupSpec.kt"
    h.write(
      spec,
      table.concat({
        "class DupSpec : FunSpec({",
        '    context("first") {',
        '        test("works") { }',
        '        test("breaks") { 1 shouldBe 2 }',
        "    }",
        '    context("second") {',
        '        test("works") { }',
        '        test("breaks") { }',
        "    }",
        "})",
      }, "\n")
    )
    local tree = h.tree(spec)
    local trace = { { message = "expected 2", stacktrace = "at DupSpec$1.invokeSuspend(DupSpec.kt:4)" } }
    local res = results.build(tree, {
      event("DupSpec", { "works" }, "passed", { path_separator = "/" }),
      event("DupSpec", { "breaks" }, "failed", { path_separator = "/", errors = trace }),
      event("DupSpec", { "works" }, "passed", { path_separator = "/" }),
      event("DupSpec", { "breaks" }, "passed", { path_separator = "/" }),
    }, { build_failed = false, tool = "Maven" })
    local base = spec .. "::DupSpec"
    assert.equal("failed", res[base .. "::first::breaks"].status)
    assert.equal(3, res[base .. "::first::breaks"].errors[1].line)
    -- the failure is not blamed on the class or copied to other tests
    assert.is_nil(res[base])
    for _, id in ipairs({ "::first::works", "::second::works", "::second::breaks" }) do
      assert.equal("skipped", res[base .. id].status)
      assert.truthy(res[base .. id].short:match("same name"), id)
    end
  end)

  it("gives a shared own name to the only test of that name that was run", function()
    -- Surefire 2.x reports only "works"; only second::works was requested, so
    -- only it ran.
    local dir = h.tempdir()
    local spec = dir .. "/src/test/kotlin/DupSpec.kt"
    h.write(
      spec,
      table.concat({
        "class DupSpec : FunSpec({",
        '    context("first") { test("works") { } }',
        '    context("second") { test("works") { } }',
        "})",
      }, "\n")
    )
    local base = spec .. "::DupSpec"
    local run = h.tree(spec):get_key(base .. "::second::works")
    local res = results.build(run, {
      event("DupSpec", { "works" }, "passed", { path_separator = "/" }),
    }, { build_failed = false, tool = "Maven" })
    assert.equal("passed", res[base .. "::second::works"].status)
    assert.is_nil(res[base .. "::first::works"])
  end)

  it("pushes failing and skipped containers down to their tests", function()
    local tree = h.tree(kotest)
    local res = results.build(tree, {
      event("com.example.kotest.Behavior", { "Given: g" }, "failed", {
        suite = true,
        errors = { { message = "setup failed" } },
      }),
      event("com.example.kotest.Free", { "outer" }, "skipped", { suite = true }),
    }, { build_failed = false, tool = "Gradle" })
    assert.equal("failed", res[kotest .. "::Behavior::g::w::t"].status)
    assert.equal("Given: g: setup failed", res[kotest .. "::Behavior::g"].errors[1].message)
    assert.equal("skipped", res[kotest .. "::Free::outer::inner::leaf"].status)
  end)

  it("only accounts for the files of its own build", function()
    local tree = h.tree(kotest)
    local res = results.build(tree, {}, { build_failed = false, tool = "Gradle", files = { ["/other.kt"] = true } })
    assert.is_nil(res[kotest .. "::Fun::a test"])
  end)

  it("disambiguates equal class names by module", function()
    local root = h.tempdir()
    local src = h.read(h.fixture("gradle/app/src/test/kotlin/com/example/KtTest.kt"))
    local files = {}
    for _, m in ipairs({ "one", "two" }) do
      h.write(root .. "/" .. m .. "/build.gradle.kts", "")
      files[m] = h.write(root .. "/" .. m .. "/src/test/kotlin/KtTest.kt", src)
    end
    h.write(root .. "/settings.gradle.kts", "")
    require("neotest-kotlin.project").clear_cache()
    local tree = h.dir_tree(root, { files.one, files.two })

    local res = results.build(tree, {
      event("com.example.KtTest", { "ktPasses()" }, "failed", { module_dir = root .. "/two" }),
      event("com.example.KtTest", { "ktPasses()" }, "passed", { module_dir = root .. "/one" }),
      -- a module dir that only contains the file (e.g. remapped project dirs)
      event("com.example.KtTest", { "ktFails()" }, "failed", { module_dir = root .. "/two/src" }),
    }, { build_failed = false, tool = "Gradle" })
    assert.equal("passed", res[files.one .. "::KtTest::ktPasses"].status)
    assert.equal("failed", res[files.two .. "::KtTest::ktPasses"].status)
    assert.equal("failed", res[files.two .. "::KtTest::ktFails"].status)
    assert.equal("skipped", res[files.one .. "::KtTest::ktFails"].status)
  end)

  it("ignores stack traces without frames in the file", function()
    assert.is_nil(results.error_line(nil, "/a/B.kt"))
    assert.is_nil(results.error_line("at x.Y(Other.kt:3)", "/a/B.kt"))
    assert.equal(2, results.error_line("at x.Y(B.kt:3)", "/a/B.kt"))
  end)
end)
