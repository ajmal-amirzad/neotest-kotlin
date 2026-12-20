# Changelog

All notable changes to this project are listed here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-20

The first release.

### Added

- Find, run and debug Kotest, kotlin.test and JUnit 4, 5 and 6 tests with
  neotest.
- Run a single test, a Kotest container, a class, a file, a folder, a module
  or the whole project.
- Results on each test: failure messages on the failing line, per-test
  output, and compiler errors shown on the right lines.
- Debugging through nvim-dap.

#### Kotest

- Kotest 4, 5 and 6, with every spec style, nested containers, tests written
  in `init {}` blocks, and specs that extend your own base classes.
- A single test or container runs on its own: through `KOTEST_INCLUDE_PATTERN`
  on Kotest 6.1 and newer, and the `kotest.filter.tests` filter on Kotest 4, 5
  and 6.0. The Kotest version, including the minor number, is read from the
  build files, or set with `kotest.version`.
- Test names with string templates (`"adds $x"`), commas and other special
  characters.
- When only a test's own name is reported and several tests share it, the
  result goes to the test that was run, or a failure is placed by its stack
  trace line.

#### JUnit and kotlin.test

- `@Test` from kotlin.test, JUnit 4 and JUnit Jupiter, including renamed and
  fully qualified imports.
- `@Nested` classes, `@DisplayName`, backtick names, `@ParameterizedTest`,
  `@RepeatedTest`, `@TestFactory`, `@TestTemplate` and JUnit 4
  `Parameterized` classes.

#### Gradle

- The wrapper or `gradle`, Kotlin and Groovy DSL, multi-project builds, extra
  test suites and Kotlin Multiplatform JVM tests.
- Works with the configuration cache (reused between runs of the same tests)
  and isolated projects.

#### Maven

- The wrapper or `mvn`, multi-module projects (`-pl -am`) and Failsafe
  integration tests (`*IT`).
- A failing test in one module doesn't stop the tests of other modules
  (`-Dmaven.test.failure.ignore=true`), and failure lines are right with
  Surefire 2.x (`-DtrimStackTrace=false`).
- Surefire 2.22 and 3. Kotest 4 needs Surefire 2.22, and Kotest 5 needs
  Surefire 2.22 or 3.6+; with Surefire 3.0 to 3.5, Kotest 5 failures are still
  shown on the right test.
- Debugging doesn't wait for the "Listening for transport" line, which
  Surefire 3 prints only after the test JVM ends: the debug port is checked
  too.

#### Other

- Neovim 0.10 and newer.
- `:help neotest-kotlin`.
- Log file `neotest-kotlin.log` with a `log_level` setting.
- LuaRocks package `neotest-kotlin-jvm`.

<!--
How to add a release:
1. Rename "Unreleased" to the version and date, e.g. "## [0.2.0] - 2027-01-15".
2. Add a new empty "## [Unreleased]" section above it.
3. Update the links at the bottom.
Use these headings as needed: Added, Changed, Deprecated, Removed, Fixed, Security.
-->

[Unreleased]: https://github.com/ajmal-amirzad/neotest-kotlin/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/ajmal-amirzad/neotest-kotlin/releases/tag/v0.1.0
