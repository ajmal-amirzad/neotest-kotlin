# CLAUDE.md

Notes for working on this repo. User docs are in `README.md` and
`doc/neotest-kotlin.txt`; this file is about the code.

## What this is

A [neotest](https://github.com/nvim-neotest/neotest) adapter for Kotlin on the
JVM. It finds, runs and debugs Kotest (4/5/6), kotlin.test and JUnit 4/5/6
tests in Gradle and Maven projects.

Three names, on purpose:

| | Name | Why |
|---|---|---|
| GitHub repo | `ajmal-amirzad/neotest-kotlin` | |
| Lua module | `require("neotest-kotlin")` | folder `lua/neotest-kotlin/` |
| LuaRocks rock | `neotest-kotlin-jvm` | `neotest-kotlin` on luarocks.org is taken by another plugin |

## Layout

```
lua/neotest-kotlin/
  init.lua      adapter entry: root, filter_dir, is_test_file, discover_positions,
                build_spec, results; DAP strategy (start build in background, attach)
  config.lua    defaults + setup() (deep-merged)
  log.lua       writes stdpath("log")/neotest-kotlin.log via neotest's logger;
                level = config log_level or neotest's log_level
  discover.lua  tree-sitter walk (node types, no queries) -> neotest position list
  project.lua   module/build root detection, wrapper lookup, Gradle task, Kotest version
  command.lua   builds Gradle/Maven invocations from a position tree
  reports.lua   parses Gradle JSONL events, JUnit XML, compiler errors
  results.lua   matches reported events to positions -> neotest results
  util.lua      fs/path helpers (safe in fast/async contexts)
scripts/neotest-kotlin.init.gradle   Gradle init script (Groovy) shipped with the plugin
doc/neotest-kotlin.txt               :help file (keep in sync with README)
assets/demo.gif      README demo (recorded with vhs; not shipped in the rock)
rockspec/neotest-kotlin-jvm-scm-1.rockspec   the only rockspec (template for releases).
                      Must NOT be in the top folder: lazy.nvim then builds the
                      plugin with luarocks, which fails (neotest's rock needs
                      plenary.nvim, not on luarocks.org)
tests/
  minimal_init.lua    test bootstrap: finds/clones plenary, nvim-nio, neotest; adds parsers
  helpers.lua         fixture(), read(), tree(), dir_tree(), tempdir(), write(), tree_on_disk(), ids()
  spec/*_spec.lua     unit tests, one per module, plus rockspec_spec.lua
  integration/        real Gradle + Maven builds (opt-in): support.lua (env-driven
                      settings, project writers, execute/expect helpers),
                      junit_spec, kotest_spec, regression_spec
  coverage/           LuaJIT line-hook coverage (init.lua records, report.lua prints)
  fixtures/           discovery/*.kt, a Gradle and a Maven sample project, report samples
.github/workflows/    ci.yml (lint, rockspec, unit tests, coverage, integration matrix
                      over Gradle, Maven and Kotest versions), release.yml
.github/actions/      integration-setup (Neovim, JDK 21, parser), setup-maven (checked download),
                      kotlin-parser (builds the tree-sitter parser for the tests)
.github/ISSUE_TEMPLATE/  bug_report.yml (issue form, asks for the debug log), config.yml
.github/pull_request_template.md  what/why, how tested, change checklist (mirrors CONTRIBUTING)
.github/CODEOWNERS    every path owned by @ajmal-amirzad (required review on main)
.github/dependabot.yml  weekly updates of GitHub Actions (workflows and .github/actions/*)
SECURITY.md           private vulnerability reporting
CHANGELOG.md          Keep a Changelog; user-visible changes go under "Unreleased"
CONTRIBUTING.md       setup, commands, change checklist, style, releasing
```

## How a run works

1. **Discover** (`discover.parse`): walks the Kotlin syntax tree. Imports and
   aliases are resolved, so `@Test` is known to be kotlin.test / JUnit 4 /
   Jupiter. Kotest specs are found by supertype (known spec classes,
   `io.kotest.*`, `kotest.spec_classes`, or a custom base class detected by
   looking for Kotest blocks). Containers become `namespace`s. Each position
   carries `kt = { kind, class, framework, method, display_name, kotest_path,
   kotest_patterns, spec_style }`. Duplicate names get `@<line>` in their id.
2. **Command** (`command.build`): groups targets by build root.
   - Gradle: `<gradlew> --console=plain --continue -I <init script>
     -PneotestKotlinOutput=<file> :mod:task --tests Class.method`.
     Kotest filters are passed as `-PneotestKotlinSysProp.<k>=` /
     `-PneotestKotlinEnv.<k>=` and forwarded to the test JVM by the init script.
   - Maven: `mvn test -Dmaven.test.failure.ignore=true -DtrimStackTrace=false -pl <mod> -am
     -Dtest=Class#m1+m2,Other` plus
     `-Dsurefire.failIfNoSpecifiedTests=false` etc. `*IT` classes use `verify`
     and `-Dit.test`. Whole-build runs have no `-pl`, and their report dirs are
     searched after the build (`report_root`).
   - Kotest 6.1+: env `KOTEST_INCLUDE_PATTERN=pkg.Spec.a -- b -- c`. Names
     with string templates cut the path at the template (parent runs instead).
     Kotest 4/5/6.0: sysprop `kotest.filter.tests`, one regex matched against
     the full path at every level (see `kotest_filter_tests`): `a -- b -- c` on
     4/5, `pkg.Spec/a -- b -- c` on 6.0. Templates become wildcards. Kotest
     splits it on "," and turns `*` into `.*?`, so neither may appear.
     `project.kotest_version` returns major and minor for this.
3. **Results** (`init.results`): Gradle JSONL from the init script if the file
   exists (build_spec creates it empty, so an empty file = no test ran, e.g.
   compile error; never fall back to XML then). Otherwise JUnit XML reports modified since the run started.
   `results.build` maps events to positions (module dir breaks ties between
   same-named classes), propagates container failures, marks requested but
   unreported tests `skipped`, and turns `e: file:///...:line:col` compiler
   errors into diagnostics on the file.
4. **Debug** (`strategy = "dap"`): Gradle `--debug-jvm`, Maven
   `-Dmaven.surefire.debug=...address=<port>`. The build is started with
   `jobstart`; once output says `Listening for transport dt_socket` (or the
   debug port accepts a connection: Surefire 3 prints that line only after the
   test JVM ends; probing is skipped if the port was busy before), an nvim-dap
   attach config is returned. `results` waits for the background build.
   Only one build is debugged per run (all JVMs would use the same port).

## Commands

```sh
make test          # unit tests (no JDK needed; needs the kotlin tree-sitter parser)
make coverage      # unit tests + per-file line coverage; COVERAGE_MIN=99 to enforce
make integration   # real Gradle + Maven builds (JDK, gradle, mvn, network; minutes)
make lint          # stylua --check lua tests
make format        # stylua lua tests
```

One spec file (`PlenaryBustedFile` can't load nvim-nio, so use the directory
command with a file path):

```sh
nvim --headless -u tests/minimal_init.lua \
  -c "PlenaryBustedDirectory tests/spec/init_spec.lua {minimal_init = 'tests/minimal_init.lua'}"
```

Dependencies come from `$NEOTEST_KOTLIN_DEPS`, the lazy.nvim plugin dir, or are
cloned into `.tests/deps`. The parser comes from nvim-treesitter's install dir
or `.tests/parsers/parser/kotlin.so` (CI compiles fwcd/tree-sitter-kotlin there).

## Coding style

- StyLua (`stylua.toml`): 2 spaces, 120 columns, double quotes, always parens.
  Run `make format` before finishing; CI fails on unformatted code.
- LuaCATS annotations (`---@param`, `---@return`, `---@class`) on public functions.
- Module pattern: `local M = {}` ... `return M`. Public helpers are on `M` so
  tests can call (and stub) them.
- Comments explain *why*, not what.
- Must work on Neovim 0.10+ (CI tests 0.10.4, stable, nightly). Check new APIs.

## Gotchas (each one was a real bug)

- `vim.fn.*` can't run in fast (libuv callback) contexts: use `util.tempname`,
  `io.open`, `vim.uv`. In tests, resume futures from `vim.system` callbacks via
  `vim.schedule`.
- `vim.fs.find` returns more than one value on newer Neovim: wrap it in
  parentheses before passing it on (`vim.list_extend(t, (vim.fs.find(...)))`).
- `vim.fn.jobstart` throws (not returns <= 0) for a missing executable: `pcall` it.
- `jobstart` rejects `env = {}`: use `env_or_nil`.
- Compilers print resolved paths; neotest may use a symlinked one. Compare
  both (`reports.compile_errors` uses `vim.uv.fs_realpath`).
- File mtimes: compare with `util.modified_since` (sub-second, and tolerant
  of whole-second file systems). Plain `os.time()` let old reports through.
- Lua patterns built from names must go through `util.pattern_escape`
  (`system-out` broke XML parsing once).
- Test files: the *last* `/src/<name>/` segment decides the source set.
- Gradle init script: plain Groovy using only long-stable APIs. It must work on
  Gradle 4.10 through 9.x, with configuration cache and isolated projects
  (`gradle.lifecycle.beforeProject` on 8.8+, `allprojects` before). It creates
  the results file up front, but not when the configuration cache is reused,
  so build_spec creates it too.
- The init script is found by `command.init_script_candidates`: git checkout,
  runtimepath (rocks.nvim), then the luarocks tree (`lib/luarocks/rocks-5.1/...`).
- The Gradle results file path is a hash of root + command
  (`util.stable_tempname`), and build_spec empties it before each run: a new
  `-P` value every run made Gradle's configuration cache never reusable.
- neotest marks missing results as failed when `output_path` is set, so the
  adapter returns explicit `skipped` for requested-but-unreported tests.

## Logging

- Use `local log = require("neotest-kotlin.log")` and `log.debug/info/warn/error(...)`.
  Tables are fine as arguments (written with vim.inspect).
- `info`: each run's command, cwd and env, and the result counts.
  `debug`: detection results, where results were read from, events that
  matched no test, tests without a result. `warn`/`error`: anything shown to
  the user (`notify()` in init.lua logs and notifies) and failures.
- Logging is skipped in fast contexts until the logger exists (it needs vim.fn).
- `make` targets set `XDG_STATE_HOME=.tests/state`, so test runs don't write
  to the user's real log folder.

## Testing rules

- Every change needs unit tests. Keep line coverage at 99%+ (`make coverage`).
  Only defensive branches that can't be reached are uncovered.
- Async tests use `nio.tests.it`. Stub `neotest.lib.notify` (it schedules).
- Fixtures under `tests/fixtures`; temp projects with `h.tempdir()` +
  `h.tree_on_disk()`.
- Builds are faked in `init_spec.lua` (write the results file / XML yourself).
  Real builds only in `tests/integration` (gated by `NEOTEST_KOTLIN_INTEGRATION=1`;
  uses its own async runner because plenary's timeout env var breaks plenary).
- If a Lua file is added/removed, update the rockspec `modules`
  (`rockspec_spec.lua` checks it).
- Previously checked by hand (not in CI): Gradle 4.10, 6.9, 7.6, 8.14, 9.9;
  Maven 3.10, plus 3.2.5/3.3.9/3.5.4 (Surefire 2.22.2) and 3.6.3/3.8.8/3.9.11
  (Surefire 3.5.3) with the integration tests' single-module project; Kotest
  4.0.7, 4.6.4, 5.0.3, 5.5.5 (each with the Kotlin of its time, JDK 11, Gradle
  6.9/7.6, Surefire 2.22.2), 5.8.1, 5.9.1, 6.0.7, 6.1.11, 6.2.4, 6.2.7, 6.3.0;
  JUnit 4.13, 5.13, 5.14, 6.0, 6.1. All integration suites passed on Gradle
  9.9.4 + Maven 3.10.3 with JDK 21, Kotlin 2.5.0 and Surefire 3.7.0, with Kotest
  6.3.0, 6.2.7, 6.1.11, 6.0.7 and 5.9.1 (the CI set). Unit tests pass on Neovim
  0.10.4 and stable. Not tried: Maven < 3.2, Android, KMP, Windows.
  Don't claim support beyond this in docs.
- Integration settings are environment variables read in
  `tests/integration/support.lua` (table in CONTRIBUTING.md): tools, suites,
  Gradle/Maven paths, Surefire, Kotest, Kotlin and JUnit versions. A nonexistent
  path skips that tool. Kotest < 5.8 fails at runtime with Kotlin 2.x
  (`TimeMark`), and Kotlin 1.3 can't read JUnit 5.13: use the versions of their
  time.
- A missing tool path makes its tests `Pending` ("... not found"), not failed,
  and plenary's summary still says 0 failed. Count successes per tool before
  reporting a pass (each Kotest version: 28 on both tools, 29 for Kotest 5).
- Integration checks must prove what ran: sample tests call `hit("name")`
  (writes `ran.txt`) and specs use `expect_ran`. Never loosen an expectation to
  get a pass; fix the adapter or document a real limitation.
- CI matrix: latest only, Gradle 9.9.4 and Maven 3.10.3 (older Gradle/Maven
  jobs were removed on purpose), the last five Kotest versions (6.3.0, 6.2.7,
  6.1.11, 6.0.7, 5.9.1) on both tools, all on JDK 21.
- Surefire 2.x differs from 3.x: parameterized cases are `name{types}[n]`,
  Kotest tests are reported by their own name only, and inner (@Nested)
  classes only run when named in `-Dtest` (the adapter names them).
- Kotest 5 + Surefire 3.0-3.5 reports every test with name="" (no Surefire
  setting fixes it); 3.5.4-3.5.6 also put classname=<container> (the
  <testsuite name> is still the spec: `report_class`). Failures are placed by
  the spec-file line in the stack trace (`results.lua` match_by_failure_line);
  passes can't be placed. Surefire 3.6+ reports own names, like 2.22 (probed
  3.5.3/3.5.4/3.5.6/3.6.0/3.6.1/3.7.0). Kotest 4 + Surefire 3 reports only
  top-level blocks.
- Neovim 0.10 turns Lua strings with NUL bytes into Blobs when passed to
  `vim.fn` (E976 in sha256): never pass "\0" to vim.fn.

## Debugging a run

- Print the spec: `adapter.build_spec({ tree = tree })` gives `command`, `cwd`,
  `env` and `context.invocation` (with `results_file`, `report_dirs`).
- Run that command yourself in a sample project; Gradle events are JSON lines in
  the `-PneotestKotlinOutput` file, Maven results in `target/surefire-reports`.
- Feed them to `adapter.results(spec, { code = 1, output = <log> }, tree)`.
- Discovery problems: `require("neotest-kotlin.discover").parse(path, src)`
  returns the nested position list.

## Release

Move the `Unreleased` entries in `CHANGELOG.md` under the new version and
commit, push `main`, then push a tag (`git tag v0.2.0 && git push origin v0.2.0`).
Also manual: Run workflow on a `v*` tag (`workflow_dispatch`).
`release.yml` job `verify` (no secrets) checks the owner started it (`github.triggering_actor`), the ref is a `v*` tag, the tag is on main, CI passed for
that commit (waits up to 60 min) and CHANGELOG has `## [<ver>]`. Job `publish`
runs in the `release` environment (owner approval required, only `v*` tags,
holds `LUAROCKS_API_KEY`): makes `neotest-kotlin-jvm-<ver>-1.rockspec` from the
scm-1 rockspec, packs the `.src.rock`, uploads it and creates a GitHub release.
Third-party actions there are pinned to commit SHAs; `dkjson` is pinned (2.8-1)
because `luarocks upload` loads it next to the key. Rulesets: only admins
create/move/delete `v*` tags or force-push/delete `main`. Never commit versioned rockspecs; the scm-1 file only changes when
modules, dependencies or shipped folders change.

## GitHub settings (not in the repo)

- Ruleset "Protect main": PR with 1 code-owner approval, squash only, required
  CI checks (every ci.yml job except the nightly unit tests, by job name), no
  force-push/deletion; admins bypass. Renaming/adding a CI job means updating
  the required checks there.
- Ruleset "Release tags": only admins create/move/delete `v*` tags.
- Environment `release`: owner approval, `v*` tags only, holds LUAROCKS_API_KEY.
- CI from outside contributors waits for approval; Dependabot alerts and
  security updates, secret scanning with push protection, private
  vulnerability reporting are on.

## Working agreements

- Don't commit, push or tag unless asked.
- Docs (README and `doc/neotest-kotlin.txt`) use plain, simple English: short
  sentences, no buzzwords. Keep enough detail; don't strip features.
- Keep README and the help file in sync; CONTRIBUTING.md and this file too
  when commands, layout or the release process change.
- Add a line under `Unreleased` in CHANGELOG.md for every user-visible change.
- The other Kotlin neotest adapter is named only in the Alternatives section of README and help.
- Be honest about what was tested; say what wasn't.
