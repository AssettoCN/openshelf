local ui = require("lib/ui")
local csp = require("lib/ui_csp")
local runtime = require("lib/runtime")

local function vec2(x, y) return { x = x, y = y } end
local function rgbm(r, g, b, a) return { r, g, b, a } end
local function id(label) return assert(label:match("###(.+)$"), label) end

local function fakeNative()
  local fake = { click = {}, edit = {}, seen = {} }
  local contentWidth = 340 - 24
  local native = {
    InputTextFlags = { Placeholder = 400 },
    textWrapped = function(value) fake.seen[value] = "wrapped" end,
    button = function(label, size)
      local key = id(label)
      fake.seen[key] = label:match("^(.-)###")
      if size then assert(size.x > 0 and size.x <= contentWidth) end
      return fake.click[key]
    end,
    inputText = function(label, value, flags)
      local key = id(label)
      assert(flags == 400)
      fake.seen[key] = label:match("^(.-)###")
      return fake.edit[key] or value
    end,
    checkbox = function(label, checked)
      local key = id(label)
      fake.seen[key] = checked
      return fake.click[key]
    end,
    progressBar = function(value, size)
      assert(size.x > 0 and size.x <= contentWidth)
      fake.seen.progress = value
    end,
    setNextItemWidth = function(value) assert(value > 0 and value <= contentWidth) end,
    availableSpaceX = function() return contentWidth end,
    image = function() error("Unexpected image request") end,
  }
  function fake.render(state, actions)
    fake.seen = {}
    fake.renderer(state, actions)
    fake.click, fake.edit = {}, {}
    return fake.seen
  end
  fake.native = native
  return fake
end

local radar, flashlight = "csp-radar", "csp-flashlight"

local function fixture()
  local state = ui.newState({
    connection = "online", catalogStatus = "ready", items = ui.bundledItems(),
    installed = { [radar] = { version = "0.9.2-cn.1" }, [flashlight] = { version = "1.2.2" } },
    updates = { [flashlight] = "1.2.3-cn.1" },
    source = { url = "https://openshelf.acmods.cn/api/v1/index.json", hostAllowlist = { "ghfast.top", "api.github.com" } },
    mirrors = { { id = "ghfast", region = "CN", priority = 10, enabled = true } },
  })
  local fake = fakeNative()
  fake.renderer = ui.renderer(csp.new(fake.native, vec2, rgbm))
  return state, fake
end

local function rgb(color)
  assert(color and color[4] == 1, "expected an opaque color")
  return ("%d,%d,%d"):format(math.floor(color[1] * 255 + 0.5), math.floor(color[2] * 255 + 0.5),
    math.floor(color[3] * 255 + 0.5))
end

