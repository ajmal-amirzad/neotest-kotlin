---Read what a build reported and turn it into a common list of "events".
---
---Sources:
---  * Gradle: JSON lines written by our init script (one line per test or
---    container, with its parent chain), see scripts/neotest-kotlin.init.gradle.
---  * Maven (and Gradle without the init script): JUnit XML report files.
---  * Compiler errors: parsed from the build's console output.
local log = require("neotest-kotlin.log")
local util = require("neotest-kotlin.util")

local M = {}

---@class neotest-kotlin.Error
---@field message string
---@field stacktrace? string

---One reported result: a test, or a container (class, Kotest block, ...).
---@class neotest-kotlin.Event
---@field class string JVM class name the event belongs to
---@field segments string[] names below the class: method, Kotest path or parameterized case
---@field display_segments string[] display names for `segments` (often the same)
---@field status "passed"|"failed"|"skipped"
---@field errors neotest-kotlin.Error[]
---@field output? string what the test printed
---@field suite boolean true for containers
---@field path_separator? string Maven: nested names arrive as one name joined with this ("/")
---@field module_dir? string folder of the module that ran it (tells same-named classes apart)
---@field report_class? string Maven: the class the report file is for (<testsuite name>)

-- ---------------------------------------------------------------------------
-- Gradle (JSON lines from the init script)
-- ---------------------------------------------------------------------------

local GRADLE_STATUS = { SUCCESS = "passed", FAILURE = "failed", SKIPPED = "skipped" }

---JSON null decodes to vim.NIL; treat it like nil.
---@param value any
---@return any
local function non_null(value)
  if value == vim.NIL then
    return nil
  end
  return value
end

---Is this descriptor the suite of a test class? Gradle names those after the
---class itself.
---@param descriptor table
---@return boolean
local function is_class_suite(descriptor)
  return non_null(descriptor.className) ~= nil and descriptor.name == descriptor.className
end

---Folder of the Gradle project that owns a task: ":a:b:test" -> <root>/a/b.
---@param root? string
---@param task? string
---@return string?
local function gradle_module_dir(root, task)
  if not root or type(task) ~= "string" then
    return nil
  end
  local project_path = task:match("^(.*):[^:]*$") or ""
  if project_path == "" then
    return root
  end
  return util.join(root, (project_path:gsub("^:", ""):gsub(":", util.sep)))
end

