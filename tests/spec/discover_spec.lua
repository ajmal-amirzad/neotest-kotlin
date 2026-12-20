local h = require("tests.helpers")

describe("discovery: JUnit / kotlin.test", function()
  local tree = h.tree(h.fixture("discovery/JUnitStyles.kt"))

  local function pos(id)
    return tree:get_key(h.fixture("discovery/JUnitStyles.kt") .. "::" .. id):data()
  end

  it("finds kotlin.test, aliased, fully qualified and meta test annotations", function()
    assert.same({
      "KotlinTestClass::plain",
      "KotlinTestClass::name with spaces",
      "JupiterClass::aliased",
      "JupiterClass::fullyQualified",
      "JupiterClass::parameterized",
      "JupiterClass::repeated",
      "JupiterClass::factory",
      "JupiterClass::ugly",
      "JupiterClass::Inner::inInner",
      "JupiterClass::Inner::Deeper::inDeeper",
    }, h.ids(tree, "test"))
  end)

  it("skips abstract classes, interfaces and classes without tests", function()
    local namespaces = h.ids(tree, "namespace")
    assert.same({
      "KotlinTestClass",
      "JupiterClass",
      "JupiterClass::Inner",
      "JupiterClass::Inner::Deeper",
    }, namespaces)
  end)

  it("records JVM binary names for nested classes", function()
    assert.equal("com.example.junit.JupiterClass$Inner$Deeper", pos("JupiterClass::Inner::Deeper").kt.class)
    assert.equal("com.example.junit.JupiterClass$Inner$Deeper", pos("JupiterClass::Inner::Deeper::inDeeper").kt.class)
    assert.equal("inDeeper", pos("JupiterClass::Inner::Deeper::inDeeper").kt.method)
  end)

  it("strips backticks and keeps @DisplayName", function()
    assert.equal("name with spaces", pos("KotlinTestClass::name with spaces").kt.method)
    assert.equal("pretty name", pos("JupiterClass::ugly").kt.display_name)
  end)

  it("uses declaration ranges", function()
    local p = pos("KotlinTestClass::plain")
    assert.equal(11, p.range[1]) -- 0-based line of the annotation
  end)
end)

describe("discovery: Kotest", function()
  local file = h.fixture("discovery/KotestStyles.kt")
  local tree = h.tree(file)

  local function pos(id)
    local node = tree:get_key(file .. "::" .. id)
    assert(node, "missing position " .. id)
    return node:data()
  end

  it("discovers every spec style", function()
    local tests = h.ids(tree, "test")
    for _, id in ipairs({
      "Fun::a test",
      "Fun::a context::nested",
      "Fun::a context::disabled",
      "Fun::a context::configured",
      "Describe::thing::works",
      "Describe::thing::ctx::deep",
      "Behavior::g::w::t",
      "Behavior::g::W::T",
      "Strings::plain string test",
      "Strings::configured string",
      "Free::outer::inner::leaf",
      "Word::a word::do it",
      "Word::b word::c::leaf",
      "Should::top",
      "Should::ctx::in ctx",
      "Expect::ctx::e",
      "Feature::f::s",
      "InitBlock::from init",
      "Annotated::annotatedTest",
      "CustomBase::custom base",
      "Assertions::uses withClue",
    }) do
      assert.is_true(vim.tbl_contains(tests, id), "missing " .. id)
    end
  end)

  it("makes containers namespaces", function()
    assert.equal("namespace", pos("Fun::a context").type)
    assert.equal("namespace", pos("Behavior::g::w").type)
    assert.equal("namespace", pos("Free::outer::inner").type)
    assert.equal("namespace", pos("Word::b word::c").type)
  end)

  it("does not treat assertion helpers as tests", function()
    assert.equal("test", pos("Assertions::uses withClue").type)
    assert.is_nil(tree:get_key(file .. "::Assertions::uses withClue::not a test"))
  end)

  it("records the kotest path and spec style", function()
    local p = pos("Describe::thing::ctx::deep")
    assert.same({ "thing", "ctx", "deep" }, p.kt.kotest_path)
    assert.equal("com.example.kotest.Describe", p.kt.class)
    assert.equal("DescribeSpec", p.kt.spec_style)
    assert.equal("kotest", p.kt.framework)
  end)

  it("treats AnnotationSpec methods as methods run by kotest", function()
    local p = pos("Annotated::annotatedTest")
    assert.equal("method", p.kt.kind)
    assert.equal("kotest", p.kt.framework)
    assert.equal("AnnotationSpec", p.kt.spec_style)
  end)

  it("builds patterns for interpolated names", function()
    local dynamic = pos("Interpolated::dynamic $x")
    assert.equal("^dynamic .-$", dynamic.kt.kotest_patterns[1])
    assert.truthy(("dynamic a"):match(dynamic.kt.kotest_patterns[1]))
    local expr = pos("Interpolated::expr ${n + 1} end")
    assert.truthy(("expr 2 end"):match(expr.kt.kotest_patterns[1]))
  end)

  it("unescapes string literals", function()
    local p = pos('Interpolated::escaped $x and "quotes"')
    assert.is_false(p.kt.kotest_patterns[1])
  end)

  it("detects specs extending a custom base class", function()
    assert.equal("MyBaseSpec", pos("CustomBase").kt.spec_style)
    assert.is_nil(tree:get_key(file .. "::MyBaseSpec"))
  end)
end)

