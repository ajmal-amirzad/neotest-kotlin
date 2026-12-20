---neotest adapter for Kotlin on the JVM: Kotest, kotlin.test and JUnit 4/5/6,
---run through Gradle or Maven.
---
---neotest calls the functions on `Adapter` in this order:
---  1. `root`, `filter_dir`, `is_test_file`  - which files to look at
---  2. `discover_positions`                  - which tests a file contains
---  3. `build_spec`                          - the command that runs the tests
---  4. `results`                             - test results after the command ran
---
---The real work happens in the other modules:
---  discover.lua - finds tests in a file (tree-sitter)
---  project.lua  - finds the Gradle/Maven build a file belongs to
---  command.lua  - turns the selected tests into a Gradle/Maven command
---  reports.lua  - reads what the build reported
---  results.lua  - matches reported results back to the tests in the tree
local command = require("neotest-kotlin.command")
local config = require("neotest-kotlin.config")
local discover = require("neotest-kotlin.discover")
local log = require("neotest-kotlin.log")
local project = require("neotest-kotlin.project")
local reports = require("neotest-kotlin.reports")
local results = require("neotest-kotlin.results")
local util = require("neotest-kotlin.util")

local lib = require("neotest.lib")
local nio = require("nio")
local Tree = require("neotest.types").Tree

---Printed by the JVM when it waits for a debugger (Gradle --debug-jvm and Maven
----Dmaven.surefire.debug both use the JDWP agent).
local DEBUGGER_READY = "Listening for transport dt_socket at address"

---@type neotest.Adapter
local Adapter = { name = "neotest-kotlin" }

---Show a message to the user and also write it to the log file.
---@param message string
---@param level integer vim.log.levels.*
local function notify(message, level)
  if level >= vim.log.levels.ERROR then
    log.error(message)
  else
    log.warn(message)
  end
  lib.notify(message, level)
end

-- ---------------------------------------------------------------------------
-- 1. Which files to look at
-- ---------------------------------------------------------------------------

---The project root for neotest: the root of the Gradle/Maven build.
---@param dir string
---@return string?
function Adapter.root(dir)
  local root = project.root(dir)
  log.debug("root", dir, "->", root)
  return root
end

---Skip ignored directories and production sources (`src/main`).
---@param name string directory name
---@param rel_path string path relative to the root
---@param _root string
---@return boolean
function Adapter.filter_dir(name, rel_path, _root)
  if util.contains(config.options.ignore_dirs, name) then
    return false
  end
  local rel = util.slashes(rel_path)
  local is_main_sources = rel:match("^src/main$") or rel:match("/src/main$")
  return not is_main_sources
end

---A `.kt` file is a test file when it lives in a test source set
---(`src/test`, `src/jvmTest`, `src/integrationTest`, ...) or, outside the
---standard layout, when its name looks like a test (`FooTest.kt`, `FooSpec.kt`).
---@param file_path string
---@return boolean
function Adapter.is_test_file(file_path)
  if not file_path then
    return false
  end
  if config.options.is_test_file then
    return config.options.is_test_file(file_path)
  end
  if not vim.endswith(file_path, ".kt") then
    return false
  end

  local path = util.slashes(file_path)
  local source_set = project.source_set(path)
  if source_set then
    return source_set:lower():match("test") ~= nil
  end

  local name = util.basename(path)
  return name:match("Tests?%.kt$") ~= nil or name:match("Spec%.kt$") ~= nil or name:match("IT%.kt$") ~= nil
end

-- ---------------------------------------------------------------------------
-- 2. Which tests a file contains
-- ---------------------------------------------------------------------------

