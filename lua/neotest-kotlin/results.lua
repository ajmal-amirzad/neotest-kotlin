---Match the test results reported by Gradle/Maven ("events", see reports.lua)
---to the positions in the neotest tree, and turn them into neotest results.
---
---Steps in `build`:
---  1. For each event, find the class it belongs to, then the test inside it.
---  2. Collect every event per position (a test can get several events, e.g.
---     one per parameterized case).
---  3. Turn the collected events into results.
---  4. Give tests that got no event a result: the failure of a parent
---     container, a build failure, or "skipped".
---  5. Put compiler errors on the file, so they show up as diagnostics.
local log = require("neotest-kotlin.log")
local util = require("neotest-kotlin.util")

local M = {}

-- ---------------------------------------------------------------------------
-- Name matching
-- ---------------------------------------------------------------------------

---@param s string
---@return string
local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

---Keywords Kotest may put in front of a name, followed by a space
---(ShouldSpec on Kotest 6: "context numbers", "should compare").
local KOTEST_PREFIXES =
  { "context", "should", "describe", "it", "expect", "feature", "scenario", "given", "when", "then", "and" }

---The names a reported Kotest block may match in the source. Kotest adds
---prefixes like "Given: ", "It: " or "Scenario: " to some spec styles, or the
---keyword and a space ("should compare"), and WordSpec reports
---`"x" should {}` as "x should".
---@param reported string
---@return string[]
local function kotest_name_variants(reported)
  reported = trim(reported)
  local variants = { reported }
  local without_prefix = reported:match("^%a+:%s+(.*)$")
  if without_prefix then
    variants[#variants + 1] = without_prefix
  end
  local first_word, rest = reported:match("^(%a+) (.+)$")
  if first_word and vim.tbl_contains(KOTEST_PREFIXES, first_word:lower()) then
    variants[#variants + 1] = rest
  end
  for _, variant in ipairs(vim.list_extend({}, variants)) do
    for _, suffix in ipairs({ " should", " when", " With", " with", " When" }) do
      if vim.endswith(variant, suffix) then
        variants[#variants + 1] = variant:sub(1, #variant - #suffix)
      end
    end
  end
  return variants
end

---Does a reported Kotest name belong to this position? Names with string
---templates (`"adds $x"`) are compared with the pattern found by discovery.
---@param reported string
---@param pos neotest-kotlin.Position
---@return boolean
function M.kotest_name_matches(reported, pos)
  local name = pos.name
  local patterns = pos.kt.kotest_patterns
  local pattern = patterns and patterns[#patterns]
  for _, variant in ipairs(kotest_name_variants(reported)) do
    if variant == name or variant:lower() == name:lower() then
      return true
    end
    if pattern and (variant:match(pattern) or variant:lower():match(pattern:lower())) then
      return true
    end
  end
  return false
end

---Method name in a reported JUnit test name: "adds()" -> "adds",
---"param(int)[1]" -> "param", "test[0]" -> "test", and Surefire 2.x's
---"param{int}[1]" -> "param".
---@param reported string
---@return string
function M.method_name(reported)
  local surefire2 = reported:match("^(.-){[^{}]*}%[[^%]]*%]$")
  if surefire2 then
    return trim(surefire2)
  end
  return trim(reported:match("^([^%(%[]*)") or reported)
end

-- ---------------------------------------------------------------------------
-- Finding the position of an event
-- ---------------------------------------------------------------------------

---All class positions by JVM class name. A name can appear more than once
---when several modules of a build have a class with the same name.
---@param tree neotest.Tree
---@return table<string, neotest.Tree[]>
local function index_classes(tree)
  local index = {}
  for _, node in tree:iter_nodes() do
    local pos = node:data()
    if pos.type == "namespace" and pos.kt and pos.kt.kind == "class" then
      index[pos.kt.class] = index[pos.kt.class] or {}
      table.insert(index[pos.kt.class], node)
    end
  end
  return index
end

---Pick the class node for an event. With several same-named classes, prefer
---the one in the module that produced the event.
---@param candidates? neotest.Tree[]
---@param event neotest-kotlin.Event
---@return neotest.Tree?
local function pick_class(candidates, event)
  if not candidates or #candidates == 0 then
    return nil
  end
  if #candidates == 1 or not event.module_dir then
    return candidates[1]
  end
  local project = require("neotest-kotlin.project")
  local inside_module
  for _, node in ipairs(candidates) do
    local path = node:data().path
    local module = project.module_for(path)
    if module and util.slashes(module.dir) == util.slashes(event.module_dir) then
      return node
    end
    if not inside_module and util.is_within(path, event.module_dir) then
      inside_module = node
    end
  end
  return inside_module
end

---The class node for an event, or nil if the class is not in the tree.
---@param classes table<string, neotest.Tree[]>
---@param event neotest-kotlin.Event
---@return neotest.Tree?
local function find_class(classes, event)
  local node = pick_class(classes[event.class], event)
  if node then
    return node
  end
  -- JUnit 4 and some engines report nested classes as Outer.Inner, not Outer$Inner.
  local binary_name = event.class:gsub("%.([%u][%w_]*)$", "$%1")
  node = pick_class(classes[binary_name], event)
  if node then
    return node
  end
  -- Surefire 3.5.4 to 3.5.6 put a Kotest 5 test under its container's name
  -- ("math"): fall back to the class the report file is for.
  if event.report_class and event.report_class ~= event.class then
    return pick_class(classes[event.report_class], event)
  end
  return nil
end

---Of `candidates`, the innermost Kotest block containing the spec-file line
---in the event's stack trace (only failures have one).
---@param candidates neotest.Tree[]
---@param path string spec file
---@param event neotest-kotlin.Event
---@return neotest.Tree?
local function place_by_failure_line(candidates, path, event)
  local line
  for _, err in ipairs(event.errors) do
    line = line or M.error_line(err.stacktrace, path)
  end
  if not line then
    return nil
  end
  local best, best_size
  for _, node in ipairs(candidates) do
    local range = node:data().range
    if range[1] <= line and line <= range[3] then
      local size = range[3] - range[1]
      if not best or size <= best_size then -- inner blocks are smaller
        best, best_size = node, size
      end
    end
  end
  return best
end

---Messages for tests that got no result, by position id: why the build's
---report could not be matched to them.
local UNNAMED = "Kotest 5 tests have no names in Surefire 3.0 to 3.5 reports; use Surefire 3.6 or newer, or Kotest 6"
local AMBIGUOUS = "only the test's own name was reported, and another test has the same name"

---Find the Kotest block for an event by walking down its path of names.
---@param class_node neotest.Tree
---@param event neotest-kotlin.Event
---@param in_run table<string, boolean> ids of the positions that were run
---@return neotest.Tree[] nodes, boolean exact, table<string, string>? unclear ids of tests the
---  event may belong to, with the reason it can't be told
local function match_kotest_event(class_node, event, in_run)
  local names = event.segments
  -- Surefire reports the whole path as one name: "outer/inner/test".
  if event.path_separator and #names == 1 then
    names = vim.split(names[1], event.path_separator, { plain = true })
  end

  local node = class_node
  local matched = 0
  for _, name in ipairs(names) do
    local child_match
    for _, child in ipairs(node:children()) do
      local pos = child:data()
      if pos.kt and pos.kt.kind == "kotest" and M.kotest_name_matches(name, pos) then
        child_match = child
        break
      end
    end
    if not child_match then
      break
    end
    node = child_match
    matched = matched + 1
  end
  if matched > 0 then
    -- Not exact when only a parent matched (e.g. a test created at runtime).
    return { node }, matched == #names
  end

  -- Some runners report only the test's own name: accept it if it is unique.
  local leaf = names[#names]
  local found = {}
  for _, candidate in class_node:iter_nodes() do
    local pos = candidate:data()
    if pos.kt and pos.kt.kind == "kotest" and pos.type == "test" and M.kotest_name_matches(leaf, pos) then
      found[#found + 1] = candidate
    end
  end
  if #found > 1 then
    -- Only the requested tests run, so if just one of the same-named tests
    -- was requested, the result is its.
    local requested = vim.tbl_filter(function(node)
      return in_run[node:data().id] ~= nil
    end, found)
    if #requested == 1 then
      found = requested
    end
  end
  if #found == 1 then
    return found, true
  end
  if #found > 1 then
    -- Several tests have this name. A failure can still be placed by its
    -- stack trace line; otherwise it is one of them, but not a class problem.
    local unclear = {}
    for _, node in ipairs(found) do
      unclear[node:data().id] = AMBIGUOUS
    end
    local placed = place_by_failure_line(found, class_node:data().path, event)
    return placed and { placed } or {}, placed ~= nil, unclear
  end
  return {}, false
end

---Find the test method for an event among the class's direct children
---(nested classes have their own class name, so they are found by class).
---Matches the method name, or the @DisplayName.
---@param class_node neotest.Tree
---@param event neotest-kotlin.Event
---@return neotest.Tree[] nodes, boolean exact
local function match_junit_event(class_node, event)
  for i, name in ipairs(event.segments) do
    local method = M.method_name(name)
    local display_name = event.display_segments[i]
    local found = {}
    for _, child in ipairs(class_node:children()) do
      local kt = child:data().kt
      if kt and kt.kind == "method" then
        local same_method = kt.method == method
        local same_display_name = kt.display_name and (kt.display_name == display_name or kt.display_name == name)
        if same_method or same_display_name then
          found[#found + 1] = child
        end
      end
    end
    if #found > 0 then
      -- Not exact when the event is below the method (a parameterized case).
      return found, i == #event.segments
    end
    if method ~= "" then
      break
    end
  end
  return {}, false
end

---Kotest 5 run by Surefire 3 reports every test with an empty name.
---@param class_node neotest.Tree
---@param event neotest-kotlin.Event
---@return boolean
local function is_unnamed_kotest_event(class_node, event)
  local kt = class_node:data().kt
  return kt.framework == "kotest"
    and kt.spec_style ~= "AnnotationSpec"
    and #event.segments == 1
    and event.segments[1] == ""
end

---For an unnamed Kotest event: the innermost Kotest block that contains the
---line of the spec file in the stack trace. Only failures have one.
---@param class_node neotest.Tree
---@param event neotest-kotlin.Event
---@return neotest.Tree[] nodes, boolean exact, table<string, string> unclear
local function match_by_failure_line(class_node, event)
  local blocks = {}
  for _, node in class_node:iter_nodes() do
    if node:data().kt.kind == "kotest" then
      blocks[#blocks + 1] = node
    end
  end
  local unclear = { [class_node:data().id] = UNNAMED }
  local placed = place_by_failure_line(blocks, class_node:data().path, event)
  if not placed then
    return {}, false, unclear
  end
  return { placed }, placed:data().type == "test", unclear
end

---The positions an event belongs to. `exact` is false when the event is for
---something below the position (e.g. a parameterized case of a test method).
---@param class_node neotest.Tree
---@param event neotest-kotlin.Event
---@param in_run table<string, boolean> ids of the positions that were run
---@return neotest.Tree[] nodes, boolean exact, table<string, string>? unclear see match_kotest_event
local function match_event(class_node, event, in_run)
  if #event.segments == 0 then
    return { class_node }, true -- an event for the class itself
  end
  local kt = class_node:data().kt
  if is_unnamed_kotest_event(class_node, event) then
    return match_by_failure_line(class_node, event)
  end
  if kt.framework == "kotest" and kt.spec_style ~= "AnnotationSpec" then
    return match_kotest_event(class_node, event, in_run)
  end
  return match_junit_event(class_node, event)
end

---Line (0-based) of the first stack frame in `file`, e.g. "(CalcTest.kt:12)".
---@param stacktrace? string
---@param file string
---@return integer?
function M.error_line(stacktrace, file)
  if not stacktrace then
    return nil
  end
  local file_name = util.pattern_escape(util.basename(file))
  local line = stacktrace:match("%(" .. file_name .. ":(%d+)%)")
  return line and (tonumber(line) - 1) or nil
end

-- ---------------------------------------------------------------------------
-- Building results
-- ---------------------------------------------------------------------------

---Everything reported for one position.
---@class neotest-kotlin.Collected
---@field statuses table<string, boolean> set of reported statuses
---@field errors neotest.Error[]
---@field output string[] one text block per event

---failed > passed > skipped
---@param statuses table<string, boolean>
---@return "passed"|"failed"|"skipped"
local function overall_status(statuses)
  if statuses.failed then
    return "failed"
  elseif statuses.passed then
    return "passed"
  end
  return "skipped"
end

---Add an event to what was collected for a position.
---@param collected table<string, neotest-kotlin.Collected>
---@param node neotest.Tree
---@param event neotest-kotlin.Event
---@param name_errors boolean prefix error messages with the reported name
---  (when the event is for something below the position, e.g. "[2] 5: expected...")
local function collect(collected, node, event, name_errors)
  local pos = node:data()
  local entry = collected[pos.id]
  if not entry then
    entry = { statuses = {}, errors = {}, output = {} }
    collected[pos.id] = entry
  end
  entry.statuses[event.status] = true

  for _, err in ipairs(event.errors) do
    local message = err.message
    if name_errors and #event.display_segments > 0 then
      message = event.display_segments[#event.display_segments] .. ": " .. message
    end
    entry.errors[#entry.errors + 1] = {
      message = message,
      line = M.error_line(err.stacktrace, pos.path) or (pos.range and pos.range[1]),
    }
  end

  local label = table.concat(vim.list_extend({ event.class }, event.display_segments), " > ")
  local block = { ("== %s [%s]"):format(label, event.status:upper()) }
  if event.output and event.output ~= "" then
    block[#block + 1] = event.output
  end
  for _, err in ipairs(event.errors) do
    block[#block + 1] = err.stacktrace or err.message
  end
  entry.output[#entry.output + 1] = table.concat(block, "\n")
end

---Steps 1 and 2: collect the events per position.
---@param tree neotest.Tree
---@param events neotest-kotlin.Event[]
---@return table<string, neotest-kotlin.Collected> collected
---@return table<string, string> unclear ids of positions whose result can't be told, with the reason
local function collect_events(tree, events)
  -- Search the whole file/folder tree: the run tree may be a single test,
  -- but its class is needed to find it.
  local classes = index_classes(tree:root())
  local collected, unclear = {}, {}
  local in_run = {}
  for _, node in tree:iter_nodes() do
    in_run[node:data().id] = true
  end

  for _, event in ipairs(events) do
    local class_node = find_class(classes, event)
    if not class_node then
      log.debug("event for a class not in the tree:", event.class, event.segments, event.status)
    else
      local nodes, exact, event_unclear = match_event(class_node, event, in_run)
      for id, reason in pairs(event_unclear or {}) do
        unclear[id] = reason
      end
      if #nodes == 0 then
        log.debug("event matched no test of", event.class, ":", event.segments, event.status)
        -- A class level problem (e.g. initializationError, @BeforeAll failure).
        -- An event that is known to belong to some test of the class (no name,
        -- or a name shared by several tests) is not: don't blame the class.
        if event.status == "failed" and not event_unclear then
          collect(collected, class_node, event, true)
        end
      else
        for _, node in ipairs(nodes) do
          if event.suite then
            -- Containers: only failures and skips matter (they are passed
            -- on to their tests); a passed container adds nothing.
            if event.status ~= "passed" and (#event.errors > 0 or event.status == "skipped") then
              collect(collected, node, event, true)
            end
          elseif node:data().type == "test" or exact or #event.errors > 0 then
            collect(collected, node, event, not exact)
          end
        end
      end
    end
  end
  return collected, unclear
end

---Step 3: results for the collected positions that are part of this run.
---@param tree neotest.Tree
---@param collected table<string, neotest-kotlin.Collected>
---@return table<string, neotest.Result> results
---@return table<string, neotest.Result> failed_containers failed/skipped namespaces, passed on to their tests
local function results_from_collected(tree, collected)
  local in_run = {}
  for _, node in tree:iter_nodes() do
    in_run[node:data().id] = node
  end

  local results, failed_containers = {}, {}
  for id, entry in pairs(collected) do
    local node = in_run[id]
    if node then
      local pos = node:data()
      local result = { status = overall_status(entry.statuses), errors = entry.errors }
      if #entry.errors > 0 then
        local messages = {}
        for _, err in ipairs(entry.errors) do
          messages[#messages + 1] = err.message
        end
        result.short = table.concat(messages, "\n")
      end
      if pos.type == "test" and #entry.output > 0 then
        local output_file = util.tempname()
        util.write(output_file, table.concat(entry.output, "\n\n") .. "\n")
        result.output = output_file
      end
      results[id] = result
      if pos.type ~= "test" and result.status ~= "passed" then
        failed_containers[id] = result
      end
    end
  end
  return results, failed_containers
end

---The closest parent with a failed/skipped result, if any.
---@param node neotest.Tree
---@param failed_containers table<string, neotest.Result>
---@return neotest.Result?
local function failed_parent(node, failed_containers)
  for parent in node:iter_parents() do
    local result = failed_containers[parent:data().id]
    if result then
      return result
    end
  end
  return nil
end

---Why a test got no result, if known: for the test itself or its class.
---@param node neotest.Tree
---@param unclear table<string, string>
---@return string?
local function unclear_reason(node, unclear)
  if unclear[node:data().id] then
    return unclear[node:data().id]
  end
  for parent in node:iter_parents() do
    if unclear[parent:data().id] then
      return unclear[parent:data().id]
    end
  end
  return nil
end

---Build neotest results for `tree` from the reported events.
---@param tree neotest.Tree the run tree (a part of the full file/folder tree)
---@param events neotest-kotlin.Event[]
---@param opts {build_failed: boolean, compile_errors?: table, tool: string, files?: table<string, boolean>}
---  build_failed: the build failed before reporting any test
---  compile_errors: compiler errors per file (from reports.compile_errors)
---  tool: "Gradle" or "Maven", for messages
---  files: the files this build ran; tests in other files are left alone
---@return table<string, neotest.Result>
function M.build(tree, events, opts)
  local collected, unclear = collect_events(tree, events)
  local results, failed_containers = results_from_collected(tree, collected)

  -- Step 4: tests in the run without a result of their own. When a run spans
  -- several builds, each build only answers for its own files.
  for _, node in tree:iter_nodes() do
    local pos = node:data()
    local in_this_build = not opts.files or opts.files[pos.path]
    if pos.type == "test" and not results[pos.id] and in_this_build then
      local parent = failed_parent(node, failed_containers)
      if parent then
        results[pos.id] = {
          status = parent.status,
          errors = parent.status == "failed" and parent.errors or nil,
          short = parent.short,
        }
      elseif opts.build_failed then
        -- The compiler errors themselves go on the file (step 5), so they are
        -- not shown once per test.
        local file_errors = opts.compile_errors and opts.compile_errors[pos.path]
        results[pos.id] = {
          status = "failed",
          errors = {},
          short = file_errors and ("Compilation failed: " .. file_errors[1].message)
            or ("The %s build failed before running tests; see output."):format(opts.tool),
        }
      else
        log.debug("not reported:", pos.id)
        local reason = unclear_reason(node, unclear) or "disabled, filtered out or not recognised as a test"
        results[pos.id] = {
          status = "skipped",
          short = ("Not reported by %s (%s)."):format(opts.tool, reason),
        }
      end
    end
  end

  -- Step 5: compiler errors as diagnostics on the file.
  if opts.build_failed and opts.compile_errors then
    for _, node in tree:iter_nodes() do
      local pos = node:data()
      local file_errors = opts.compile_errors[pos.path]
      if pos.type == "file" and file_errors then
        results[pos.id] = { status = "failed", errors = vim.deepcopy(file_errors), short = "Compilation failed" }
      end
    end
  end

  return results
end

return M
