local ui = require("lib/ui")
local csp = require("lib/ui_csp")

local function vec2(x, y) return { x = x, y = y } end
local function rgbm(r, g, b, a) return { r, g, b, a } end
local function id(label) return assert(label:match("###(.+)$"), label) end

local function fakeNative()
  local fake = { click = {}, edit = {}, seen = {} }
  local native = {
    InputTextFlags = { Placeholder = 400 },
    textWrapped = function(value) fake.seen[value] = "wrapped" end,
    button = function(label, size)
      local key = id(label)
      fake.seen[key] = label:match("^(.-)###")
      if size then assert(size.x > 0 and size.x <= 316) end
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
      assert(size.x > 0 and size.x <= 316)
      fake.seen.progress = value
    end,
    setNextItemWidth = function(value) assert(value > 0 and value <= 316) end,
    availableSpaceX = function() return 316 end,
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

return {
  discoverySearchAndClear = function(t)
    local state, fake = fixture()
    local actions = ui.newActions(state)
    local shown = fake.render(state, actions)
    t.equal(shown["tab-discover"], "发现货架 2")
    t.equal(shown["tab-installed"], "已安装 / 可更新 1")
    t.equal(shown.search, "搜索插件，比如「雷达」")
    for _, label in ipairs({ "在线", "雷达", "手电筒", "已安装", "可更新", "MIT", "v1.2.2 → v1.2.3-cn.1" }) do
      t.equal(shown[label], "wrapped")
    end
    t.equal(shown["update/" .. flashlight], "更新")
    t.equal(shown["uninstall/" .. radar], "卸载")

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

  styledPanelKeepsWidgetsInsideTheContentArea = function(t)
    local x, y, textWrap, fills, pushed = 12, 12, nil, 0, 0
    local groups = {}
    local native = {
      StyleColor = { Text = 0, ChildBg = 3 },
      StyleVar = { FrameRounding = 7 },
      Font = { Monospace = 3 },
      WindowFlags = { AlwaysUseWindowPadding = 65536 },
      availableSpaceX = function() return 328 - x end,
      getCursor = function() return vec2(x, y) end,
      getCursorX = function() return x end,
      setCursorX = function(value) x = value end,
      offsetCursorY = function(value) y = y + value end,
      dummy = function(size) y = y + size.y end,
      itemRectMax = function() return vec2(328, y) end,
      beginGroup = function() groups[#groups + 1] = x end,
      endGroup = function() x = table.remove(groups) end,
      drawRectFilled = function(start, finish)
        assert(start.x >= 12 and finish.x <= 328)
        fills = fills + 1
      end,
      drawRect = function(start, finish, _, radius)
        t.equal(radius, 10)
        t.equal(start.x, 12)
        t.equal(finish.x, 328)
      end,
      childWindow = function(_, size, border, flags, draw)
        t.equal(size.x, 0)
        t.equal(size.y, 0)
        t.equal(border, false)
        t.equal(flags, 65536)
        draw()
      end,
      textWrapped = function(_, wrap)
        y = y + 15
        textWrap = wrap
      end,
      pushStyleColor = function() pushed = pushed + 1 end,
      popStyleColor = function(count) pushed = pushed - count end,
      pushStyleVar = function() pushed = pushed + 1 end,
      popStyleVar = function(count) pushed = pushed - count end,
      pushFont = function(font)
        t.equal(font, 3)
        pushed = pushed + 1
      end,
      popFont = function() pushed = pushed - 1 end,
      progressBar = function(_, size)
        t.equal(size.x, 296)
        t.equal(size.y, 4)
        y = y + size.y
      end,
    }
    local view = csp.new(native, vec2, rgbm)
    for _ = 1, 2 do
      x, y = 12, 12
      view.panel(function()
        view.card("transfer", true, function()
          view.text(string.rep("1.2.3-beta.", 40), "muted", "mono")
          view.progress(0.64)
        end)
      end)
      t.equal(textWrap, 318)
      t.equal(pushed, 0)
      t.equal(#groups, 0)
    end
    t.equal(fills, 3)
  end,
}
