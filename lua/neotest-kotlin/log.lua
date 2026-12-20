---Logging to `stdpath("log")/neotest-kotlin.log` through neotest's logger.
---
---Use: `log.debug("found", count, "tests in", path)`. Tables are written with
---vim.inspect. What goes in at which level is described in CLAUDE.md.
---
---The level is the adapter's `log_level` setting, or neotest's own
---`log_level` when that is not set (read on every call, so it follows
---`require("neotest").setup()` even when that runs after this module loads).
local M = {}

local NAME = "neotest-kotlin"
local LEVELS = { "trace", "debug", "info", "warn", "error" }

---@type neotest.Logger?
local logger

---The level to log at: our `log_level` setting, else neotest's, else WARN.
---Names ("debug") and numbers (vim.log.levels.DEBUG) both work.
---@return integer
local function current_level()
  local level = require("neotest-kotlin.config").options.log_level
  if level == nil then
    local ok, neotest_config = pcall(require, "neotest.config")
    level = ok and neotest_config.log_level or nil
  end
  if type(level) == "string" then
    level = vim.log.levels[level:upper()]
  end
  return level or vim.log.levels.WARN
end

---The logger, created on first use. Returns nil when it can't be created yet
---(fast context) or at all (neotest without `neotest.logging`).
---@return neotest.Logger?
local function get()
  if logger == nil then
    -- Creating the logger needs vim.fn (not allowed in fast contexts).
    if vim.in_fast_event() then
      return nil
    end
    local ok, base = pcall(require, "neotest.logging")
    if ok and base and base.new then
      -- source_offset 1: report the caller of M.<level>(), not this file
      logger = base.new(NAME, { level = current_level(), source_offset = 1 })
    else
      logger = false -- never try again
    end
  end
  return logger or nil
end

-- M.trace, M.debug, M.info, M.warn, M.error
for _, name in ipairs(LEVELS) do
  ---@param ... any
  M[name] = function(...)
    local l = get()
    if not l then
      return
    end
    -- neotest's logger fixes its level when created; update it on every call
    -- so a later change of the setting takes effect.
    l._level = current_level()
    l[name](...)
  end
end

---Path of the log file (nil if it can't be created).
---@return string?
function M.get_filename()
  local l = get()
  return l and l:get_filename() or nil
end

-- Create the logger on the main loop when the adapter is loaded.
get()

return M
