local h = require("tests.helpers")
local adapter = require("neotest-kotlin")
local config = require("neotest-kotlin.config")
local project = require("neotest-kotlin.project")

describe("project detection", function()
  before_each(function()
    config.setup({})
    project.clear_cache()
  end)

  it("finds gradle modules and the settings root", function()
    local m = project.module_for(h.fixture("gradle/app/src/test/kotlin/com/example/CalcTest.kt"))
    assert.equal("gradle", m.tool)
    assert.equal(h.fixture("gradle"), m.root)
    assert.equal(h.fixture("gradle/app"), m.dir)
    assert.equal("app", m.rel)
    assert.equal(":app", project.gradle_project_path(m))
  end)

  it("finds maven modules and the reactor root", function()
    local m = project.module_for(h.fixture("maven/core/src/test/kotlin/com/example/CalcTest.kt"))
    assert.equal("maven", m.tool)
    assert.equal(h.fixture("maven"), m.root)
    assert.equal("core", m.rel)
  end)

  it("returns the build root for neotest", function()
    assert.equal(h.fixture("gradle"), adapter.root(h.fixture("gradle/app/src")))
    assert.equal(h.fixture("maven"), adapter.root(h.fixture("maven/core")))
  end)

  it("detects kotest versions from build files", function()
    local g = project.module_for(h.fixture("gradle/app/src/test/kotlin/com/example/CalcTest.kt"))
    assert.equal(5, project.kotest_version(g))
    local m = project.module_for(h.fixture("maven/core/src/test/kotlin/com/example/CalcTest.kt"))
    assert.equal(6, project.kotest_version(m))
  end)

  it("maps source sets to gradle tasks", function()
    local m = { root = "/r", dir = "/r/app", rel = "app", tool = "gradle" }
    assert.equal("test", project.gradle_task(m, "/r/app/src/test/kotlin/A.kt"))
    assert.equal("jvmTest", project.gradle_task(m, "/r/app/src/commonTest/kotlin/A.kt"))
    assert.equal("jvmTest", project.gradle_task(m, "/r/app/src/jvmTest/kotlin/A.kt"))
    assert.equal("integrationTest", project.gradle_task(m, "/r/app/src/integrationTest/kotlin/A.kt"))
    assert.equal("testDebugUnitTest", project.gradle_task(m, "/r/app/src/androidUnitTest/kotlin/A.kt"))
    config.setup({ gradle = { task = "check" } })
    assert.equal("check", project.gradle_task(m, "/r/app/src/test/kotlin/A.kt"))
  end)
end)

describe("test file detection", function()
  before_each(function()
    config.setup({})
  end)

  it("accepts kotlin files in test source sets", function()
    assert.is_true(adapter.is_test_file("/p/app/src/test/kotlin/com/A.kt"))
    assert.is_true(adapter.is_test_file("/p/app/src/jvmTest/kotlin/A.kt"))
    assert.is_true(adapter.is_test_file("/p/app/src/integrationTest/kotlin/A.kt"))
    assert.is_true(adapter.is_test_file("/home/me/src/project/app/src/test/kotlin/A.kt"))
  end)

  it("rejects production code and other files", function()
    assert.is_false(adapter.is_test_file("/p/app/src/main/kotlin/ATest.kt"))
    assert.is_false(adapter.is_test_file("/p/app/src/test/java/ATest.java"))
    assert.is_false(adapter.is_test_file("/home/me/src/project/app/src/main/kotlin/A.kt"))
  end)

  it("falls back to file names for non standard layouts", function()
    assert.is_true(adapter.is_test_file("/p/test/FooTest.kt"))
    assert.is_true(adapter.is_test_file("/p/test/FooSpec.kt"))
    assert.is_false(adapter.is_test_file("/p/test/Foo.kt"))
  end)

  it("filters build output and main directories", function()
    assert.is_false(adapter.filter_dir("build", "app/build", "/p"))
    assert.is_false(adapter.filter_dir("target", "core/target", "/p"))
    assert.is_false(adapter.filter_dir("main", "app/src/main", "/p"))
    assert.is_true(adapter.filter_dir("test", "app/src/test", "/p"))
  end)
end)

