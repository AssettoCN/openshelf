local ui = require("lib/ui")
local csp = require("lib/ui_csp")
local runtime = require("lib/runtime")
local native = require("fake_ui")
local vec2, rgbm = native.vec2, native.rgbm
local radar, light = "csp-radar", "csp-flashlight"

local function fixture(width, height, hooks)
  local state = ui.newState({
    connection = "online", catalogStatus = "ready", version = "1.0.0-alpha.1",
    items = {
      { id = radar, name = "雷达", category = "driving", downloads = 0, github_stars = 14, icon = "radar",
        summary = "显示附近车手。这里的介绍来自目录。", author = "AssettoCN", tags = { "awareness", "mit" }, version = "2.0.0",
        license = "MIT", target = "apps/lua/radar-custom", source = "openshelf.acmods.cn", security = "pass" },
      { id = light, name = "手电筒", category = "utility", downloads = 5, icon = "flashlight",
        summary = "照亮驾驶舱。", author = "Acme", version = "1.0.0" },
      { id = "uncategorized", name = "旧插件", tags = { "driving" }, blocked = true },
    },
    installed = { [radar] = { version = "1.0.0" } }, updates = { [radar] = "2.0.0" },
    sources = { { id = "acmods-official", url = "https://openshelf.acmods.cn/api/v1/index.json" } },
    source = { hostAllowlist = { "ghfast.top", "github.com" } },
    mirrors = { { id = "ghfast", name = "GHFast", region = "CN", priority = 10, enabled = true } },
    diagnostics = { "镜像连接记录" },
  })
  local fake = native.new(width, height)
  local actions = ui.newActions(state, hooks)
  function fake.bind(namespace)
    local adapter = runtime.new({ ui = namespace or fake.native })
    local render = ui.renderer(fake.instrument(csp.new(adapter.ui, vec2, rgbm)))
    fake.render = function(click) return fake.frame(function() render(state, actions) end, click) end
    return adapter
  end
  fake.bind()
  return state, fake, actions
end

local function seen(fake, label)
  return fake.labels[label] and fake.labels[label][1]
end

local function assertAbsent(t, fake, ...)
  for i = 1, select("#", ...) do t.equal(fake.labels[select(i, ...)], nil) end
end