---Convert one JSON object written by the init script.
---
---The object has the test's own descriptor plus its parents, from the outside
---in: [Gradle Test Run] > [Gradle Test Executor] > [class] > [kotest blocks /
---method] > [this]. The innermost class suite decides the class; everything
---below it becomes `segments`.
---@param e table decoded JSON
---@param root? string build root, to find the module of the event
---@return neotest-kotlin.Event? nil for Gradle's own wrapper suites
function M.gradle_event(e, root)
  local chain = vim.list_extend({}, e.parents or {})
  chain[#chain + 1] = { name = e.name, className = e.className, displayName = e.displayName }

  local class_index
  for i = #chain, 1, -1 do
    if is_class_suite(chain[i]) then
      class_index = i
      break
    end
  end

  local class, segments, display_names = nil, {}, {}
  if class_index then
    class = chain[class_index].className
    for i = class_index + 1, #chain do
      segments[#segments + 1] = chain[i].name
      display_names[#display_names + 1] = non_null(chain[i].displayName) or chain[i].name
    end
  elseif non_null(e.className) then
    -- No class suite in the chain (e.g. JUnit 4): the test names its class.
    class = e.className
    segments = { e.name }
    display_names = { non_null(e.displayName) or e.name }
  else
    return nil -- "Gradle Test Executor 1" and similar
  end

  local errors = {}
  for _, err in ipairs(e.errors or {}) do
    errors[#errors + 1] = { message = err.message or "", stacktrace = err.stackTrace }
  end

  return {
    class = class,
    segments = segments,
    display_segments = display_names,
    status = GRADLE_STATUS[e.result] or "skipped",
    errors = errors,
    output = non_null(e.output),
    suite = e.kind == "suite",
    module_dir = gradle_module_dir(root, e.task),
  }
end

---Parse the file written by the init script.
---@param content string
---@param root? string build root
---@return neotest-kotlin.Event[]
function M.parse_gradle(content, root)
  local events = {}
  for line in content:gmatch("[^\n]+") do
    local ok, decoded = pcall(vim.json.decode, line)
    if ok and type(decoded) == "table" then
      local event = M.gradle_event(decoded, root)
      if event then
        events[#events + 1] = event
      end
    else
      log.warn("ignoring a line of the Gradle results file that is not JSON:", line)
    end
  end
  return events
end

-- ---------------------------------------------------------------------------
-- JUnit XML reports
--
-- A small reader for the report format, enough for <testcase> elements and
-- their <failure>, <error>, <skipped>, <system-out> and <system-err> children.
-- Stack traces and output often sit in CDATA sections, which may contain
-- anything (even text that looks like a closing tag).
-- ---------------------------------------------------------------------------

local XML_ENTITIES = { lt = "<", gt = ">", amp = "&", quot = '"', apos = "'" }

---Decode `&lt;`, `&#65;`, `&#x41;` and friends.
---@param s string
---@return string
local function decode_entities(s)
  return (
    s:gsub("&(#?x?)(%w+);", function(kind, value)
      if kind == "#" then
        return vim.fn.nr2char(tonumber(value) or 63)
      elseif kind == "#x" then
        return vim.fn.nr2char(tonumber(value, 16) or 63)
      end
      return XML_ENTITIES[value] or ("&" .. kind .. value .. ";")
    end)
  )
end

---Attributes of a start tag (single or double quoted).
---@param tag string
---@return table<string, string>
local function attributes(tag)
  local attrs = {}
  for key, value in tag:gmatch('([%w_:%-]+)%s*=%s*"([^"]*)"') do
    attrs[key] = decode_entities(value)
  end
  for key, value in tag:gmatch("([%w_:%-]+)%s*=%s*'([^']*)'") do
    attrs[key] = decode_entities(value)
  end
  return attrs
end

---Text inside an element: entities decoded, CDATA sections taken as they are.
---@param body string
---@return string
local function element_text(body)
  local parts = {}
  local pos = 1
  while true do
    local cdata_start, cdata_open_end = body:find("<!%[CDATA%[", pos)
    if not cdata_start then
      parts[#parts + 1] = decode_entities(body:sub(pos))
      break
    end
    parts[#parts + 1] = decode_entities(body:sub(pos, cdata_start - 1))
    local cdata_end = body:find("]]>", cdata_open_end + 1, true)
    if not cdata_end then -- unterminated: take the rest
      parts[#parts + 1] = body:sub(cdata_open_end + 1)
      break
    end
    parts[#parts + 1] = body:sub(cdata_open_end + 1, cdata_end - 1)
    pos = cdata_end + 3
  end
  return table.concat(parts)
end

---Position of the `>` that ends a start tag, skipping `>` inside quoted
---attribute values.
---@param body string
---@param from integer
---@return integer
local function start_tag_end(body, from)
  local i = from
  local quote
  while i <= #body do
    local c = body:sub(i, i)
    if quote then
      if c == quote then
        quote = nil
      end
    elseif c == '"' or c == "'" then
      quote = c
    elseif c == ">" then
      break
    end
    i = i + 1
  end
  return i
end

---Position of `</name>` after `from`, ignoring look-alikes inside CDATA.
---@param body string
---@param name string
---@param from integer
---@return integer? start, integer? finish
local function closing_tag(body, name, from)
  local close_tag = "</" .. name .. ">"
  local close_start, close_end = body:find(close_tag, from, true)
  local search_from = from
  while close_start do
    local cdata = body:find("<![CDATA[", search_from, true)
    if not cdata or cdata > close_start then
      break -- no CDATA before the closing tag: it's real
    end
    local cdata_end = body:find("]]>", cdata, true)
    if not cdata_end then
      break
    end
    search_from = cdata_end + 3
    if close_start < search_from then
      -- that closing tag was inside the CDATA: look again after it
      close_start, close_end = body:find(close_tag, search_from, true)
    end
  end
  return close_start, close_end
end

---Elements called `name` in `body` (not nested in each other).
---@param body string
---@param name string
---@return {attrs: table<string,string>, body: string}[]
local function elements(body, name)
  local found = {}
  local pos = 1
  while true do
    local tag_start, after_name = body:find("<" .. util.pattern_escape(name) .. "[%s/>]", pos)
    if not tag_start then
      break
    end
    local tag_end = start_tag_end(body, after_name)
    local tag = body:sub(tag_start, tag_end)
    local attrs = attributes(tag)

    if tag:sub(-2) == "/>" then -- <name ... />
      found[#found + 1] = { attrs = attrs, body = "" }
      pos = tag_end + 1
    else
      local close_start, close_end = closing_tag(body, name, tag_end + 1)
      if not close_start then -- truncated report: take the rest
        found[#found + 1] = { attrs = attrs, body = body:sub(tag_end + 1) }
        break
      end
      found[#found + 1] = { attrs = attrs, body = body:sub(tag_end + 1, close_start - 1) }
      pos = close_end + 1
    end
  end
  return found
end

---Parse a JUnit XML report (Surefire, Failsafe or Gradle).
---
---Surefire reports nested Kotest tests as one name joined with "/"
---("outer/inner/test"), hence `path_separator`.
---@param content string
---@param module_dir? string
---@return neotest-kotlin.Event[]
function M.parse_junit_xml(content, module_dir)
  local events = {}
  -- The class the report file is for. Surefire 3.5.4 to 3.5.6 report Kotest 5
  -- tests under their container's name ("math") instead of the spec class, so
  -- results fall back to this one (see results.lua find_class).
  local suite_tag = content:match("<testsuite[%s>][^>]*>")
  local report_class = suite_tag and attributes(suite_tag).name or nil
  for _, testcase in ipairs(elements(content, "testcase")) do
    local name = testcase.attrs.name or ""
    local status = "passed"

    local errors = {}
    for _, kind in ipairs({ "failure", "error" }) do
      for _, problem in ipairs(elements(testcase.body, kind)) do
        status = "failed"
        local stacktrace = element_text(problem.body)
        errors[#errors + 1] = {
          message = problem.attrs.message or (stacktrace:match("^[^\n]*") or ""),
          stacktrace = stacktrace ~= "" and stacktrace or nil,
        }
      end
    end
    if status == "passed" and #elements(testcase.body, "skipped") > 0 then
      status = "skipped"
    end

    local output = {}
    for _, kind in ipairs({ "system-out", "system-err" }) do
      for _, el in ipairs(elements(testcase.body, kind)) do
        local text = element_text(el.body)
        if text:match("%S") then
          output[#output + 1] = text
        end
      end
    end

    events[#events + 1] = {
      class = testcase.attrs.classname or testcase.attrs.class or "",
      segments = { name },
      display_segments = { name },
      status = status,
      errors = errors,
      output = #output > 0 and table.concat(output, "\n") or nil,
      suite = false,
      path_separator = "/",
      module_dir = module_dir,
      report_class = report_class,
    }
  end
  return events
end

---Surefire/Failsafe report folders below `root`.
---@param root string
---@return string[]
function M.find_report_dirs(root)
  -- In parentheses: newer Neovim versions return a second value.
  return (
    vim.fs.find(function(name)
      return name == "surefire-reports" or name == "failsafe-reports"
    end, { path = root, type = "directory", limit = math.huge })
  )
end

---Events from the `TEST-*.xml` reports in `dirs`, skipping files from earlier
---runs (modified before `since`).
---@param dirs string[]
---@param since? number seconds, as returned by util.now()
---@return neotest-kotlin.Event[]
function M.collect_xml_reports(dirs, since)
  local events = {}
  for _, dir in ipairs(dirs) do
    if util.is_dir(dir) then
      -- <module>/target/surefire-reports or <module>/build/test-results/<task>
      local module_dir = dir:match("^(.*)[/\\]target[/\\][^/\\]+$")
        or dir:match("^(.*)[/\\]build[/\\]test%-results[/\\][^/\\]+$")
      for name, type in vim.fs.dir(dir) do
        local file = util.join(dir, name)
        local is_report = type == "file" and name:match("^TEST%-.*%.xml$")
        if is_report and (not since or util.modified_since(file, since)) then
          log.trace("reading report", file)
          local content = util.read(file)
          if content then
            vim.list_extend(events, M.parse_junit_xml(content, module_dir))
          end
        end
      end
    end
  end
  return events
end

-- ---------------------------------------------------------------------------
-- Compiler errors
-- ---------------------------------------------------------------------------

---Line formats of Kotlin compiler errors:
---  Gradle / kotlinc:          e: file:///a/B.kt:12:5 message
---  kotlin-maven-plugin:       [ERROR] file:///a/B.kt:[12,5] message
---  older kotlin-maven-plugin: [ERROR] /a/B.kt: (12, 5): message
local COMPILE_ERROR_PATTERNS = {
  "([/\\]?[^%s:]*%.kts?):(%d+):%d+%s*[%-:]?%s*(.*)$",
  "([/\\]?[^%s:]*%.kts?):%[(%d+),%s*%d+%]%s*(.*)$",
  "([/\\]?[^%s:]*%.kts?):%s*%((%d+),%s*%d+%):%s*(.*)$",
}

---@param line string
---@return string? path, string? line_number, string? message
local function parse_compile_error(line)
  for _, pattern in ipairs(COMPILE_ERROR_PATTERNS) do
    local path, line_number, message = line:match(pattern)
    if path then
      -- `file:///a/B.kt` is matched as `///a/B.kt` (the pattern stops at ':')
      path = util.slashes((path:gsub("^file://", ""):gsub("^/+", "/")))
      return path, line_number, message
    end
  end
  return nil
end

---Compiler errors in the build output for the given files.
---@param output string build console output
---@param files table<string, boolean> set of file paths
---@return table<string, {line: integer, message: string}[]> errors per file (0-based lines)
function M.compile_errors(output, files)
  -- Compilers print resolved paths, but neotest may know a file by a
  -- symlinked path (e.g. macOS /tmp -> /private/tmp): compare both forms.
  local paths_of = {}
  for file in pairs(files) do
    local real = vim.uv.fs_realpath(file)
    paths_of[file] = util.uniq({ util.slashes(file), util.slashes(real or file) })
  end

  local errors = {}
  for raw_line in output:gmatch("[^\r\n]+") do
    local line = raw_line:gsub("\27%[[%d;]*m", "") -- strip terminal colours
    local looks_like_error = line:match("^%s*e:") or line:match("ERROR") or line:match("error:")
    local path, line_number, message
    if looks_like_error then
      path, line_number, message = parse_compile_error(line)
    end
    if path then
      for file, paths in pairs(paths_of) do
        for _, candidate in ipairs(paths) do
          -- The reported path may be relative: compare the end of the path.
          if candidate == path or vim.endswith(candidate, path) then
            errors[file] = errors[file] or {}
            table.insert(errors[file], { line = tonumber(line_number) - 1, message = message })
            break
          end
        end
      end
    end
  end
  return errors
end

return M
