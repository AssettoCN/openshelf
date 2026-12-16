local controller = require("lib/controller")
local fixture = require("fake_install")
local network = require("fake_network")
local hash = require("lib/hash")
local icons = require("lib/icons")
local json = require("lib/json")
local ui = require("lib/ui")
local cspUi = require("lib/ui_csp")

local cache = "apps/lua/openshelf/cache/icons/"
local url = "https://github.com/Example/demo/icon.png?key=private"

local function nativeView()
  local view = { images = {}, geometry = 0, ready = true, visible = true, textureChecks = 0 }
  local function vec2(x, y) return { x = x, y = y } end
  local function noop() end
  local native = {
    availableSpaceX = function() return 316 end, getCursor = function() return vec2(0, 0) end,
    drawRectFilled = noop, drawRect = noop, drawLine = noop, dummy = noop,
    drawCircle = function() view.geometry = view.geometry + 1 end,
    rectVisible = function() return view.visible end,
    isImageReady = function()
      view.textureChecks = view.textureChecks + 1
      return view.ready
    end,
    imageState = function() return view.ready and "ready" or "missing" end,
    drawImage = function(filename, top, bottom)
      assert(bottom.x - top.x == 26 and bottom.y - top.y == 26)
      view.images[#view.images + 1] = filename
    end,
    textWrapped = noop,
  }
  local render = ui.renderer(cspUi.new(native, vec2, noop))
  function view.render(app)
    view.images, view.geometry = {}, 0
    render(app.state, app.actions)
  end
  return view
end

local function bundled(fake, t)
  fake.files["defaults.json"] = assert(json.encode({ defaultRegistry = fake.source, defaultMirrors = fake.mirrors }))
  fake.files["companion-files.txt"] = t.read("apps/lua/openshelf/companion-files.txt")
end

local function testPng(t)
  return t.read("apps/lua/openshelf/icon.png")
end

local function uint32(value)
  return string.char(math.floor(value / 16777216) % 256, math.floor(value / 65536) % 256,
    math.floor(value / 256) % 256, value % 256)
end

local function pngChunk(kind, data)
  local contents = kind .. data
  return uint32(#data) .. contents .. uint32(hash.crc32(contents))
end

local function revisedPng(png)
  return png:sub(1, -13) .. pngChunk("tEXt", "Title\0Revised icon") .. png:sub(-12)
end

return {
  installedCardsUseOnlyManifestTarget = function(t)
    local fake = fixture.new()
    bundled(fake, t)
    local radar, flashlight = network.app("csp-radar"), network.app("csp-flashlight")
    radar.icon_url, flashlight.icon_url = url, "https://github.com/Example/light/icon.png"
    local target = "apps/lua/my-radar"
    fake.installed({
      [radar.id] = fixture.record(radar.id, { target .. "/main.lua" }, nil, target),
      [flashlight.id] = fixture.record(flashlight.id, { "apps/lua/csp-flashlight/main.lua" }),
    })
    fake.put(target .. "/icon.png", testPng(t))
    network.serve(fake, fake.source, { radar, flashlight })
    local app, view = controller.new(fake.adapter), nativeView()
    app.start()
    t.equal(#fake.requests, 1)
    app.actions.setTab("installed")
    view.render(app)
    t.equal(#view.images, 1)
    t.equal(view.images[1], target .. "/icon.png")
    t.equal(app.state.installed[radar.id].iconStatus, "local")
    t.equal(app.state.installed[flashlight.id].iconStatus, "fallback")
    t.equal(#fake.requests, 1)
    app.actions.setTab("discover")
    view.render(app)
    t.equal(#view.images, 1)
    t.equal(view.images[1], target .. "/icon.png")
    t.equal(#fake.requests, 1)
  end,

  shelfIconsAreLazyAndCacheSurvivesRestart = function(t)
    local fake, png = fixture.new(), testPng(t)
    bundled(fake, t)
    local radar = network.app("csp-radar")
    radar.icon_url, radar.icon_sha256 = url, hash.sha256(png)
    local filename = cache .. radar.icon_sha256 .. ".png"
    network.serve(fake, fake.source, { radar })
    fake.routes[url] = { body = png, delay = true }
    fake.adapter.checksum.sha256 = function() error("native hash unavailable") end
    local app, view = controller.new(fake.adapter), nativeView()
    app.start()
    view.visible = false
    view.render(app)
    t.equal(#fake.requests, 1)
    view.visible = true
    view.render(app)
    view.render(app)
    t.equal(#fake.requests, 2)
    t.equal(#view.images, 0)
    assert(view.geometry > 0)
    t.equal(app.state.items[1].iconStatus, "loading")
    fake.release()
    view.render(app)
    t.equal(app.state.items[1].iconStatus, "download")
    t.equal(view.images[1], filename)
    t.equal(fake.bytes(filename), png)

    local nextApp = controller.new(fake.adapter)
    nextApp.start()
    local before = #fake.requests
    view.render(nextApp)
    t.equal(nextApp.state.items[1].iconStatus, "cache")
    t.equal(view.images[1], filename)
    t.equal(#fake.requests, before)
    view.ready = false
    view.render(nextApp)
    t.equal(#view.images, 0)
    assert(view.geometry > 0)
    local checks = view.textureChecks
    view.render(nextApp)
    t.equal(view.textureChecks, checks)
    t.equal(#fake.requests, before)
  end,

  portedIconDoesNotRejectCatalogOrMakeARequest = function(t)
    local fake, png = fixture.new(), testPng(t)
    fake.source.hostAllowlist[#fake.source.hostAllowlist + 1] = "icons.example.com"
    bundled(fake, t)
    local radar, flashlight = network.app("csp-radar"), network.app("csp-flashlight")
    radar.icon_url = "https://icons.example.com:8443/assets/icon@2x.png?size=256"
    flashlight.icon_url, flashlight.icon_sha256 = url, hash.sha256(png)
    fake.routes[radar.icon_url], fake.routes[url] = { body = png }, { body = png }
    network.serve(fake, fake.source, { radar, flashlight })
    local app, view = controller.new(fake.adapter), nativeView()
    app.start()
    t.equal(app.state.catalogStatus, "ready")
    t.equal(#app.state.items, 2)
    view.render(app)
    t.equal(app.state.items[1].id, radar.id)
    t.equal(app.state.items[1].iconStatus, "fallback")
    t.equal(app.state.items[2].iconStatus, "download")
    t.equal(#fake.requests, 2)
    t.equal(fake.requests[2], url)
    t.equal(#view.images, 1)
    t.equal(view.images[1], cache .. flashlight.icon_sha256 .. ".png")
    assert(view.geometry > 0)
    assert(table.concat(app.state.diagnostics, "\n"):find("图标地址未通过白名单检查", 1, true))
  end,

  rejectsUntrustedIconsWithoutPersistingOrLoggingUrls = function(t)
    local fake, png = fixture.new(), testPng(t)
    bundled(fake, t)
    local radar = network.app("csp-radar")
    radar.icon_url, radar.icon_sha256 = url, string.rep("a", 64)
    network.serve(fake, fake.source, { radar })
    fake.routes[url] = { body = png }
    local view, app = nativeView(), controller.new(fake.adapter)
    app.start()
    view.render(app)
    view.render(app)
    t.equal(#fake.requests, 2)
    t.equal(app.state.items[1].iconStatus, "fallback")
    t.equal(#view.images, 0)
    assert(view.geometry > 0)
    t.equal(fake.bytes(cache .. radar.icon_sha256 .. ".png"), nil)
    local log = table.concat(app.state.diagnostics, "\n")
    assert(log:find("图标校验失败", 1, true))
    t.equal(log:find("key=private", 1, true), nil)
    t.equal(log:find(url, 1, true), nil)
  end,

  cacheIdentityAndStrictTransport = function(t)
    local fake, png = fixture.new(), testPng(t)
    local seen = {}
    local client = icons.new(fake.adapter, function(event) seen[#seen + 1] = event.status end)
    local unhashedFile = cache .. "url-" .. hash.sha256(url) .. ".png"
    fake.routes[url] = { body = png }
    t.equal(client.catalogIcon(fake.source, url), unhashedFile)
    t.equal(fake.bytes(unhashedFile), png)
    local expected = hash.sha256(png)
    local file = cache .. expected .. ".png"
    t.equal(client.catalogIcon(fake.source, url, expected), file)
    t.equal(#fake.requests, 2)
    t.equal(fake.bytes(file), png)

    local revised = revisedPng(png)
    local revisedDigest = hash.sha256(revised)
    local revisedFile = cache .. revisedDigest .. ".png"
    fake.routes[url] = { body = revised }
    t.equal(client.catalogIcon(fake.source, url, revisedDigest), revisedFile)
    t.equal(fake.bytes(revisedFile), revised)
    t.equal(fake.bytes(file), png)

    fake.adapter.capabilities.web.redirectSafe = false
    local offline = icons.new(fake.adapter, function(event) seen[#seen + 1] = event.status end)
    t.equal(offline.catalogIcon(fake.source, url, expected), file)
    t.equal(offline.catalogIcon(fake.source, "https://github.com/other.png"), nil)
    t.equal(seen[#seen], "icon_network")
    t.equal(offline.catalogIcon(fake.source, "https://outside.example/icon.png"), nil)
    t.equal(seen[#seen], "icon_disallowed")
    t.equal(offline.catalogIcon(fake.source, "https://api.github.com/icon.png"), nil)
    t.equal(seen[#seen], "icon_disallowed")
    t.equal(#fake.requests, 3)

    fake.put(file, revised)
    local corruptCache = icons.new(fake.adapter, function(event) seen[#seen + 1] = event.status end)
    t.equal(corruptCache.catalogIcon(fake.source, url, expected), nil)
    t.equal(seen[#seen - 1], "icon_hash")
    t.equal(seen[#seen], "icon_network")
    t.equal(fake.bytes(file), nil)
    t.equal(#fake.requests, 3)
  end,

  invalidCachedFilesAreDeletedBeforeRefetch = function(t)
    local png = testPng(t)
    local expected = hash.sha256(png)
    local file = cache .. expected .. ".png"
    local header, chunks, trailer = png:sub(1, 33), png:sub(34, -13), png:sub(-12)
    local changedCrc = png:sub(1, -2) .. string.char((png:byte(-1) + 1) % 256)
    local textChunk = pngChunk("tEXt", "Title\0Split chunks")
    for _, case in ipairs({
      { "not a PNG", "icon_format" },
      { png:sub(1, 33), "icon_format" },
      { png:sub(1, 40), "icon_format" },
      { png:sub(1, 45), "icon_format" },
      { header .. chunks, "icon_format" }, -- Missing IEND
      { changedCrc, "icon_format" },
      { png .. "tail", "icon_format" },
      { header .. chunks:sub(1, -9), "icon_format" }, -- Truncated IDAT payload
      { header .. chunks:sub(1, -5) .. trailer, "icon_format" }, -- Missing IDAT CRC
      { header .. uint32(0xffffffff) .. chunks:sub(5) .. trailer, "icon_format" },
      { header .. trailer, "icon_format" }, -- Missing IDAT
      { header .. chunks .. pngChunk("IEND", "bad trailer"), "icon_format" },
      { header .. header:sub(9) .. chunks .. trailer, "icon_format" },
      { header .. chunks .. pngChunk("PLTE", "\0\0\0") .. trailer, "icon_format" },
      { header .. chunks .. textChunk .. pngChunk("IDAT", "") .. trailer, "icon_format" },
      { revisedPng(png), "icon_hash" },
    }) do
      local fake, diagnostics = fixture.new(), {}
      fake.put(file, case[1])
      fake.routes[url] = { body = png, delay = true }
      local client = icons.new(fake.adapter, function(event) diagnostics[#diagnostics + 1] = event.status end)
      local image, status = client.catalogIcon(fake.source, url, expected)
      t.equal(image, nil)
      t.equal(status, "loading")
      t.equal(diagnostics[1], case[2])
      t.equal(fixture.count(fake, "delete", file), 1)
      t.equal(fake.bytes(file), nil)
      t.equal(#fake.requests, 1)
      fake.release()
      t.equal(client.catalogIcon(fake.source, url, expected), file)
      t.equal(fake.bytes(file), png)
      local nextClient = icons.new(fake.adapter)
      image, status = nextClient.catalogIcon(fake.source, url, expected)
      t.equal(image, file)
      t.equal(status, "cache")
      t.equal(#fake.requests, 1)
    end
  end,

  validatesCompletePngOnDownloadWithoutADigest = function(t)
    local fake, png = fixture.new(), testPng(t)
    local client = icons.new(fake.adapter)
    local invalidUrl = "https://github.com/example/incomplete.png"
    fake.routes[invalidUrl] = { body = png:sub(1, 45) }
    local image, status = client.catalogIcon(fake.source, invalidUrl)
    t.equal(image, nil)
    t.equal(status, "fallback")
    t.equal(fake.bytes(cache .. "url-" .. hash.sha256(invalidUrl) .. ".png"), nil)

    local extraIdat = png:sub(1, -13) .. pngChunk("IDAT", "") .. png:sub(-12)
    fake.routes[url] = { body = extraIdat }
    local file = cache .. "url-" .. hash.sha256(url) .. ".png"
    t.equal(client.catalogIcon(fake.source, url), file)
    t.equal(fake.bytes(file), extraIdat)
  end,

  cacheDeletionFailureFallsBackAndNextClientCanRecover = function(t)
    local fake, png = fixture.new(), testPng(t)
    local expected = hash.sha256(png)
    local file = cache .. expected .. ".png"
    local diagnostic
    fake.put(file, "corrupt")
    fake.routes[url] = { body = png }
    fake.fail = function(action, filename) return action == "delete" and filename == file end
    local client = icons.new(fake.adapter, function(event) diagnostic = event.status end)
    local image, status = client.catalogIcon(fake.source, url, expected)
    t.equal(image, nil)
    t.equal(status, "fallback")
    t.equal(diagnostic, "icon_cache")
    t.equal(#fake.requests, 0)
    t.equal(fake.bytes(file), "corrupt")
    fake.fail = nil
    t.equal(icons.new(fake.adapter).catalogIcon(fake.source, url, expected), file)
    t.equal(#fake.requests, 1)
    t.equal(fake.bytes(file), png)
  end,

  coalescesDownloadsAndBoundsInFlightRequests = function(t)
    local fake, png = fixture.new(), testPng(t)
    local client = icons.new(fake.adapter)
    local other, third = "https://github.com/other.png", "https://github.com/third.png"
    for _, target in ipairs({ url, other, third }) do fake.routes[target] = { body = png, delay = true } end
    local function status(target, digest)
      local _, value = client.catalogIcon(fake.source, target, digest)
      return value
    end
    t.equal(status(url), "loading")
    t.equal(status(url), "loading")
    t.equal(status(url, hash.sha256(png)), "loading")
    t.equal(status(other), "loading")
    t.equal(status(third), "waiting")
    t.equal(#fake.requests, 2)
    fake.release()
    t.equal(status(url), "download")
    t.equal(status(third), "loading")
    t.equal(#fake.requests, 3)
  end,
}
