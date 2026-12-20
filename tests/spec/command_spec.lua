local h = require("tests.helpers")
local command = require("neotest-kotlin.command")
local config = require("neotest-kotlin.config")
local project = require("neotest-kotlin.project")

local gdir = h.fixture("gradle/app/src/test/kotlin/com/example")
local mdir = h.fixture("maven/core/src/test/kotlin/com/example")

---@param list string[]
---@param flag string
---@return string[] values following `flag`
local function values_after(list, flag)
  local out = {}
  for i, v in ipairs(list) do
    if v == flag then
      out[#out + 1] = list[i + 1]
    end
  end
  return out
end

---@param list string[]
---@param prefix string
---@return string?
local function with_prefix(list, prefix)
  for _, v in ipairs(list) do
    if vim.startswith(v, prefix) then
      return v:sub(#prefix + 1)
    end
  end
end

describe("gradle commands", function()
  before_each(function()
    config.setup({})
    project.clear_cache()
  end)

  local calc = gdir .. "/CalcTest.kt"
  local funspec = gdir .. "/FunSpecTest.kt"

  it("runs a single JUnit method in its module", function()
    local tree = h.tree(calc):get_key(calc .. "::CalcTest::Inner::Deeper::deepFails")
    local inv = command.build(tree, { debug = false })[1]
    assert.equal("gradle", inv.tool)
    assert.equal(h.fixture("gradle"), inv.root)
    assert.is_true(vim.tbl_contains(inv.command, ":app:test"))
    assert.same({ "com.example.CalcTest$Inner$Deeper.deepFails" }, values_after(inv.command, "--tests"))
    assert.truthy(with_prefix(inv.command, "-PneotestKotlinOutput="))
    assert.equal(command.init_script(), values_after(inv.command, "-I")[1])
    assert.is_true(vim.uv.fs_stat(command.init_script()) ~= nil)
  end)

  it("uses the same Gradle results file for the same command only", function()
    -- A new -PneotestKotlinOutput path each run would stop Gradle from reusing
    -- its configuration cache.
    local function results_file(t)
      return command.build(t, { debug = false })[1].results_file
    end
    local method = h.tree(calc):get_key(calc .. "::CalcTest::adds")
    local first = results_file(method)
    assert.equal(first, results_file(method))
    assert.truthy(first:match("%.jsonl$"))
    assert.not_equal(first, results_file(h.tree(calc)))
    local inv = command.build(method, { debug = false })[1]
    assert.equal(inv.results_file, with_prefix(inv.command, "-PneotestKotlinOutput="))
  end)

  it("selects whole classes for files", function()
    local inv = command.build(h.tree(funspec), { debug = false })[1]
    assert.same({ "com.example.FunSpecTest", "com.example.DotSpec" }, values_after(inv.command, "--tests"))
    assert.is_nil(with_prefix(inv.command, "-PneotestKotlinEnv.KOTEST_INCLUDE_PATTERN="))
  end)

  it("uses kotest 4/5 filters when the build uses kotest 5", function()
    -- the fixture's app/build.gradle.kts depends on kotest 5.9.1
    local tree = h.tree(funspec):get_key(funspec .. "::FunSpecTest::a context::deeper::deep fails")
    local inv = command.build(tree, { debug = false })[1]
    assert.same({ "com.example.FunSpecTest" }, values_after(inv.command, "--tests"))
    local filter = with_prefix(inv.command, "-PneotestKotlinSysProp.kotest.filter.tests=")
    assert.truthy(filter)
    -- ancestors must be accepted on their own, the target with its descendants
    local name = function(n)
      return "([A-Za-z]+: |context |should )?" .. n .. "( should| when| with)?"
    end
    assert.equal(
      "("
        .. name("a context")
        .. "|"
        .. name("a context")
        .. " -- "
        .. name("deeper")
        .. "|"
        .. name("a context")
        .. " -- "
        .. name("deeper")
        .. " -- "
        .. name("deep fails")
        .. "( -- ..*)?"
        .. ")",
      filter
    )
  end)

  it("uses KOTEST_INCLUDE_PATTERN for kotest 6", function()
    config.setup({ kotest = { version = 6 } })
    local tree = h.tree(funspec):get_key(funspec .. "::FunSpecTest::a context::deeper::deep fails")
    local inv = command.build(tree, { debug = false })[1]
    assert.equal(
      "com.example.FunSpecTest.a context -- deeper -- deep fails",
      with_prefix(inv.command, "-PneotestKotlinEnv.KOTEST_INCLUDE_PATTERN=")
    )
    assert.is_nil(with_prefix(inv.command, "-PneotestKotlinSysProp.kotest.filter.tests="))
  end)

  it("runs whole modules without filters", function()
    local tree = h.dir_tree(h.fixture("gradle/app"), { calc })
    local inv = command.build(tree, { debug = false })[1]
    assert.same({}, values_after(inv.command, "--tests"))
    assert.is_true(vim.tbl_contains(inv.command, ":app:test"))
  end)

  it("runs the whole build from the root", function()
    local tree = h.dir_tree(h.fixture("gradle"), { calc })
    local inv = command.build(tree, { debug = false })[1]
    assert.is_true(vim.tbl_contains(inv.command, "test"))
    assert.is_false(vim.tbl_contains(inv.command, ":app:test"))
  end)

  it("adds --debug-jvm for debugging and user arguments", function()
    config.setup({ gradle = { args = { "--offline" } } })
    local inv = command.build(h.tree(calc), { debug = true })[1]
    assert.is_true(vim.tbl_contains(inv.command, "--debug-jvm"))
    assert.equal("--offline", inv.command[#inv.command])
  end)

  it("honours a custom command", function()
    config.setup({ gradle = { command = { "my-gradle", "--foo" } } })
    local inv = command.build(h.tree(calc), { debug = false })[1]
    assert.equal("my-gradle", inv.command[1])
    assert.equal("--foo", inv.command[2])
  end)
end)

describe("maven commands", function()
  before_each(function()
    config.setup({})
    project.clear_cache()
  end)

  local calc = mdir .. "/CalcTest.kt"
  local funspec = mdir .. "/FunSpecTest.kt"

  it("selects methods with surefire syntax and builds upstream modules", function()
    local tree = h.tree(calc):get_key(calc .. "::CalcTest::Inner::Deeper::deepFails")
    local inv = command.build(tree, { debug = false })[1]
    assert.equal("maven", inv.tool)
    assert.equal(h.fixture("maven"), inv.root)
    assert.equal("mvn", inv.command[1])
    assert.equal("test", inv.command[2])
    assert.same({ "core" }, values_after(inv.command, "-pl"))
    assert.is_true(vim.tbl_contains(inv.command, "-am"))
    assert.equal("com.example.CalcTest$Inner$Deeper#deepFails", with_prefix(inv.command, "-Dtest="))
    assert.is_true(vim.tbl_contains(inv.command, "-Dsurefire.failIfNoSpecifiedTests=false"))
    -- a failing test in a module built with -am must not stop the build
    assert.is_true(vim.tbl_contains(inv.command, "-Dmaven.test.failure.ignore=true"))
    assert.is_true(vim.tbl_contains(inv.command, "-DtrimStackTrace=false"))
    assert.same({
      h.fixture("maven/core") .. "/target/surefire-reports",
      h.fixture("maven/core") .. "/target/failsafe-reports",
    }, inv.report_dirs)
  end)

  it("names the @Nested classes of a whole class (Surefire 2.x skips them otherwise)", function()
    local inv = command.build(h.tree(calc), { debug = false })[1]
    assert.equal(
      "com.example.CalcTest,com.example.CalcTest$Inner,com.example.CalcTest$Inner$Deeper",
      with_prefix(inv.command, "-Dtest=")
    )
    local inner = h.tree(calc):get_key(calc .. "::CalcTest::Inner")
    inv = command.build(inner, { debug = false })[1]
    assert.equal("com.example.CalcTest$Inner,com.example.CalcTest$Inner$Deeper", with_prefix(inv.command, "-Dtest="))
  end)

  it("uses the kotest.filter.tests property with the spec name for kotest 6.0", function()
    -- the fixture's parent pom declares kotest 6.0.3: Kotest 6.0 doesn't know
    -- KOTEST_INCLUDE_PATTERN yet, and its test paths start with "<spec>/"
    local tree = h.tree(funspec):get_key(funspec .. "::FunSpecTest::a context")
    local inv = command.build(tree, { debug = false })[1]
    assert.equal("com.example.FunSpecTest", with_prefix(inv.command, "-Dtest="))
    assert.is_nil(inv.env.KOTEST_INCLUDE_PATTERN)
    assert.equal(
      "(com\\.example\\.FunSpecTest/"
        .. "([A-Za-z]+: |context |should )?"
        .. "a context( should| when| with)?( -- ..*)?)",
      with_prefix(inv.command, "-Dkotest.filter.tests=")
    )
  end)

  it("passes kotest 6.1+ nested selection through the environment", function()
    config.setup({ kotest = { version = "6.1" } })
    local tree = h.tree(funspec):get_key(funspec .. "::FunSpecTest::a context")
    local inv = command.build(tree, { debug = false })[1]
    assert.equal("com.example.FunSpecTest", with_prefix(inv.command, "-Dtest="))
    assert.equal("com.example.FunSpecTest.a context", inv.env.KOTEST_INCLUDE_PATTERN)
    assert.is_nil(with_prefix(inv.command, "-Dkotest.filter.tests="))
  end)

  it("uses failsafe for integration test classes", function()
    local targets = {
      { file = calc, class = "com.example.ThingIT", framework = "junit", method = "works" },
    }
    local inv = command.maven({ type = "test", path = calc }, {
      root = h.fixture("maven"),
      modules = { project.module_for(calc) },
      targets = targets,
      files = { calc },
    }, { debug = false })
    assert.equal("verify", inv.command[2])
    assert.equal("com.example.ThingIT#works", with_prefix(inv.command, "-Dit.test="))
  end)

  it("enables surefire debugging", function()
    local inv = command.build(h.tree(calc), { debug = true })[1]
    assert.truthy(with_prefix(inv.command, "-Dmaven.surefire.debug="))
  end)
end)

describe("kotest include pattern", function()
  it("cuts the path at interpolated names", function()
    assert.equal(
      "a.Spec.outer",
      command.kotest_include_pattern({
        class = "a.Spec",
        framework = "kotest",
        kotest_path = { "outer", "dyn $x", "leaf" },
        kotest_patterns = { false, "^dyn .-$", false },
      })
    )
    assert.equal(
      "a.Spec",
      command.kotest_include_pattern({
        class = "a.Spec",
        framework = "kotest",
        kotest_path = { "dyn $x" },
        kotest_patterns = { "^dyn .-$" },
      })
    )
  end)
end)

describe("command edge cases", function()
  local Tree = require("neotest.types").Tree

  before_each(function()
    config.setup({})
    project.clear_cache()
  end)

  it("ignores positions without class information", function()
    local tree = Tree.from_list({ { type = "test", id = "x", name = "x", path = "/x.kt" } }, function(p)
      return p.id
    end)
    local targets, files = command.targets(tree)
    assert.same({}, targets)
    assert.same({}, files)
  end)

  it("runs the module task for directories without test files", function()
    local dir = h.fixture("gradle/app/src/test")
    local tree = Tree.from_list({ { type = "dir", id = dir, name = "test", path = dir } }, function(p)
      return p.id
    end)
    local inv = command.build(tree, { debug = false })[1]
    assert.is_true(vim.tbl_contains(inv.command, ":app:test"))
  end)

  it("finds the init script in a git checkout or a luarocks tree", function()
    -- git checkout: <plugin>/lua/neotest-kotlin/command.lua -> <plugin>/scripts
    local plugin = h.tempdir()
    h.write(plugin .. "/scripts/neotest-kotlin.init.gradle", "")
    local c = command.init_script_candidates(plugin .. "/lua/neotest-kotlin/command.lua")
    assert.equal(plugin .. "/scripts/neotest-kotlin.init.gradle", c[1])

    -- luarocks: modules in share/lua/5.1, scripts in lib/luarocks/rocks-5.1/<rock>/<version>
    local tree = h.tempdir()
    local script =
      h.write(tree .. "/lib/luarocks/rocks-5.1/neotest-kotlin-jvm/0.1.0-1/scripts/neotest-kotlin.init.gradle", "")
    c = command.init_script_candidates(tree .. "/share/lua/5.1/neotest-kotlin/command.lua")
    assert.is_true(vim.tbl_contains(c, script))
  end)

  it("reports where it looked when the init script is missing", function()
    local orig = command.init_script_candidates
    command.init_script_candidates = function()
      return { "/nowhere/neotest-kotlin.init.gradle" }
    end
    local ok, err = pcall(command.init_script)
    command.init_script_candidates = orig
    assert.is_false(ok)
    assert.truthy(err:match("/nowhere/neotest%-kotlin%.init%.gradle"))
  end)

  it("uses a configured init script", function()
    config.setup({ gradle = { init_script = "/custom/init.gradle" } })
    assert.equal("/custom/init.gradle", command.init_script())
  end)

  it("builds include patterns for AnnotationSpec methods", function()
    assert.equal(
      "a.Spec.annotated",
      command.kotest_include_pattern({ class = "a.Spec", framework = "kotest", method = "annotated" })
    )
  end)

  it("builds kotest 4/5 filters for methods and interpolated names", function()
    assert.equal(
      "(([A-Za-z]+: |context |should )?annotated( should| when| with)?( -- ..*)?)",
      command.kotest_filter_tests({ { class = "a.Spec", framework = "kotest", method = "annotated" } })
    )
    local f = command.kotest_filter_tests({
      {
        class = "a.Spec",
        framework = "kotest",
        kotest_path = { "sum of ${a + b}", "x*y" },
        kotest_patterns = { "^sum of .-$", false },
      },
    })
    assert.equal(
      "(([A-Za-z]+: |context |should )?sum of *( should| when| with)?|([A-Za-z]+: |context |should )?sum of *( should| when| with)? -- ([A-Za-z]+: |context |should )?x.y( should| when| with)?( -- ..*)?)",
      f
    )
    -- commas would split the filter (Kotest splits it on ","), so they become "."
    assert.equal(
      "(([A-Za-z]+: |context |should )?adds 1.2( should| when| with)?( -- ..*)?)",
      command.kotest_filter_tests({ { class = "a.Spec", framework = "kotest", kotest_path = { "adds 1,2" } } })
    )
    -- Kotest 6.0 paths start with the spec name
    assert.equal(
      "(a\\.Spec\\$In/([A-Za-z]+: |context |should )?x( should| when| with)?( -- ..*)?)",
      command.kotest_filter_tests({ { class = "a.Spec$In", framework = "kotest", kotest_path = { "x" } } }, true)
    )
    -- a whole spec cannot be expressed: no filter
    assert.is_nil(command.kotest_filter_tests({ { class = "a.Spec", framework = "kotest", kotest_path = {} } }))
    -- JUnit targets need no kotest filter
    assert.is_nil(command.kotest_filter_tests({ { class = "a.T", framework = "junit", method = "m" } }))
  end)

  it("passes kotest 4/5 filters to maven as a system property", function()
    local root = h.tempdir()
    h.write(root .. "/pom.xml", "<properties><kotest.version>5.9.1</kotest.version></properties>")
    local file = h.write(
      root .. "/src/test/kotlin/FunSpecTest.kt",
      h.read(h.fixture("maven/core/src/test/kotlin/com/example/FunSpecTest.kt"))
    )
    local tree = h.tree(file):get_key(file .. "::FunSpecTest::a context")
    local inv = command.build(tree, { debug = false })[1]
    assert.is_nil(inv.env.KOTEST_INCLUDE_PATTERN)
    assert.truthy(with_prefix(inv.command, "-Dkotest.filter.tests="))
    -- single-module build: no -pl
    assert.same({}, values_after(inv.command, "-pl"))
  end)

  it("runs the whole maven reactor from its root and finds every report directory", function()
    local root = h.tempdir()
    h.tree_on_disk(root, {
      ["pom.xml"] = "",
      ["a/pom.xml"] = "",
      ["a/target/surefire-reports/.keep"] = "",
      ["b/pom.xml"] = "",
      ["b/target/failsafe-reports/.keep"] = "",
    })
    local file = h.write(
      root .. "/a/src/test/kotlin/CalcTest.kt",
      h.read(h.fixture("maven/core/src/test/kotlin/com/example/CalcTest.kt"))
    )
    local tree = h.dir_tree(root, { file })
    local inv = command.build(tree, { debug = false })[1]
    assert.same({ "mvn", "test", "-Dmaven.test.failure.ignore=true", "-DtrimStackTrace=false" }, inv.command)
    -- report directories are looked up after the build has created them
    assert.same({}, inv.report_dirs)
    assert.equal(root, inv.report_root)
    local dirs = require("neotest-kotlin.reports").find_report_dirs(inv.report_root)
    table.sort(dirs)
    assert.same({ root .. "/a/target/surefire-reports", root .. "/b/target/failsafe-reports" }, dirs)
  end)
end)