---@param file_path string
---@return neotest.Tree?
function Adapter.discover_positions(file_path)
  local source = lib.files.read(file_path)
  -- Tree-sitter must run on the main loop, not in an async task.
  nio.scheduler()

  local ok, positions = pcall(discover.parse, file_path, source)
  if not ok then
    log.error("discovery failed for", file_path, positions)
    error(positions, 0)
  end
  if not positions then
    log.warn("no syntax tree for", file_path)
    return nil
  end

  log.debug("discovered", #positions - 1, "top-level classes in", file_path)
  return Tree.from_list(positions, function(pos)
    return pos.id
  end)
end

-- ---------------------------------------------------------------------------
-- 3. The command that runs the tests
-- ---------------------------------------------------------------------------

---`jobstart()` rejects an empty Lua table as `env` (it is not a dictionary),
---so pass nil instead.
---@param env? table<string, string>
---@return table<string, string>?
local function env_or_nil(env)
  if env and next(env) then
    return env
  end
  return nil
end

---@class neotest-kotlin.BackgroundJob
---@field job integer job id
---@field ready nio.control.Future set to true once the output contains the ready text (false if the job exits first)
---@field finished nio.control.Future set to the exit code

---Start a command in the background, writing all its output to `output_file`.
---Used for debugging, where the build has to be running before nvim-dap attaches.
---@param invocation neotest-kotlin.Invocation
---@param output_file string
---@param ready_text string Lua pattern that marks the command as ready
---@return neotest-kotlin.BackgroundJob
local function start_in_background(invocation, output_file, ready_text)
  local finished = nio.control.future()
  local ready = nio.control.future()
  local file = assert(io.open(output_file, "w"))
  -- The ready text can be split across two output chunks, so keep a tail of
  -- recent output to search in.
  local recent_output = ""

  local function on_output(_, lines)
    if not lines then
      return
    end
    local chunk = table.concat(lines, "\n")
    file:write(chunk)
    file:flush()
    recent_output = (recent_output .. chunk):sub(-4096)
    if not ready.is_set() and recent_output:find(ready_text) then
      ready.set(true)
    end
  end

  local function on_exit(_, code)
    file:close()
    if not ready.is_set() then
      ready.set(false)
    end
    finished.set(code)
  end

  nio.scheduler() -- jobstart must run on the main loop
  -- jobstart throws (rather than returning <= 0) when the executable is missing.
  local ok, job = pcall(vim.fn.jobstart, invocation.command, {
    cwd = invocation.root,
    env = env_or_nil(invocation.env),
    on_stdout = on_output,
    on_stderr = on_output,
    on_exit = on_exit,
  })
  log.info("starting", invocation.command, "in", invocation.root, "output:", output_file)

  if not ok or job <= 0 then
    file:close()
    local reason = ok and job or tostring(job)
    error(("neotest-kotlin: failed to start %s: %s"):format(table.concat(invocation.command, " "), reason))
  end
  return { finished = finished, ready = ready, job = job }
end

---Run a libuv function that takes a callback as its last argument, and wait
---for that callback on the main loop. Must be called from an async context.
---@param fn function
---@return any ... the callback's arguments
local function await_uv(fn, ...)
  local result = nio.control.future()
  -- Arguments may contain nil (e.g. getaddrinfo's service), so count them
  -- with select("#") rather than #.
  local count = select("#", ...)
  local args = { ... }
  args[count + 1] = function(...)
    local values = { n = select("#", ...), ... }
    -- resume on the main loop, not in this libuv callback
    vim.schedule(function()
      result.set(values)
    end)
  end
  local ok = pcall(fn, unpack(args, 1, count + 1))
  if not ok then
    return nil
  end
  local values = result.wait()
  return unpack(values, 1, values.n)
end

---Can a TCP connection be made to host:port? The host may be a name such as
---"localhost": libuv connects only to IP addresses, so try each address the
---name resolves to. Must be called from an async context.
---@param host string
---@param port integer
---@return boolean
function Adapter.port_open(host, port)
  local _, addresses = await_uv(vim.uv.getaddrinfo, host, nil, { socktype = "stream" })
  for _, address in ipairs(addresses or {}) do
    local tcp = vim.uv.new_tcp()
    local err = await_uv(tcp.connect, tcp, address.addr, port)
    tcp:close()
    if err == nil then
      return true
    end
  end
  return false
end

---Wait until the test JVM waits for a debugger, the build exits, or the
---configured timeout passes.
---
---The JVM prints "Listening for transport dt_socket" when it starts to wait.
---Gradle shows that line at once, but Maven's Surefire 3 holds it back until
---the test JVM ends. So also check the debug port: a probe connection without
---the debugger handshake is refused by the JVM, which keeps listening. Only
---when nothing listened there before the build, so we don't attach to
---something else.
---@param job neotest-kotlin.BackgroundJob
---@param probe_port boolean
---@return boolean ready
local function wait_for_debugger_port(job, probe_port)
  local dap = config.options.dap
  local ok, ready = pcall(nio.first, {
    function()
      return job.ready.wait()
    end,
    function()
      while not probe_port or not Adapter.port_open(dap.host, dap.port) do
        nio.sleep(500)
      end
      if not job.ready.is_set() then
        job.ready.set(true) -- ready, however it was noticed
      end
      return true
    end,
    function()
      nio.sleep(dap.timeout_ms)
      return false
    end,
  })
  if not ok then
    log.error("waiting for the debuggable test JVM failed:", ready)
    return false
  end
  return ready
end

---Run spec for debugging. We start the build ourselves, with the test JVM
---paused until a debugger attaches, and give neotest an nvim-dap "attach"
---configuration as the strategy.
---@param invocation neotest-kotlin.Invocation
---@return neotest.RunSpec
local function debug_spec(invocation)
  local dap = config.options.dap
  local output_file = util.tempname()
  local port_in_use = Adapter.port_open(dap.host, dap.port)
  if port_in_use then
    log.warn("something already listens on", dap.host .. ":" .. dap.port, "; waiting for the build's output only")
  end
  local job = start_in_background(invocation, output_file, DEBUGGER_READY)

  if wait_for_debugger_port(job, not port_in_use) then
    log.info("test JVM is waiting for a debugger on", dap.host .. ":" .. dap.port)
  else
    pcall(vim.fn.jobstop, job.job)
    notify("neotest-kotlin: the build did not start a debuggable test JVM; see " .. output_file, vim.log.levels.ERROR)
  end

  local attach = vim.tbl_deep_extend("force", {
    type = dap.adapter,
    request = "attach",
    name = "neotest-kotlin: attach to test JVM",
    -- kotlin-debug-adapter reads hostName, java-debug reads host
    hostName = dap.host,
    host = dap.host,
    port = dap.port,
    projectRoot = invocation.root,
    timeout = 30000,
  }, dap.config or {})

  return {
    command = invocation.command,
    cwd = invocation.root,
    env = env_or_nil(invocation.env),
    strategy = attach,
    context = {
      invocation = invocation,
      background = job, -- results() waits for it to finish
      console = output_file,
      started = util.now(),
    },
  }
end

---Run spec for a normal run: neotest runs the command itself.
---@param invocation neotest-kotlin.Invocation
---@return neotest.RunSpec
local function run_spec(invocation)
  return {
    command = invocation.command,
    cwd = invocation.root,
    env = env_or_nil(invocation.env),
    context = {
      invocation = invocation,
      -- reports older than this belong to earlier runs
      started = util.now(),
    },
  }
end

---One run spec per build. A folder can hold several builds (for example a
---Gradle and a Maven project); each one gets its own command.
---@param args neotest.RunArgs
---@return neotest.RunSpec|neotest.RunSpec[]|nil
function Adapter.build_spec(args)
  local tree = args.tree
  if not tree then
    return nil
  end
  local is_debug = args.strategy == "dap"

  local invocations = command.build(tree, { debug = is_debug })
  if #invocations == 0 then
    notify("neotest-kotlin: no Gradle or Maven build found for " .. tree:data().path, vim.log.levels.WARN)
    return nil
  end

  if is_debug and #invocations > 1 then
    -- Every debugged test JVM would listen on the same port: debug one build.
    local message = ("neotest-kotlin: the selection spans %d builds; debugging only the one in %s"):format(
      #invocations,
      invocations[1].root
    )
    notify(message, vim.log.levels.WARN)
    invocations = { invocations[1] }
  end

  local specs = {}
  for _, invocation in ipairs(invocations) do
    if args.extra_args then
      vim.list_extend(invocation.command, args.extra_args)
    end
    if invocation.results_file then
      -- Empty, so no results of an earlier run with the same command are
      -- read. The init script doesn't create it when Gradle reuses its
      -- configuration cache, so create it here.
      local file = io.open(invocation.results_file, "w")
      if file then
        file:close()
      end
    end
    log.info(
      ("run %s (%s)"):format(tree:data().id, is_debug and "debug" or "run"),
      "\n  command:",
      invocation.command,
      "\n  cwd:",
      invocation.root,
      "\n  env:",
      invocation.env
    )
    specs[#specs + 1] = is_debug and debug_spec(invocation) or run_spec(invocation)
  end

  if #specs == 1 then
    return specs[1]
  end
  return specs
end

-- ---------------------------------------------------------------------------
-- 4. Test results after the command ran
-- ---------------------------------------------------------------------------

---Read what the build reported about the tests.
---
---Gradle: the init script writes one JSON line per test to `results_file`.
---build_spec creates that file empty before the build starts, so it is the
---complete answer: an empty file means no test ran (e.g. compilation failed).
---
---Maven (or Gradle without our init script): JUnit XML reports written during
---this run.
---@param invocation neotest-kotlin.Invocation
---@param started? number when the run started (seconds)
---@return neotest-kotlin.Event[]
local function read_reported_events(invocation, started)
  if invocation.results_file and util.exists(invocation.results_file) then
    local events = reports.parse_gradle(lib.files.read(invocation.results_file), invocation.root)
    pcall(os.remove, invocation.results_file)
    log.debug("read", #events, "events from", invocation.results_file)
    return events
  end

  local dirs = vim.list_extend({}, invocation.report_dirs)
  if invocation.report_root then
    -- Whole-build Maven runs: the report folders only exist after the build.
    vim.list_extend(dirs, reports.find_report_dirs(invocation.report_root))
  end
  local events = reports.collect_xml_reports(dirs, started)
  log.debug("read", #events, "events from XML reports in", dirs)
  return events
end

---@param spec neotest.RunSpec
---@param result neotest.StrategyResult
---@param tree neotest.Tree
---@return table<string, neotest.Result>
function Adapter.results(spec, result, tree)
  local context = spec.context or {}
  local invocation = context.invocation
  if not invocation then
    return {}
  end

  local exit_code = result.code
  local console_path = result.output
  if context.background then
    -- Debug runs: we started the build ourselves, so wait for it here.
    exit_code = context.background.finished.wait()
    console_path = context.console
  end
  local console = console_path and lib.files.read(console_path) or ""

  local events = read_reported_events(invocation, context.started)

  -- No test reported and a failed build: most likely a compilation error.
  local build_failed = #events == 0 and exit_code ~= 0
  local files = {}
  for _, file in ipairs(invocation.files) do
    files[file] = true
  end
  local compile_errors
  if build_failed then
    compile_errors = reports.compile_errors(console, files)
    log.warn(
      "build exited with",
      exit_code,
      "before reporting tests; compiler errors:",
      compile_errors,
      "output:",
      console_path
    )
  elseif #events == 0 then
    log.warn("build exited with", exit_code, "but reported no tests; output:", console_path)
  end

  local test_results = results.build(tree, events, {
    build_failed = build_failed,
    compile_errors = compile_errors,
    files = next(files) and files or nil,
    tool = invocation.tool == "gradle" and "Gradle" or "Maven",
  })

  local counts = {}
  for _, test_result in pairs(test_results) do
    counts[test_result.status] = (counts[test_result.status] or 0) + 1
    -- Without output of its own, a test shows the whole build output.
    if console_path then
      test_result.output = test_result.output or console_path
    end
  end
  log.info("results for", tree:data().id, "exit code", exit_code, counts)
  return test_results
end

-- ---------------------------------------------------------------------------
-- Setup: require("neotest-kotlin")(opts) or require("neotest-kotlin").setup(opts)
-- ---------------------------------------------------------------------------

---@param opts? neotest-kotlin.Config
---@return neotest.Adapter
local function setup(opts)
  config.setup(opts)
  project.clear_cache()
  return Adapter
end

Adapter.setup = setup

setmetatable(Adapter, {
  __call = function(_, opts)
    return setup(opts)
  end,
})

return Adapter
