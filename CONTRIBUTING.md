# Contributing

Thanks for helping with neotest-kotlin. Bug reports, ideas and pull requests
are all welcome.

## Reporting a bug

Use the [bug report form](https://github.com/ajmal-amirzad/neotest-kotlin/issues/new?template=bug_report.yml).
The most useful things to include:

- The test code that goes wrong (a small example is best).
- Your Neovim, Gradle or Maven, and test framework versions.
- What you expected and what happened.
- The log file: set `log_level = vim.log.levels.DEBUG` in the adapter
  settings (`require("neotest-kotlin")({ log_level = vim.log.levels.DEBUG })`),
  run the test again, and attach the file from
  `:lua print(require("neotest-kotlin.log").get_filename())`.

For questions and ideas, open a
[blank issue](https://github.com/ajmal-amirzad/neotest-kotlin/issues/new).

## Setting up

You need Neovim 0.10 or newer, `make`, `git`, and the Kotlin tree-sitter parser
(`:TSInstall kotlin`). For the integration tests you also need a JDK, Gradle and
Maven.

```sh
git clone https://github.com/ajmal-amirzad/neotest-kotlin
cd neotest-kotlin
make test
```

The tests need neotest, nvim-nio and plenary.nvim. They are taken from
`$NEOTEST_KOTLIN_DEPS`, your lazy.nvim plugin folder, or cloned into `.tests/`
the first time you run them.

## Commands

| Command | What it does |
|---|---|
| `make test` | Unit tests. Fast, no JDK needed. |
| `make coverage` | Unit tests plus line coverage per file. Add `COVERAGE_MIN=99` to fail below 99%. |
| `make integration` | Runs real Gradle and Maven builds. Slow, needs a JDK, `gradle`, `mvn` and network. |
| `make lint` | Checks formatting with [StyLua](https://github.com/JohnnyMorganz/StyLua). |
| `make format` | Formats the code with StyLua. |

### Integration tests

The integration tests build small sample projects with real Gradle and Maven
and check every result against what really ran (each sample test writes its
name to a file). They are in `tests/integration/`:

| File | What it checks |
|---|---|
| `junit_spec.lua` | JUnit 4, 5 and 6 and kotlin.test: every status, failure lines, output, `@Nested`, `@DisplayName`, parameterized and single tests |
| `kotest_spec.lua` | Kotest: every spec style, nested containers, single tests, containers, template names, tests with the same name |
| `regression_spec.lua` | Things that broke once: multi-module builds, same-named classes, compile errors (also through a symlink), stale results, whole-project Maven runs, Failsafe, configuration cache, custom test suites, debugging |
| `support.lua` | Shared helpers and the settings below |

Environment variables pick what to test. All are optional:

| Variable | Default | What it picks |
|---|---|---|
| `NEOTEST_KOTLIN_TOOLS` | `gradle,maven` | Build tools |
| `NEOTEST_KOTLIN_SUITES` | all | `junit4,junit5,junit6,kotest,regression,mixed` (`mixed` needs both tools) |
| `NEOTEST_KOTLIN_GRADLE` | `gradle` | Gradle executable |
| `NEOTEST_KOTLIN_MAVEN` | `mvn` | Maven executable |
| `NEOTEST_KOTLIN_SUREFIRE` | `3.7.0` | Surefire version. Surefire 3 needs Maven 3.6.3 or newer; use `2.22.2` for older Maven |
| `NEOTEST_KOTLIN_KOTEST` | `6.3.0` | Kotest version. On Maven, Kotest 4 (and Kotest 5 with Surefire before 3.6) use Surefire 2.22 |
| `NEOTEST_KOTLIN_KOTLIN` | `2.5.0` | Kotlin version. Kotest before 5.8 needs the Kotlin of its time (1.7 or 1.8) |
| `NEOTEST_KOTLIN_JUNIT4`, `_JUNIT5`, `_JUNIT6` | `4.13.2`, `5.14.5`, `6.1.3` | JUnit versions |

A path that doesn't exist skips that tool. For example, Maven 3.5.4 alone:

```sh
NEOTEST_KOTLIN_TOOLS=maven \
NEOTEST_KOTLIN_MAVEN=/path/to/apache-maven-3.5.4/bin/mvn \
NEOTEST_KOTLIN_SUREFIRE=2.22.2 \
make integration
```

Give each variable separately (`NEOTEST_KOTLIN_GRADLE=... NEOTEST_KOTLIN_MAVEN=...`).
A test whose tool can't be found is skipped, not failed: its line in the output
says `pending` and `not found`. Check for those before you trust a pass.

All suites on one Gradle and one Maven take about 10 minutes once the
dependencies are downloaded. CI runs them on Gradle 9.9.4 and Maven 3.10.3, and
on the last 5 Kotest versions, in parallel (see `.github/workflows/ci.yml`).
CI uses JDK 21. Locally, any JDK from 17 on (JUnit 6 needs 17)
works with current Gradle and Maven.

To run one test file:

```sh
nvim --headless -u tests/minimal_init.lua \
  -c "PlenaryBustedDirectory tests/spec/results_spec.lua {minimal_init = 'tests/minimal_init.lua'}"
```

## Making a change

1. Fork the repo and create a branch.
2. Make your change. Keep it focused on one thing.
3. Add or update tests in `tests/spec/`. Line coverage is kept at 99% or
   higher, so new code needs tests.
4. Run `make format`, `make lint` and `make coverage COVERAGE_MIN=99`.
5. If you change behaviour or settings, update `README.md` and
   `doc/neotest-kotlin.txt` (they should say the same thing).
6. Add a line to the `Unreleased` section of `CHANGELOG.md`.
7. Open a pull request. The template asks what changed and why, how you
   tested it, and has a short checklist. It is merged (as one squashed
   commit) once CI passes and the maintainer has approved it.

CI runs the same checks on Linux and macOS, with Neovim 0.10, stable and
nightly.

## Code layout

| Path | What is in it |
|---|---|
| `lua/neotest-kotlin/init.lua` | The adapter neotest calls, and debugging |
| `lua/neotest-kotlin/discover.lua` | Finds tests with tree-sitter |
| `lua/neotest-kotlin/project.lua` | Finds the build, module, wrapper, task and Kotest version |
| `lua/neotest-kotlin/command.lua` | Builds the Gradle and Maven commands |
| `lua/neotest-kotlin/reports.lua` | Reads Gradle events, JUnit XML and compiler errors |
| `lua/neotest-kotlin/results.lua` | Matches results to tests |
| `lua/neotest-kotlin/config.lua` | Settings and defaults |
| `lua/neotest-kotlin/log.lua` | Writes `neotest-kotlin.log` |
| `lua/neotest-kotlin/util.lua` | File and path helpers |
| `scripts/neotest-kotlin.init.gradle` | Gradle init script that reports results |
| `tests/` | Unit tests, integration tests and fixtures |

## Code style

- Format with StyLua (`stylua.toml`: 2 spaces, 120 columns, double quotes).
- Add type annotations (`---@param`, `---@return`) to public functions.
- Write comments that explain why, not what.
- Log what helps with bug reports through `require("neotest-kotlin.log")`:
  `debug` for decisions and detection, `info` for commands and result counts,
  `warn`/`error` for problems.
- Keep it working on Neovim 0.10.
- If you add or remove a file in `lua/neotest-kotlin/`, update the `modules`
  list in `rockspec/neotest-kotlin-jvm-scm-1.rockspec` (a test checks this).
- Keep the rockspec in `rockspec/`, never in the top folder: lazy.nvim builds
  any plugin with a `*-scm-1.rockspec` at its top level through luarocks, and
  that fails (a test checks this too).

## Releasing (maintainers)

Once: add the `LUAROCKS_API_KEY` secret to the `release` environment (Settings →
Environments → release), with an API key from
<https://luarocks.org/settings/api-keys>. Not as a repository secret. The
environment only accepts `v*` tags and waits for the owner's approval before a
release runs.

```sh
gh secret set LUAROCKS_API_KEY --env release   # paste the key when asked
```

The repo also has two rulesets. "Release tags": only admins can create, move
or delete `v*` tags. "Protect main": changes go through a pull request with a
code-owner approval (`.github/CODEOWNERS`) and passing CI checks; no force-push
or deletion. Admins can bypass both. If you rename or add CI jobs (for example
new Kotest versions in `ci.yml`), update the required checks in "Protect main"
(Settings → Rules), or pull requests wait for checks that never run.

For each release:

1. Move the `Unreleased` entries in `CHANGELOG.md` under the new version and
   date, commit, and push `main`.
2. Push a tag:

   ```sh
   git tag v0.2.0
   git push origin v0.2.0
   ```

3. Approve the run: open the Release run on the Actions tab, then **Review
   deployments → release → Approve and deploy**.

To start a release by hand instead (for example to retry one), push the tag,
then go to Actions → Release → **Run workflow** and pick the tag under "Use
workflow from". Only the repository owner can release: runs started by anyone
else stop at the first check.

The Release workflow first checks that the tag is on `main`, that CI passed for
that commit (it waits for CI to finish) and that `CHANGELOG.md` has a
`## [0.2.0]` section. After your approval it makes
`neotest-kotlin-jvm-0.2.0-1.rockspec` from
`rockspec/neotest-kotlin-jvm-scm-1.rockspec`, builds the `.src.rock`, uploads it to
luarocks.org (rock name `neotest-kotlin-jvm`) and creates a GitHub release with
both files attached. Don't commit the versioned rockspec.

The third-party actions in `release.yml` are pinned to commits. To update one,
replace the hash with the commit of the new version and update the comment.

To upload by hand instead (needs `luarocks` and the tag pushed):

```sh
luarocks new_version rockspec/neotest-kotlin-jvm-scm-1.rockspec 0.2.0 --tag=v0.2.0
luarocks pack neotest-kotlin-jvm-0.2.0-1.rockspec
luarocks upload neotest-kotlin-jvm-0.2.0-1.rockspec --api-key=<key>
```

## License

By contributing, you agree that your contributions are licensed under the
[MIT License](LICENSE).
