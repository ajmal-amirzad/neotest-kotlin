NVIM ?= nvim

# Keep log files written during tests (neotest.log, neotest-kotlin.log) out of
# the user's own Neovim state directory.
export XDG_STATE_HOME := $(CURDIR)/.tests/state

.PHONY: test integration coverage format lint

test:
	$(NVIM) --headless -u tests/minimal_init.lua \
		-c "PlenaryBustedDirectory tests/spec {minimal_init = 'tests/minimal_init.lua', sequential = true}"

# Runs the real-build integration tests (needs a JDK, Gradle and Maven on $PATH and network access).
integration:
	NEOTEST_KOTLIN_INTEGRATION=1 $(NVIM) --headless -u tests/minimal_init.lua \
		-c "PlenaryBustedDirectory tests/integration {minimal_init = 'tests/minimal_init.lua', sequential = true, timeout = 3600000}"

COVERAGE_DIR ?= .tests/coverage
COVERAGE_MIN ?= 0

# Line coverage of lua/neotest-kotlin/ by the unit tests.
coverage:
	rm -rf $(COVERAGE_DIR) && mkdir -p $(COVERAGE_DIR)
	NEOTEST_KOTLIN_COVERAGE=$(abspath $(COVERAGE_DIR)) $(NVIM) --headless -u tests/coverage/init.lua \
		-c "PlenaryBustedDirectory tests/spec {minimal_init = 'tests/coverage/init.lua', sequential = true}"
	$(NVIM) --headless -u NONE -l tests/coverage/report.lua $(abspath $(COVERAGE_DIR)) $(CURDIR) $(COVERAGE_MIN)

format:
	stylua lua tests

lint:
	stylua --check lua tests
