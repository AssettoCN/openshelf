local controller = require("lib/controller")
local installFixture = require("fake_install")
local fixture = require("fake_network")
local fakeUi = require("fake_ui")
local json = require("lib/json")
local ui = require("lib/ui")
local csp = require("lib/ui_csp")

local radar, flashlight = "csp-radar", "csp-flashlight"

local function renderWithNative(app)
  local f = fakeUi.new()
  local draw = ui.renderer(f.instrument(csp.new(f.native, fakeUi.vec2, fakeUi.rgbm)))
  return function(id)
    if id and not f.controls[id] then f.frame(function() draw(app.state, app.actions) end) end
    local labels = f.frame(function() draw(app.state, app.actions) end, id)
    local seen = {}
    for label in pairs(labels) do seen[label] = true end
    for key, control in pairs(f.controls) do seen[key] = control.label or true end
    return seen, f.bars
  end
end

local function harness(build)
  local fake = { reads = {}, syncs = {}, operations = {}, seen = {} }
  local source = fixture.source("official", 1)
  local mirror = { id = "direct", name = "GitHub 直连", enabled = true, priority = 10, region = "GLOBAL",
    mode = "direct", baseUrl = "https://github.com" }
  local bundle = {
    ["defaults.json"] = assert(json.encode({ defaultRegistry = source, defaultMirrors = { mirror } })),
    ["companion-files.txt"] = "apps/lua/openshelf/companion-files.txt\napps/lua/openshelf/openshelf.lua\n",
  }
  local adapter = { csp = { status = build or "supported" }, storage = { read = function(filename)
    fake.reads[#fake.reads + 1] = filename
    return bundle[filename]
  end } }
  local route = { source = source, sourceId = source.id, mirrors = { mirror } }
  local radarApp = { id = radar, name = "目录雷达", summary = "实时目录介绍", version = "1.2.0",
    tags = { "mit" }, category = "driving", github_stars = 0, downloads = 13, author = "AssettoCN", license = "MIT" }
  local lightApp = { id = flashlight, name = "目录手电筒", version = "2.0.0",
    category = {}, github_stars = -2, downloads = "9" }
  fake.result = { apps = { radarApp, lightApp, { id = "openshelf", name = "伴侣", version = "9.0.0" } },
    sources = { route }, bySource = { official = route }, diagnostics = {
      { status = "redirect_follow", host = "official.example", sourceId = "private-id", message = "secret token" },
    } }
  fake.snapshot = { installed = { [flashlight] = { version = "1.0.0" } },
    updates = { [flashlight] = "2.0.0" }, progress = {} }
  local installEngine = {}
  installEngine.setCatalog = function(result)
    fake.engineCatalog = result
    fake.onState(fake.snapshot)
  end
  installEngine.snapshot = function() return fake.snapshot end
  installEngine.isProtected = function(app) return app.id == "openshelf" end
  installEngine.selfUpdateOffer = function() return fake.offer end
  for _, name in ipairs({ "install", "update", "updateAll", "uninstall" }) do
    installEngine[name] = function(id, done)
      fake.operations[#fake.operations + 1] = { action = name, argument = id, done = done }
    end
  end
  installEngine.cancel = function(id)
    fake.operations[#fake.operations + 1] = { action = "cancel", argument = id }
    return true
  end
  installEngine.selfUpdate = function(done)
    fake.operations[#fake.operations + 1] = { action = "selfUpdate", done = done }
  end
  fake.app = controller.new(adapter, {
    newCatalog = function(found, defaults)
      fake.catalogAdapter, fake.defaults = found, defaults
      return { sync = function(sources, done) fake.syncs[#fake.syncs + 1] = { sources = sources, done = done } end }
    end,
    newEngine = function(_, _, options)
      fake.onState, fake.inventory = options.onState, options.companionFiles
      return installEngine
    end,
  })
  fake.render = renderWithNative(fake.app)
  return fake
end

return {
  catalogToInstallerThroughTheUi = function(t)
    local fake = installFixture.new()
    local options = { defaultRegistry = fake.source, defaultMirrors = fake.mirrors }
    local root = "apps/lua/csp-radar/"
    local raw = fixture.app(radar)
    local archive = fake.zip(installFixture.runnable(raw, {}))
    fake.serveArchive(raw, archive)
    fake.routes[fake.source.url] = { body = assert(json.encode(fixture.index(fake.source, { raw }))), delay = true }
    fake.files["defaults.json"] = assert(json.encode(options))
    fake.files["companion-files.txt"] = "apps/lua/openshelf/companion-files.txt\napps/lua/openshelf/openshelf.lua\n"
    local app = controller.new(fake.adapter)
    app.start()
    t.equal(app.state.catalogStatus, "loading")
    t.equal(#app.state.items, 0)
    fake.release()
    t.equal(app.state.catalogStatus, "ready")
    t.equal(app.state.items[1].id, radar)
    t.equal(app.state.installed[radar], nil)
    app.actions.install(radar)
    t.equal(fake.bytes(root .. "csp-radar.lua"), "function script.windowMain() end")
    t.equal(app.state.installed[radar].version, raw.version)
    t.equal(app.state.feedback.text, "插件已安装。")
    t.equal(installFixture.count(fake, "noticeNewApp", radar), 1)
    t.equal(#fake.posts, 0)
  end,

  appUpdatesReportEachCommitToItsCatalogSource = function(t)
    local fake = installFixture.new()
    fake.source.url = "https://primary.example/api/v1/index.json"
    local function endpoint(id) return "https://primary.example/api/v1/apps/" .. id .. "/install-event" end
    local function serve(id, version)
      local item = fixture.app(id, version)
      fake.serveArchive(item, fake.zip(installFixture.runnable(item, {})))
      return item
    end
    local broken, skipped = "broken-app", "skipped-app"
    local existing = {}
    for _, id in ipairs({ radar, flashlight, broken, skipped }) do
      local filename = "apps/lua/" .. id .. "/" .. id .. ".lua"
      fake.put(filename, "function script.windowMain() end")
      existing[id] = installFixture.record(id, { filename })
    end
    fake.installed(existing)
    local function syncApps(...)
      fixture.serve(fake, fake.source, { ... })
    end
    syncApps(serve(radar, "1.1.0"))
    fake.files["defaults.json"] = assert(json.encode({ defaultRegistry = fake.source, defaultMirrors = fake.mirrors }))
    local app = controller.new(fake.adapter)
    app.start()
    fake.routes[endpoint(radar)] = { delay = true, error = "private transport error" }
    app.actions.startUpdate(radar)
    t.equal(app.state.installed[radar].version, "1.1.0")
    t.equal(app.state.feedback.text, "插件已更新。")
    t.equal(#fake.posts, 1)
    t.equal(fake.posts[1].url, endpoint(radar))
    t.equal(#fake.pending, 1)
    local feedback, logs = app.state.feedback, table.concat(app.state.diagnostics, "\n")
    t.equal(logs:find("安装事件", 1, true), nil)
    fake.release()
    t.equal(app.state.feedback, feedback)
    t.equal(table.concat(app.state.diagnostics, "\n"), logs)

    local newRadar, newFlashlight = serve(radar, "2.0.0"), serve(flashlight, "2.0.0")
    local invalidUpdate, runningUpdate = serve(broken, "2.0.0"), serve(skipped, "2.0.0")
    fake.routes[invalidUpdate.download_url] = { status = 500 }
    fake.running[skipped] = true
    syncApps(newRadar, newFlashlight, invalidUpdate, runningUpdate)
    app.actions.refresh()
    fake.routes[endpoint(radar)] = { status = 503 }
    fake.routes[endpoint(flashlight)] = { status = 204 }
    fake.adapter.capabilities.web.redirectSafe = false
    fake.adapter.capabilities.web.followsRedirects = true
    app.actions.updateAll()
    t.equal(app.state.feedback.text, "全部更新 · 成功 2 · 失败 1 · 跳过 1")
    t.equal(#fake.posts, 3)
    t.equal(fake.posts[2].url, endpoint(flashlight))
    t.equal(fake.posts[3].url, endpoint(radar))
    t.equal(app.state.installed[flashlight].version, "2.0.0")
    t.equal(app.state.installed[radar].version, "2.0.0")
    t.equal(app.state.installed[broken].version, "1.0.0")
    t.equal(app.state.installed[skipped].version, "1.0.0")
    local reported = {}
    for _, message in ipairs(app.state.diagnostics) do
      local id = message:match("^primary%.example · 安装事件（([a-z%-]+)）的重定向由 CSP 跟随，仅校验初始网址。$")
      if id then reported[#reported + 1] = id end
      t.equal(message:find("503", 1, true), nil)
    end
    t.equal(table.concat(reported, ","), radar .. "," .. flashlight)
    app.actions.requestUninstall(radar)
    app.actions.confirmUninstall()
    t.equal(app.state.feedback.text, "插件已卸载。")
    t.equal(#fake.posts, 3)
    fixture.assertSafe(t, fake)
  end,

  installAndUpdateRenderEachStageAfterTheDownloadCallback = function(t)
    for _, kind in ipairs({ "install", "update" }) do
      local fake = installFixture.new()
      local raw = fixture.app(radar, "1.1.0")
      local filename = raw.install_target .. "/csp-radar.lua"
      local source = "function script.windowMain() return 'new' end"
      local old = kind == "update" and "previous app" or nil
      if old then
        fake.put(filename, old)
        fake.installed({ [radar] = installFixture.record(radar, { filename }) })
      end
      fake.serveArchive(raw, fake.zip(installFixture.runnable(raw, { [filename] = source })))
      fake.routes[raw.download_url].delay = true
      fake.routes[fake.source.url] = { body = assert(json.encode(fixture.index(fake.source, { raw }))) }
      fake.files["defaults.json"] = assert(json.encode({ defaultRegistry = fake.source, defaultMirrors = fake.mirrors }))
      local now = 0
      local app = controller.new(fake.adapter, { frameClock = function() return now end })
      app.start()
      if old then app.actions.setTab("installed") end

      local render = renderWithNative(app)
      local function checkStage(label, cancellable)
        local labels, bars = render()
        t.equal(labels[label], true)
        t.equal(bars, 2)
        t.equal(labels["cancel/" .. radar], cancellable and "取消" or nil)
        t.equal(fake.bytes(filename), old)
      end

      render(kind .. "/" .. radar)
      t.equal(#fake.pending, 1)
      checkStage("下载安装包 15%", true)
      now = 0.25
      app.updateFrame()
      checkStage("下载安装包 15%", true)
      now = 3.25
      app.updateFrame()
      checkStage("下载安装包 39%", true)
      now = 10
      app.updateFrame()
      checkStage("下载安装包 51%", true)
      fake.release()
      checkStage("下载安装包 51%", true)
      for _, label in ipairs({ "校验文件（SHA-256） 72%", "解压中 84%", "写入并热加载 94%" }) do
        app.updateFrame()
        checkStage(label, label ~= "写入并热加载 94%")
      end
      app.updateFrame()
      local completeLabel = old and "更新完成 100%" or "安装完成 100%"
      local labels, bars = render()
      t.equal(bars, 2)
      t.equal(labels[completeLabel], true)
      t.equal(labels["cancel/" .. radar], nil)
      app.actions.refresh()
      t.equal(render()[completeLabel], true)
      now = 10.99
      app.updateFrame()
      t.equal(render()[completeLabel], true)
      now = 11
      app.updateFrame()
      labels, bars = render()
      t.equal(bars, 0)
      t.equal(labels["已安装"], true)
      t.equal(app.state.progress[radar], nil)
      t.equal(app.state.installed[radar].version, raw.version)
      t.equal(fake.bytes(filename), source)
      t.equal(app.state.feedback.text, old and "插件已更新。" or "插件已安装。")
    end
  end,

  batchProgressAndCompletedRowsShareTheSameTransferComponent = function(t)
    local fake = installFixture.new()
    local apps, existing = {}, {}
    for _, id in ipairs({ flashlight, radar }) do
      local item = fixture.app(id, "1.1.0")
      local filename = item.install_target .. "/" .. id .. ".lua"
      fake.put(filename, "function script.windowMain() end")
      existing[id] = installFixture.record(id, { filename })
      fake.serveArchive(item, fake.zip(installFixture.runnable(item, {})))
      fake.routes[item.download_url].delay = true
      apps[#apps + 1] = item
    end
    fake.installed(existing)
    fixture.serve(fake, fake.source, apps)
    fake.files["defaults.json"] = assert(json.encode({ defaultRegistry = fake.source, defaultMirrors = fake.mirrors }))
    local now = 0
    local app = controller.new(fake.adapter, { frameClock = function() return now end })
    app.start()
    app.actions.setTab("installed")
    local render = renderWithNative(app)
    render("update-all")
    t.equal(render()["1/2 · 下载安装包 8%"], true)
    fake.release()
    app.updateFrame()
    t.equal(render()["1/2 · 校验文件（SHA-256） 36%"], true)
    for _ = 1, 3 do app.updateFrame() end
    local labels = render()
    t.equal(labels["更新完成 100%"], true)
    t.equal(labels["2/2 · 下载安装包 58%"], true)
    t.equal(app.state.progress[flashlight].stage, "complete")
    t.equal(app.state.progress[radar].stage, "downloading")

    fake.release()
    for _ = 1, 4 do app.updateFrame() end
    t.equal(app.state.batchUpdate.stage, "complete")
    t.equal(app.state.feedback.text, "全部更新 · 成功 2 · 失败 0 · 跳过 0")
    t.equal(render()["更新完成 100%"], true)
    now = 1
    app.updateFrame()
    t.equal(app.state.batchUpdate, nil)
    t.equal(next(app.state.progress), nil)
    t.equal(render()["已安装"], true)
  end,

  initialSyncMapsStateAndKeepsUiChoices = function(t)
    local fake = harness()
    local state = fake.app.state
    t.equal(#state.items, 0)
    t.equal(state.installed[flashlight].version, "1.0.0")
    t.equal(state.installed[radar], nil)
    t.equal(#fake.syncs, 0)
    t.equal(fake.inventory[1], "apps/lua/openshelf/companion-files.txt")
    fake.app.start()
    fake.app.start()
    t.equal(#fake.syncs, 1)
    t.equal(fake.syncs[1].sources, nil)
    t.equal(state.connection, "syncing")
    t.equal(state.catalogStatus, "loading")
    fake.app.actions.setTab("installed")
    fake.app.actions.setQuery("保留输入")
    fake.app.actions.toggleDiagnostics()
    fake.syncs[1].done(fake.result)
    t.equal(fake.app.state, state)
    t.equal(state.tab, "installed")
    t.equal(state.query, "保留输入")
    t.equal(state.diagnosticsOpen, true)
    t.equal(state.connection, "online")
    t.equal(state.catalogStatus, "ready")
    t.equal(#state.items, 2)
    t.equal(state.items[1].icon, "radar")
    t.equal(state.items[2].icon, "flashlight")
    t.equal(state.items[1].summary, "实时目录介绍")
    t.equal(state.items[1].tags[1], "mit")
    t.equal(state.items[1].category, "driving")
    t.equal(state.items[1].author, "AssettoCN")
    t.equal(state.items[1].license, "MIT")
    t.equal(state.items[1].github_stars, 0)
    t.equal(state.items[1].downloads, 13)
    t.equal(state.items[2].category, nil)
    t.equal(state.items[2].github_stars, nil)
    t.equal(state.items[2].downloads, nil)
    t.equal(state.installed[flashlight].name, "目录手电筒")
    t.equal(state.source.url, "https://official.example/index.json")
    t.equal(state.source.hostAllowlist[2], "github.com")
    t.equal(state.mirrors[1].name, "GitHub 直连")
    t.equal(state.diagnostics[1], "official.example · 重定向由 CSP 跟随，仅校验初始网址。")
    t.equal(state.diagnostics[1]:find("secret", 1, true), nil)
  end,

  hooksPublishRealProgressAndOperationOutcomes = function(t)
    local fake = harness()
    local actions, state = fake.app.actions, fake.app.state
    fake.app.start()
    fake.syncs[1].done(fake.result)
    actions.install(radar)
    t.equal(fake.operations[1].action, "install")
    t.equal(fake.operations[1].argument, radar)
    fake.snapshot.progress[radar] = { stage = "downloading", fraction = 0.35, cancellable = true }
    fake.onState(fake.snapshot)
    t.equal(state.progress[radar].label, "下载安装包")
    t.equal(state.progress[radar].fraction, 0.35)
    actions.cancelUpdate(radar)
    t.equal(fake.operations[2].action, "cancel")
    t.equal(fake.operations[2].argument, radar)
    fake.operations[1].done(nil, "cancelled")
    t.equal(state.feedback.text, "操作已取消。")
    fake.snapshot.progress[radar] = nil
    fake.onState(fake.snapshot)
    actions.startUpdate(flashlight)
    t.equal(fake.operations[3].action, "update")
    fake.operations[3].done(nil, "target app is running")
    t.equal(state.feedback.text, "请先关闭目标插件。")
    actions.updateAll()
    t.equal(fake.operations[4].action, "updateAll")
    t.equal(fake.operations[4].argument[1], flashlight)
    fake.operations[4].done({ succeeded = {}, failed = {}, skipped = { { id = flashlight } } })
    t.equal(state.feedback.text, "全部更新 · 成功 0 · 失败 0 · 跳过 1")
    actions.requestUninstall(flashlight)
    t.equal(#fake.operations, 4)
    actions.confirmUninstall()
    t.equal(fake.operations[5].action, "uninstall")
    fake.snapshot.installed[flashlight], fake.snapshot.updates[flashlight] = nil, nil
    fake.onState(fake.snapshot)
    fake.operations[5].done({ status = "uninstalled" })
    t.equal(state.installed[flashlight], nil)
    t.equal(state.feedback.text, "插件已卸载。")
  end,

  selfUpdateOfferRendersAndDispatchesOnce = function(t)
    local fake = harness()
    local state = fake.app.state
    t.equal(fake.render()["update-companion"], nil)
    fake.offer = { version = "1.1.0" }
    fake.app.start()
    fake.syncs[1].done(fake.result)
    t.equal(fake.render()["伴侣有新版本 v1.1.0"], true)
    t.equal(fake.render("update-companion")["update-companion"], "更新伴侣")
    t.equal(fake.operations[1].action, "selfUpdate")
    fake.app.actions.startSelfUpdate()
    t.equal(#fake.operations, 1)
    fake.snapshot.progress.openshelf = { stage = "verifying", fraction = 0.4, cancellable = true }
    fake.onState(fake.snapshot)
    t.equal(state.selfUpdate.progress.label, "校验文件（SHA-256）")
    t.equal(fake.render("cancel-companion")["cancel-companion"], "取消")
    t.equal(fake.operations[2].argument, "openshelf")
    fake.operations[1].done(nil, "archive SHA-256 mismatch")
    t.equal(state.feedback.text, "压缩包校验失败。")
    t.equal(fake.render()["update-companion"], "更新伴侣")
    fake.app.actions.startSelfUpdate()
    fake.offer = nil
    fake.operations[3].done({ status = "self_updated" })
    t.equal(fake.render()["update-companion"], nil)
  end,

  staleFailureRetryAndOldBuild = function(t)
    local fake = harness()
    fake.offer = { version = "1.1.0" }
    fake.app.start()
    fake.result.stale = true
    fake.syncs[1].done(fake.result)
    t.equal(fake.app.state.connection, "offline")
    t.equal(fake.app.state.catalogStatus, "ready")
    t.equal(fake.app.state.catalogStale, true)
    t.equal(#fake.app.state.items, 2)
    t.equal(fake.render()["正在显示上次同步的目录。"], true)
    t.equal(fake.render()["update-companion"], nil)
    fake.render("retry-stale")
    t.equal(#fake.syncs, 2)
    fake.syncs[2].done(nil, "network timeout", { diagnostics = {} })
    t.equal(fake.app.state.catalogStatus, "error")
    t.equal(#fake.app.state.items, 0)
    t.equal(fake.app.state.installed[flashlight].version, "1.0.0")
    fake.render("retry-catalog")
    t.equal(#fake.syncs, 3)

    local older = harness("below_baseline")
    older.app.start()
    t.equal(#older.syncs, 0)
    t.equal(older.app.state.installed, nil)
    t.equal(older.render()["请将 CSP 升级至 0.3.1 build 4302 或更新版本。"], true)
  end,

  advancedHooksUseRealSourcesAndMirrorRoutes = function(t)
    local fake = harness()
    local actions, state = fake.app.actions, fake.app.state
    fake.app.start()
    fake.syncs[1].done(fake.result)
    actions.setMirrorEnabled("direct", false)
    t.equal(state.mirrors[1].enabled, false)
    t.equal(#fake.engineCatalog.bySource.official.mirrors, 0)
    actions.setMirrorEnabled("direct", true)
    t.equal(#fake.engineCatalog.bySource.official.mirrors, 1)
    actions.openSourceEditor()
    actions.setSourceDraft("https://official.example@evil.example/index.json")
    actions.addSource()
    t.equal(#fake.syncs, 1)
    actions.setSourceDraft("https://custom.example/index.json")
    actions.addSource()
    t.equal(#fake.syncs, 2)
    t.equal(fake.syncs[2].sources[2].hostAllowlist[1], "custom.example")
    t.equal(state.sourceDraft, nil)
    t.equal(state.sources[2].url, "https://custom.example/index.json")
    fake.syncs[1].done(nil, "expired callback")
    t.equal(state.catalogStatus, "loading")
  end,
}