describe("project detection on disk", function()
  before_each(function()
    config.setup({})
    project.clear_cache()
  end)

  local test_file = "src/test/kotlin/ATest.kt"

  it("treats a lone build.gradle as its own root", function()
    local dir = h.tempdir()
    h.tree_on_disk(dir, { ["build.gradle"] = "", [test_file] = "" })
    local m = project.module_for(dir .. "/" .. test_file)
    assert.equal(dir, m.root)
    assert.equal("", m.rel)
    assert.equal("", project.gradle_project_path(m))
    assert.same({ "gradle" }, project.gradle_command(m))
  end)

  it("uses the top-most wrapper as root when there is no settings file", function()
    local dir = h.tempdir()
    h.tree_on_disk(dir, { gradlew = "", ["lib/build.gradle.kts"] = "", ["lib/" .. test_file] = "" })
    local m = project.module_for(dir .. "/lib/" .. test_file)
    assert.equal(dir, m.root)
    assert.equal("lib", m.rel)
    assert.same({ dir .. "/gradlew" }, project.gradle_command(m))
  end)

  it("maps nested gradle projects to project paths", function()
    local dir = h.tempdir()
    h.tree_on_disk(dir, {
      ["settings.gradle"] = "",
      ["services/api/build.gradle"] = "",
      ["services/api/" .. test_file] = "",
    })
    local m = project.module_for(dir .. "/services/api/" .. test_file)
    assert.equal(":services:api", project.gradle_project_path(m))
  end)

  it("supports command overrides", function()
    local m = { root = "/r", dir = "/r/a", rel = "a", tool = "gradle" }
    config.setup({ gradle = { command = "gradle9" } })
    assert.same({ "gradle9" }, project.gradle_command(m))
    config.setup({
      gradle = {
        command = function(root)
          return root .. "/custom"
        end,
      },
    })
    assert.same({ "/r/custom" }, project.gradle_command(m))
    config.setup({ maven = { command = { "mvnd", "-q" } } })
    assert.same({ "mvnd", "-q" }, project.maven_command(m))
  end)

  it("finds the maven wrapper and the reactor root without .mvn", function()
    local dir = h.tempdir()
    h.tree_on_disk(dir, {
      ["pom.xml"] = "",
      mvnw = "",
      ["a/pom.xml"] = "",
      ["a/b/pom.xml"] = "",
      ["a/b/" .. test_file] = "",
    })
    local m = project.module_for(dir .. "/a/b/" .. test_file)
    assert.equal("maven", m.tool)
    assert.equal(dir, m.root)
    assert.equal("a/b", m.rel)
    assert.same({ dir .. "/mvnw" }, project.maven_command(m))
  end)

  it("falls back to mvn on $PATH", function()
    local dir = h.tempdir()
    h.tree_on_disk(dir, { ["pom.xml"] = "", [test_file] = "" })
    assert.same({ "mvn" }, project.maven_command(project.module_for(dir .. "/" .. test_file)))
  end)

  it("picks the closest build when Gradle and Maven files coexist", function()
    local dir = h.tempdir()
    h.tree_on_disk(dir, { ["pom.xml"] = "", ["app/build.gradle.kts"] = "", ["app/" .. test_file] = "" })
    local file = dir .. "/app/" .. test_file
    assert.equal("gradle", project.module_for(file).tool)
    config.setup({ build_tool = "maven" })
    project.clear_cache()
    assert.equal("maven", project.module_for(file).tool)
    config.setup({ build_tool = "gradle" })
    project.clear_cache()
    assert.equal("gradle", project.module_for(file).tool)
  end)

  it("returns no module or root outside of builds", function()
    local dir = h.tempdir()
    h.write(dir .. "/" .. test_file)
    assert.is_nil(project.module_for(dir .. "/" .. test_file))
    assert.is_nil(adapter.root(dir))
  end)

  it("resolves kotest versions through version catalog references", function()
    local dir = h.tempdir()
    h.tree_on_disk(dir, {
      ["settings.gradle.kts"] = "",
      ["build.gradle.kts"] = "dependencies { testImplementation(libs.kotest.runner) }\n",
      ["gradle/libs.versions.toml"] = table.concat({
        "[versions]",
        'kt = "5.8.0"',
        "[libraries]",
        'kotest-runner = { module = "io.kotest:kotest-runner-junit5", version.ref = "kt" }',
      }, "\n"),
    })
    local m = project.module_for(dir)
    assert.equal(5, project.kotest_version(m))
    -- cached
    assert.equal(5, project.kotest_version(m))
  end)

  it("resolves kotest versions through maven properties", function()
    local dir = h.tempdir()
    h.write(
      dir .. "/pom.xml",
      table.concat({
        "<properties><k.v>4.6.4</k.v></properties>",
        "<dependency><artifactId>kotest-runner-junit5-jvm</artifactId><version>${k.v}</version></dependency>",
      }, "\n")
    )
    assert.equal(4, project.kotest_version(project.module_for(dir)))
  end)

  it("reads the minor kotest version, newest first", function()
    local dir = h.tempdir()
    h.write(
      dir .. "/build.gradle.kts",
      table.concat({
        'testImplementation("io.kotest:kotest-runner-junit5:6.0.7")',
        'testImplementation("io.kotest:kotest-assertions-core:6.1.11")',
      }, "\n")
    )
    assert.same({ 6, 1 }, { project.kotest_version(project.module_for(dir)) })
    -- cached with the minor number
    assert.same({ 6, 1 }, { project.kotest_version(project.module_for(dir)) })

    local catalog = h.tempdir()
    h.tree_on_disk(catalog, {
      ["build.gradle.kts"] = "",
      ["gradle/libs.versions.toml"] = table.concat({
        "[versions]",
        'kotest = "6.0.7"',
        "[libraries]",
        'kotest-runner = { module = "io.kotest:kotest-runner-junit5", version.ref = "kotest" }',
      }, "\n"),
    })
    assert.same({ 6, 0 }, { project.kotest_version(project.module_for(catalog)) })

    local pom = h.tempdir()
    h.write(
      pom .. "/pom.xml",
      "<properties><kotest.version>6.0.3</kotest.version></properties>\n<version>${kotest.version}</version>"
    )
    assert.same({ 6, 0 }, { project.kotest_version(project.module_for(pom)) })
  end)

  it("reads a kotest version setting as a number or a string", function()
    local dir = h.tempdir()
    config.setup({ kotest = { version = 5 } })
    assert.same({ 5 }, { project.kotest_version(project.module_for(dir)) })
    config.setup({ kotest = { version = "6.0" } })
    assert.same({ 6, 0 }, { project.kotest_version(project.module_for(dir)) })
    config.setup({ kotest = { version = "6" } })
    assert.same({ 6 }, { project.kotest_version(project.module_for(dir)) })
  end)

  it("returns nil when kotest is not used", function()
    local dir = h.tempdir()
    h.write(dir .. "/build.gradle", "dependencies { testImplementation 'junit:junit:4.13.2' }\n")
    assert.is_nil(project.kotest_version(project.module_for(dir)))
    -- "not found" is cached too
    assert.is_nil(project.kotest_version(project.module_for(dir)))
    config.setup({ kotest = { version = 6 } })
    assert.equal(6, project.kotest_version(project.module_for(dir)))
  end)

  it("falls back to the default task when an override returns nil", function()
    local m = { root = "/r", dir = "/r/app", rel = "app", tool = "gradle" }
    config.setup({
      gradle = {
        task = function(ctx)
          return ctx.source_set == "slowTest" and "slow" or nil
        end,
      },
    })
    assert.equal("slow", project.gradle_task(m, "/r/app/src/slowTest/kotlin/A.kt"))
    assert.equal("test", project.gradle_task(m, "/r/app/src/test/kotlin/A.kt"))
    assert.equal("test", project.gradle_task(m, "/r/app/src/benchmarks/kotlin/A.kt"))
    assert.equal("test", project.gradle_task(m, "/r/app/FooTest.kt"))
  end)
end)
