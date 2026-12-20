rockspec_format = "3.0"
package = "neotest-kotlin-jvm"
version = "scm-1"

source = {
  url = "git+https://github.com/ajmal-amirzad/neotest-kotlin",
}

description = {
  summary = "neotest adapter for Kotlin: Kotest, kotlin.test and JUnit 4/5/6 with Gradle and Maven",
  detailed = [[
Run and debug Kotlin tests from Neovim with neotest. Supports Kotest, kotlin.test and JUnit, in Gradle and Maven projects.
]],
  homepage = "https://github.com/ajmal-amirzad/neotest-kotlin",
  issues_url = "https://github.com/ajmal-amirzad/neotest-kotlin/issues",
  license = "MIT",
  labels = { "neovim", "neotest", "kotlin", "kotest", "junit", "gradle", "maven" },
}

dependencies = {
  "lua >= 5.1",
  "neotest",
  "nvim-nio",
}

build = {
  type = "builtin",
  modules = {
    ["neotest-kotlin"] = "lua/neotest-kotlin/init.lua",
    ["neotest-kotlin.command"] = "lua/neotest-kotlin/command.lua",
    ["neotest-kotlin.config"] = "lua/neotest-kotlin/config.lua",
    ["neotest-kotlin.discover"] = "lua/neotest-kotlin/discover.lua",
    ["neotest-kotlin.log"] = "lua/neotest-kotlin/log.lua",
    ["neotest-kotlin.project"] = "lua/neotest-kotlin/project.lua",
    ["neotest-kotlin.reports"] = "lua/neotest-kotlin/reports.lua",
    ["neotest-kotlin.results"] = "lua/neotest-kotlin/results.lua",
    ["neotest-kotlin.util"] = "lua/neotest-kotlin/util.lua",
  },
  -- the Gradle init script and the :help file
  copy_directories = { "doc", "scripts" },
}
