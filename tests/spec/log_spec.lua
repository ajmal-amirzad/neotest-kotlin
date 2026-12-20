local h = require("tests.helpers")
local config = require("neotest-kotlin.config")
local log = require("neotest-kotlin.log")

describe("log", function()
  after_each(function()
    config.setup({})
  end)

  it("writes to neotest-kotlin.log in the log directory", function()
    local file = log.get_filename()
    assert.equal(vim.fn.stdpath("log") .. "/neotest-kotlin.log", file)
  end)

  it("honours log_level and names the calling file", function()
    local file = log.get_filename()
    local marker = ("marker%.0f"):format(vim.uv.hrtime())
    config.setup({ log_level = vim.log.levels.ERROR })
    log.debug(marker .. "-hidden")
    config.setup({ log_level = "debug" })
    log.debug(marker .. "-shown", { a = 1 })
    local content = h.read(file)
    assert.is_nil(content:find(marker .. "-hidden", 1, true))
    local start = content:find("[^\n]*" .. marker .. "%-shown")
    assert.truthy(start)
    local entry = content:sub(start)
    assert.truthy(entry:match("^DEBUG"))
    assert.truthy(entry:match("^[^\n]*log_spec%.lua:%d+"))
    -- tables are written with vim.inspect (over several lines)
    assert.truthy(entry:match("^[^\n]*{%s*a = 1%s*}"))
  end)

  it("follows neotest's log_level when its own is not set", function()
    local neotest_config = require("neotest.config")
    local orig = neotest_config.log_level
    neotest_config.log_level = vim.log.levels.DEBUG
    local marker = ("follow%.0f"):format(vim.uv.hrtime())
    log.debug(marker)
    neotest_config.log_level = orig
    assert.truthy(h.read(log.get_filename()):find(marker, 1, true))
  end)

  ---Load a fresh copy of the log module, run `fn` with it, then restore.
  local function with_fresh_log(fn)
    local saved = package.loaded["neotest-kotlin.log"]
    package.loaded["neotest-kotlin.log"] = nil
    local ok, err = pcall(fn)
    package.loaded["neotest-kotlin.log"] = saved
    assert(ok, err)
  end

  it("skips logging in fast contexts until the logger exists", function()
    with_fresh_log(function()
      local fresh, filename, done
      vim.uv.new_timer():start(0, 0, function()
        fresh = require("neotest-kotlin.log")
        fresh.warn("from a fast context") -- must not error
        filename = fresh.get_filename()
        done = true
      end)
      vim.wait(1000, function()
        return done
      end)
      assert.is_true(done)
      assert.is_nil(filename)
      -- back on the main loop the logger is created
      assert.is_string(fresh.get_filename())
    end)
  end)

  it("stays silent when neotest has no logger", function()
    local saved = package.loaded["neotest.logging"]
    package.loaded["neotest.logging"] = {}
    with_fresh_log(function()
      local fresh = require("neotest-kotlin.log")
      fresh.error("nowhere to write")
      assert.is_nil(fresh.get_filename())
    end)
    package.loaded["neotest.logging"] = saved
  end)
end)
