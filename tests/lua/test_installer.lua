local fixture = require("fake_install")
local hash = require("lib/hash")

local id, target = "csp-radar", "apps/lua/csp-radar/"

local function release(fake, version, files)
  local app = fixture.app(id, version)
  return fake.serveArchive(app, fake.zip(files or {
    [target .. "manifest.ini"] = "app descriptor", [target .. "csp-radar.lua"] = "main\0", [target .. "lib/data.lua"] = "data",
  }))
end

return {
  installWritesManifestAfterPayload = function(t)
    local fake = fixture.new()
    local stages = {}
    local app = release(fake)
    local client = fake.client({ app }, { onState = function(state)
      if state.progress[id] then stages[#stages + 1] = state.progress[id].stage end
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
    t.equal(fake.bytes(target .. "csp-radar.lua"), "main\0")
    t.equal(fixture.count(fake, "mkdir", target .. "lib/data.lua"), 1)
    t.equal(fixture.count(fake, "noticeNewApp", id), 1)
    local writes = {}
    for _, event in ipairs(fake.events) do
      if event.action == "write" then writes[#writes + 1] = event.path end
    end
    t.equal(writes[1], target .. "lib/data.lua")
    t.equal(writes[#writes], fixture.manifestPath)
    t.equal(table.concat(stages, ","), "downloading,verifying,extracting,writing,complete")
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

  sourceZipRecordsComputedHashAndMissingNoticeWarns = function(t)
    local fake = fixture.new()
    local app = fixture.app(id)
    app.packaging, app.tag = "source_zip", "v1"
    local body = fake.zip({ ["repository-v1/manifest.ini"] = "ini", ["repository-v1/csp-radar.lua"] = "main" })
    fake.serveArchive(app, body, true)
    fake.adapter.capabilities.ac.noticeNewApp = false
    local result = assert(fixture.operation(fake.client({ app }), "install", id))
    t.equal(result.record.sha256, hash.sha256(body))
    t.equal(result.record.packaging, "source_zip")
    t.equal(fake.bytes(target .. "manifest.ini"), "ini")
    assert(result.warnings[1]:find("unavailable", 1, true))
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
    local app = release(fake, "1.1.0", { [target .. "file.lua"] = "new", [target .. "manifest.ini"] = "ini" })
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
    fake.serveArchive(torch, fake.zip({ [torchPath] = "new torch" }))
    local busy = fixture.app("busy", "1.1.0")
    fake.serveArchive(busy, fake.zip({ ["apps/lua/busy/main.lua"] = "new busy" }))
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
