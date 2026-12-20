local h = require("tests.helpers")
local nio = require("nio")
local adapter = require("neotest-kotlin")
local config = require("neotest-kotlin.config")
local project = require("neotest-kotlin.project")

local it = nio.tests.it

---Capture neotest notifications (lib.notify schedules vim.notify, so stub it).
---@param fn fun()
---@return string? message
local function capture_notify(fn)
  local lib = require("neotest.lib")
  local orig = lib.notify
  local message
  lib.notify = function(msg)
    message = msg
  end
  local ok, err = pcall(fn)
  lib.notify = orig
  assert(ok, err)
  return message
end

local gdir = h.fixture("gradle/app/src/test/kotlin/com/example")
local mdir = h.fixture("maven/core/src/test/kotlin/com/example")

local function reset(opts)
  adapter(opts or {})
  project.clear_cache()
end

---@param spec neotest.RunSpec
---@param flag string
local function has(spec, flag)
  return vim.tbl_contains(spec.command, flag)
end

---Status of a position id ending in `suffix`.
local function status(results, suffix)
  for id, r in pairs(results) do
    if vim.endswith(id, suffix) then
      return r.status
    end
  end
end

describe("adapter setup", function()
  it("is callable with options and exposes setup()", function()
    local a = adapter({ gradle = { args = { "--offline" } } })
    assert.equal(adapter, a)
    assert.same({ "--offline" }, config.options.gradle.args)
    adapter.setup({})
    assert.same({}, config.options.gradle.args)
    assert.equal("neotest-kotlin", adapter.name)
  end)

  it("lets users override test file detection", function()
    reset({
      is_test_file = function(path)
        return vim.endswith(path, "Custom.kt")
      end,
    })
    assert.is_true(adapter.is_test_file("/x/src/main/Custom.kt"))
    assert.is_false(adapter.is_test_file("/x/src/test/kotlin/ATest.kt"))
    reset()
    assert.is_false(adapter.is_test_file(nil))
  end)
end)

