---Find the tests in a Kotlin file, using the tree-sitter `kotlin` parser.
---
---Finds:
---  * Test methods: `@Test` (JUnit 4, JUnit 5/6, kotlin.test) and the other
---    JUnit test annotations (`@ParameterizedTest`, `@RepeatedTest`, ...),
---    including `@Nested` inner classes and names in backticks.
---  * Kotest specs of every style, with tests written in the constructor
---    lambda (`class X : FunSpec({ ... })`) or in `init { }` blocks, nested
---    to any depth.
---
---The result is a nested list for neotest's `Tree.from_list`:
---  { file, { class, { test }, { namespace, { test }, ... } }, ... }
---Each position carries a `kt` table with what command.lua and results.lua
---need (see neotest-kotlin.PositionMeta).
---
---The code walks the syntax tree by node type instead of using tree-sitter
---queries: a query fails as a whole if the installed Kotlin grammar does not
---know one of its node names, and grammar versions differ.
local config = require("neotest-kotlin.config")
local util = require("neotest-kotlin.util")

local M = {}

-- Node types that hold a name. Different grammar versions use different ones.
local IDENTIFIER = { simple_identifier = true, identifier = true }
local TYPE_IDENTIFIER = { type_identifier = true, simple_identifier = true, identifier = true }
local STRING_LITERAL = { string_literal = true, multiline_string_literal = true, line_string_literal = true }

---Annotations that mark a function as a test (by simple name, so renamed
---imports are resolved first). More can be added with `test_annotations`.
local TEST_ANNOTATIONS = {
  Test = true, -- JUnit 4/5/6, kotlin.test, Kotest AnnotationSpec
  ParameterizedTest = true,
  RepeatedTest = true,
  TestFactory = true,
  TestTemplate = true,
  CartesianTest = true, -- junit-pioneer
  ParameterizedClassTest = true,
  Property = true, -- jqwik
  Example = true, -- jqwik
}

---Kotest spec classes (by simple name).
M.KOTEST_SPECS = {
  FunSpec = true,
  DescribeSpec = true,
  BehaviorSpec = true,
  StringSpec = true,
  FreeSpec = true,
  WordSpec = true,
  ShouldSpec = true,
  ExpectSpec = true,
  FeatureSpec = true,
  AnnotationSpec = true,
}

---Kotest functions that declare a test or container: `test("name") { }`.
---Each also exists with an `x` prefix (disabled) and an `f` prefix (focused):
---`xtest`, `ftest`, `xGiven`, ...
local KOTEST_CALLS = {}
for _, name in ipairs({
  "test",
  "context",
  "describe",
  "it",
  "should",
  "expect",
  "feature",
  "scenario",
  "given",
  "when",
  "then",
  "and",
  "Given",
  "When",
  "Then",
  "And",
  "Context",
  "Describe",
  "Feature",
  "Scenario",
}) do
  local capitalized = name:sub(1, 1):upper() .. name:sub(2)
  KOTEST_CALLS[name] = true
  KOTEST_CALLS["x" .. name] = true
  KOTEST_CALLS["f" .. name] = true
  KOTEST_CALLS["x" .. capitalized] = true
  KOTEST_CALLS["f" .. capitalized] = true
end

---WordSpec containers are infix calls: `"name" should { }`.
local KOTEST_INFIX = { should = true, When = true, ["when"] = true, With = true, with = true }

-- ---------------------------------------------------------------------------
-- Syntax tree helpers
-- ---------------------------------------------------------------------------

---@param node TSNode
---@param src string
---@return string
local function text(node, src)
  return vim.treesitter.get_node_text(node, src)
end

