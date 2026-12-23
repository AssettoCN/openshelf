local fixture = require("fake_install")
local catalog = require("lib/catalog")
local hash = require("lib/hash")
local json = require("lib/json")
local network = require("fake_network")
local registry = require("lib/registry")

local id, target = "csp-radar", "apps/lua/csp-radar/"

local function release(fake, version, files)
  local app = fixture.app(id, version)
  return fake.serveArchive(app, fake.zip(fixture.runnable(app, files or { [target .. "lib/data.lua"] = "data" })))
end

local function appshelf(t, fake)
  fake.source.hostAllowlist[#fake.source.hostAllowlist + 1] = "acstuff.club"
  local app = assert(json.decode(t.read("contracts/examples/index-1.3.0.json"))).apps[1]
  app._sourceId = fake.source.id
  return app
end

local function serveAppshelf(fake, app, rawVersion, entry)
  return fake.serveArchive(app, fake.zip({
    ["SampleAppShelf/manifest.ini"] = fixture.appManifest(rawVersion),
    ["SampleAppShelf/SampleAppShelf.lua"] = entry,
  }))
end

return {
  installWritesManifestAfterPayload = function(t)
    local fake = fixture.new()
    local stages, fractions = {}, {}
    local app = release(fake)
    local client = fake.client({ app }, { onState = function(state)
      local transfer = state.progress[id]
      if transfer then
        stages[#stages + 1] = transfer.stage
        fractions[#fractions + 1] = tostring(transfer.fraction)
      end
    end })
    t.equal(client.snapshot().status[id], "not_installed")
    local result = assert(fixture.operation(client, "install", id))
    t.equal(result.status, "installed")
    t.equal(result.record.version, app.version)
    t.equal(result.record.source, app._sourceId)
    t.equal(result.record.sha256, app.whole_sha256)
    t.equal(result.record.installedAt, fixture.now)
    t.equal(result.record.packaging, "release_zip")
    t.equal(result.record.installTarget, app.install_target)
    t.equal(table.concat(result.record.files, ","), target .. "csp-radar.lua," .. target .. "lib/data.lua," .. target .. "manifest.ini")
    t.equal(fake.bytes(target .. "csp-radar.lua"), "function script.windowMain() end")
    t.equal(fixture.count(fake, "mkdir", target .. "lib/data.lua"), 1)
    t.equal(fixture.count(fake, "noticeNewApp", id), 1)
    local writes = {}
    for _, event in ipairs(fake.events) do
      if event.action == "write" then writes[#writes + 1] = event.path end
    end
    t.equal(writes[1], target .. "lib/data.lua")
    t.equal(writes[#writes], fixture.manifestPath)
    t.equal(table.concat(stages, ","), "downloading,verifying,extracting,writing,complete")
    t.equal(table.concat(fractions, ","), "0.15,0.72,0.84,0.94,1")
  end,

  sizeAndDigestFailuresLeaveInstalledDiskUntouched = function(t)
    local fake = fixture.new()
    local app = release(fake)
    app.size = app.size + 1
    local client = fake.client({ app })
    t.reject("size mismatch", fixture.operation(client, "install", id))
    t.equal(#fake.events, 0)
    app.size = app.size - 1
    app.whole_sha256 = string.rep("0", 64)
    t.reject("SHA-256 mismatch", fixture.operation(client, "install", id))
    t.equal(#fake.events, 0)
    app.whole_sha256 = nil
    t.reject("whole_sha256", fixture.operation(client, "install", id))
    t.equal(#fake.requests, 2)
  end,

  retriesAnInvalidMirrorWithoutRegressingVisibleProgress = function(t)
    local fake = fixture.new()
    local app = release(fake)
    table.insert(fake.mirrors, 1, { id = "prefix", baseUrl = "https://ghfast.top", priority = 5,
      region = "CN", enabled = true, mode = "prefix" })
    fake.routes["https://ghfast.top/" .. app.download_url] = { body = string.rep("x", app.size), delay = true }
    fake.routes[app.download_url].delay = true
    local observed = {}
    local client = fake.client({ app }, { onState = function(state)
      local progress = state.progress[id]
      if progress then observed[#observed + 1] = progress end
    end })
    local result, failure
    client.install(id, function(value, err) result, failure = value, err end)
    t.equal(client.snapshot().progress[id].stage, "downloading")
    fake.release()
    local retry = client.snapshot().progress[id]
    t.equal(retry.stage, "downloading")
    t.equal(retry.fraction, 0.72)
    t.equal(retry.label, "下载安装包")
    t.equal(retry.cancellable, true)
    t.equal(#fake.requests, 2)
    t.equal(fixture.count(fake, "write"), 0)
    local retryIndex = #observed
    fake.release()
    local verified = observed[retryIndex + 1]
    t.equal(verified.stage, "verifying")
    t.equal(verified.fraction, 0.72)
    t.equal(verified.label, "校验文件（SHA-256）")
    assert(result, failure)
    t.equal(result.record.sha256, app.whole_sha256)
  end,

  concurrentScheduledDownloadsKeepBothInstallRecords = function(t)
    local fake = fixture.new()
    local radar = release(fake)
    local torch = fixture.app("csp-flashlight")
    fake.serveArchive(torch, fake.zip(fixture.runnable(torch, {})))
    fake.routes[radar.download_url].delay = true
    fake.routes[torch.download_url].delay = true
    local client = fake.client({ radar, torch }, { frameClock = function() return 0 end })
    local results = {}
    local function done(appId)
      return function(result, err) results[appId] = assert(result, err) end
    end
    client.install(radar.id, done(radar.id))
    client.install(torch.id, done(torch.id))
    fake.release(2)
    fake.release()
    for _ = 1, 12 do client.updateFrame() end
    t.equal(results[radar.id].status, "installed")
    t.equal(results[torch.id].status, "installed")
    local snapshot = client.snapshot()
    t.equal(snapshot.installed[radar.id].sha256, radar.whole_sha256)
    t.equal(snapshot.installed[torch.id].sha256, torch.whole_sha256)
  end,

  sourceZipRecordsComputedHashAndMissingNoticeWarns = function(t)
    local fake = fixture.new()
    local app = fixture.app(id)
    app.packaging, app.tag = "source_zip", "v1"
    app.download_url = "https://github.com/" .. app.repo .. "/archive/refs/tags/v1.zip"
    local ini = fixture.appManifest()
    local body = fake.zip({ ["repository-v1/manifest.ini"] = ini,
      ["repository-v1/csp-radar.lua"] = "function script.windowMain() end" })
    fake.serveArchive(app, body, true)
    fake.adapter.capabilities.ac.noticeNewApp = false
    local result = assert(fixture.operation(fake.client({ app }), "install", id))
    t.equal(result.record.sha256, hash.sha256(body))
    t.equal(result.record.packaging, "source_zip")
    t.equal(fake.bytes(target .. "manifest.ini"), ini)
    assert(result.warnings[1]:find("unavailable", 1, true))
  end,

  appshelfCatalogInstallsDirectlyAndUsesTheLocalVersionForUpdates = function(t)
    local fake = fixture.new()
    local defaults = assert(registry.decodeDefaults(t.read("apps/lua/openshelf/defaults.json")))
    fake.source, fake.mirrors = defaults.defaultRegistry, defaults.defaultMirrors
    fake.routes[fake.source.mirrorsUrl] = { body = t.read("contracts/examples/mirrors.json") }
    local payload = assert(json.decode(t.read("contracts/examples/index-1.3.0.json")))
    local app = payload.apps[1]
    local folder = "SampleAppShelf/"
    local manifestPath = app.install_target .. "/manifest.ini"
    local reader, client = catalog.new(fake.adapter, defaults), fake.client({})
    local function publishCatalog()
      local body = assert(json.encode(payload))
      local fingerprint = network.fingerprint(body)
      fingerprint.schemaVersion = payload["$meta"].schemaVersion
      fingerprint.generatedAt = payload["$meta"].generatedAt
      fake.routes[fake.source.md5Url] = { body = assert(json.encode(fingerprint)) }
      fake.routes[fake.source.url] = { body = body }
      reader.sync(nil, function(result, err) client.setCatalog(assert(result, err)) end)
    end
    local function serveArchive(rawVersion)
      fake.serveArchive(app, fake.zip({
        [folder .. "manifest.ini"] = fixture.appManifest(rawVersion),
        [folder .. "SampleAppShelf.lua"] = "function script.windowMain() end",
      }))
    end

    serveArchive("0.09")
    publishCatalog()
    t.equal(client.snapshot().status[app.id], "not_installed")
    local result = assert(fixture.operation(client, "install", app.id))
    t.equal(result.record.packaging, "appshelf_zip")
    t.equal(result.record.sha256, app.whole_sha256)
    t.equal(fake.requests[4], app.download_url)
    t.equal(#fake.requests, 4)
    t.equal(fixture.count(fake, "noticeNewApp", "SampleAppShelf"), 1)
    t.equal(fake.bytes(manifestPath), fixture.appManifest("0.09"))
    t.equal(client.snapshot().installed[app.id].version, "0.9.0")
    t.equal(client.snapshot().status[app.id], "installed")

    fake.put(manifestPath, fixture.appManifest("1.0"))
    app.version = "0.9.9"
    serveArchive("0.9.9")
    assert(app.whole_sha256 ~= result.record.sha256)
    publishCatalog()
    t.equal(client.snapshot().installed[app.id].version, "1.0.0")
    t.equal(client.snapshot().updates[app.id], nil)
    t.reject("no newer", fixture.operation(client, "update", app.id))
    t.equal(result.record.version, "0.9.0")

    app.version = "1.1.0"
    serveArchive("1.1")
    publishCatalog()
    t.equal(client.snapshot().updates[app.id], "1.1.0")
    result = assert(fixture.operation(client, "update", app.id))
    t.equal(result.status, "updated")
    t.equal(fake.requests[#fake.requests], app.download_url)
    t.equal(fake.bytes(manifestPath), fixture.appManifest("1.1"))
    t.equal(client.snapshot().status[app.id], "installed")
    result = assert(fixture.operation(client, "uninstall", app.id))
    t.equal(result.status, "uninstalled")
    t.equal(result.native, true)
    t.equal(fixture.count(fake, "uninstallApp", "SampleAppShelf"), 1)
    t.equal(fake.bytes(manifestPath), nil)
    t.equal(client.snapshot().status[app.id], "not_installed")
  end,

  appshelfRejectsWrongBytesBeforeExtractionOrWriting = function(t)
    for _, mismatch in ipairs({ "SHA-256 mismatch", "size mismatch" }) do
      local fake = fixture.new()
      fake.source.hostAllowlist[#fake.source.hostAllowlist + 1] = "acstuff.club"
      local app = assert(json.decode(t.read("contracts/examples/index-1.3.0.json"))).apps[1]
      app._sourceId = fake.source.id
      local body = fake.zip({ ["SampleAppShelf/manifest.ini"] = fixture.appManifest("0.09") })
      fake.serveArchive(app, body)
      if mismatch == "size mismatch" then app.size = #body + 1
      else app.whole_sha256 = string.rep("0", 64) end
      local scans = 0
      local scanZip = fake.adapter.fs.scanZip
      fake.adapter.fs.scanZip = function(bytes) scans = scans + 1; return scanZip(bytes) end
      t.reject(mismatch, fixture.operation(fake.client({ app }, nil, nil, "1.3.0"), "install", app.id))
      t.equal(scans, 0)
      t.equal(fixture.count(fake, "write"), 0)
      t.equal(fake.bytes(fixture.manifestPath), nil)
      t.equal(#fake.requests, 1)
    end
  end,

  appshelfDoesNotOfferTheInstalledArchiveAgainWhenVersionsDisagree = function(t)
    local fake = fixture.new()
    local app = appshelf(t, fake)
    serveAppshelf(fake, app, "0.09", "return 'initial archive'")
    local client = fake.client({ app }, nil, nil, "1.3.0")
    assert(fixture.operation(client, "install", app.id))

    app.version = "1.0.0"
    serveAppshelf(fake, app, "0.09", "return 'replacement archive with an old manifest version'")
    t.equal(client.snapshot().status[app.id], "update_available")
    local result = assert(fixture.operation(client, "update", app.id))
    t.equal(result.record.version, "1.0.0")
    t.equal(client.snapshot().installed[app.id].version, "0.9.0")
    t.equal(client.snapshot().status[app.id], "installed")
    t.equal(client.snapshot().updates[app.id], nil)
    t.reject("no newer", fixture.operation(client, "update", app.id))
    t.equal(#fake.requests, 2)
  end,

  appshelfRejectsVersionsBelowTheCommittedVersionEvenWithAnOlderLocalManifest = function(t)
    local fake = fixture.new()
    local app = appshelf(t, fake)
    app.version = "1.0.0"
    serveAppshelf(fake, app, "0.09", "return 'original archive'")
    local client = fake.client({ app }, nil, nil, "1.3.0")
    local installed = assert(fixture.operation(client, "install", app.id)).record
    t.equal(installed.version, "1.0.0")
    t.equal(client.snapshot().installed[app.id].version, "0.9.0")
    local committedManifest = fake.bytes(fixture.manifestPath)

    app.version = "0.9.0"
    serveAppshelf(fake, app, "0.09", "return 'replacement archive'")
    assert(app.whole_sha256 ~= installed.sha256)
    t.equal(client.snapshot().status[app.id], "installed")
    t.equal(client.snapshot().updates[app.id], nil)
    t.reject("no newer", fixture.operation(client, "update", app.id))
    local summary = assert(fixture.operation(client, "updateAll", { app.id }))
    t.equal(#summary.skipped, 1)
    assert(summary.skipped[1].reason:find("no newer", 1, true))
    t.equal(#fake.requests, 1)
    t.equal(fake.bytes(fixture.manifestPath), committedManifest)

    app.version = "1.0.0"
    t.equal(client.snapshot().updates[app.id], "1.0.0")
    local replacement = assert(fixture.operation(client, "update", app.id)).record
    t.equal(replacement.version, "1.0.0")
    t.equal(replacement.sha256, app.whole_sha256)
    t.equal(client.snapshot().updates[app.id], nil)
    t.equal(#fake.requests, 2)
  end,

  appshelfUpdatesToDifferentBytesAtTheSameVersionFromTheOriginalSource = function(t)
    local fake = fixture.new()
    local app = appshelf(t, fake)
    serveAppshelf(fake, app, "0.09", "return 'original archive'")
    local client = fake.client({ app }, nil, nil, "1.3.0")
    local installed = assert(fixture.operation(client, "install", app.id)).record
    serveAppshelf(fake, app, "0.09", "return 'replacement archive'")
    assert(app.whole_sha256 ~= installed.sha256)

    app._sourceId = "other-source"
    t.equal(client.snapshot().updates[app.id], nil)
    t.reject("original source", fixture.operation(client, "update", app.id))
    app._sourceId = fake.source.id
    app.version = "0.8.0"
    t.equal(client.snapshot().updates[app.id], nil)
    t.reject("no newer", fixture.operation(client, "update", app.id))
    t.equal(#fake.requests, 1)

    app.version = "0.9.0"
    t.equal(client.snapshot().updates[app.id], "0.9.0")
    local summary = assert(fixture.operation(client, "updateAll"))
    t.equal(#summary.succeeded, 1)
    t.equal(summary.succeeded[1].record.sha256, app.whole_sha256)
    t.equal(fake.bytes(app.install_target .. "/SampleAppShelf.lua"), "return 'replacement archive'")
    t.equal(client.snapshot().updates[app.id], nil)
    t.equal(#fake.requests, 2)
  end,

  updatesPreserveUnownedFilesAndFixFileCase = function(t)
    local fake = fixture.new()
    fake.put(target .. "File.lua", "old")
    fake.put(target .. "old.lua", "obsolete")
    fake.put(target .. "settings.ini", "user")
    fake.put("apps/lua/csp-flashlight/main.lua", "other")
    fake.installed({
      [id] = fixture.record(id, { target .. "File.lua", target .. "old.lua" }),
      ["csp-flashlight"] = fixture.record("csp-flashlight", { "apps/lua/csp-flashlight/main.lua" }),
    })
    local app = release(fake, "1.1.0", { [target .. "file.lua"] = "new" })
    local client = fake.client({ app })
    t.equal(client.snapshot().updates[id], "1.1.0")
    local result = assert(fixture.operation(client, "update", id))
    t.equal(result.record.version, "1.1.0")
    t.equal(fake.disk[(target .. "file.lua"):lower()].name, target .. "file.lua")
    t.equal(fake.bytes(target .. "FILE.lua"), "new")
    t.equal(fake.bytes(target .. "old.lua"), nil)
    t.equal(fake.bytes(target .. "settings.ini"), "user")
    t.equal(fake.bytes("apps/lua/csp-flashlight/main.lua"), "other")
    t.equal(fixture.count(fake, "delete", target .. "File.lua"), 1)
    t.equal(client.snapshot().updates[id], nil)
    t.reject("no newer", fixture.operation(client, "update", id))
    app.version = "1.0.0"
    t.reject("no newer", fixture.operation(client, "update", id))
    t.equal(client.snapshot().status[id], "installed")
  end,

  updatesStayPinnedWhenOfficialSourceFails = function(t)
    local fake = fixture.new()
    local installed = fixture.record(id, { target .. "csp-radar.lua", target .. "manifest.ini" })
    fake.put(target .. "csp-radar.lua", "original entry")
    fake.put(target .. "manifest.ini", fixture.appManifest())
    fake.installed({ [id] = installed })
    local saved = fake.bytes(fixture.manifestPath)
    local custom = network.source("custom", 2)
    local raw = network.app(id, "9.0.0")
    network.serve(fake, custom, { raw })
    fake.routes[fake.source.url] = { error = "offline" }
    local catalogClient = assert(catalog.new(fake.adapter, {
      defaultRegistry = fake.source, defaultMirrors = fake.mirrors,
    }))
    local client = fake.client({})
    local function sync()
      catalogClient.sync({ custom, fake.source }, function(result, err) client.setCatalog(assert(result, err)) end)
    end
    sync()
    t.equal(#fake.requests, 2)
    t.equal(client.snapshot().updates[id], nil)
    t.reject("original source", fixture.operation(client, "update", id))
    local automatic = assert(fixture.operation(client, "updateAll"))
    local explicit = assert(fixture.operation(client, "updateAll", { id }))
    t.equal(#automatic.succeeded + #automatic.failed + #explicit.succeeded + #explicit.failed, 0)
    assert(explicit.skipped[1].reason:find("original source", 1, true))
    t.equal(#fake.requests, 2)
    t.equal(fake.bytes(fixture.manifestPath), saved)
    t.equal(fake.bytes(target .. "csp-radar.lua"), "original entry")
    t.equal(client.snapshot().installed[id].sha256, installed.sha256)

    local official = network.app(id, "1.1.0")
    fake.serveArchive(official, fake.zip(fixture.runnable(official, {})))
    network.serve(fake, fake.source, { official })
    sync()
    t.equal(client.snapshot().updates[id], "1.1.0")
    local result = assert(fixture.operation(client, "update", id))
    t.equal(result.record.source, installed.source)
    t.equal(result.record.version, "1.1.0")
    t.equal(result.record.sha256, official.whole_sha256)
  end,

  nonRunnableUpdatesKeepOldFilesAndManifest = function(t)
    local cases = {
      { { [target .. "README.md"] = "docs only" }, "manifest.ini" },
      { { [target .. "manifest.ini"] = "[ABOUT]\nNAME=Test\n", [target .. "csp-radar.lua"] = "main" }, "FUNCTION_MAIN" },
      { { [target .. "manifest.ini"] = fixture.appManifest(), [target .. "csp-radar.lua"] = " " }, "main Lua script" },
      { { [target .. "manifest.ini"] = fixture.appManifest(), [target .. "csp-radar.lua"] = "return\0" }, "main Lua script" },
    }
    for _, case in ipairs(cases) do
      local fake = fixture.new()
      fake.put(target .. "csp-radar.lua", "old entry")
      fake.put(target .. "manifest.ini", fixture.appManifest())
      fake.installed({ [id] = fixture.record(id, { target .. "csp-radar.lua", target .. "manifest.ini" }) })
      local saved = fake.bytes(fixture.manifestPath)
      local app = fake.serveArchive(fixture.app(id, "1.1.0"), fake.zip(case[1]))
      t.reject(case[2], fixture.operation(fake.client({ app }), "update", id))
      t.equal(fake.bytes(target .. "csp-radar.lua"), "old entry")
      t.equal(fake.bytes(target .. "manifest.ini"), fixture.appManifest())
      t.equal(fake.bytes(fixture.manifestPath), saved)
      t.equal(fixture.count(fake, "write"), 0)
      t.equal(fixture.count(fake, "delete"), 0)
    end
  end,

  brokenLuaEntriesFailBeforeInstallOrUpdateWrites = function(t)
    local entry, payload = target .. "csp-radar.lua", target .. "old.ini"
    local oldEntry = "function script.windowMain() return 1 end"
    for _, operation in ipairs({ "install", "update" }) do
      for _, case in ipairs({ { "function script.windowMain(", "invalid syntax" }, { "\27LJ\0", "source text" } }) do
        local fake = fixture.new()
        if operation == "update" then
          fake.put(entry, oldEntry)
          fake.put(payload, "old data")
          fake.installed({ [id] = fixture.record(id, { entry, payload }) })
        end
        local saved = fake.bytes(fixture.manifestPath)
        local app = release(fake, "1.1.0", { [entry] = case[1] })
        t.reject(case[2], fixture.operation(fake.client({ app }), operation, id))
        t.equal(#fake.requests, 1)
        t.equal(fake.bytes(entry), operation == "update" and oldEntry or nil)
        t.equal(fake.bytes(payload), operation == "update" and "old data" or nil)
        t.equal(fake.bytes(fixture.manifestPath), saved)
        t.equal(fixture.count(fake, "write"), 0)
        t.equal(fixture.count(fake, "delete"), 0)
        t.equal(fixture.count(fake, "noticeNewApp"), 0)
      end
    end
  end,

  validationCompilesWithoutRunningTopLevelCode = function(t)
    local fake = fixture.new()
    local entry = target .. "csp-radar.lua"
    local code = "error('entry must only be executed by CSP')\nfunction script.windowMain() end"
    local app = release(fake, "1.1.0", { [entry] = code })
    local client = fake.client({ app })
    local standardLoad, standardLoadstring = _G.load, _G.loadstring
    local ok, err = pcall(function()
      _G.load, _G.loadstring = nil, nil
      t.reject("Lua source compiler is unavailable", fixture.operation(client, "install", id))
      t.equal(fixture.count(fake, "write"), 0)
      t.equal(fixture.count(fake, "noticeNewApp"), 0)
      _G.load = standardLoad
      local result, failure = fixture.operation(client, "install", id)
      assert(result, failure)
      t.equal(fake.bytes(entry), code)
    end)
    _G.load, _G.loadstring = standardLoad, standardLoadstring
    assert(ok, err)
  end,

  fileAndManifestFailuresRollBack = function(t)
    for _, failure in ipairs({ target .. "z.lua", fixture.manifestPath }) do
      local fake = fixture.new()
      fake.put(target .. "old.lua", "old file")
      fake.put(target .. "A.lua", "old spelling and bytes")
      fake.installed({ [id] = fixture.record(id, { target .. "old.lua", target .. "A.lua" }) })
      local saved = fake.bytes(fixture.manifestPath)
      local app = release(fake, "1.1.0", { [target .. "a.lua"] = "new", [target .. "new.lua"] = "added", [target .. "z.lua"] = "last" })
      fake.fail = function(action, filename) return action == "write" and filename == failure end
      local client = fake.client({ app })
      t.reject("write", fixture.operation(client, "update", id))
      t.equal(fake.bytes(fixture.manifestPath), saved)
      t.equal(fake.bytes(target .. "old.lua"), "old file")
      t.equal(fake.bytes(target .. "a.lua"), "old spelling and bytes")
      t.equal(fake.disk[(target .. "a.lua"):lower()].name, target .. "A.lua")
      t.equal(fake.bytes(target .. "new.lua"), nil)
      t.equal(fake.bytes(target .. "z.lua"), nil)
      t.equal(fixture.count(fake, "noticeNewApp"), 0)
      t.equal(client.snapshot().installed[id].version, "1.0.0")
    end
  end,

  runningUnownedAndProtectedTargetsAreRejected = function(t)
    local fake = fixture.new()
    local app = release(fake, "1.1.0", { [target .. "settings.ini"] = "replace" })
    fake.put(target .. "settings.ini", "user")
    fake.installed({ [id] = fixture.record(id, { target .. "old.lua" }) })
    local client = fake.client({ app })
    fake.running[id] = true
    t.reject("app is running", fixture.operation(client, "update", id))
    t.equal(#fake.requests, 0)
    fake.running[id] = false
    t.reject("unowned file", fixture.operation(client, "update", id))
    t.equal(fake.bytes(target .. "settings.ini"), "user")
    t.equal(fixture.count(fake, "write"), 0)

    app.install_target = "apps/lua/OPENSHELF"
    t.equal(client.isProtected(app), true)
    t.reject("protected", fixture.operation(client, "update", id))
    t.reject("protected", fixture.operation(client, "uninstall", "openshelf"))
  end,

  cancellationAndDuplicateTransfers = function(t)
    local fake = fixture.new()
    local app = release(fake)
    fake.routes[app.download_url].delay = true
    local client = fake.client({ app })
    local completions = 0
    local cancel = client.install(id, function(result, err)
      completions = completions + 1
      t.reject("cancelled", result, err)
    end)
    t.reject("in progress", fixture.operation(client, "install", id))
    t.equal(#fake.pending, 1)
    assert(cancel())
    local nextApp = release(fake, "1.1.0", { [target .. "later.lua"] = "new" })
    client.setCatalog(fake.catalog({ nextApp }))
    assert(fixture.operation(client, "install", id))
    fake.release()
    t.equal(completions, 1)
    t.equal(fake.bytes(target .. "lib/data.lua"), nil)
    t.equal(fake.bytes(target .. "later.lua"), "new")
    t.equal(fixture.count(fake, "write", fixture.manifestPath), 1)
  end,

  updateAllSkipsAndIsolatesFailure = function(t)
    local fake = fixture.new()
    local radar = release(fake, "1.1.0")
    fake.routes[radar.download_url] = { error = "offline" }
    local torch = fixture.app("csp-flashlight", "1.1.0")
    local torchPath = "apps/lua/csp-flashlight/light.lua"
    fake.serveArchive(torch, fake.zip(fixture.runnable(torch, { [torchPath] = "new torch" })))
    local busy = fixture.app("busy", "1.1.0")
    fake.serveArchive(busy, fake.zip(fixture.runnable(busy, { ["apps/lua/busy/main.lua"] = "new busy" })))
    fake.routes[busy.download_url].delay = true
    local current = fixture.app("current", "1.0.0")
    fake.installed({
      [id] = fixture.record(id, { target .. "old.lua" }),
      [torch.id] = fixture.record(torch.id, { torchPath }),
      [current.id] = fixture.record(current.id, { "apps/lua/current/app.lua" }),
      [busy.id] = fixture.record(busy.id, { "apps/lua/busy/main.lua" }),
    })
    local client = fake.client({ radar, torch, busy, current })
    client.update(busy.id)
    local summary = assert(fixture.operation(client, "updateAll", { busy.id, current.id, id, "openshelf", torch.id, torch.id }))
    t.equal(#summary.failed, 1)
    t.equal(summary.failed[1].id, id)
    t.equal(#summary.succeeded, 1)
    t.equal(summary.succeeded[1].id, torch.id)
    t.equal(#summary.skipped, 3)
    t.equal(fake.requests[2], radar.download_url)
    t.equal(fake.requests[3], torch.download_url)
    t.equal(fake.bytes(torchPath), "new torch")
    client.cancel(busy.id)
    fake.release()
  end,
}