return {
  geometryTypographyAndPageIsolation = function(t)
    for _, size in ipairs({ { 780, 540 }, { 680, 460 } }) do
      local state, f = fixture(size[1], size[2])
      f.render()
      t.equal(f.children[1].x, 192)
      t.equal(f.children[1].w, size[1] - 192)
      t.equal(f.children[1].y + f.children[1].h, size[2])
      local rail = f.controls["category-utility"]
      local refresh = f.controls.refresh
      assert(rail.y + rail.h < refresh.y and refresh.y + refresh.h <= size[2])
      for label, pixels in pairs({ OpenShelf = 20, ["手电筒"] = 16, ["安装"] = 14, ["v1.0.0-alpha.1"] = 12.5 }) do
        t.equal(seen(f, label).size, pixels)
      end
      t.equal(seen(f, "OpenShelf").font, "Microsoft YaHei UI:@System;Weight=Bold")
      t.equal(seen(f, "v1.0.0-alpha.1").font, "Consolas:@System")
      t.equal(seen(f, "手电筒").from.y, seen(f, "雷达").from.y)
      assert(seen(f, "手电筒").to.x < seen(f, "雷达").from.x)
      t.equal(seen(f, state.items[1].summary).wrap, true)
      assertAbsent(t, f, "GHFast", "镜像连接记录", "ACMods 官方源", "已安装插件")
      t.equal(f.inputs["mirror-prefix"], nil)

      f.render("category-driving")
      t.equal(state.category, "driving")
      assertAbsent(t, f, "手电筒", "旧插件")
      f.render("tab-installed")
      t.equal(f.inputs.search, nil)
      t.equal(seen(f, "已装 1 款，1 款可一键热更新").size, 14)
      assert(seen(f, "1 更新"))
      assertAbsent(t, f, "GHFast", "镜像连接记录")
      assert(not f.controls["category-utility"])
      f.render("tab-settings")
      t.equal(f.inputs.search, nil)
      assert(seen(f, "GHFast"))
      assertAbsent(t, f, "雷达", "已安装插件", "镜像连接记录")
      f.render("tab-discover")
      t.equal(state.category, "driving")
      assertAbsent(t, f, "手电筒", "GHFast")
    end
  end,

  listToolbarsAndCompanionBannerStayClickableAfterScrolling = function(t)
    local starts, batch = 0, nil
    local state, f = fixture(680, 460, {
      startSelfUpdate = function() starts = starts + 1 end,
      updateAll = function(ids) batch = ids end,
    })
    state.items, state.installed, state.updates = {}, {}, {}
    state.selfUpdate = { version = "2.1.0" }
    for i = 1, 12 do
      local id = ("app-%02d"):format(i)
      state.items[i] = { id = id, name = ("插件 %02d"):format(i), downloads = i, github_stars = 12 - i }
      state.installed[id], state.updates[id] = { version = "1.0.0" }, "2.0.0"
    end

    f.render()
    local discover = f.children[1]
    local search, sort = f.inputs.search, f.controls.sort
    local offer = f.controls["update-companion"]
    local card = f.controls["detail/app-10"]
    assert(discover.contentHeight > discover.h and discover.h >= 2 * 130)
    assert(search.y + 32 <= discover.y and sort.y + sort.h <= discover.y and offer.y + offer.h <= discover.y)
    f.scrolls[discover.id] = 180
    f.render()
    t.equal(f.controls["detail/app-10"].y, card.y - 180)
    t.equal(f.inputs.search.y, search.y)
    t.equal(f.controls.sort.y, sort.y)
    t.equal(f.controls["update-companion"].y, offer.y)
    t.equal(seen(f, "发现货架").child, nil)
    f.mouse, f.edit.search = vec2(search.x + 6, search.y + 6), "插件"
    f.render()
    t.equal(f.inputs.search.clicked, true)
    t.equal(state.query, "插件")
    f.render("sort")
    t.equal(state.sort, "github_stars")
    f.render("update-companion")
    t.equal(starts, 1)

    f.render("tab-installed")
    local installed = f.children[1]
    local updateAll = f.controls["update-all"]
    local installedOffer = f.controls["update-companion"]
    local row = f.controls["update/app-04"]
    assert(installed.contentHeight > installed.h and installed.h >= 2 * 130)
    assert(updateAll.y + updateAll.h <= installed.y and installedOffer.y + installedOffer.h <= installed.y)
    f.scrolls[installed.id] = 180
    f.render()
    t.equal(f.controls["update/app-04"].y, row.y - 180)
    t.equal(f.controls["update-all"].y, updateAll.y)
    t.equal(f.controls["update-companion"].y, installedOffer.y)
    t.equal(seen(f, "已安装插件").child, nil)
    t.equal(seen(f, "已装 12 款，12 款可一键热更新").child, nil)
    f.render("update-all")
    t.equal(#batch, 12)
    f.render("update-companion")
    t.equal(starts, 2)
  end,

  discoverSearchSortCountsAndDetail = function(t)
    local state, f = fixture()
    f.render()
    local function badge(id, label)
      local row = f.controls["category-" .. id]
      for _, value in ipairs(f.labels[label] or {}) do
        if value.from.y >= row.y and value.to.y <= row.y + row.h then return true end
      end
    end
    assert(badge("all", "3") and badge("driving", "1") and badge("utility", "1") and badge("hud", "0"))
    assert(seen(f, "↓ 5 安装") and seen(f, "★ 14 Star  ↓ 0 安装") and not seen(f, "★ — Star"))
    t.equal(f.controls.sort.label, "排序：最多安装")
    assert(f.controls["detail/" .. light].x < f.controls["detail/" .. radar].x)
    f.render("sort")
    t.equal(state.sort, "github_stars")
    f.render()
    t.equal(f.controls.sort.label, "排序：最多 Star")
    assert(f.controls["detail/" .. radar].x < f.controls["detail/" .. light].x)
    for _, query in ipairs({ " awareness ", " assettocn ", "驾驶辅助", "车手", "雷达" }) do
      f.edit.search = query
      f.render()
      assert(seen(f, "雷达") and not seen(f, "手电筒"))
    end
    f.edit.search = "%["
    f.render()
    assert(seen(f, "没找到符合条件的插件"))
    f.render("clear-empty")
    t.equal(state.query, "")
    f.render()
    f.render("detail/" .. radar)
    t.equal(state.detail, radar)
    f.render()
    assertAbsent(t, f, "手电筒", "GHFast")
    t.equal(f.inputs.search, nil)
    for _, label in ipairs({ "完整介绍", state.items[1].summary, "独立分类", "真实热度",
      "安装目录", "apps/lua/radar-custom", "安全扫描与来源", "已通过静态扫描 · openshelf.acmods.cn",
      "v2.0.0  ·  MIT" }) do
      assert(seen(f, label), label)
    end
    f.render("back")
    t.equal(state.detail, nil)
    f.render()
    f.render("detail/" .. light)
    f.render()
    assert(seen(f, "★ — Star  ↓ 5 安装"))
    f.render("tab-settings")
    t.equal(state.detail, nil)
    f.render("tab-discover")
    assert(f.inputs.search)
    f.render("category-utility")
    assert(seen(f, "手电筒") and not seen(f, "旧插件"))
    f.edit.search = "Acme"
    f.render()
    f.render()
    f.render("clear")
    t.equal(state.query, "")
  end,

  appButtonsAndProgressDoNotOpenDetail = function(t)
    local installed, cancelled, updated, batch
    local state, f = fixture(nil, nil, {
      install = function(id) installed = id end,
      startUpdate = function(id) updated = id end,
      cancelUpdate = function(id) cancelled = id end,
      updateAll = function(ids) batch = table.concat(ids, ",") end,
    })
    f.render()
    assert(seen(f, "未通过安全审核"))
    assert(not f.controls["install/uncategorized"])
    f.render("install/" .. light)
    t.equal(installed, light)
    t.equal(state.detail, nil)
    f.render("update/" .. radar)
    t.equal(updated, radar)
    t.equal(state.detail, nil)
    state.progress[light] = { stage = "downloading", label = "下载安装包", fraction = 0.15, cancellable = true }
    f.render()
    t.equal(f.bars, 2)
    assert(seen(f, "下载安装包 15%"))
    local segmentStart = f.rects[#f.rects]
    for _, rect in ipairs(f.rects) do
      if rect.last.y - rect.first.y == 4 then segmentStart = rect end
    end
    state.progress[light].fraction = 0.4
    f.render("cancel/" .. light)
    t.equal(cancelled, light)
    t.equal(state.detail, nil)
    local segmentLater
    for _, rect in ipairs(f.rects) do
      if rect.last.y - rect.first.y == 4 then segmentLater = rect end
    end
    t.equal(segmentLater.first.x, segmentStart.first.x)
    assert(segmentLater.last.x > segmentStart.last.x)
    state.progress[light] = nil
    f.render("tab-installed")
    t.equal(f.controls["update-all"].label, "全部更新 (1)")
    t.equal(f.controls["update/" .. radar].label, "热更新")
    assert(seen(f, "v1.0.0 → v2.0.0") and seen(f, "可更新"))
    f.render("update-all")
    t.equal(batch, radar)
    state.progress[radar] = { stage = "writing", label = "写入并热加载", fraction = 3, cancellable = false }
    f.render()
    assert(seen(f, "写入并热加载 100%"))
    t.equal(f.bars, 2)
    t.equal(f.controls["cancel/" .. radar], nil)
    t.equal(f.controls["uninstall/" .. radar], nil)
    t.equal(f.controls["update-all"].label, "全部更新 (0)")
    t.equal(f.controls["update-all"].enabled, false)
    state.progress[radar] = { stage = "complete", label = "更新完成", fraction = 1, cancellable = false }
    f.render()
    assert(seen(f, "更新完成 100%"))
    local fill
    for _, rect in ipairs(f.rects) do
      if rect.last.y - rect.first.y == 4 then fill = rect end
    end
    t.equal(fill.color[1], 52 / 255)
    t.equal(fill.color[2], 211 / 255)
    t.equal(fill.color[3], 153 / 255)
    t.equal(f.controls["cancel/" .. radar], nil)
    state.progress[radar], state.updates[radar] = nil, nil
    f.render("tab-discover")
    assert(seen(f, "已安装"))
  end,

  updateBannerAndVersionCheckedConfirmation = function(t)
    local uninstall, cancelled, starts = nil, false, 0
    local state, f = fixture()
    local actions = ui.newActions(state, {
      uninstall = function(id) uninstall = id end,
      startSelfUpdate = function() starts = starts + 1; state.selfUpdate.pending = true end,
      cancelSelfUpdate = function() cancelled = true end,
    })
    local draw = ui.renderer(f.instrument(csp.new(f.native, vec2, rgbm)))
    f.render = function(click) f.frame(function() draw(state, actions) end, click) end
    state.selfUpdate = { version = "2.1.0" }
    f.render()
    assert(seen(f, "伴侣有新版本 v2.1.0"))
    f.render("update-companion")
    f.render()
    t.equal(f.controls["update-companion"], nil)
    t.equal(starts, 1)
    state.selfUpdate.progress = { fraction = 0.62, label = "下载安装包", cancellable = true }
    f.render()
    assert(seen(f, "下载安装包 62%"))
    f.render("cancel-companion")
    t.equal(cancelled, true)
    state.selfUpdate = nil

    f.render("tab-installed")
    f.render("uninstall/" .. radar)
    t.equal(state.uninstallConfirm.version, "1.0.0")
    f.render()
    assert(seen(f, "卸载雷达？"))
    t.equal(f.controls["update-all"], nil)
    f.render("cancel-uninstall")
    t.equal(state.uninstallConfirm, nil)
    t.equal(uninstall, nil)

    f.render()
    f.render("uninstall/" .. radar)
    state.installed[radar].version = "1.5.0"
    f.render()
    f.render("confirm-uninstall")
    t.equal(uninstall, nil)
    f.render()
    f.render("uninstall/" .. radar)
    f.render()
    f.render("confirm-uninstall")
    t.equal(uninstall, radar)
  end,

  settingsMirrorSourceAndDiagnostics = function(t)
    local toggled, submitted
    local state, f = fixture(680, 460, {
      setMirrorEnabled = function(id, value) toggled = { id, value } end,
      addSource = function(url) submitted = url; return url == "https://custom.example/api/v1/index.json" end,
    })
    f.render()
    f.render("tab-settings")
    t.equal(f.inputs["mirror-prefix"].placeholder, "输入 HTTPS 镜像前缀")
    assertAbsent(t, f, "镜像连接记录")
    assert(seen(f, "优先级 10 · CN") and seen(f, "ACMods 官方源"))
    f.render("mirror/ghfast")
    t.equal(toggled[1], "ghfast")
    t.equal(toggled[2], false)
    for _, prefix in ipairs({ "https://github.com.evil.example/p", "https://api.github.com", "https://ghfast.top/p" }) do
      f.edit["mirror-prefix"] = prefix
      f.render("check-prefix")
      t.equal(state.mirrorCheck.valid, prefix == "https://ghfast.top/p")
      assert(seen(f, state.mirrorCheck.message))
    end
    f.render("edit-source")
    f.render()
    assert(not f.controls["add-source"].enabled)
    f.edit.source = "http://wrong.example/"
    f.render("add-source")
    t.equal(submitted, "http://wrong.example/")
    t.equal(state.sourceDraft, submitted)
    f.render("cancel-source")
    t.equal(state.sourceDraft, nil)
    f.render()
    f.render("edit-source")
    f.render()
    f.edit.source = " https://custom.example/api/v1/index.json "
    f.render("add-source")
    t.equal(submitted, "https://custom.example/api/v1/index.json")
    t.equal(state.sourceDraft, nil)
    f.render()
    f.render("diagnostics")
    assert(seen(f, "镜像连接记录"))
    f.render("tab-installed")
    assertAbsent(t, f, "镜像连接记录", "市场源")
    for i = 1, 12 do state.diagnostics[i] = "诊断 " .. i end
    f.render("tab-settings")
    assert(f.children[1].contentHeight > 460)
    f.scrolls["OpenShelf/settings"] = 120
    f.render()
    assert(f.controls.diagnostics.y < 400)
    f.render("diagnostics")
    assertAbsent(t, f, "诊断 1")
  end,

  emptyLoadingStaleErrorsAndMissingCapabilities = function(t)
    local refreshes = 0
    local state, f = fixture(nil, nil, { refresh = function() refreshes = refreshes + 1 end })
    state.items, state.catalogStatus = {}, "idle"
    f.render()
    assert(seen(f, "连接市场后，这里会显示插件。"))
    state.catalogStatus = "loading"
    f.render()
    assert(seen(f, "正在同步货架…"))
    f.render("refresh")
    t.equal(refreshes, 0)
    state.catalogStatus = "error"
    f.render()
    assert(seen(f, "同步失败，请稍后再试。"))
    f.render("retry-catalog")
    t.equal(refreshes, 1)
    state.catalogStatus, state.catalogStale = "ready", true
    f.render()
    assert(seen(f, "货架上暂时没有插件。") and seen(f, "正在显示上次同步的目录。"))
    f.render("retry-stale")
    t.equal(refreshes, 2)
    state.installed, state.installedError = nil, true
    f.render("tab-installed")
    assert(seen(f, "无法读取本地插件记录。"))
    state.installed, state.installedError = {}, false
    f.render()
    assert(seen(f, "还没有安装插件。"))
    state.cspStatus = "below_baseline"
    f.render()
    assert(seen(f, "请将 CSP 升级至 0.3.1 build 4302 或更新版本。"))
    t.equal(#f.children, 0)
    f.native.dwriteDrawText = nil
    f.bind()
    f.render()
    assert(seen(f, "请将 CSP 升级至 0.3.1 build 4302 或更新版本。"))
    state.cspStatus = "supported"
    f.render()
    assert(seen(f, "无法使用伴侣界面。需要 CSP 0.3.1 build 4302 或更新版本。"))
    ui.renderer(csp.new({}))(state, ui.newActions(state))
  end,

  roundedIconsFallbackCacheAndCdata = function(t)
    local ffi = require("ffi")
    local filename = "apps/lua/radar/icon.png"
    local fetched, checks, unloading, async = 0, 0, 0, 0
    local revision, image = "v1", filename
    local state, f = fixture(nil, nil, { appIcon = function(id)
      if id == radar then fetched = fetched + 1; return image, revision end
    end })
    local calls = 0
    local click = ffi.cast("bool (*)(void)", function() calls = calls + 1; return false end)
    local ready = "ready"
    f.native.mouseClicked = click
    f.native.imageSize = function() return vec2(64, 32) end
    f.native.isImageReady = function() checks = checks + 1; return ready == "ready" end
    f.native.imageState = function() return ready end
    f.native.setAsynchronousImagesLoading = function(on) assert(on); async = async + 1 end
    f.native.unloadImage = function(path) t.equal(path, filename); unloading = unloading + 1 end
    f.native.drawImageRounded = function(path, first, last, _, _, _, radius)
      t.equal(path, filename)
      t.equal(last.x - first.x, 38)
      t.equal(last.y - first.y, 19)
      t.equal(radius, 7)
      f.icons[#f.icons + 1] = path
    end
    local adapter = f.bind()
    t.equal(calls, 0)
    for _, name in ipairs({ "windowSize", "windowHovered", "setCursor", "rectHovered", "mouseClicked",
      "childWindow", "pushDWriteFont", "popDWriteFont", "measureDWriteText", "dwriteDrawText", "dwriteDrawTextClipped",
      "drawImageRounded", "imageSize" }) do t.equal(adapter.capabilities.ui[name], true) end
    f.visible = false
    f.render()
    t.equal(fetched, 0)
    t.equal(calls, 1)
    f.visible = true
    f.render()
    t.equal(#f.icons, 1)
    t.equal(async, 1)
    ready = "loading"
    f.render()
    t.equal(f.fallbacks, 2)
    ready = "missing"
    f.render()
    f.render()
    t.equal(checks, 3)
    ready, revision = "ready", "v2"
    f.render()
    t.equal(unloading, 1)
    t.equal(#f.icons, 1)
    image = "https://example.com/icon.png"
    f.render()
    t.equal(#f.icons, 0)
    t.equal(checks, 4)
    f.native.drawImageRounded = nil
    f.native.drawImage = function(path, first, last, _, _, _, fit)
      t.equal(last.x - first.x, 38)
      t.equal(last.y - first.y, 38)
      t.equal(fit, 1)
      f.icons[#f.icons + 1] = path
    end
    image, f.unavailableFont = filename, "Microsoft YaHei UI"
    f.bind()
    f.render()
    t.equal(#f.icons, 1)
    t.equal(seen(f, "OpenShelf").font, "Segoe UI:@System;Weight=Bold")
    click:free()
  end,
}