describe("adapter.discover_positions", function()
  before_each(function()
    reset()
  end)

  it("builds a neotest tree from a file", function()
    local file = gdir .. "/CalcTest.kt"
    local tree = adapter.discover_positions(file)
    assert.equal(file, tree:data().id)
    assert.is_not_nil(tree:get_key(file .. "::CalcTest::Inner::Deeper::deepFails"))
  end)

  it("logs and re-raises discovery errors", function()
    local orig = vim.treesitter.get_string_parser
    vim.treesitter.get_string_parser = function()
      error("no parser")
    end
    local ok, err = pcall(adapter.discover_positions, gdir .. "/KtTest.kt")
    vim.treesitter.get_string_parser = orig
    assert.is_false(ok)
    assert.truthy(tostring(err):match("TSInstall kotlin"))
  end)

  it("returns nothing when the file has no syntax tree", function()
    local discover = require("neotest-kotlin.discover")
    local orig = discover.parse
    discover.parse = function()
      return nil
    end
    local tree = adapter.discover_positions(gdir .. "/KtTest.kt")
    discover.parse = orig
    assert.is_nil(tree)
  end)

  it("returns just the file for files without tests", function()
    local tree = adapter.discover_positions(h.fixture("gradle/app/src/main/kotlin/com/example/Main.kt"))
    assert.equal(1, #tree:to_list())
  end)
end)

describe("adapter.build_spec", function()
  before_each(function()
    reset()
  end)

  it("returns nil without a tree", function()
    assert.is_nil(adapter.build_spec({}))
  end)

  it("builds a Gradle run spec for a test", function()
    local file = gdir .. "/KtTest.kt"
    local tree = adapter.discover_positions(file):get_key(file .. "::KtTest::ktFails")
    local spec = adapter.build_spec({ tree = tree, extra_args = { "--info" } })
    assert.equal(h.fixture("gradle"), spec.cwd)
    assert.is_nil(spec.env) -- jobstart() rejects an empty env table
    assert.is_true(has(spec, ":app:test"))
    assert.is_true(has(spec, "com.example.KtTest.ktFails"))
    assert.equal("--info", spec.command[#spec.command])
    assert.equal("gradle", spec.context.invocation.tool)
    assert.is_number(spec.context.started)
  end)

  it("passes configured environment variables", function()
    reset({
      env = function()
        return { FOO = "bar" }
      end,
    })
    local spec = adapter.build_spec({ tree = adapter.discover_positions(mdir .. "/CalcTest.kt") })
    assert.equal("bar", spec.env.FOO)
    assert.equal("maven", spec.context.invocation.tool)
  end)

  it("returns one spec per build when a directory spans several builds", function()
    local tree = h.dir_tree(h.fixture(""), { gdir .. "/KtTest.kt", mdir .. "/CalcTest.kt" })
    local specs = adapter.build_spec({ tree = tree })
    assert.equal(2, #specs)
    local tools = { specs[1].context.invocation.tool, specs[2].context.invocation.tool }
    table.sort(tools)
    assert.same({ "gradle", "maven" }, tools)
  end)

  it("warns and returns nil when no build is found", function()
    local dir = h.tempdir()
    local file = h.write(dir .. "/src/test/kotlin/LonelyTest.kt", "class LonelyTest { @Test fun t() {} }\n")
    local spec
    local notified = capture_notify(function()
      spec = adapter.build_spec({ tree = adapter.discover_positions(file) })
    end)
    assert.is_nil(spec)
    assert.truthy(notified and notified:match("no Gradle or Maven build"))
  end)
end)

describe("adapter.results", function()
  before_each(function()
    reset()
  end)

  it("returns nothing for foreign run specs", function()
    assert.same({}, adapter.results({}, { code = 0 }, nil))
  end)

  it("reads Gradle init script events", function()
    local tree = h.dir_tree(gdir, { gdir .. "/BehaviorTest.kt", gdir .. "/CalcTest.kt", gdir .. "/FunSpecTest.kt" })
    local spec = adapter.build_spec({ tree = tree })
    local results_file = spec.context.invocation.results_file
    h.write(results_file, h.read(h.fixture("reports/gradle-events.jsonl")))
    local console = h.write(vim.fn.tempname(), "BUILD FAILED\n")

    local results = adapter.results(spec, { code = 1, output = console }, tree)
    assert.equal("failed", status(results, "CalcTest::Inner::Deeper::deepFails"))
    assert.equal("passed", status(results, "CalcTest::adds"))
    assert.equal("failed", status(results, "FunSpecTest::a context::deeper::deep fails"))
    assert.equal("skipped", status(results, "FunSpecTest::disabled"))
    for _, r in pairs(results) do
      assert.is_string(r.output)
    end
    assert.is_nil(vim.uv.fs_stat(results_file)) -- cleaned up
  end)

  it("falls back to JUnit XML reports", function()
    local file = mdir .. "/FunSpecTest.kt"
    local tree = adapter.discover_positions(file)
    local spec = adapter.build_spec({ tree = tree })
    local reports = h.tempdir() .. "/target/surefire-reports"
    h.write(reports .. "/TEST-com.example.FunSpecTest.xml", h.read(h.fixture("reports/surefire-kotest.xml")))
    spec.context.invocation.report_dirs = { reports }

    local results = adapter.results(spec, { code = 1 }, tree)
    assert.equal("failed", status(results, "FunSpecTest::a context::deeper::deep fails"))
    assert.equal("passed", status(results, "FunSpecTest::top passes"))
  end)

  it("ignores XML reports older than the run", function()
    local file = mdir .. "/FunSpecTest.kt"
    local tree = adapter.discover_positions(file)
    local spec = adapter.build_spec({ tree = tree })
    local reports = h.tempdir() .. "/target/surefire-reports"
    local xml =
      h.write(reports .. "/TEST-com.example.FunSpecTest.xml", h.read(h.fixture("reports/surefire-kotest.xml")))
    vim.uv.fs_utime(xml, 1000, 1000)
    spec.context.invocation.report_dirs = { reports }

    local results = adapter.results(spec, { code = 0 }, tree)
    assert.equal("skipped", status(results, "FunSpecTest::top passes"))
  end)

  it("trusts an existing (even empty) Gradle results file over stale XML reports", function()
    local file = gdir .. "/KtTest.kt"
    local tree = adapter.discover_positions(file)
    local spec = adapter.build_spec({ tree = tree })
    local xml_dir = h.tempdir()
    h.write(xml_dir .. "/TEST-com.example.KtTest.xml", '<testcase name="ktPasses" classname="com.example.KtTest"/>')
    spec.context.invocation.report_dirs = { xml_dir }
    spec.context.started = 0 -- the XML would count as fresh
    h.write(spec.context.invocation.results_file, "")
    local results = adapter.results(spec, { code = 1 }, tree)
    assert.equal("failed", results[file .. "::KtTest::ktPasses"].status)
  end)

  it("creates an empty results file for each Gradle run", function()
    local tree = adapter.discover_positions(gdir .. "/KtTest.kt")
    local results_file = adapter.build_spec({ tree = tree }).context.invocation.results_file
    h.write(results_file, "left over from an earlier run\n")
    -- the same command again: same file, emptied
    local spec = adapter.build_spec({ tree = tree })
    assert.equal(results_file, spec.context.invocation.results_file)
    assert.equal("", h.read(results_file))
  end)

  it("falls back to Gradle XML reports when there is no results file", function()
    local file = gdir .. "/KtTest.kt"
    local tree = adapter.discover_positions(file)
    local spec = adapter.build_spec({ tree = tree })
    os.remove(spec.context.invocation.results_file)
    local xml_dir = h.tempdir()
    h.write(xml_dir .. "/TEST-com.example.KtTest.xml", '<testcase name="ktPasses" classname="com.example.KtTest"/>')
    spec.context.invocation.report_dirs = { xml_dir }
    local results = adapter.results(spec, { code = 0 }, tree)
    assert.equal("passed", results[file .. "::KtTest::ktPasses"].status)
  end)

  it("searches report directories below the root after whole-build runs", function()
    local file = mdir .. "/FunSpecTest.kt"
    local tree = adapter.discover_positions(file)
    local spec = adapter.build_spec({ tree = tree })
    local root = h.tempdir()
    h.write(
      root .. "/m/target/surefire-reports/TEST-com.example.FunSpecTest.xml",
      h.read(h.fixture("reports/surefire-kotest.xml"))
    )
    spec.context.invocation.report_dirs = {}
    spec.context.invocation.report_root = root
    local results = adapter.results(spec, { code = 1 }, tree)
    assert.equal("passed", status(results, "FunSpecTest::top passes"))
  end)

  it("turns compiler errors into diagnostics when the build fails", function()
    local file = gdir .. "/KtTest.kt"
    local tree = adapter.discover_positions(file)
    local spec = adapter.build_spec({ tree = tree })
    local console = h.write(
      vim.fn.tempname(),
      "> Task :app:compileTestKotlin FAILED\ne: file://" .. file .. ":12:9 Unresolved reference 'oops'.\n"
    )
    local results = adapter.results(spec, { code = 1, output = console }, tree)
    assert.equal("failed", results[file].status)
    assert.same({ { line = 11, message = "Unresolved reference 'oops'." } }, results[file].errors)
    assert.equal("failed", results[file .. "::KtTest::ktPasses"].status)
    assert.truthy(results[file .. "::KtTest::ktPasses"].short:match("Compilation failed"))
  end)
end)

describe("debugging", function()
  local file = gdir .. "/KtTest.kt"

  it("waits for the test JVM and hands nvim-dap an attach config", function()
    reset({
      gradle = {
        -- stand-in for Gradle: announce the debug port, then finish
        command = { "sh", "-c", "echo 'Listening for transport dt_socket at address: 5005'; sleep 0.2", "sh" },
      },
      dap = { port = 5006, config = { extra = true } },
    })
    local tree = adapter.discover_positions(file)
    local spec = adapter.build_spec({ tree = tree, strategy = "dap" })
    assert.equal("attach", spec.strategy.request)
    assert.equal("kotlin", spec.strategy.type)
    assert.equal(5006, spec.strategy.port)
    assert.is_true(spec.strategy.extra)
    assert.is_true(has(spec, "--debug-jvm"))

    -- results() waits for the background build to finish
    local results = adapter.results(spec, { code = 0 }, tree)
    assert.equal(0, spec.context.background.finished.wait())
    assert.truthy(h.read(spec.context.console):match("Listening for transport"))
    assert.equal("skipped", results[file .. "::KtTest::ktPasses"].status)
  end)

  it("debugs only one build when the selection spans several", function()
    local listen = { "sh", "-c", "echo 'Listening for transport dt_socket at address: 5005'", "sh" }
    reset({ gradle = { command = listen }, maven = { command = listen } })
    local tree = h.dir_tree(h.fixture(""), { gdir .. "/KtTest.kt", mdir .. "/CalcTest.kt" })
    local spec
    local notified = capture_notify(function()
      spec = adapter.build_spec({ tree = tree, strategy = "dap" })
    end)
    assert.truthy(notified and notified:match("spans 2 builds; debugging only"))
    -- a single spec, not a list
    assert.equal("attach", spec.strategy.request)
    spec.context.background.finished.wait()
  end)

  it("reports builds that never start a debuggable JVM", function()
    reset({ gradle = { command = { "sh", "-c", "echo 'compilation failed'; exit 3", "sh" } } })
    local tree = adapter.discover_positions(file)
    local spec
    local notified = capture_notify(function()
      spec = adapter.build_spec({ tree = tree, strategy = "dap" })
    end)
    assert.truthy(notified and notified:match("did not start a debuggable test JVM"))
    local results = adapter.results(spec, { code = 0 }, tree)
    assert.equal("failed", results[file .. "::KtTest::ktPasses"].status)
  end)

  it("fails loudly when the build cannot be started", function()
    reset({ gradle = { command = { "/nonexistent/neotest-kotlin-gradle" } } })
    local ok, err = pcall(adapter.build_spec, { tree = adapter.discover_positions(file), strategy = "dap" })
    assert.is_false(ok)
    assert.truthy(tostring(err):match("failed to start"))
  end)

  ---A TCP port nothing listens on.
  local function free_port()
    local server = vim.uv.new_tcp()
    server:bind("127.0.0.1", 0)
    local port = server:getsockname().port
    server:close()
    return port
  end

  ---Listen on `port` (the stand-in for a test JVM waiting for a debugger).
  local function listen(port)
    local server = vim.uv.new_tcp()
    server:bind("127.0.0.1", port)
    server:listen(8, function()
      local client = vim.uv.new_tcp()
      server:accept(client)
      client:close()
    end)
    return server
  end

  it("notices the debug port when the build doesn't print that it listens", function()
    -- Maven's Surefire 3 shows "Listening for transport" only after the test JVM ends.
    -- The default host is "localhost", a name, not an address.
    local port = free_port()
    reset({
      gradle = { command = { "sh", "-c", "sleep 30", "sh" } },
      dap = { port = port, timeout_ms = 20000 },
    })
    local server
    vim.defer_fn(function()
      server = listen(port)
    end, 300)
    local started = vim.uv.now()
    local spec
    local notified = capture_notify(function()
      spec = adapter.build_spec({ tree = adapter.discover_positions(file), strategy = "dap" })
    end)
    assert.is_nil(notified)
    assert.is_true(vim.uv.now() - started < 10000)
    assert.equal(port, spec.strategy.port)
    assert.is_true(spec.context.background.ready.is_set() and spec.context.background.ready.wait())
    vim.fn.jobstop(spec.context.background.job)
    spec.context.background.finished.wait()
    server:close()
  end)

  it("doesn't trust a debug port that was in use before the build", function()
    local port = free_port()
    local server = listen(port)
    reset({
      gradle = { command = { "sh", "-c", "sleep 30", "sh" } },
      dap = { host = "127.0.0.1", port = port, timeout_ms = 500 },
    })
    local notified = capture_notify(function()
      adapter.build_spec({ tree = adapter.discover_positions(file), strategy = "dap" })
    end)
    server:close()
    assert.truthy(notified and notified:match("did not start a debuggable test JVM"))
  end)

  it("checks whether a port is open", function()
    local port = free_port()
    assert.is_false(adapter.port_open("127.0.0.1", port))
    local server = listen(port)
    assert.is_true(adapter.port_open("127.0.0.1", port))
    assert.is_true(adapter.port_open("localhost", port))
    server:close()
    assert.is_false(adapter.port_open("no-such-host.invalid", port))
  end)

  it("gives up after the configured timeout", function()
    reset({ gradle = { command = { "sh", "-c", "sleep 30", "sh" } }, dap = { timeout_ms = 300 } })
    local started = vim.uv.now()
    local spec
    capture_notify(function()
      spec = adapter.build_spec({ tree = adapter.discover_positions(file), strategy = "dap" })
    end)
    assert.is_true(vim.uv.now() - started < 5000)
    -- the stand-in build is stopped
    assert.is_not_nil(spec.context.background.finished.wait())
  end)
end)