---@param node TSNode
---@return TSNode[]
local function named_children(node)
  local children = {}
  for i = 0, node:named_child_count() - 1 do
    children[#children + 1] = node:named_child(i)
  end
  return children
end

---The first named child of one of the given types.
---@param node TSNode
---@param types table<string, boolean>|string
---@return TSNode?
local function child_of_type(node, types)
  if type(types) == "string" then
    types = { [types] = true }
  end
  for i = 0, node:named_child_count() - 1 do
    local child = node:named_child(i)
    if types[child:type()] then
      return child
    end
  end
end

---@param node TSNode
---@return Range4
local function range(node)
  local start_row, start_col, end_row, end_col = node:range()
  return { start_row, start_col, end_row, end_col }
end

---@param name string
---@return string
local function strip_backticks(name)
  return (name:gsub("^`(.*)`$", "%1"))
end

---@param node TSNode
---@return boolean
local function is_string(node)
  return STRING_LITERAL[node:type()] == true
end

-- ---------------------------------------------------------------------------
-- String literals
-- ---------------------------------------------------------------------------

local ESCAPES = { n = "\n", t = "\t", r = "\r", b = "\b", ["$"] = "$", ['"'] = '"', ["'"] = "'", ["\\"] = "\\" }

---@class neotest-kotlin.KotlinString
---@field value string the text, with escapes decoded and templates kept as written ("adds $x")
---@field pattern? string only for strings with templates: a Lua pattern that matches the
---  name Kotest reports at runtime ("adds $x" -> "^adds .-$")

---Decode a backslash escape at `body[i]`.
---@param body string
---@param i integer position of the backslash
---@return string decoded, integer next position
local function decode_escape(body, i)
  local kind = body:sub(i + 1, i + 1)
  if kind == "u" then -- \u00e9
    local code = tonumber(body:sub(i + 2, i + 5), 16)
    return code and vim.fn.nr2char(code) or "", i + 6
  end
  return ESCAPES[kind] or kind, i + 2
end

---End position of a `${ ... }` template starting at `body[i]` (the `$`),
---allowing nested braces.
---@param body string
---@param i integer
---@return integer position of the closing brace
local function template_end(body, i)
  local depth = 0
  local j = i + 1
  while j <= #body do
    local c = body:sub(j, j)
    if c == "{" then
      depth = depth + 1
    elseif c == "}" then
      depth = depth - 1
      if depth == 0 then
        break
      end
    end
    j = j + 1
  end
  return j
end

---Decode a Kotlin string literal (`"..."` or `"""..."""`).
---@param node TSNode a string literal node
---@param src string
---@return neotest-kotlin.KotlinString?
function M.string_value(node, src)
  local raw = text(node, src)
  local body = raw:match('^"""(.*)"""$') or raw:match('^"(.*)"$')
  if not body then
    return nil
  end
  local is_raw_string = raw:sub(1, 3) == '"""' -- no escapes in """ strings

  local value, pattern = {}, {}
  local has_template = false
  local i = 1
  while i <= #body do
    local c = body:sub(i, i)
    local next_char = body:sub(i + 1, i + 1)
    if c == "\\" and not is_raw_string then
      local decoded
      decoded, i = decode_escape(body, i)
      value[#value + 1] = decoded
      pattern[#pattern + 1] = util.pattern_escape(decoded)
    elseif c == "$" and next_char == "{" then -- ${expression}
      local j = template_end(body, i)
      value[#value + 1] = body:sub(i, j)
      pattern[#pattern + 1] = ".-"
      has_template = true
      i = j + 1
    elseif c == "$" and next_char:match("[%a_]") then -- $name
      local name = body:match("^[%w_]+", i + 1)
      value[#value + 1] = "$" .. name
      pattern[#pattern + 1] = ".-"
      has_template = true
      i = i + 1 + #name
    else
      value[#value + 1] = c
      pattern[#pattern + 1] = util.pattern_escape(c)
      i = i + 1
    end
  end

  return {
    value = table.concat(value),
    pattern = has_template and ("^" .. table.concat(pattern) .. "$") or nil,
  }
end

-- ---------------------------------------------------------------------------
-- Package, imports and annotations
-- ---------------------------------------------------------------------------

---@class neotest-kotlin.FileInfo
---@field package string
---@field imports table<string, string> simple name or alias -> fully qualified name

---The package and the imports of a file.
---@param root TSNode
---@param src string
---@return neotest-kotlin.FileInfo
local function file_info(root, src)
  local info = { package = "", imports = {} }

  local function add_import(node)
    local import = text(node, src):gsub("^%s*import%s+", ""):gsub("%s*;?%s*$", "")
    local path = import:match("^([%w_%.`]+)")
    if not path or import:match("^[%w_%.`]+%.%*") then
      return -- star imports name no single type
    end
    path = path:gsub("`", "")
    local alias = import:match("%sas%s+([%w_`]+)")
    local simple_name = alias and alias:gsub("`", "") or path:match("([%w_]+)$")
    info.imports[simple_name] = path
  end

  for _, child in ipairs(named_children(root)) do
    local child_type = child:type()
    if child_type == "package_header" then
      info.package = text(child, src):gsub("^%s*package%s+", ""):gsub("[%s;`]", "")
    elseif child_type == "import_list" then
      for _, import in ipairs(named_children(child)) do
        if import:type() == "import_header" then
          add_import(import)
        end
      end
    elseif child_type == "import_header" then
      add_import(child)
    end
  end
  return info
end

---A type name as written in the source, resolved through the imports.
---`JTest` with `import org.junit.jupiter.api.Test as JTest` gives
---("org.junit.jupiter.api.Test", "Test").
---@param name string
---@param info neotest-kotlin.FileInfo
---@return string fqn, string simple_name
local function resolve(name, info)
  name = name:gsub("%b<>", ""):gsub("[%s`?]", "") -- drop generics, backticks, `?`
  if name:find("%.") then
    -- Qualified: resolve the first part (`Outer.Inner` with Outer imported).
    local first = name:match("^([^%.]+)")
    if info.imports[first] then
      name = info.imports[first] .. name:sub(#first + 1)
    end
    return name, name:match("([^%.]+)$")
  end
  local fqn = info.imports[name] or name
  return fqn, fqn:match("([^%.]+)$") or name
end

---@class neotest-kotlin.Annotation
---@field name string simple name (renamed imports resolved)
---@field fqn string
---@field node TSNode the annotation (with its arguments)

---Annotations of a declaration.
---@param decl TSNode
---@param src string
---@param info neotest-kotlin.FileInfo
---@return neotest-kotlin.Annotation[]
local function annotations(decl, src, info)
  local found = {}

  -- One annotation node can hold several annotations: `@[Tag("x") Test]`.
  local function add(annotation)
    for _, child in ipairs(named_children(annotation)) do
      local user_type, node
      if child:type() == "user_type" then -- @Test
        user_type, node = child, child
      elseif child:type() == "constructor_invocation" then -- @DisplayName("x")
        user_type, node = child_of_type(child, "user_type"), child
      end
      if user_type then
        local fqn, simple_name = resolve(text(user_type, src), info)
        found[#found + 1] = { name = simple_name, fqn = fqn, node = node }
      end
    end
  end

  for _, child in ipairs(named_children(decl)) do
    if child:type() == "modifiers" then
      for _, modifier in ipairs(named_children(child)) do
        if modifier:type() == "annotation" then
          add(modifier)
        end
      end
    elseif child:type() == "annotation" then
      add(child)
    end
  end
  return found
end

---First string argument of an annotation: `@DisplayName("x")` -> "x".
---@param annotation TSNode
---@param src string
---@return string?
local function annotation_string_arg(annotation, src)
  if is_string(annotation) then
    local value = M.string_value(annotation, src)
    return value and value.value
  end
  for _, child in ipairs(named_children(annotation)) do
    local found = annotation_string_arg(child, src)
    if found then
      return found
    end
  end
  return nil
end

---@param annotation_list neotest-kotlin.Annotation[]
---@param src string
---@return string?
local function display_name_of(annotation_list, src)
  for _, annotation in ipairs(annotation_list) do
    if annotation.name == "DisplayName" then
      return annotation_string_arg(annotation.node, src)
    end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Classes
-- ---------------------------------------------------------------------------

---Does the declaration have a modifier keyword (abstract, inner, ...)?
---@param decl TSNode
---@param src string
---@param keyword string
---@return boolean
local function has_modifier(decl, src, keyword)
  local modifiers = child_of_type(decl, "modifiers")
  if not modifiers then
    return false
  end
  for _, modifier in ipairs(named_children(modifiers)) do
    if modifier:type() ~= "annotation" and text(modifier, src) == keyword then
      return true
    end
  end
  return false
end

---Interfaces are class_declaration nodes too; tell them apart by keyword.
---@param decl TSNode class_declaration
---@param src string
---@return boolean
local function is_interface(decl, src)
  for i = 0, decl:child_count() - 1 do
    local child = decl:child(i)
    if not child:named() and child:type() == "interface" then
      return true
    end
    if child:named() and TYPE_IDENTIFIER[child:type()] then
      break -- reached the name: no `interface` keyword before it
    end
  end
  -- Some grammar versions have no separate keyword node.
  return text(decl, src):match("^[^{(]-%f[%w]interface%f[%W]") ~= nil
end

---@class neotest-kotlin.Supertype
---@field name string simple name
---@field fqn string
---@field node TSNode the whole supertype entry, e.g. `FunSpec({ ... })`

---The supertypes after `:` in a class declaration.
---@param decl TSNode
---@param src string
---@param info neotest-kotlin.FileInfo
---@return neotest-kotlin.Supertype[]
local function supertypes(decl, src, info)
  local found = {}

  local function add(entry)
    local user_type = entry:type() == "user_type" and entry or nil
    if not user_type then
      local invocation = child_of_type(entry, "constructor_invocation")
      user_type = invocation and child_of_type(invocation, "user_type") or child_of_type(entry, "user_type")
    end
    if user_type then
      local fqn, simple_name = resolve(text(user_type, src), info)
      found[#found + 1] = { name = simple_name, fqn = fqn, node = entry }
    end
  end

  for _, child in ipairs(named_children(decl)) do
    if child:type() == "delegation_specifier" then
      add(child)
    elseif child:type() == "delegation_specifiers" then
      for _, entry in ipairs(named_children(child)) do
        add(entry)
      end
    end
  end
  return found
end

---Is this supertype a Kotest spec class (known name, `io.kotest.*`, or listed
---in the `kotest.spec_classes` setting)?
---@param super neotest-kotlin.Supertype
---@return boolean
local function is_kotest_spec(super)
  if M.KOTEST_SPECS[super.name] or vim.startswith(super.fqn, "io.kotest.") then
    return true
  end
  for _, custom in ipairs(config.options.kotest.spec_classes or {}) do
    if custom == super.name or custom == super.fqn then
      return true
    end
  end
  return false
end

-- ---------------------------------------------------------------------------
-- Kotest blocks
-- ---------------------------------------------------------------------------

---A Kotest test or container in the source.
---@class neotest-kotlin.KotestBlock
---@field name string
---@field pattern? string see neotest-kotlin.KotlinString
---@field keyword string how it was declared: "test", "should", "-", "string", ...
---@field node TSNode the whole declaration
---@field body TSNode its lambda

---If `node` is `<receiver>.config(...)`, return the receiver.
---@param node TSNode a navigation_expression
---@param src string
---@return TSNode?
local function config_receiver(node, src)
  local receiver = node:named_child(0)
  local suffix = child_of_type(node, "navigation_suffix")
  local member = suffix and child_of_type(suffix, IDENTIFIER)
  if receiver and member and text(member, src) == "config" then
    return receiver
  end
  return nil
end

---The name of a Kotest block, from the part before its lambda:
---  `"name"`                     (StringSpec, FreeSpec, WordSpec)
---  `test("name")`               (FunSpec and most other styles)
---  `"name".config(...)` / `test("name").config(...)`
---@param node TSNode
---@param src string
---@return neotest-kotlin.KotlinString? name, string? keyword
local function kotest_name(node, src)
  if is_string(node) then
    return M.string_value(node, src), "string"
  end

  local node_type = node:type()
  if node_type == "navigation_expression" then -- `"name".config` without (...)
    local receiver = config_receiver(node, src)
    if receiver then
      return kotest_name(receiver, src)
    end
    return nil
  end
  if node_type ~= "call_expression" then
    return nil
  end

  local callee = node:named_child(0)
  if not callee then
    return nil
  end
  if callee:type() == "navigation_expression" then -- `<name>.config(...)`
    local receiver = config_receiver(callee, src)
    if receiver then
      return kotest_name(receiver, src)
    end
    return nil
  end
  if not IDENTIFIER[callee:type()] then
    return nil
  end

  -- `test("name")`: the function must be a Kotest function, and its first
  -- argument a string.
  local keyword = strip_backticks(text(callee, src))
  if not (KOTEST_CALLS[keyword] or util.contains(config.options.kotest.keywords or {}, keyword)) then
    return nil
  end
  local suffix = child_of_type(node, "call_suffix")
  local arguments = suffix and child_of_type(suffix, "value_arguments")
  local first = arguments and child_of_type(arguments, "value_argument")
  local name = first and child_of_type(first, STRING_LITERAL)
  if not name then
    return nil
  end
  return M.string_value(name, src), keyword
end

---Is `node` a Kotest test or container? Three forms:
---  `test("name") { }`  a call with a trailing lambda
---  `"name" - { }`      FreeSpec
---  `"name" should { }` WordSpec (infix call)
---@param node TSNode
---@param src string
---@return neotest-kotlin.KotestBlock?
local function kotest_block(node, src)
  local node_type = node:type()

  if node_type == "call_expression" then
    local suffix = child_of_type(node, "call_suffix")
    local lambda = suffix and child_of_type(suffix, "annotated_lambda")
    local body = lambda and child_of_type(lambda, "lambda_literal")
    local callee = node:named_child(0)
    if not body or not callee then
      return nil
    end
    -- `test("name") { }` is one call; `"name" { }` and `"name".config() { }`
    -- are a call on the name expression.
    local name, keyword
    if IDENTIFIER[callee:type()] then
      name, keyword = kotest_name(node, src)
    else
      name, keyword = kotest_name(callee, src)
    end
    if name then
      return { name = name.value, pattern = name.pattern, keyword = keyword, node = node, body = body }
    end
  elseif node_type == "additive_expression" then
    local children = named_children(node)
    local left, right = children[1], children[#children]
    local is_minus = false
    for i = 0, node:child_count() - 1 do
      local child = node:child(i)
      if not child:named() and text(child, src) == "-" then
        is_minus = true
      end
    end
    if is_minus and left and right and right:type() == "lambda_literal" then
      local name = kotest_name(left, src)
      if name then
        return { name = name.value, pattern = name.pattern, keyword = "-", node = node, body = right }
      end
    end
  elseif node_type == "infix_expression" then
    local children = named_children(node)
    local left, operator, right = children[1], children[2], children[#children]
    if left and operator and right and right:type() == "lambda_literal" and IDENTIFIER[operator:type()] then
      local keyword = text(operator, src)
      local name = KOTEST_INFIX[keyword] and kotest_name(left, src)
      if name then
        return { name = name.value, pattern = name.pattern, keyword = keyword, node = node, body = right }
      end
    end
  end
  return nil
end

---@class neotest-kotlin.KotestTree
---@field block neotest-kotlin.KotestBlock
---@field children neotest-kotlin.KotestTree[]

---Collect the Kotest blocks below `node`, nested as in the source. Classes
---and functions inside are skipped: their blocks are not part of this spec.
---@param node TSNode
---@param src string
---@param found neotest-kotlin.KotestTree[] blocks are appended here
local function collect_kotest(node, src, found)
  local block = kotest_block(node, src)
  if block then
    local children = {}
    collect_kotest(block.body, src, children)
    found[#found + 1] = { block = block, children = children }
    return
  end
  local node_type = node:type()
  if node_type == "class_declaration" or node_type == "object_declaration" or node_type == "function_declaration" then
    return
  end
  for _, child in ipairs(named_children(node)) do
    collect_kotest(child, src, found)
  end
end

---The `init { }` blocks of a class body.
---@param body? TSNode
---@return TSNode[]
local function init_blocks(body)
  local blocks = {}
  for _, member in ipairs(body and named_children(body) or {}) do
    if member:type() == "anonymous_initializer" then
      blocks[#blocks + 1] = member
    end
  end
  return blocks
end

-- ---------------------------------------------------------------------------
-- Positions
-- ---------------------------------------------------------------------------

---What the rest of the adapter needs to know about a position.
---@class neotest-kotlin.PositionMeta
---@field kind "class"|"method"|"kotest"
---@field class string JVM class name of the class or spec (com.example.Outer$Inner)
---@field framework "junit"|"kotest"
---@field method? string test method name
---@field display_name? string @DisplayName value
---@field kotest_path? string[] block names from the spec down to this block
---@field kotest_patterns? (string|false)[] per name: a Lua pattern if it has templates, else false
---@field spec_style? string Kotest spec style (FunSpec, ...)

---@class neotest-kotlin.Position : neotest.Position
---@field kt neotest-kotlin.PositionMeta

---State shared while one file is parsed.
---@class neotest-kotlin.ParseContext
---@field path string file path
---@field src string file content
---@field info neotest-kotlin.FileInfo
---@field test_annotations table<string, boolean>
---@field used_ids table<string, boolean>

---Position ids must be unique. Kotlin allows overloads and Kotest allows
---repeated names, so a repeated id gets the line number added: `...::add@12`.
---@param ctx neotest-kotlin.ParseContext
---@param id string
---@param node TSNode
---@return string
local function unique_id(ctx, id, node)
  if ctx.used_ids[id] then
    id = id .. "@" .. (node:start() + 1)
  end
  ctx.used_ids[id] = true
  return id
end

---Positions for Kotest blocks. A block with blocks inside is a namespace,
---otherwise a test.
---@param ctx neotest-kotlin.ParseContext
---@param blocks neotest-kotlin.KotestTree[]
---@param parent_id string
---@param class string JVM class name of the spec
---@param style string spec style
---@param parent_path string[] names of the enclosing blocks
---@param parent_patterns (string|false)[]
---@return table[] position lists
local function kotest_positions(ctx, blocks, parent_id, class, style, parent_path, parent_patterns)
  local lists = {}
  for _, entry in ipairs(blocks) do
    local block = entry.block
    local path = vim.list_extend(vim.list_extend({}, parent_path), { block.name })
    local patterns = vim.list_extend(vim.list_extend({}, parent_patterns), { block.pattern or false })
    local id = unique_id(ctx, parent_id .. "::" .. block.name, block.node)
    local list = {
      {
        type = #entry.children > 0 and "namespace" or "test",
        id = id,
        name = block.name,
        path = ctx.path,
        range = range(block.node),
        kt = {
          kind = "kotest",
          framework = "kotest",
          class = class,
          kotest_path = path,
          kotest_patterns = patterns,
          spec_style = style,
        },
      },
    }
    vim.list_extend(list, kotest_positions(ctx, entry.children, id, class, style, path, patterns))
    lists[#lists + 1] = list
  end
  return lists
end

---The Kotest spec style of a class, or nil if it is not a Kotest spec.
---
---A class that extends a custom base class (`class X : MySpec({ ... })`)
---counts as Kotest when its constructor lambda or init blocks declare Kotest
---blocks; the base class name is then used as the style.
---@param ctx neotest-kotlin.ParseContext
---@param supers neotest-kotlin.Supertype[]
---@param body? TSNode
---@return string?
local function spec_style_of(ctx, supers, body)
  for _, super in ipairs(supers) do
    if is_kotest_spec(super) then
      return super.name
    end
  end
  for _, super in ipairs(supers) do
    local found = {}
    collect_kotest(super.node, ctx.src, found)
    if #found == 0 then
      for _, init in ipairs(init_blocks(body)) do
        collect_kotest(init, ctx.src, found)
      end
    end
    if #found > 0 then
      return super.name
    end
  end
  return nil
end

---The Kotest blocks of a spec: in the constructor lambda first
---(`class X : FunSpec({ ... })`), then in `init { }` blocks.
---@param ctx neotest-kotlin.ParseContext
---@param supers neotest-kotlin.Supertype[]
---@param style string
---@param body? TSNode
---@return neotest-kotlin.KotestTree[]
local function spec_blocks(ctx, supers, style, body)
  local blocks = {}
  for _, super in ipairs(supers) do
    if super.name == style then
      collect_kotest(super.node, ctx.src, blocks)
      break
    end
  end
  for _, init in ipairs(init_blocks(body)) do
    collect_kotest(init, ctx.src, blocks)
  end
  return blocks
end

---Position for a function, if it is a test method (has a test annotation).
---@param ctx neotest-kotlin.ParseContext
---@param func TSNode function_declaration
---@param class_pos neotest-kotlin.Position
---@return neotest-kotlin.Position?
local function test_method_position(ctx, func, class_pos)
  local name_node = child_of_type(func, IDENTIFIER)
  local function_annotations = annotations(func, ctx.src, ctx.info)
  local is_test = false
  for _, annotation in ipairs(function_annotations) do
    if ctx.test_annotations[annotation.name] then
      is_test = true
      break
    end
  end
  if not is_test or not name_node then
    return nil
  end

  local name = strip_backticks(text(name_node, ctx.src))
  return {
    type = "test",
    id = unique_id(ctx, class_pos.id .. "::" .. name, func),
    name = name,
    path = ctx.path,
    range = range(func),
    kt = {
      kind = "method",
      framework = class_pos.kt.framework,
      class = class_pos.kt.class,
      method = name,
      display_name = display_name_of(function_annotations, ctx.src),
      spec_style = class_pos.kt.spec_style,
    },
  }
end

local class_positions -- defined below; used recursively for nested classes

---Positions inside a class that is not a Kotest spec (or is an
---AnnotationSpec): test methods and nested classes.
---@param ctx neotest-kotlin.ParseContext
---@param body TSNode
---@param class_pos neotest-kotlin.Position
---@return table[] position lists
local function member_positions(ctx, body, class_pos)
  local lists = {}
  for _, member in ipairs(named_children(body)) do
    local member_type = member:type()
    if member_type == "function_declaration" then
      local test = test_method_position(ctx, member, class_pos)
      if test then
        lists[#lists + 1] = { test }
      end
    elseif member_type == "class_declaration" then
      local nested = class_positions(ctx, member, class_pos.id, class_pos.kt.class)
      if nested then
        lists[#lists + 1] = nested
      end
    end
  end
  return lists
end

---Positions for a class and the tests in it; nil when it has no tests, or is
---abstract or an interface (tests in those run through subclasses).
---@param ctx neotest-kotlin.ParseContext
---@param decl TSNode class_declaration
---@param parent_id string
---@param outer_class? string JVM name of the enclosing class, for nested classes
---@return table? position list
function class_positions(ctx, decl, parent_id, outer_class)
  local name_node = child_of_type(decl, TYPE_IDENTIFIER)
  if not name_node then
    return nil
  end
  if has_modifier(decl, ctx.src, "abstract") or is_interface(decl, ctx.src) then
    return nil
  end

  local name = strip_backticks(text(name_node, ctx.src))
  -- The JVM name of a nested class is Outer$Inner.
  local jvm_name
  if outer_class then
    jvm_name = outer_class .. "$" .. name
  elseif ctx.info.package ~= "" then
    jvm_name = ctx.info.package .. "." .. name
  else
    jvm_name = name
  end

  local class_pos = {
    type = "namespace",
    id = unique_id(ctx, parent_id .. "::" .. name, decl),
    name = name,
    path = ctx.path,
    range = range(decl),
    kt = { kind = "class", class = jvm_name, framework = "junit" },
  }

  local body = child_of_type(decl, { class_body = true, enum_class_body = true })
  local supers = supertypes(decl, ctx.src, ctx.info)
  local style = spec_style_of(ctx, supers, body)
  if style then
    class_pos.kt.framework = "kotest"
    class_pos.kt.spec_style = style
  end

  local children = {}
  if style and style ~= "AnnotationSpec" then
    local blocks = spec_blocks(ctx, supers, style, body)
    children = kotest_positions(ctx, blocks, class_pos.id, jvm_name, style, {}, {})
  elseif body then
    -- JUnit / kotlin.test, and Kotest AnnotationSpec (which uses @Test too).
    children = member_positions(ctx, body, class_pos)
  end
  if #children == 0 then
    return nil
  end

  class_pos.kt.display_name = display_name_of(annotations(decl, ctx.src, ctx.info), ctx.src)
  return vim.list_extend({ class_pos }, children)
end

---Find the tests in a Kotlin file.
---@param file_path string
---@param src string file content
---@return table? nested position list for neotest.Tree.from_list
function M.parse(file_path, src)
  local ok, parser = pcall(vim.treesitter.get_string_parser, src, "kotlin")
  if not ok or not parser then
    error("neotest-kotlin: the tree-sitter 'kotlin' parser is not installed (:TSInstall kotlin)")
  end
  local syntax_tree = parser:parse()[1]
  if not syntax_tree then
    return nil
  end
  local root = syntax_tree:root()

  local test_annotations = vim.deepcopy(TEST_ANNOTATIONS)
  for _, name in ipairs(config.options.test_annotations or {}) do
    test_annotations[name] = true
  end

  ---@type neotest-kotlin.ParseContext
  local ctx = {
    path = file_path,
    src = src,
    info = file_info(root, src),
    test_annotations = test_annotations,
    used_ids = {},
  }

  local list = {
    {
      type = "file",
      id = file_path,
      name = util.basename(file_path),
      path = file_path,
      range = range(root),
      kt = { package = ctx.info.package },
    },
  }
  for _, child in ipairs(named_children(root)) do
    if child:type() == "class_declaration" then
      local class_list = class_positions(ctx, child, file_path, nil)
      if class_list then
        list[#list + 1] = class_list
      end
    end
  end
  return list
end

return M
