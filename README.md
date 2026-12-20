# neotest-kotlin

[![CI](https://github.com/ajmal-amirzad/neotest-kotlin/actions/workflows/ci.yml/badge.svg)](https://github.com/ajmal-amirzad/neotest-kotlin/actions/workflows/ci.yml)

Run and debug Kotlin tests from Neovim with [neotest](https://github.com/nvim-neotest/neotest).

![Running Kotest, kotlin.test and JUnit 5 tests with neotest-kotlin](assets/demo.gif)

Works with:

- **Kotest** (5 and 6)
- **kotlin.test** (`@kotlin.test.Test`)
- **JUnit 4, 5 and 6**
- **Gradle** and **Maven** projects, including multi-module ones

You can run a single test, a Kotest `context`, a class, a file, a folder, a
module or the whole project. Failures show up on the line that failed.

## Features

### Kotest

- All spec styles: `FunSpec`, `DescribeSpec`, `BehaviorSpec`, `StringSpec`,
  `FreeSpec`, `WordSpec`, `ShouldSpec`, `ExpectSpec`, `FeatureSpec` and
  `AnnotationSpec`.
- Tests written in the constructor lambda (`FunSpec({ ... })`) or in an
  `init { }` block.
- Containers nested to any depth. Each one can be run on its own.
- Disabled and focused variants such as `xtest`, `xdescribe` and `fcontext`.
- Tests with `.config(...)`.
- Specs that extend your own base class (`class MySpec : BaseSpec()`).
- Names with string templates, like `"adds $a and $b"`.

### JUnit and kotlin.test

- `@Test` from `kotlin.test`, JUnit 4 (`org.junit`) and JUnit 5/6
  (`org.junit.jupiter.api`).
- `@ParameterizedTest`, `@RepeatedTest`, `@TestFactory` and `@TestTemplate`.
- `@Nested` inner classes, to any depth.
- `@DisplayName` and names in backticks (`` fun `adds two numbers`() ``).
- Renamed imports (`import org.junit.jupiter.api.Test as JTest`) and fully
  qualified annotations (`@org.junit.jupiter.api.Test`).

### Gradle

- Uses `gradlew` if your project has one, otherwise `gradle`.
- Kotlin DSL and Groovy DSL builds.
- Multi-project builds. Each test runs through its own module's task, such as
  `:app:test`.
- Works with the configuration cache and isolated projects.
- Extra test suites such as `src/integrationTest`, and the JVM tests of Kotlin
  Multiplatform projects (`src/jvmTest`).
- Tests always run, even if Gradle thinks nothing changed.

### Maven

- Uses `mvnw` if your project has one, otherwise `mvn`.
- Multi-module projects. Only the module you test is built, plus the modules
  it depends on (`-pl <module> -am`).
- Integration tests (`*IT` classes) run through the Failsafe plugin.

### Results

- Passed, failed or skipped for every test, class and Kotest container.
- The failure message is shown on the line that failed, found from the stack
  trace.
- Each test has its own output (what it printed and its stack trace).
- If the code doesn't compile, the compiler errors are shown on the right lines.

## Requirements

- Neovim 0.10 or newer
- [neotest](https://github.com/nvim-neotest/neotest)
- The Kotlin tree-sitter parser: `:TSInstall kotlin`
- A JDK, plus Gradle or Maven. If your project has `gradlew` or `mvnw`, that is used.

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "nvim-neotest/neotest",
  dependencies = {
    "nvim-neotest/nvim-nio",
    "nvim-lua/plenary.nvim",
    "nvim-treesitter/nvim-treesitter",
    "ajmal-amirzad/neotest-kotlin",
  },
  config = function()
    require("neotest").setup({
      adapters = {
        require("neotest-kotlin"),
      },
    })
  end,
}
```

<details>
<summary>rocks.nvim, packer.nvim, vim-plug, vim.pack</summary>

[rocks.nvim](https://github.com/nvim-neorocks/rocks.nvim), from
[luarocks.org](https://luarocks.org). The rock is called `neotest-kotlin-jvm`;
the Lua module is still `neotest-kotlin`:

```vim
:Rocks install neotest-kotlin-jvm
```

packer.nvim:

```lua
use({
  "nvim-neotest/neotest",
  requires = {
    "nvim-neotest/nvim-nio",
    "nvim-lua/plenary.nvim",
    "nvim-treesitter/nvim-treesitter",
    "ajmal-amirzad/neotest-kotlin",
  },
})
```

vim-plug:

```vim
Plug 'nvim-neotest/nvim-nio'
Plug 'nvim-lua/plenary.nvim'
Plug 'nvim-treesitter/nvim-treesitter'
Plug 'nvim-neotest/neotest'
Plug 'ajmal-amirzad/neotest-kotlin'
```

vim.pack (Neovim 0.12+):

```lua
vim.pack.add({
  "https://github.com/nvim-neotest/nvim-nio",
  "https://github.com/nvim-lua/plenary.nvim",
  "https://github.com/nvim-treesitter/nvim-treesitter",
  "https://github.com/nvim-neotest/neotest",
  "https://github.com/ajmal-amirzad/neotest-kotlin",
})
```

With rocks.nvim, packer, vim-plug and vim.pack, add the adapter in your neotest setup the
same way as in the lazy.nvim example.

</details>

## Usage

Use the normal neotest commands. For example:

```lua
require("neotest").run.run()                    -- test under the cursor
require("neotest").run.run(vim.fn.expand("%"))  -- current file
require("neotest").run.run({ strategy = "dap" }) -- debug the test under the cursor
```

## Settings

You don't need to set anything. To change something, call the adapter with a table:

```lua
require("neotest-kotlin")({
  gradle = { args = { "--offline" } },
})
```

These are the settings you are most likely to need:

| Setting | What it does |
|---|---|
| `build_tool` | `"gradle"` or `"maven"`. Only needed if a folder has files for both. |
| `gradle.command` / `maven.command` | The command to run, if not `gradlew`/`mvnw` or `gradle`/`mvn`. Can be a string, a list or a function. |
| `gradle.args` / `maven.args` | Extra arguments added to every run. |
| `gradle.task` | The Gradle test task. By default it comes from the folder: `src/test` uses `test`, `src/integrationTest` uses `integrationTest`. |
| `maven.also_make` | Also build modules the tested module depends on (`-am`). Default `true`. |
| `kotest.version` | `5`, `6`, or `"6.0"` when the minor version matters. Found from your build files, so you rarely need it. |
| `kotest.keywords` | Names of your own Kotest helper functions that create tests. |
| `test_annotations` | Names of your own test annotations, besides `@Test` and friends. |
| `env` | Extra environment variables for the build. |
| `dap` | Debug settings, see below. |
| `log_level` | How much to write to the log file, see [Troubleshooting](#troubleshooting). |

<details>
<summary>All settings with their defaults</summary>

```lua
require("neotest-kotlin")({
  build_tool = nil, -- "gradle" | "maven" | nil (detect)

  gradle = {
    command = nil, -- string | string[] | fun(root): string|string[]
    args = {},
    task = nil, -- string | fun(ctx: { module, source_set, path }): string?
    init_script = nil, -- path to your own init script
  },

  maven = {
    command = nil, -- string | string[] | fun(root): string|string[]
    args = {},
    also_make = true,
  },

  kotest = {
    version = nil, -- 5 | 6 | "6.0" | nil (detect)
    spec_classes = {}, -- your own base classes for specs, if not found automatically
    keywords = {}, -- your own functions that create tests or containers
  },

  test_annotations = {},
  env = {}, -- table, or function returning a table
  ignore_dirs = { ".git", ".gradle", ".idea", ".kotlin", ".mvn", "build", "target", "out", "bin", "node_modules", "generated", "kapt" },
  is_test_file = nil, -- fun(path): boolean

  dap = {
    adapter = "kotlin", -- the nvim-dap adapter name
    host = "localhost",
    port = 5005,
    timeout_ms = 300000, -- how long to wait for the build to start the tests
    config = {}, -- added to the attach configuration
  },

  log_level = nil, -- vim.log.levels value or name; nil = neotest's log_level
})
```

</details>

### Which files are test files

A `.kt` file is a test file if it is inside a test folder such as `src/test`,
`src/jvmTest` or `src/integrationTest`, or if its name ends in `Test.kt`,
`Tests.kt`, `Spec.kt` or `IT.kt`.

## Debugging

You need [nvim-dap](https://github.com/mfussenegger/nvim-dap) and a Java or
Kotlin debug adapter. The plugin starts the build with the test JVM
paused (Gradle `--debug-jvm`, Maven `-Dmaven.surefire.debug`), waits until it
listens on port 5005, and then tells nvim-dap to attach. Set breakpoints first,
then run:

```lua
require("neotest").run.run({ strategy = "dap" })
```

With [kotlin-debug-adapter](https://github.com/fwcd/kotlin-debug-adapter):

```lua
require("dap").adapters.kotlin = {
  type = "executable",
  command = "kotlin-debug-adapter",
  options = { auto_continue_if_many_stopped = false },
}
```

If you use nvim-jdtls instead, set `dap = { adapter = "java" }`.

Only one build is debugged at a time. If you debug a folder that holds both a
Gradle and a Maven project, only the first one is debugged.

## What was tested

| | Versions |
|---|---|
| Gradle | 4.10, 6.9, 7.6, 8.14, 9.9 |
| Maven | 3.2.5, 3.3.9, 3.5.4, 3.6.3, 3.8.8, 3.9.11, 3.10 |
| Surefire | 2.22.2, 3.5.3, 3.5.6, 3.7.0 |
| Kotest | 4.0.7, 4.6.4, 5.0.3, 5.5.5, 5.8.1, 5.9.1, 6.0.7, 6.1.11, 6.2.4, 6.2.7, 6.3.0 |
| JUnit | 4.13, 5.13, 5.14, 6.0, 6.1 |

Surefire 3 needs Maven 3.6.3 or newer, so on older Maven versions use
Surefire 2.22. Maven before 3.6.3 was tested with a single-module project
(running tests, not debugging). Kotest 4 and 5 were tested with the Kotlin
version of their time (Kotlin 1.3 to 1.7 for releases before 5.8). On Maven,
Kotest 4 needs Surefire 2.22, and Kotest 5 needs Surefire 2.22 or 3.6 and newer
(see Limitations). Maven before 3.2, Android, Kotlin
Multiplatform and Windows have not been tried. Please open an issue if
something breaks.

CI runs the integration tests (real builds of sample projects) on Gradle 9.9.4
and Maven 3.10.3, with the latest release of the last five Kotest versions (5.9
to 6.3).

## Troubleshooting

The plugin writes a log file, `neotest-kotlin.log`, in Neovim's log folder. To
see where it is:

```vim
:lua print(require("neotest-kotlin.log").get_filename())
```

By default only warnings and errors are written. To see everything (which build
and module were found, the exact Gradle or Maven command, where results were
read from, and tests that got no result), turn on debug logging and run the
test again:

```lua
require("neotest-kotlin")({ log_level = vim.log.levels.DEBUG })
```

Without `log_level`, the plugin uses neotest's own `log_level` setting. The
build's own output is shown by neotest's output window for each test.

## Limitations

- Tests created while the tests run (`withData`, parameterized tests,
  `@TestFactory`) show as one result on the line that declares them. If any
  case fails, that line fails, and the message says which case.
- Tests inherited from an abstract base class are not shown.
- Maven only runs classes whose names match its defaults (`*Test`, `Test*`,
  `*Tests`, `*TestCase`). Other classes show as skipped.
- Results appear when the run finishes, not one by one.
- Android instrumented tests are not supported.
- On Maven, Kotest 5 needs Surefire 2.22 or 3.6 and newer. Surefire 3.0 to 3.5
  report Kotest 5 tests without names: failures still show on the right test
  (found by the line in the stack trace), but passed tests show as not
  reported. Kotest 4 needs Surefire 2.22; with Surefire 3 it reports only
  top-level tests. Gradle and Kotest 6 don't have these problems.
- Maven selects tests by class name in every module it builds. When a module
  it depends on (built with `-am`) has a test class with the same full name,
  that class runs too. Its result doesn't stop your tests or replace their
  results.

## How it works

**Finding tests.** The plugin reads each file with tree-sitter. It follows
your imports, so it knows whether `@Test` comes from kotlin.test, JUnit 4 or
JUnit 5/6. A class is a Kotest spec if it extends a Kotest spec class, or your
own base class that does.

**Running with Gradle.** The plugin runs the module's test task with a filter,
for example:

```sh
./gradlew :app:test --tests 'com.example.CalcTest.adds'
```

It also adds a small init script (`scripts/neotest-kotlin.init.gradle`). The
script writes each test result to a file, including which container or nested
class it belongs to, so the plugin doesn't have to read console output. It also
makes sure the tests run even when Gradle thinks nothing changed.

**Running with Maven.** The plugin runs, for example:

```sh
mvn test -pl core -am -Dtest='CalcTest#adds+subtracts'
```

and then reads the reports Maven writes to `target/surefire-reports` and
`target/failsafe-reports`. It also adds `-Dmaven.test.failure.ignore=true`, so a
failing test in one module doesn't stop the tests of the next one, and
`-DtrimStackTrace=false`, so Surefire 2.x keeps the line of a failing assertion
in its reports.

**Running one Kotest test.** The whole spec class is selected, and a filter
tells Kotest which test inside it to run:

- Kotest 6.1 and newer: the `KOTEST_INCLUDE_PATTERN` environment variable
  (`com.example.CalcSpec.outer -- inner -- test`).
- Kotest 4, 5 and 6.0: the `kotest.filter.tests` system property, a regular
  expression.

The Kotest version, including the minor number, is read from your build
files. Test names with string templates (for example `"adds $x"`) are handled
differently by the two filters. With `kotest.filter.tests`, the template
becomes a wildcard, so only the tests whose names fit run. With
`KOTEST_INCLUDE_PATTERN`, the name can't be matched, so the surrounding
`context` or class runs instead. Either way, only the results you asked for
are shown.

## Alternatives

- [codymikol/neotest-kotlin](https://github.com/codymikol/neotest-kotlin),
  another neotest adapter for Kotlin. Both plugins use the same module name
  (`require("neotest-kotlin")`), so install only one of them.

## Contributing

Found a bug? Please use the
[bug report form](https://github.com/ajmal-amirzad/neotest-kotlin/issues/new?template=bug_report.yml).
It asks for the test code, your versions and the log file (see
[Troubleshooting](#troubleshooting)).

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to set up, test and send a
change, and [CHANGELOG.md](CHANGELOG.md) for what changed in each version.
Security problems: see [SECURITY.md](SECURITY.md).

To work on the plugin:

```sh
git clone https://github.com/ajmal-amirzad/neotest-kotlin
cd neotest-kotlin
make test          # fast tests, no JDK needed
make coverage      # tests plus a coverage report
make integration   # runs real Gradle and Maven builds (slow, needs a JDK, gradle and mvn)
```

The tests need neotest, nvim-nio and plenary.nvim. They are taken from
`$NEOTEST_KOTLIN_DEPS`, your lazy.nvim plugin folder, or cloned into `.tests/`.
The Kotlin tree-sitter parser must be installed.

## License

MIT. See [LICENSE](./LICENSE).
