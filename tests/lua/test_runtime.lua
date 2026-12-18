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

  nativeUiFunctionsAreCollectedWithoutCallingThem = function(t)
    local ffi = require("ffi")
    ffi.cdef("int abs(int value);")
    local native = ffi.C.abs
    local calls = 0
    local callback = ffi.cast("float (*)(void)", function()
      calls = calls + 1
      return 316
    end)
    local function unexpectedMetamethod() error("capability detection used a cdata metamethod") end
    local record = ffi.metatype("struct { int value; }", { __tostring = unexpectedMetamethod, __eq = unexpectedMetamethod })
    local unsupported = {
      header = record(),
      drawRect = ffi.new("uint64_t", 1),
      dummy = ffi.cast("void *", callback),
      endGroup = ffi.cast("void (*)(void)", nil),
      drawCircle = ffi.new("void (*[1])(void)"),
      itemRectMax = ffi.typeof("void (*)(void)"),
    }
    local ui = { getCursorX = native, availableSpaceX = callback, text = noop }
    for name, value in pairs(unsupported) do ui[name] = value end
    local adapter = runtime.new({ ui = ui, clock = { now = callback } })
    t.equal(calls, 0)
    for _, name in ipairs({ "getCursorX", "availableSpaceX", "text" }) do
      t.equal(adapter.capabilities.ui[name], true)
      t.equal(adapter.ui[name], ui[name])
    end
    for name in pairs(unsupported) do
      t.equal(adapter.capabilities.ui[name], false)
      t.equal(adapter.ui[name], nil)
      t.reject("ui." .. name .. " is unavailable", adapter.call("ui", name))
    end
    t.equal(adapter.capabilities.clock.now, false)
    t.equal(adapter.call("ui", "getCursorX", -12), 12)
    t.equal(adapter.call("ui", "availableSpaceX"), 316)
    t.equal(calls, 1)
    callback:free()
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
    local json = require("lib/json")
    local fixture = require("fake_network")
    local fakeUi = require("fake_ui")
    local oldScript, oldUi, oldAc, oldIo, oldWeb = _G.script, _G.ui, _G.ac, _G.io, _G.web
    local oldVec2, oldRgbm = _G.vec2, _G.rgbm
    local oldEntry = package.loaded.openshelf
    local fake = fakeUi.new()
    local configReads, requests, respond = 0, 0
    local source = {
      id = "acmods-official", priority = 10, enabled = true, url = "https://openshelf.acmods.cn/api/v1/index.json",
      hostAllowlist = { "openshelf.acmods.cn", "github.com" },
    }
    local config = assert(json.encode({ defaultRegistry = source, defaultMirrors = json.array() }))
    local inventory = "apps/lua/openshelf/companion-files.txt\napps/lua/openshelf/openshelf.lua\n"
    local radar = fixture.app("csp-radar")
    radar.name = "目录中的雷达"
    _G.script, _G.ui, _G.vec2, _G.rgbm = {}, fake.native, fakeUi.vec2, fakeUi.rgbm
    _G.ac = { FolderID = { Root = 42 }, getFolder = function(id)
      t.equal(id, 42)
      return "C:/FakeAC"
    end }
    _G.io = {
      getAttributes = function(filename)
        local directory = filename == "C:/FakeAC/apps" or filename == "C:/FakeAC/apps/lua"
          or filename == "C:/FakeAC/apps/lua/openshelf"
        local file = filename:match("/defaults%.json$") or filename:match("/companion%-files%.txt$")
          or filename:match("/manifest%.ini$")
        return { exists = directory or file ~= nil, isDirectory = directory, isReparsePoint = false }
      end,
      load = function(path)
        if path:match("/companion%-files%.txt$") then return inventory end
        if path:match("/manifest%.ini$") then return "[ABOUT]\nVERSION = 1.0.0-alpha.1\n" end
        t.equal(path, "C:/FakeAC/apps/lua/openshelf/defaults.json")
        configReads = configReads + 1
        return config
      end,
    }
    _G.web = { get = function(url, callback)
      t.equal(url, source.url)
      requests, respond = requests + 1, callback
    end }
    local ok, err = pcall(function()
      package.loaded.openshelf = nil
      require("openshelf")
      t.equal(requests, 0)
      local function draw() _G.script.windowMain(0) end
      fake.frame(draw)
      t.equal(fake.labels[source.url], nil)
      assert(fake.labels["正在同步货架…"])
      t.equal(fake.labels["雷达"], nil)
      t.equal(fake.labels["手电筒"], nil)
      fake.frame(draw)
      t.equal(requests, 1)
      respond(nil, { status = 200, body = assert(json.encode(fixture.index(source, { radar }))) })
      fake.frame(draw)
      assert(fake.labels["目录中的雷达"])
      assert(fake.labels["v1.0.0-alpha.1"])
      assert(fake.labels["神力科莎开源插件商店"])
      assert(fake.labels["在线"])
      t.equal(fake.labels[source.url], nil)
      fake.mouse = fakeUi.vec2(20, 145)
      fake.frame(draw)
      assert(fake.labels[source.url])
      t.equal(fake.labels["目录中的雷达"], nil)
      local diagnostics = fake.labels["+ 诊断日志"][1]
      fake.mouse = fakeUi.vec2(diagnostics.child.x + diagnostics.from.x + 2, diagnostics.child.y + diagnostics.from.y + 5)
      fake.frame(draw)
      assert(fake.labels["openshelf.acmods.cn · 重定向由 CSP 跟随，仅校验初始网址。"])
    end)
    _G.script, _G.ui, _G.ac, _G.io, _G.web = oldScript, oldUi, oldAc, oldIo, oldWeb
    _G.vec2, _G.rgbm = oldVec2, oldRgbm
    package.loaded.openshelf = oldEntry
    assert(ok, err)
    t.equal(configReads, 1)
    t.equal(requests, 1)
    t.equal(fake.labels["可更新"], nil)
  end,
}
