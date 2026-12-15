local hash = require("lib/hash")
local runtime = require("lib/runtime")

local function noop() end

return {
  redirectPolicies = function(t)
    local web = { get = noop, request = noop }
    local unconfigured = runtime.new({ web = web }).capabilities.web
    t.equal(unconfigured.redirectSafe, false)
    t.equal(unconfigured.followsRedirects, false)

    local following = runtime.new({ web = web }, { redirectPolicy = "follow" }).capabilities.web
    t.equal(following.get, true)
    t.equal(following.request, true)
    t.equal(following.redirectSafe, false)
    t.equal(following.followsRedirects, true)
    t.equal(web.redirectSafe, nil)

    local strict = runtime.new({ web = { get = noop, redirectSafe = true } },
      { redirectPolicy = "follow" }).capabilities.web
    t.equal(strict.redirectSafe, true)
    t.equal(strict.followsRedirects, false)
  end,

  fullCapabilities = function(t)
    local md5Calls, shaCalls = 0, 0
    local env = {
      web = { get = function(url) return url, nil, "third result" end, request = noop },
      io = { scanZip = noop, loadFromZip = noop, save = noop, createFileDir = noop, dirExists = noop, scanDir = noop },
      ac = {
        uninstallApp = noop, restartApp = noop, noticeNewApp = noop,
        INIConfig = { load = noop },
        getPatchVersionCode = function() return 4302 end,
        checksumMD5 = function(bytes)
          md5Calls = md5Calls + 1
          if bytes == "error" then error("native failure") end
          return hash.md5(bytes):upper()
        end,
        checksumSHA256 = function(bytes)
          shaCalls = shaCalls + 1
          if bytes == "malformed" then return "invalid format" end
          return (hash.sha256(bytes):gsub("..", function(hex) return string.char(tonumber(hex, 16)) end))
        end,
      },
      storage = { read = noop, writeAtomic = noop },
      clock = { now = function() return 123 end },
    }
    local adapter = runtime.new(env)
    for _, group in ipairs({ "web", "io", "ac", "storage", "clock" }) do
      for name in pairs(env[group]) do
        t.equal(adapter.capabilities[group][name], true)
      end
    end
    t.equal(adapter.ac.INIConfig, env.ac.INIConfig)
    t.equal(adapter.csp.status, "supported")
    t.equal(adapter.csp.build, 4302)
    t.equal(adapter.capabilities.checksum.md5, true)
    t.equal(adapter.capabilities.checksum.sha256, true)
    local url, second, third = adapter.call("web", "get", "https://example.com")
    t.equal(url, "https://example.com")
    t.equal(second, nil)
    t.equal(third, "third result")
    t.equal(adapter.call("clock", "now"), 123)
    t.equal(adapter.checksum.md5("abc"), hash.md5("abc"))
    t.equal(adapter.checksum.sha256("abc"), hash.sha256("abc"))
    t.equal(md5Calls, 2)
    t.equal(shaCalls, 2)
    t.equal(adapter.checksum.md5("error"), hash.md5("error"))
    t.equal(adapter.checksum.sha256("malformed"), hash.sha256("malformed"))
  end,

  missingOptionalAndInvalidCapabilities = function(t)
    local adapter = runtime.new({
      web = { get = noop, request = true },
      io = { save = function() error("read-only") end },
      ac = { getPatchVersionCode = function() return 4301 end, checksumMD5 = function() return string.rep("0", 32) end },
    })
    t.equal(adapter.capabilities.web.get, true)
    t.equal(adapter.capabilities.web.request, false)
    t.equal(adapter.capabilities.io.scanZip, false)
    t.equal(adapter.capabilities.ac.INIConfig, false)
    t.equal(adapter.capabilities.ac.checksumMD5, true)
    t.equal(adapter.capabilities.checksum.md5, false)
    t.equal(adapter.capabilities.checksum.sha256, false)
    t.equal(adapter.csp.status, "below_baseline")
    t.equal(adapter.checksum.md5("a\0b"), hash.pure.md5("a\0b"))
    t.reject("web.request is unavailable", adapter.call("web", "request"))
    t.reject("read-only", adapter.call("io", "save"))
  end,

  allCapabilitiesMissing = function(t)
    local missing = setmetatable({}, { __index = function() error("unavailable") end })
    for _, environment in ipairs({ {}, missing, { io = missing, ac = false, web = "absent" } }) do
      local adapter = runtime.new(environment)
      t.equal(adapter.csp.status, "unknown")
      t.equal(adapter.csp.build, nil)
      for _, capabilities in pairs(adapter.capabilities) do
        for _, available in pairs(capabilities) do t.equal(available, false) end
      end
      t.reject("unavailable", adapter.call("ac", "restartApp"))
      t.equal(adapter.checksum.sha256("a\0b"), hash.pure.sha256("a\0b"))
    end
    t.equal(runtime.new({ ac = { getPatchVersionCode = function() return "4302" end } }).csp.status, "unknown")
  end,

  entryWithFakeUi = function(t)
    local oldScript, oldUi = _G.script, _G.ui
    local shown = {}
    _G.script, _G.ui = {}, {
      header = function(value) shown.header = value end,
      text = noop, separator = noop, textWrapped = noop, offsetCursorY = noop,
      textDisabled = function(value) shown.registry = value end,
    }
    local ok, err = pcall(function()
      require("openshelf")
      _G.script.windowMain(0)
    end)
    _G.script, _G.ui = oldScript, oldUi
    assert(ok, err)
    t.equal(shown.header, "OpenShelf Companion")
    assert(shown.registry:find("https://openshelf.acmods.cn/api/v1/index.json", 1, true))
  end,
}
