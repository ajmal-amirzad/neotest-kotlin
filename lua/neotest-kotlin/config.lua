---Settings: the defaults, and setup() which merges the user's options into them.
---Other modules read the current values from `config.options`.
---Every setting is described in README.md and doc/neotest-kotlin.txt.

---@class neotest-kotlin.GradleConfig
---@field command? string|string[]|fun(root: string): string[] Gradle executable. Defaults to the project's wrapper (`gradlew`), falling back to `gradle` on $PATH.
---@field args? string[] Extra arguments appended to every Gradle invocation.
---@field task? string|fun(ctx: neotest-kotlin.TaskContext): string? Test task name. Defaults to a name derived from the source set (`test`, `jvmTest`, `integrationTest`, ...).
---@field init_script? string Path to the init script. Defaults to the one shipped with the plugin.

---@class neotest-kotlin.MavenConfig
---@field command? string|string[]|fun(root: string): string[] Maven executable. Defaults to the project's wrapper (`mvnw`), falling back to `mvn` on $PATH.
---@field args? string[] Extra arguments appended to every Maven invocation.
---@field also_make? boolean Pass `-am` so modules the tested module depends on are built in the same reactor. Default: true.

---@class neotest-kotlin.KotestConfig
---@field version? integer|string Kotest version: a major number (4, 5, 6) or "major.minor" ("6.0").
---Detected from build files when nil.
---@field spec_classes? string[] Extra (custom/abstract) base classes whose subclasses are Kotest specs.
---@field keywords? string[] Extra function names that declare Kotest tests or containers.

---@class neotest-kotlin.DapConfig
---@field adapter? string nvim-dap adapter type used to attach. Default: "kotlin" (kotlin-debug-adapter). Use "java" for nvim-jdtls/java-debug.
---@field port? integer Port the test JVM listens on. Default: 5005.
---@field host? string Default: "localhost".
---@field timeout_ms? integer How long to wait for the build to reach the debug-wait state. Default: 300000.
---@field config? table Extra fields merged into the dap attach configuration.

---@class neotest-kotlin.Config
---@field build_tool? "gradle"|"maven" Force a build tool instead of detecting it.
---@field gradle? neotest-kotlin.GradleConfig
---@field maven? neotest-kotlin.MavenConfig
---@field kotest? neotest-kotlin.KotestConfig
---@field test_annotations? string[] Extra annotation names marking test methods (on top of Test, ParameterizedTest, RepeatedTest, TestFactory, TestTemplate, ...).
---@field env? table<string, string>|fun(): table<string, string> Extra environment variables for the build process.
---@field ignore_dirs? string[] Directory names never scanned for tests.
---@field is_test_file? fun(path: string): boolean Override test file detection.
---@field dap? neotest-kotlin.DapConfig
---@field log_level? integer|string Level for `stdpath("log")/neotest-kotlin.log` (vim.log.levels value or name). Default: neotest's `log_level`.

local M = {}

---@type neotest-kotlin.Config
M.defaults = {
  build_tool = nil,
  gradle = {
    command = nil,
    args = {},
    task = nil,
    init_script = nil,
  },
  maven = {
    command = nil,
    args = {},
    also_make = true,
  },
  kotest = {
    version = nil,
    spec_classes = {},
    keywords = {},
  },
  test_annotations = {},
  env = {},
  ignore_dirs = {
    ".git",
    ".gradle",
    ".idea",
    ".kotlin",
    ".mvn",
    "build",
    "target",
    "out",
    "bin",
    "node_modules",
    "generated",
    "kapt",
  },
  is_test_file = nil,
  dap = {
    adapter = "kotlin",
    port = 5005,
    host = "localhost",
    timeout_ms = 300000,
    config = {},
  },
  log_level = nil,
}

---@type neotest-kotlin.Config
M.options = vim.deepcopy(M.defaults)

---@param opts? neotest-kotlin.Config
function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  return M.options
end

return M