local function addStyles(native)
  local styles, vars, colors, values = {}, {}, {}, {}
  for _, key in ipairs({ "ChildBg", "WindowBg", "PopupBg", "Text", "Border", "FrameBg", "FrameBgHovered",
    "FrameBgActive", "PlotHistogram", "Button", "ButtonHovered", "ButtonActive", "CheckMark", "Separator" }) do
    styles[key] = key
  end
  for _, key in ipairs({ "FrameRounding", "FrameBorderSize", "FramePadding", "WindowPadding", "ItemSpacing" }) do
    vars[key] = key
  end
  native.StyleColor, native.StyleVar = styles, vars
  local function stack(current)
    local entries = {}
    return function(key, value)
      assert(value ~= nil)
      entries[#entries + 1] = { key, current[key] }
      current[key] = value
    end, function(count)
      for _ = 1, count or 1 do
        local entry = assert(table.remove(entries), "popped an empty style stack")
        current[entry[1]] = entry[2]
      end
    end
  end
  native.pushStyleColor, native.popStyleColor = stack(colors)
  native.pushStyleVar, native.popStyleVar = stack(values)
  return colors, values
end

return {
  discoverySearchAndClear = function(t)
    local state, fake = fixture()
    local actions = ui.newActions(state)
    local shown = fake.render(state, actions)
    t.equal(shown["tab-discover"], "发现货架 2")
    t.equal(shown["tab-installed"], "已安装 / 可更新 1")
    t.equal(shown.search, "搜索插件，比如「雷达」")
    for _, label in ipairs({ "在线", "雷达", "手电筒", "已安装", "可更新", "v1.2.2 → v1.2.3-cn.1",
      state.items[1].summary, state.items[2].summary }) do
      t.equal(shown[label], "wrapped")
    end
    t.equal(shown.MIT, nil)
    t.equal(shown["官方"], nil)
    t.equal(shown["update/" .. flashlight], "更新")
    t.equal(shown["uninstall/" .. radar], "卸载")

    state.installed[flashlight] = nil
    for _, tag in ipairs({ "mit", "官方" }) do
      fake.edit.search = tag
      shown = fake.render(state, actions)
      t.equal(shown["雷达"], "wrapped")
      t.equal(shown["手电筒"], "wrapped")
      t.equal(shown["install/" .. flashlight], "安装")
      t.equal(shown["MIT"], nil)
      t.equal(shown["官方"], nil)
    end

    fake.edit.search = " radar "
    shown = fake.render(state, actions)
    t.equal(state.query, " radar ")
    t.equal(shown["雷达"], "wrapped")
    t.equal(shown["手电筒"], nil)

    fake.edit.search = "%["
    shown = fake.render(state, actions)
    t.equal(shown["没找到符合条件的插件"], "wrapped")
    t.equal(shown["试试「雷达」或「手电筒」，也可以清空搜索。"], "wrapped")
    t.equal(shown.clear, "清空搜索")
    t.equal(shown["clear-empty"], "清空搜索")
    fake.click.clear = true
    shown = fake.render(state, actions)
    t.equal(state.query, "")
    t.equal(shown["手电筒"], "wrapped")
    fake.edit.search, fake.click["clear-empty"] = "无匹配", true
    fake.render(state, actions)
    t.equal(state.query, "")
  end,

  updatesAndProgress = function(t)
    local state, fake = fixture()
    local updated, cancelled, batch
    local actions = ui.newActions(state, {
      startUpdate = function(id) updated = id end,
      cancelUpdate = function(id) cancelled = id end,
      updateAll = function(ids) batch = ids end,
    })
    fake.click["tab-installed"] = true
    local shown = fake.render(state, actions)
    t.equal(state.tab, "installed")
    t.equal(shown.search, nil)
    t.equal(shown["已安装 2 · 可更新 1"], "wrapped")
    t.equal(shown["update-all"], "全部更新")
    t.equal(shown["v0.9.2-cn.1"], "wrapped")
    fake.click["update/" .. flashlight] = true
    fake.render(state, actions)
    t.equal(updated, flashlight)

    state.updates[radar] = "0.9.3"
    fake.click["update-all"] = true
    fake.render(state, actions)
    t.equal(table.concat(batch, ","), flashlight .. "," .. radar)
    state.progress[flashlight] = { fraction = 0.64 }
    shown = fake.render(state, actions)
    t.equal(shown["更新中"], "wrapped")
    t.equal(shown["64%"], "wrapped")
    t.equal(shown.progress, 0.64)
    t.equal(shown["cancel/" .. flashlight], "取消下载")
    t.equal(shown["uninstall/" .. flashlight], nil)
    fake.click["cancel/" .. flashlight], fake.click["update-all"] = true, true
    fake.render(state, actions)
    t.equal(cancelled, flashlight)
    t.equal(table.concat(batch, ","), radar)
    state.progress[flashlight] = { fraction = 3, label = "正在应用更新", cancellable = false }
    shown = fake.render(state, actions)
    t.equal(shown["100%"], "wrapped")
    t.equal(shown["正在应用更新"], "wrapped")
    t.equal(shown["cancel/" .. flashlight], nil)
    fake.click["tab-discover"] = true
    t.equal(fake.render(state, actions).search, "搜索插件，比如「雷达」")
  end,

  downloadDrawsAnAnimatedBarWithoutAPercentage = function(t)
    local state, fake = fixture()
    local time, rectangles, reserved, cancelled = 0, {}, nil, nil
    local native = fake.native
    native.getCursor = function() return vec2(12, 40) end
    native.drawRectFilled = function(first, last)
      if last.y - first.y == 4 then rectangles[#rectangles + 1] = { first = first, last = last } end
    end
    native.dummy = function(size) if size.y == 4 then reserved = size end end
    native.time = function() return time end
    fake.renderer = ui.renderer(csp.new(native, vec2, rgbm))
    local actions = ui.newActions(state, {
      cancelUpdate = function(appId) cancelled = appId end,
      cancelSelfUpdate = function() cancelled = "companion" end,
    })
    state.progress[flashlight] = { stage = "downloading", label = "下载中", cancellable = true }
    local shown = fake.render(state, actions)
    t.equal(shown["下载中"], "wrapped")
    t.equal(shown["cancel/" .. flashlight], "取消下载")
    t.equal(shown.progress, nil)
    for label in pairs(shown) do assert(not label:match("^%d+%%$")) end
    t.equal(#rectangles, 2)
    t.equal(reserved.y, 4)
    t.equal(rectangles[1].last.x - rectangles[1].first.x, reserved.x)

    time = 0.3
    fake.click["cancel/" .. flashlight] = true
    fake.render(state, actions)
    t.equal(cancelled, flashlight)
    assert(rectangles[4].first.x > rectangles[2].first.x)
    assert(rectangles[4].last.x <= rectangles[3].last.x)

    state.progress[flashlight] = nil
    state.selfUpdate = { version = "1.2.3", pending = true,
      progress = { stage = "downloading", label = "下载中", cancellable = true } }
    fake.click["cancel-companion"] = true
    shown = fake.render(state, actions)
    t.equal(shown["cancel-companion"], "取消下载")
    t.equal(shown.progress, nil)
    t.equal(cancelled, "companion")
    t.equal(#rectangles, 6)
  end,

  companionUpdateSwitchesFromOfferToTransfer = function(t)
    local state, fake = fixture()
    state.selfUpdate = { version = "1.2.3" }
    local cancelled = false
    local actions = ui.newActions(state, {
      startSelfUpdate = function()
        state.selfUpdate.pending = true
        state.selfUpdate.progress = { label = "下载中", fraction = 0.64, cancellable = true }
      end,
      cancelSelfUpdate = function() cancelled = true end,
    })
    fake.click["update-companion"] = true
    local shown = fake.render(state, actions)
    t.equal(shown["伴侣有新版本 v1.2.3"], "wrapped")
    t.equal(shown["update-companion"], "更新伴侣")
    fake.click["cancel-companion"] = true
    shown = fake.render(state, actions)
    t.equal(shown["update-companion"], nil)
    t.equal(shown["下载中"], "wrapped")
    t.equal(shown.progress, 0.64)
    t.equal(shown["cancel-companion"], "取消下载")
    t.equal(cancelled, true)
    state.selfUpdate.progress = { label = "正在应用更新", fraction = 1, cancellable = false }
    shown = fake.render(state, actions)
    t.equal(shown["正在应用更新"], "wrapped")
    t.equal(shown.progress, 1)
    t.equal(shown["cancel-companion"], nil)
  end,

  uninstallRequiresCurrentConfirmation = function(t)
    local state, fake = fixture()
    local removed = {}
    local actions = ui.newActions(state, { uninstall = function(id) removed[#removed + 1] = id end })
    fake.click["uninstall/" .. radar] = true
    fake.render(state, actions)
    t.equal(state.uninstallConfirm.id, radar)
    t.equal(#removed, 0)
    local shown = fake.render(state, actions)
    t.equal(shown["卸载雷达？"], "wrapped")
    t.equal(shown["confirm-uninstall"], "确认卸载")
    t.equal(shown["cancel-uninstall"], "取消")
    t.equal(shown["uninstall/" .. flashlight], nil)
    fake.click["cancel-uninstall"] = true
    fake.render(state, actions)
    t.equal(state.uninstallConfirm, nil)
    t.equal(#removed, 0)

    actions.requestUninstall(flashlight)
    state.installed[flashlight].version = "1.2.3-cn.1"
    actions.confirmUninstall()
    t.equal(#removed, 0)
    actions.requestUninstall(flashlight)
    fake.click["confirm-uninstall"] = true
    fake.render(state, actions)
    t.equal(state.uninstallConfirm, nil)
    t.equal(#removed, 1)
    t.equal(removed[1], flashlight)
  end,

  nativeModalOpensOnceAndDismisses = function(t)
    local state, fake = fixture()
    local draw, dismiss, opened, removed = nil, nil, 0, 0
    local colors, values = addStyles(fake.native)
    local button = fake.native.button
    fake.native.button = function(label, size)
      if id(label) == "cancel-uninstall" or id(label) == "confirm-uninstall" then
        t.equal(rgb(colors.WindowBg), "13,12,12")
        t.equal(rgb(colors.PopupBg), "29,23,23")
        t.equal(rgb(colors.Border), "41,37,37")
        t.equal(values.FrameRounding, 10)
        t.equal(values.FrameBorderSize, id(label) == "cancel-uninstall" and 1 or 0)
      end
      return button(label, size)
    end
    fake.native.modalDialog = function(title, callback, autoclose, onClose)
      t.equal(title, "OpenShelf")
      t.equal(autoclose, true)
      opened, draw, dismiss = opened + 1, callback, onClose
    end
    fake.renderer = ui.renderer(csp.new(fake.native, vec2, rgbm))
    local actions = ui.newActions(state, { uninstall = function() removed = removed + 1 end })
    actions.requestUninstall(radar)
    fake.render(state, actions)
    fake.render(state, actions)
    t.equal(opened, 1)
    t.equal(draw(), false)
    t.equal(next(colors), nil)
    t.equal(next(values), nil)
    dismiss()
    t.equal(state.uninstallConfirm, nil)
    t.equal(removed, 0)
    actions.requestUninstall(radar)
    fake.render(state, actions)
    t.equal(opened, 2)
    fake.click["confirm-uninstall"] = true
    t.equal(draw(), true)
    dismiss()
    t.equal(removed, 1)
  end,

  advancedConnectionSettings = function(t)
    local state, fake = fixture()
    local source, enabled
    local actions = ui.newActions(state, {
      addSource = function(value)
        source = value
        return true
      end,
      setMirrorEnabled = function(key, value)
        t.equal(key, "ghfast")
        enabled = value
      end,
    })
    local shown = fake.render(state, actions)
    t.equal(state.advancedOpen, false)
    t.equal(shown[state.source.url], nil)
    t.equal(shown["mirror/ghfast"], nil)
    fake.click.advanced = true
    shown = fake.render(state, actions)
    t.equal(state.advancedOpen, true)
    t.equal(shown[state.source.url], "wrapped")
    t.equal(shown["优先级 10 · CN"], "wrapped")
    t.equal(shown["mirror/ghfast"], true)
    t.equal(shown["暂无诊断记录。"], "wrapped")
    t.equal(shown["只允许白名单里的域名，禁止使用 api.github.com。"], "wrapped")
    fake.click["mirror/ghfast"], fake.click["edit-source"] = true, true
    fake.render(state, actions)
    t.equal(enabled, false)

    fake.edit.source, fake.click["add-source"] = " https://example.com/index.json ", true
    fake.edit["mirror-prefix"], fake.click["check-prefix"] = "https://GHFAST.TOP/mirror/", true
    fake.render(state, actions)
    t.equal(source, "https://example.com/index.json")
    t.equal(state.sourceDraft, nil)
    t.equal(state.mirrorCheck.valid, true)
    for _, value in ipairs({
      "https://api.github.com", "http://ghfast.top", "https://ghfast.top.example.com",
      "https://ghfast.top@elsewhere.test", "https://ghfast.top:443", "https://ghfast.top/?target=elsewhere",
      "https://ghfast.top/path\\other",
    }) do
      fake.edit["mirror-prefix"], fake.click["check-prefix"] = value, true
      fake.render(state, actions)
      t.equal(state.mirrorCheck.valid, false)
    end
    fake.click.advanced = true
    shown = fake.render(state, actions)
    t.equal(state.advancedOpen, false)
    t.equal(shown[state.source.url], nil)
  end,

  emptyLoadingErrorAndMissingCapabilities = function(t)
    local fake = fakeNative()
    fake.renderer = ui.renderer(csp.new(fake.native))
    local state = ui.newState()
    local actions = ui.newActions(state)
    t.equal(fake.render(state, actions)["连接市场后，这里会显示插件。"], "wrapped")
    state.connection, state.catalogStatus = "syncing", "loading"
    local shown = fake.render(state, actions)
    t.equal(shown["同步中"], "wrapped")
    t.equal(shown["正在同步货架…"], "wrapped")
    state.connection, state.catalogStatus = "offline", "error"
    t.equal(fake.render(state, actions)["同步失败，请稍后再试。"], "wrapped")
    state.catalogStatus = "ready"
    t.equal(fake.render(state, actions)["货架上暂时没有插件。"], "wrapped")
    fake.click["tab-installed"] = true
    t.equal(fake.render(state, actions)["正在等待本地插件记录。"], "wrapped")
    state.installed = {}
    t.equal(fake.render(state, actions)["还没有安装插件。"], "wrapped")
    ui.renderer(csp.new({}))(state, actions)
  end,

  boundedTextAndNoExternalAssets = function(t)
    local state, fake = fixture()
    local summary = string.rep("夜间行车也能看清周围。", 40)
    local version = "v" .. string.rep("1.0.0-alpha.", 35)
    local url = "https://openshelf.acmods.cn/" .. string.rep("path/", 60)
    local diagnostic = string.rep("已检查目录，等待同步。", 40)
    state.items[1].summary, state.installed[radar].version = summary, version:sub(2)
    state.source.url, state.diagnostics[1] = url, diagnostic
    local actions = ui.newActions(state)
    local shown = fake.render(state, actions)
    t.equal(shown[summary], "wrapped")
    t.equal(shown[version], "wrapped")
    t.equal(shown[url], nil)
    fake.click.advanced = true
    shown = fake.render(state, actions)
    t.equal(shown[url], "wrapped")
    t.equal(shown[diagnostic], "wrapped")
    for key, value in pairs(shown) do
      local text = (key .. " " .. tostring(value)):lower()
      for _, excluded in ipairs({ "screenshot", "预览图", "图片重试", "coming soon" }) do
        assert(not text:find(excluded, 1, true), text)
      end
    end
  end,

  p3dPaletteStylesAndSemanticStates = function(t)
    local fake = fakeNative()
    local native = fake.native
    local colors, values = addStyles(native)
    local text, badges, buttons, shades = {}, {}, {}, {}
    local fill
    native.getCursor = function() return vec2(12, 12) end
    native.dummy = function() end
    native.measureText = function() return vec2(92, 14) end
    native.itemRectMin = native.getCursor
    native.itemRectMax = function() return vec2(60, 32) end
    native.drawRect = function() error("Unexpected border") end
    native.drawLine = function(_, _, color, thickness)
      t.equal(rgb(color), "242,239,239")
      t.equal(thickness, nil) -- Glyph strokes are one pixel.
    end
    native.drawRectFilled = function(_, _, color, radius)
      if radius == 10 or radius == 3 or radius == 2 then return end -- Title slots and fallback glyphs.
      t.equal(radius, 8)
      fill = rgb(color)
    end
    native.drawText = function(label, _, color) badges[label] = fill .. "/" .. rgb(color) end
    native.textWrapped = function(label) text[label] = rgb(colors.Text) end
    native.button = function(label)
      t.equal(values.FrameRounding, 10)
      local key = id(label)
      t.equal(values.FrameBorderSize, (key == "uninstall/csp-radar" or key == "cancel/csp-radar") and 1 or 0)
      buttons[key] = table.concat({ rgb(colors.Button), rgb(colors.ButtonHovered),
        rgb(colors.ButtonActive), rgb(colors.Text) }, "/")
    end
    native.childWindow = function(_, size, border, flags, draw)
      t.equal(size.x, 0)
      t.equal(size.y, 0)
      t.equal(border, false)
      t.equal(flags, 65536)
      t.equal(values.WindowPadding.x, 12)
      t.equal(rgb(colors.ChildBg), "13,12,12")
      draw()
    end
    native.WindowFlags = { AlwaysUseWindowPadding = 65536 }
    native.progressBar = function(value, size, overlay)
      t.equal(value, 0.64)
      t.equal(size.y, 4)
      t.equal(overlay, "")
      t.equal(rgb(colors.PlotHistogram), "196,38,42")
      t.equal(rgb(colors.FrameBg), "41,37,37")
    end
    local input = native.inputText
    native.inputText = function(...)
      t.equal(rgb(colors.FrameBg), "31,28,28")
      t.equal(rgb(colors.FrameBgHovered), "40,36,36")
      t.equal(rgb(colors.FrameBgActive), "56,26,28")
      return input(...)
    end
    native.checkbox = function() t.equal(rgb(colors.CheckMark), "214,52,54") end
    native.separator = function() t.equal(rgb(colors.Separator), "41,37,37") end
    local view = csp.new(native, vec2, function(...)
      local color = rgbm(...)
      if color[4] == 1 then shades[rgb(color)] = true end
      return color
    end)
    local state = fixture()
    local actions = ui.newActions(state, { install = function() end, uninstall = function() end })
    state.installed[flashlight] = nil
    state.progress[radar] = { fraction = 0.64 }
    state.advancedOpen = true
    local render = ui.renderer(view)
    render(state, actions)
    t.equal(text.OpenShelf, "242,239,239")
    t.equal(text["神力科莎开源插件商店"], "146,140,140")
    t.equal(text[state.items[1].summary], "189,184,184")
    t.equal(text["64%"], "244,197,125")
    t.equal(badges["在线"], "5,38,20/139,217,166")
    t.equal(badges["更新中"], "54,34,2/244,197,125")
    t.equal(buttons["tab-discover"], "56,26,28/76,25,24/56,26,28/247,217,216")
    t.equal(buttons["tab-installed"], "13,12,12/31,28,28/40,36,36/146,140,140")
    t.equal(buttons["install/" .. flashlight], "196,38,42/214,52,54/196,38,42/253,251,251")
    state.progress = {}
    state.connection, state.feedback = "syncing", { text = "操作已完成。", tone = "cool" }
    render(state, actions)
    t.equal(text["操作已完成。"], "139,217,166")
    t.equal(badges["已安装"], "5,38,20/139,217,166")
    t.equal(badges["同步中"], "54,34,2/244,197,125")
    state.connection, state.feedback = "offline", { text = "操作未能完成，请稍后重试。", tone = "warning" }
    state.items[2].blocked = true
    render(state, actions)
    t.equal(badges["离线"], "31,28,28/146,140,140")
    t.equal(text["该插件未通过安全审核。"], "255,172,169")
    t.equal(text[state.feedback.text], "255,172,169")
    view.badges({ "操作失败" }, "danger")
    t.equal(badges["操作失败"], "63,20,20/255,172,169")
    for _, legacy in ipairs({ "184,198,212", "28,33,38", "255,110,104", "201,13,35" }) do
      t.equal(shades[legacy], nil)
    end
    t.equal(next(colors), nil)
    t.equal(next(values), nil)
  end,

  roundedIconSlotAndAsyncFallbacks = function(t)
    local filename = "apps/lua/example/icon.png"
    local space, imageState, checks, circles = 36, "ready", 0, 0
    local fills, images, unloaded = {}, {}, {}
    local imageSize = vec2(64, 32)
    local asyncCalls = 0
    local native = {
      availableSpaceX = function() return space end,
      getCursor = function() return vec2(20, 30) end,
      dummy = function(size) t.equal(size.x, 36); t.equal(size.y, 36) end,
      rectVisible = function(start, finish)
        t.equal(finish.x - start.x, 36)
        t.equal(finish.y - start.y, 36)
        return true
      end,
      drawRectFilled = function(start, finish, color, radius)
        fills[#fills + 1] = { finish.x - start.x, finish.y - start.y, rgb(color), radius }
      end,
      drawRect = function() error("Unexpected icon border") end,
      drawCircle = function() circles = circles + 1 end,
      drawLine = function() end,
      setAsynchronousImagesLoading = function(enabled)
        t.equal(enabled, true)
        asyncCalls = asyncCalls + 1
      end,
      isImageReady = function() checks = checks + 1; return imageState == "ready" end,
      imageSize = function() return imageSize end,
      imageState = function() return imageState end,
      unloadImage = function(path) unloaded[#unloaded + 1] = path end,
      ImageFit = { Fit = 1 },
      drawImageRounded = function(path, start, finish, _, _, _, radius)
        images[#images + 1] = { "rounded", path, finish.x - start.x, finish.y - start.y, radius }
      end,
      drawImage = function(path, start, finish, _, _, _, fit)
        images[#images + 1] = { "plain", path, finish.x - start.x, finish.y - start.y, fit }
      end,
    }
    local adapter = runtime.new({ ui = native })
    for _, name in ipairs({ "drawImageRounded", "imageSize" }) do
      t.equal(adapter.capabilities.ui[name], true)
      t.equal(adapter.ui[name], native[name])
    end
    local view = csp.new(adapter.ui, vec2, rgbm)
    t.equal(view.iconVisible(), true)
    space = 35
    t.equal(view.iconVisible(), false)
    view.title("雷达", "radar", filename)
    t.equal(#fills, 0)
    space = 36
    view.title("雷达", "radar", filename, "v1")
    t.equal(table.concat(fills[1], "/"), "36/36/31,28,28/10")
    t.equal(table.concat(images[1], "/"), "rounded/" .. filename .. "/26/13/7")
    t.equal(#images, 1)
    view.title("雷达", "radar")
    view.title("雷达", "radar", "https://example.com/icon.png")
    t.equal(checks, 1)
    t.equal(circles, 4)
    imageState = "loading"
    view.title("雷达", "radar", filename, "v1")
    t.equal(circles, 6)
    t.equal(#images, 1)
    imageState = "ready"
    view.title("雷达", "radar", filename, "v1")
    t.equal(#images, 2)
    imageState = "missing"
    view.title("雷达", "radar", filename, "v1")
    view.title("雷达", "radar", filename, "v1")
    t.equal(circles, 10)
    t.equal(checks, 4)
    imageState = "ready"
    view.title("雷达", "radar", filename, "v2")
    t.equal(unloaded[1], filename)
    t.equal(#images, 3)
    t.equal(asyncCalls, 1)

    native.drawImageRounded, native.imageSize = nil, nil
    local legacy = runtime.new({ ui = native })
    for _, name in ipairs({ "drawImageRounded", "imageSize" }) do
      t.equal(legacy.capabilities.ui[name], false)
      t.equal(legacy.ui[name], nil)
    end
    local legacyView = csp.new(legacy.ui, vec2, rgbm)
    t.equal(legacyView.iconVisible(), true)
    legacyView.title("雷达", "radar", filename)
    t.equal(table.concat(images[4], "/"), "plain/" .. filename .. "/26/26/1")
    t.equal(asyncCalls, 2)
  end,

  nativeCdataEnablesCardsAndBothIconPaths = function(t)
    local ffi = require("ffi")
    local point = ffi.typeof("struct { float x, y; }")
    local pointGetter = ffi.typeof("const $ *(*)(void)", point)
    local cursor, lastItem = point(12, 12), point(328, 88)
    local callbacks, nativeCalls = {}, 0
    local function bind(signature, fn)
      local callback = ffi.cast(signature, function()
        nativeCalls = nativeCalls + 1
        return fn()
      end)
      callbacks[#callbacks + 1] = callback
      return callback
    end

    local cardFills, groups, images, circles, dividers = 0, 0, 0, 0, 0
    local wrappedAt, title
    local filename = "apps/lua/example/icon.png"
    local function noop() end
    local native = {
      getCursor = bind(pointGetter, function() return cursor end),
      getCursorX = bind("float (*)(void)", function() return cursor.x end),
      availableSpaceX = bind("float (*)(void)", function() return 316 end),
      endGroup = bind("void (*)(void)", function() groups = groups - 1 end),
      itemRectMax = bind(pointGetter, function() return lastItem end),
      beginGroup = function() groups = groups + 1 end,
      setCursorX = noop, offsetCursorY = noop, dummy = noop, drawLine = noop,
      drawRectFilled = function(_, _, _, radius)
        if radius == 14 then cardFills = cardFills + 1 end
      end,
      isImageReady = function(path) return path == filename end,
      drawImageRounded = function(path)
        t.equal(path, filename)
        images = images + 1
      end,
      drawCircle = function() circles = circles + 1 end,
      separator = function() dividers = dividers + 1 end,
      textWrapped = function(value, wrap) title, wrappedAt = value, wrap end,
    }

    local adapter = runtime.new({ ui = native })
    local view = csp.new(adapter.ui, vec2, rgbm)
    t.equal(nativeCalls, 0)
    t.equal(view.iconVisible(), true)
    for _, image in ipairs({ filename, "apps/lua/example/missing.png" }) do
      view.panel(function()
        view.card("radar", false, function() view.title("Radar", "radar", image) end)
      end)
      t.equal(groups, 0)
      t.equal(wrappedAt, 316)
    end
    t.equal(cardFills, 1)
    t.equal(images, 1)
    t.equal(circles, 2)
    t.equal(dividers, 0)

    native.getCursor = nil
    native.availableSpaceX = ffi.new("uint64_t", 316)
    local fallback = csp.new(runtime.new({ ui = native }).ui, vec2, rgbm)
    local callsBeforeFallback = nativeCalls
    t.equal(fallback.iconVisible(), false)
    fallback.card("radar", false, function() fallback.title("Radar fallback", "radar", filename) end)
    t.equal(dividers, 1)
    t.equal(title, "Radar fallback")
    t.equal(wrappedAt, nil)
    t.equal(cardFills, 1)
    t.equal(images, 1)
    t.equal(circles, 2)
    t.equal(nativeCalls, callsBeforeFallback)
    for _, callback in ipairs(callbacks) do callback:free() end
  end,

  styledCardsAndWidgetsFitBothWindowWidths = function(t)
    for _, windowWidth in ipairs({ 340, 280 }) do
      local left, right, pad = 12, windowWidth - 12, 12
      local x, y, wraps, fills, groups, placed = left, 12, {}, {}, {}, {}
      local itemRight, font
      local function measureText(label) return vec2(14 * #label / 3, 14) end
      local native = {
        Font = { Monospace = 3 },
        availableSpaceX = function() return right - x end,
        getCursor = function() return vec2(x, y) end,
        getCursorX = function() return x end,
        setCursorX = function(value) x = value end,
        offsetCursorY = function(value) y = y + value end,
        dummy = function(size) itemRight, y = x + size.x, y + size.y end,
        itemRectMax = function() return vec2(itemRight, y) end,
        beginGroup = function() groups[#groups + 1] = x end,
        endGroup = function() x = assert(table.remove(groups)) end,
        sameLine = function(_, gap) x = itemRight + (gap or 8) end,
        drawRectFilled = function(start, finish, color, radius)
          assert(start.x >= left and finish.x <= right)
          fills[#fills + 1] = { start.x, finish.x, rgb(color), radius, finish.y - start.y }
        end,
        textWrapped = function(label, wrap)
          wraps[label] = { start = x, finish = wrap, font = font }
          y = y + 15
          x = groups[#groups] or left
        end,
        pushFont = function(value) font = value end,
        popFont = function() font = nil end,
        measureText = measureText,
        button = function(label, size)
          local text = label:match("^(.-)###")
          local minimum = measureText(text).x + 16
          placed[id(label)] = x
          itemRight = x + (size and size.x or minimum)
          assert(itemRight <= right - pad and (not size or size.x >= minimum), label)
          x = groups[#groups]
        end,
        progressBar = function(_, size)
          t.equal(size.x, windowWidth - 4 * pad)
          t.equal(size.y, 4)
          y = y + size.y
        end,
      }
      local view = csp.new(native, vec2, rgbm)
      local chinese = string.rep("测试窄窗长中文", 30)
      local version = string.rep("1.2.3-beta.", 40)
      for _ = 1, 2 do
        x, y = left, 12
        view.panel(function()
          view.card("transfer", true, function()
            view.title(chinese, "default")
            view.text(version, "muted", "mono")
            view.progress(0.64)
            view.buttons({
              { label = "卸载", id = "uninstall", enabled = true, tone = "outline" },
              { label = "更新", id = "update", enabled = true, tone = "primary" },
            })
            view.buttons({
              { label = "包含长中文的次要按钮", id = "wide", enabled = true },
              { label = "取消", id = "cancel", enabled = true },
            })
          end)
        end)
        t.equal(wraps[chinese].start, (left + pad) + 36 + 8)
        t.equal(wraps[chinese].finish, right - pad)
        t.equal(wraps[version].start, left + pad)
        t.equal(wraps[version].finish, right - pad)
        t.equal(wraps[version].font, 3)
        assert(placed.update > placed.uninstall)
        t.equal(placed.cancel, placed.wide)
        t.equal(#groups, 0)
      end
      -- Two tonal slots and two fallback glyphs, plus the measured second-frame card fill.
      t.equal(#fills, 5)
      t.equal(table.concat(fills[3], "/"), left .. "/" .. right .. "/22,20,20/14/95")
    end
  end,
}
