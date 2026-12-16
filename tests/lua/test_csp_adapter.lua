local csp = require("lib/csp_adapter")
local controller = require("lib/controller")
local cspUi = require("lib/ui_csp")
local hash = require("lib/hash")
local json = require("lib/json")
local net = require("lib/net")
local fixture = require("fake_install")
local network = require("fake_network")

local function environment()
  local fake = fixture.new()
  local operations, reparse = {}, {}
  local function relative(filename)
    return assert(filename:match("^C:/AC/(.*)$"), "outside fake AC root")
  end
  local io = {
    load = function(filename) return fake.adapter.fs.read(relative(filename)) end,
    save = function(filename, data) return fake.adapter.fs.writeAtomic(relative(filename), data) end,
    move = function(from, to, replace)
      local source, destination = relative(from), relative(to)
      operations[#operations + 1] = { from = source, to = destination, replace = replace }
      if not replace and fake.bytes(destination) ~= nil then return false end
      local bytes = fake.bytes(source)
      if not bytes then return false end
      fake.put(destination, bytes)
      fake.adapter.fs.delete(source)
      return true
    end,
    deleteFile = function(filename) return fake.adapter.fs.delete(relative(filename)) end,
    createFileDir = function(filename) return fake.adapter.fs.createFileDir(relative(filename)) end,
    dirExists = function(filename) return fake.dirs[relative(filename):lower()] ~= nil end,
    getAttributes = function(filename)
      local name = relative(filename):lower()
      local directory = fake.dirs[name] ~= nil
      return { exists = directory or fake.disk[name] ~= nil or reparse[name] == true,
        isDirectory = directory, isReparsePoint = reparse[name] == true }
    end,
    scanDir = function(filename, _, callback)
      for _, item in ipairs(fake.adapter.fs.scanDir(relative(filename))) do callback(item.name, item) end
    end,
    scanZip = fake.adapter.fs.scanZip,
    loadFromZip = fake.adapter.fs.loadFromZip,
  }
  local env = {
    io = io, clock = { now = function() return 1234 end, nowRFC3339 = function() return fixture.now end },
    ac = { FolderID = { Root = 42 }, getFolder = function(id) if id == 42 then return "C:\\AC\\" end end,
      getPatchVersionCode = function() return 4302 end },
    web = { get = function(_, respond) respond(nil, { status = 200, body = "response" }) end },
  }
  return env, fake, operations, reparse
end

return {
  publicIoUsesSameDirectoryMoveAndAppStorage = function(t)
    local env, fake, calls = environment()
    local adapter = assert(csp.new(env))
    local fs = adapter.fs
    t.equal(adapter.csp.status, "supported")
    t.equal(fs.getRoot(), "C:/AC/")
    t.equal(adapter.capabilities.fs.delete, true)
    t.equal(adapter.capabilities.fs.createExclusive, true)
    assert(adapter.storage.writeAtomic("cache/local.json", "a\0b"))
    t.equal(fake.bytes("apps/lua/openshelf/cache/local.json"), "a\0b")
    t.equal(adapter.storage.read("cache/local.json"), "a\0b")
    t.equal(calls[1].replace, true)
    assert(calls[1].from:find("apps/lua/openshelf/cache/.openshelf-", 1, true) == 1)
    assert(fs.dirExists("apps/lua/openshelf/cache"))
    t.equal(fs.scanDir("apps/lua/openshelf/cache")[1].name, "local.json")
    fake.put("apps/lua/example/icon.png", "image")
    t.equal(fs.imagePath("apps/lua/example/icon.png"), "C:/AC/apps/lua/example/icon.png")
    t.reject("regular image file", fs.imagePath("apps/lua/example/missing.png"))
    assert(fs.createExclusive("apps/.openshelf-work/lock", "owner"))
    t.equal(calls[2].replace, false)
    t.reject("already exists", fs.createExclusive("apps/.openshelf-work/lock", "other"))
    t.equal(fs.read("apps/.openshelf-work/lock"), "owner")
    assert(fs.delete("apps/.openshelf-work/lock"))
    t.equal(fs.read("apps/.openshelf-work/lock"), nil)
    t.reject("unsafe app storage path", adapter.storage.writeAtomic("../file.ini", "escape"))
  end,

  builtinTransportSyncsDownloadsAndDrawsIcons = function(t)
    local env, fake = environment()
    local png = t.read(fixture.target .. "/icon.png")
    local item = network.app("csp-radar")
    local entry = item.install_target .. "/csp-radar.lua"
    item.icon_url, item.icon_sha256 = "https://ghfast.top/example/icon.png", hash.sha256(png)
    fake.serveArchive(item, fake.zip(fixture.runnable(item, { [entry] = "app entry" })))
    network.serve(fake, fake.source, { item })
    fake.routes[item.icon_url] = { body = png }
    fake.put(fixture.target .. "/defaults.json", assert(json.encode({
      defaultRegistry = fake.source, defaultMirrors = fake.mirrors,
    })))
    fake.put(fixture.target .. "/companion-files.txt", t.read(fixture.target .. "/companion-files.txt"))
    env.web = { get = function(url, respond) return fake.adapter.call("web", "get", url, respond) end }
    env.ac.noticeNewApp = function() return true end
    local drawn
    local function vec2(x, y) return { x = x, y = y } end
    local function noop() end
    env.ui = {
      getCursor = function() return vec2(0, 0) end, availableSpaceX = function() return 316 end,
      drawRect = noop, drawRectFilled = noop, drawLine = noop, drawCircle = noop, dummy = noop,
      drawImage = function(filename) drawn = filename end,
      isImageReady = function() return true end, rectVisible = function() return true end,
    }
    local adapter = assert(csp.new(env))
    t.equal(adapter.capabilities.web.redirectSafe, false)
    t.equal(adapter.capabilities.web.followsRedirects, true)
    local app = controller.new(adapter)
    app.start()
    t.equal(app.state.catalogStatus, "ready")
    t.equal(app.state.items[1].id, item.id)
    t.equal(fake.requests[1], fake.source.url)
    assert(table.concat(app.state.diagnostics, "\n"):find("primary.example · 重定向由 CSP 跟随，仅校验初始网址。", 1, true))

    local image = app.actions.appIcon(item.id, app.state.items[1])
    t.equal(fake.requests[2], item.icon_url)
    local view = cspUi.new(adapter.ui, vec2, noop)
    t.equal(view.iconVisible(), true)
    view.title(item.name, "radar", image)
    t.equal(drawn, "C:/AC/" .. fixture.target .. "/cache/icons/" .. item.icon_sha256 .. ".png")
    assert(table.concat(app.state.diagnostics, "\n"):find("ghfast.top · 重定向由 CSP 跟随，仅校验初始网址。", 1, true))

    app.actions.install(item.id)
    t.equal(fake.requests[3], item.download_url)
    t.equal(fake.bytes(entry), "app entry")
    t.equal(app.state.installed[item.id].version, item.version)
    t.equal(#fake.requests, 3)
    assert(table.concat(app.state.diagnostics, "\n"):find("github.com · 重定向由 CSP 跟随，仅校验初始网址。", 1, true))
  end,

  rejectsUnsafeInitialUrlsAndHonorsStrictTransport = function(t)
    local env, fake = environment()
    local requests = 0
    local get = env.web.get
    env.web.get = function(url, respond)
      requests = requests + 1
      get(url, respond)
    end
    local adapter = assert(csp.new(env))
    local body = fake.zip({ ["bundle/main.lua"] = "archive data" })
    t.equal(adapter.fs.scanZip(body)[1], "bundle/main.lua")
    t.equal(adapter.fs.loadFromZip(body, "bundle/main.lua"), "archive data")
    t.reject("ZIP bytes", adapter.fs.loadFromZip("C:/outside.zip", "x"))
    local source = network.source("primary", 1)
    local function noDiagnostic() error("no request should be dispatched") end
    for _, url in ipairs({
      "http://github.com/demo", "https://other.github.com/demo", "https://github.com.invalid/demo",
      "https://evilgithub.com/demo", "https://github.com@primary.example/demo", "https://github.com:443/demo",
      "https://github.com./demo", "https://api.github.com/demo", "https://github.com/next/api%2egithub.com",
    }) do
      net.get(adapter, source, url, function(bytes, err) t.reject(nil, bytes, err) end, noDiagnostic)
    end
    t.equal(requests, 0)
    net.get(adapter, source, source.url, function(bytes, err) t.reject("require diagnostics", bytes, err) end)
    t.equal(requests, 0)
    local warning
    net.get(adapter, source, source.url, function(bytes) t.equal(bytes, "response") end,
      function(event) warning = event end)
    t.equal(warning.status, "redirect_follow")
    t.equal(warning.level, "warn")
    t.equal(warning.host, "primary.example")
    t.equal(warning.message, "transport follows redirects; only the initial URL is validated")
    t.equal(requests, 1)

    t.reject("invalid CSP redirect policy", csp.new(env, { redirectPolicy = "unexpected" }))
    adapter = assert(csp.new(env, { redirectPolicy = "strict" }))
    t.equal(adapter.capabilities.web.followsRedirects, false)
    t.equal(adapter.capabilities.web.redirectSafe, false)
    net.get(adapter, source, source.url, function(bytes, err) t.reject("redirect policy", bytes, err) end)
    t.equal(requests, 1)
    env.web.redirectSafe = true
    env.web.get = function(_, respond)
      requests = requests + 1
      respond(nil, { status = 302, headers = { location = "https://api.github.com/example" } })
    end
    for _, options in ipairs({ {}, { redirectPolicy = "strict" } }) do
      adapter = assert(csp.new(env, options))
      t.equal(adapter.capabilities.web.redirectSafe, true)
      t.equal(adapter.capabilities.web.followsRedirects, false)
      net.get(adapter, source, source.url, function(bytes, err) t.reject("HTTP 302", bytes, err) end, noDiagnostic)
    end
    t.equal(requests, 3)
  end,

  missingCapabilitiesAndReparsePointsRefuseSafely = function(t)
    local env, fake, _, reparse = environment()
    fake.put("apps/lua/other/link/settings.ini", "original data")
    reparse["apps/lua/other/link"] = true
    local adapter = assert(csp.new(env))
    t.reject("reparse point", adapter.fs.writeAtomic("apps/lua/other/link/settings.ini", "would escape"))
    t.reject("reparse point", adapter.fs.delete("apps/lua/other/link/settings.ini"))
    t.reject("reparse point", adapter.fs.imagePath("apps/lua/other/link/icon.png"))
    t.equal(fake.bytes("apps/lua/other/link/settings.ini"), "original data")
    env.io.scanZip, env.io.loadFromZip, env.io.save, env.io.createFileDir, env.io.deleteFile = nil, nil, nil, nil, nil
    adapter = assert(csp.new(env))
    t.equal(adapter.capabilities.fs.scanZip, false)
    t.equal(adapter.capabilities.fs.writeAtomic, false)
    t.equal(adapter.capabilities.fs.delete, false)
    t.equal(adapter.capabilities.ac.uninstallApp, false)
    t.equal(adapter.capabilities.ac.noticeNewApp, false)
    t.equal(adapter.capabilities.ac.restartApp, false)
    t.reject("scanZip", adapter.fs.scanZip("PK\3\4abc"))
    t.reject("loadFromZip", adapter.fs.loadFromZip("PK\3\4abc", "test.lua"))
    t.reject("io.save", adapter.fs.writeAtomic("test.lua", "a"))
    t.reject("createFileDir", adapter.fs.createFileDir("sub/test.lua"))
    t.reject("deleteFile", adapter.fs.delete("test.lua"))
    t.reject("root is unavailable", assert(csp.new({})).fs.getRoot())
  end,
}
