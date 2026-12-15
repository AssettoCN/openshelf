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
    local oldScript, oldUi, oldAc, oldIo = _G.script, _G.ui, _G.ac, _G.io
    local oldEntry = package.loaded.openshelf
    local shown = {}
    local configReads, toggled = 0, false
    local config = '{"defaultRegistry":{"url":"https://openshelf.acmods.cn/api/v1/index.json"},'
      .. '"defaultMirrors":[{"id":"ghfast","priority":10,"region":"CN","enabled":true}]}'
    _G.script, _G.ui = {}, {
      separator = noop,
      textWrapped = function(value) shown[value] = true end,
      button = function(label)
        if toggled and label:find("###advanced", 1, true) then
          toggled = false
          return true
        end
      end,
    }
    _G.ac = { FolderID = { ScriptOrigin = 1024 }, getFolder = function(id)
      t.equal(id, 1024)
      return "fake/openshelf"
    end }
    _G.io = { load = function(path)
      t.equal(path, "fake/openshelf/defaults.json")
      configReads = configReads + 1
      return config
    end }
    local ok, err = pcall(function()
      package.loaded.openshelf = nil
      require("openshelf")
      _G.script.windowMain(0)
      t.equal(shown["https://openshelf.acmods.cn/api/v1/index.json"], nil)
      toggled = true
      _G.script.windowMain(0)
    end)
    _G.script, _G.ui, _G.ac, _G.io = oldScript, oldUi, oldAc, oldIo
    package.loaded.openshelf = oldEntry
    assert(ok, err)
    t.equal(configReads, 1)
    for _, label in ipairs({
      "OpenShelf", "神力科莎开源插件商店", "离线", "雷达", "手电筒", "https://openshelf.acmods.cn/api/v1/index.json",
    }) do
      t.equal(shown[label], true)
    end
    t.equal(shown["已安装"], nil)
    t.equal(shown["可更新"], nil)
  end,
}
