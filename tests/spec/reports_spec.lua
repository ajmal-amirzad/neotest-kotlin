local h = require("tests.helpers")
local reports = require("neotest-kotlin.reports")

describe("gradle events", function()
  local events = reports.parse_gradle(h.read(h.fixture("reports/gradle-events.jsonl")), "/project")

  local function find(class, last)
    for _, e in ipairs(events) do
      if e.class == class and e.segments[#e.segments] == last and not e.suite then
        return e
      end
    end
  end

  it("drops synthetic executor suites", function()
    for _, e in ipairs(events) do
      assert.is_not_nil(e.class)
      assert.is_falsy(e.class:match("^Gradle Test"))
    end
  end)

  it("keeps the kotest container path", function()
    local e = find("com.example.FunSpecTest", "deep fails")
    assert.same({ "a context", "deeper", "deep fails" }, e.segments)
    assert.equal("failed", e.status)
    assert.truthy(e.errors[1].message:match("expected"))
  end)

  it("resolves JUnit nested classes to the innermost class", function()
    local e = find("com.example.CalcTest$Inner$Deeper", "deepFails()")
    assert.same({ "deepFails()" }, e.segments)
    assert.equal("failed", e.status)
    assert.equal("boom", e.errors[1].message)
  end)

  it("keeps parameterized invocations below their method", function()
    local e = find("com.example.CalcTest", "param(int)[3]")
    assert.same({ "param(int)", "param(int)[3]" }, e.segments)
    assert.same({ "param(int)", "[3] 3" }, e.display_segments)
  end)

  it("maps statuses", function()
    assert.equal("passed", find("com.example.CalcTest", "adds()").status)
    assert.equal("skipped", find("com.example.FunSpecTest", "disabled").status)
  end)

  it("locates the module of each event from its task path", function()
    local e = find("com.example.CalcTest", "adds()")
    assert.equal("/project/junit5", e.module_dir)
  end)
end)

describe("JUnit XML reports", function()
  it("parses surefire output for kotest with flattened paths", function()
    local events = reports.parse_junit_xml(h.read(h.fixture("reports/surefire-kotest.xml")))
    local by_name = {}
    for _, e in ipairs(events) do
      by_name[e.segments[1]] = e
    end
    assert.equal("passed", by_name["top passes"].status)
    assert.equal("failed", by_name["a context/deeper/deep fails"].status)
    assert.equal("expected:<b> but was:<a>", by_name["a context/deeper/deep fails"].errors[1].message)
    assert.truthy(by_name["a context/deeper/deep fails"].errors[1].stacktrace:match("FunSpecTest%.kt:%d+"))
    assert.equal("skipped", by_name["disabled"].status)
    assert.equal("/", by_name["disabled"].path_separator)
  end)

  it("parses surefire output for junit", function()
    local events = reports.parse_junit_xml(h.read(h.fixture("reports/surefire-junit.xml")))
    local classes = {}
    for _, e in ipairs(events) do
      classes[e.class .. "#" .. e.segments[1]] = e.status
    end
    assert.equal("passed", classes["com.example.CalcTest#adds"])
    assert.equal("failed", classes["com.example.CalcTest#fails with backticks"])
  end)

  it("handles self-closing, CDATA, entities and system-out", function()
    local xml = [==[
<testsuite>
  <testcase name="a &amp; b" classname="x.Y"/>
  <testcase name="c" classname="x.Y"><failure message="m &lt;1&gt;"><![CDATA[trace </testcase> inside]]></failure>
    <system-out><![CDATA[printed]]></system-out></testcase>
  <testcase name="d" classname="x.Y"><skipped/></testcase>
</testsuite>]==]
    local events = reports.parse_junit_xml(xml)
    assert.equal(3, #events)
    assert.equal("a & b", events[1].segments[1])
    assert.equal("failed", events[2].status)
    assert.equal("m <1>", events[2].errors[1].message)
    assert.equal("trace </testcase> inside", events[2].errors[1].stacktrace)
    assert.equal("printed", events[2].output)
    assert.equal("skipped", events[3].status)
  end)
end)

describe("compile errors", function()
  it("extracts kotlinc diagnostics for known files", function()
    local out = table.concat({
      "> Task :app:compileTestKotlin FAILED",
      "e: file:///p/app/src/test/kotlin/A.kt:7:5 Unresolved reference 'x'.",
      "e: file:///p/app/src/test/kotlin/Other.kt:1:1 not ours",
      "[ERROR] /p/app/src/test/kotlin/A.kt: (9, 3): Old style message",
      "[ERROR] file:///p/app/src/test/kotlin/A.kt:[11,2] Maven style",
      "[ERROR] BUILD FAILURE", -- looks like an error but names no file
    }, "\n")
    local errs = reports.compile_errors(out, { ["/p/app/src/test/kotlin/A.kt"] = true })
    local a = errs["/p/app/src/test/kotlin/A.kt"]
    assert.equal(3, #a)
    assert.same({ line = 6, message = "Unresolved reference 'x'." }, a[1])
    assert.same({ line = 8, message = "Old style message" }, a[2])
    assert.same({ line = 10, message = "Maven style" }, a[3])
  end)

  it("matches files opened through a symlinked directory", function()
    local real = h.tempdir() -- already resolved
    local file = h.write(real .. "/src/test/kotlin/A.kt", "")
    local link = h.tempdir() .. "/link"
    assert(vim.uv.fs_symlink(real, link))
    local linked_file = link .. "/src/test/kotlin/A.kt"
    local out = "e: file://" .. file .. ":3:1 Unresolved reference 'x'."
    local errs = reports.compile_errors(out, { [linked_file] = true })
    assert.same({ { line = 2, message = "Unresolved reference 'x'." } }, errs[linked_file])
  end)
end)

describe("gradle event edge cases", function()
  it("falls back to the test's class when no class suite is reported", function()
    local e = reports.gradle_event({
      name = "works",
      className = "x.Vintage",
      displayName = "works",
      kind = "test",
      task = ":test",
      parents = { { name = "Gradle Test Run :test", className = vim.NIL } },
      result = "SUCCESS",
      errors = {},
    }, "/root")
    assert.equal("x.Vintage", e.class)
    assert.same({ "works" }, e.segments)
    assert.equal("/root", e.module_dir) -- root project task
  end)

  it("ignores events without any class", function()
    assert.is_nil(reports.gradle_event({ name = "Gradle Test Executor 1", className = vim.NIL, parents = {} }))
  end)

  it("skips lines that are not JSON", function()
    local events = reports.parse_gradle('garbage\n{"name":"t","className":"x.Y","parents":[],"result":"FAILURE"}\n')
    assert.equal(1, #events)
    assert.equal("failed", events[1].status)
    assert.is_nil(events[1].module_dir)
  end)
end)

describe("JUnit XML edge cases", function()
  it("decodes numeric entities and single quoted attributes", function()
    local events = reports.parse_junit_xml("<testcase name='a &#65;&#x42; &unknown;' classname='x.Y'/>")
    assert.equal("a AB &unknown;", events[1].segments[1])
    assert.equal("x.Y", events[1].class)
  end)

  it("tolerates truncated reports", function()
    local events =
      reports.parse_junit_xml('<testcase name="a" classname="x.Y"><failure message="m"><![CDATA[unterminated')
    assert.equal(1, #events)
    assert.equal("failed", events[1].status)
    assert.equal("unterminated", events[1].errors[1].stacktrace)
  end)

  it("uses the first stack trace line when there is no message attribute", function()
    local events = reports.parse_junit_xml('<testcase name="a" classname="x.Y"><error>boom\n\tat x</error></testcase>')
    assert.equal("boom", events[1].errors[1].message)
  end)

  it("collects recent TEST-*.xml files and derives their module", function()
    local dir = h.tempdir()
    local surefire = dir .. "/core/target/surefire-reports"
    local gradle = dir .. "/app/build/test-results/test"
    local xml = '<testcase name="a" classname="x.Y"/>'
    h.write(surefire .. "/TEST-x.Y.xml", xml)
    h.write(surefire .. "/x.Y.txt", "not a report")
    local old = h.write(surefire .. "/TEST-x.Old.xml", xml)
    vim.uv.fs_utime(old, 1000, 1000)
    h.write(gradle .. "/TEST-x.Z.xml", xml)

    local events = reports.collect_xml_reports({ surefire, gradle, dir .. "/missing" }, 2000)
    assert.equal(2, #events)
    local modules = { events[1].module_dir, events[2].module_dir }
    table.sort(modules)
    assert.same({ dir .. "/app", dir .. "/core" }, modules)

    assert.equal(3, #reports.collect_xml_reports({ surefire, gradle }))
  end)
end)