describe("discovery: string literals", function()
  local discover = require("neotest-kotlin.discover")

  local function value(code)
    local src = "val x = " .. code
    local parser = vim.treesitter.get_string_parser(src, "kotlin")
    local root = parser:parse()[1]:root()
    local found
    local function walk(n)
      if n:type() == "string_literal" or n:type() == "multiline_string_literal" then
        found = found or n
      end
      for c in n:iter_children() do
        walk(c)
      end
    end
    walk(root)
    return discover.string_value(found, src)
  end

  it("decodes escapes", function()
    assert.equal('a "b" \\ $c', value([["a \"b\" \\ \$c"]]).value)
  end)

  it("keeps raw strings verbatim", function()
    assert.equal([[a \n b]], value('"""a \\n b"""').value)
  end)
end)

describe("discovery: edge cases", function()
  local discover = require("neotest-kotlin.discover")
  local config = require("neotest-kotlin.config")

  local function parse(src, opts)
    config.setup(opts or {})
    local Tree = require("neotest.types").Tree
    local tree = Tree.from_list(discover.parse("/x/T.kt", src), function(p)
      return p.id
    end)
    config.setup({})
    return tree
  end

  local function ids(tree)
    return vim.tbl_map(function(id)
      return (id:gsub("^/x/T%.kt::", ""))
    end, h.ids(tree))
  end

  it("handles files without a package", function()
    local tree = parse("class A {\n  @Test fun t() {}\n}\n")
    assert.equal("A", tree:get_key("/x/T.kt::A::t"):data().kt.class)
    -- backticks in the package name are dropped
    local quoted = parse("// header\npackage a.`b`\nclass A {\n  @Test fun t() {}\n}\n")
    assert.equal("a.b.A", quoted:get_key("/x/T.kt::A::t"):data().kt.class)
  end)

  it("supports custom test annotations and wildcard imports", function()
    local src = "package p\nimport org.junit.jupiter.api.*\nclass A {\n  @Scenario fun s() {}\n  @Test fun t() {}\n}\n"
    assert.same({ "/x/T.kt", "A", "A::t" }, ids(parse(src)))
    assert.same({ "/x/T.kt", "A", "A::s", "A::t" }, ids(parse(src, { test_annotations = { "Scenario" } })))
  end)

  it("resolves annotations qualified through an import", function()
    local src = "import org.junit.jupiter.api.Nested\nclass A {\n  @Nested.Test fun t() {}\n}\n"
    assert.same({ "/x/T.kt", "A", "A::t" }, ids(parse(src)))
  end)

  it("reads every annotation of a multi-annotation", function()
    local src = 'class A {\n  @[Tag("x") Test] fun t() {}\n  @[DisplayName("shown") Test] fun d() {}\n}\n'
    local tree = parse(src)
    assert.same({ "/x/T.kt", "A", "A::t", "A::d" }, ids(tree))
    assert.equal("shown", tree:get_key("/x/T.kt::A::d"):data().kt.display_name)
  end)

  it("keeps class level @DisplayName", function()
    local tree = parse('@DisplayName("Nice")\nclass A {\n  @Test fun t() {}\n}\n')
    assert.equal("Nice", tree:get_key("/x/T.kt::A"):data().kt.display_name)
  end)

  it("makes duplicate names unique", function()
    local tree = parse('class S : FunSpec({\n  test("same") {}\n  test("same") {}\n})\n')
    assert.same({ "/x/T.kt", "S", "S::same", "S::same@3" }, ids(tree))
  end)

  it("ignores blocks that are not kotest builders", function()
    local src = table.concat({
      "class S : FunSpec({",
      '  helper("x") { }',
      "  test { }",
      "  test(name) { }",
      '  test("real") { }',
      '  fun nested() { test("inside fun") { } }',
      "})",
    }, "\n")
    assert.same({ "/x/T.kt", "S", "S::real" }, ids(parse(src)))
  end)

  it("supports configured spec classes and keywords", function()
    local src = 'class S : MyBase() {\n  init {\n    scenarioOutline("o") { }\n  }\n}\n'
    assert.same({ "/x/T.kt" }, ids(parse(src)))
    assert.same(
      { "/x/T.kt", "S", "S::o" },
      ids(parse(src, { kotest = { spec_classes = { "MyBase" }, keywords = { "scenarioOutline" } } }))
    )
  end)

  it("detects specs from io.kotest base classes and custom bases using init blocks", function()
    local src = table.concat({
      "import io.kotest.core.spec.style.scopes.Custom",
      'class A : Custom() { init { test("a") { } } }',
      'class B : Unknown() { init { test("b") { } } }',
    }, "\n")
    local tree = parse(src)
    assert.equal("Custom", tree:get_key("/x/T.kt::A"):data().kt.spec_style)
    assert.equal("Unknown", tree:get_key("/x/T.kt::B"):data().kt.spec_style)
  end)

  it("reads names through .config(...) on FreeSpec and WordSpec containers", function()
    local src = table.concat({
      "class S : FreeSpec({",
      '  "outer".config(enabled = false) - {',
      '    "leaf" { }',
      "  }",
      '  test("t").config(enabled = false).config(invocations = 2) { }',
      "})",
    }, "\n")
    assert.same({ "/x/T.kt", "S", "S::outer", "S::outer::leaf", "S::t" }, ids(parse(src)))
  end)

  it("takes the first string of an annotation argument", function()
    local tree = parse('@DisplayName("a" + "b")\nclass A {\n  @Test fun t() {}\n}\n')
    assert.equal("a", tree:get_key("/x/T.kt::A"):data().kt.display_name)
  end)

  it("only decodes string literals", function()
    local src = "val x = y"
    local root = vim.treesitter.get_string_parser(src, "kotlin"):parse()[1]:root()
    assert.is_nil(discover.string_value(root, src))
  end)

  it("decodes unicode escapes", function()
    local tree = parse('class S : StringSpec({\n  "caf\\u00e9" { }\n})\n')
    assert.same({ "/x/T.kt", "S", "S::café" }, ids(tree))
  end)

  it("ignores calls with a lambda that are not Kotest blocks", function()
    local src = table.concat({
      "class S : FunSpec({",
      "  items[0] { }", -- callee is an index expression
      "  make(1)(2) { }", -- callee is itself a call
      "  items[0](1) { }", -- ... whose callee is an index expression
      "  x.make(1)(2) { }", -- ... whose callee is a member that is not .config
      "  listOf(1).forEach { }", -- a member call that is not .config
      '  "a".trim { }', -- a string member call that is not .config
      '  test("kept") { }',
      "})",
    }, "\n")
    assert.same({ "/x/T.kt", "S", "S::kept" }, ids(parse(src)))
  end)

  it("reads names declared with .config(...)", function()
    local src = table.concat({
      "class S : FunSpec({",
      '  test("a").config(enabled = true) { }',
      "})",
      "class W : StringSpec({",
      '  "b".config(enabled = true) { }',
      "})",
    }, "\n")
    assert.same({ "/x/T.kt", "S", "S::a", "W", "W::b" }, ids(parse(src)))
  end)

  it("reports a missing kotlin parser", function()
    local orig = vim.treesitter.get_string_parser
    vim.treesitter.get_string_parser = function()
      error("no parser for 'kotlin' language")
    end
    local ok, err = pcall(discover.parse, "/x/T.kt", "class A")
    vim.treesitter.get_string_parser = orig
    assert.is_false(ok)
    assert.truthy(err:match("TSInstall kotlin"))
  end)
end)
