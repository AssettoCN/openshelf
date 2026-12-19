local model = require("lib/ui_state")
local scale = require("lib/ui_scale")
local progress = require("lib/transfer_progress")
local ui = { newState = model.newState, newActions = model.newActions }

local railWidth, padding, gap = 192, 16, 12
local icons = { ["csp-radar"] = "radar", ["csp-flashlight"] = "flashlight" }
local connections = { online = { "在线", "success" }, syncing = { "同步中", "warning" }, offline = { "离线", "muted" } }
local securityLabels = { pass = "已通过静态扫描", warn = "静态扫描有提示", deny = "未通过安全审核" }
local securityTones = { pass = "success", warn = "warning", deny = "danger" }
local tabs = { { "discover", "发现货架" }, { "installed", "已安装" }, { "settings", "设置与镜像" } }
local mirrorNames = { ghfast = "GHFast", ["gh-proxy"] = "GH Proxy",
  ["jsdelivr-fastly"] = "jsDelivr / Fastly", ["github-direct"] = "GitHub 直连" }

local function button(view, id, label, x, y, w, tone, enabled, action, arg)
  if view.button(id, label, x, y, w, 30, tone, enabled) then action(arg) end
end

local function title(view, label, x, y)
  view.text(label, x, y, nil, nil, 20, "ink", "bold")
end

local function paragraph(view, label, x, y, w, tone, size, font)
  size = size or 14
  local height = math.max(size + 4, math.ceil(view.measure(label, size, font, w).y) + 4)
  view.text(label, x, y, w, height, size, tone, font, true)
  return y + height
end

local function appIcon(view, actions, item, id, x, y, size)
  local filename, revision = actions.appIcon(id, item)
  view.icon(x, y, size, item and item.icon or icons[id], filename, revision)
end

local function withVersion(version)
  return version and ("v" .. version) or "—"
end

local function appName(record, item, id)
  return item and item.name or record and record.name or id
end

local function navRow(view, id, name, y, selected, badge, amber, enabled, action, arg, height)
  local x, w = 10, railWidth - 20
  local hovered = enabled and view.hovered(x, y, w, height)
  if selected or hovered then view.rect(x, y, w, height, selected and "accentSoft" or "hover", 8) end
  if selected then view.rect(x, y + 5, 3, height - 10, "accentHi", 1.5) end
  local badgeWidth = badge and math.min(62, math.max(24, view.measure(badge, 12.5, "mono").x + 12)) or 0
  view.text(name, x + 10, y + math.floor((height - 18) / 2), w - badgeWidth - 24, 20, 14,
    selected and "ink" or enabled and "body" or "muted")
  if badge then
    view.pill(badge, x + w - badgeWidth - 6, y + (height - 20) / 2, badgeWidth, 20,
      amber and "warningFill" or "tonal", amber and "warning" or "muted")
  end
  if enabled and view.hit(id, x, y, w, height, true) then action(arg) end
end

local function drawRail(view, state, actions, height, installedCount, updateCount)
  local navEnabled = state.uninstallConfirm == nil
  view.rect(0, 0, railWidth, height, "rail")
  view.rect(railWidth - 1, 0, 1, height, "rule")
  view.rect(12, 17, 32, 32, "accent", 9)
  view.rect(20, 26, 16, 3, "ink", 1)
  view.rect(20, 33, 16, 3, "ink", 1)
  view.rect(20, 40, 10, 2, "ink", 1)
  title(view, "OpenShelf", 52, 14)
  view.text("神力科莎开源插件商店", 52, 37, 135, 18, 12.5, "muted")

  local badges = { discover = tostring(#state.items),
    installed = updateCount > 0 and (updateCount .. " 更新") or (state.installed and tostring(installedCount) or "—") }
  for i, tab in ipairs(tabs) do
    local key, label = tab[1], tab[2]
    navRow(view, "tab-" .. key, label, 66 + (i - 1) * 34, state.tab == key, badges[key],
      key == "installed" and updateCount > 0, navEnabled, actions.setTab, key, 31)
  end

  view.rect(14, 173, railWidth - 28, 1, "rule")
  local counts = model.categoryCounts(state.items)
  local enabled = navEnabled and state.tab == "discover"
  for i, category in ipairs(model.categories) do
    local key = category[1]
    navRow(view, "category-" .. key, category[2], 181 + (i - 1) * 31, enabled and state.category == key,
      tostring(counts[key] or 0), false, enabled, actions.setCategory, key, 28)
  end

  local footer = height - 43
  local connection = connections[state.connection] or connections.offline
  view.rect(14, footer, railWidth - 28, 1, "rule")
  view.rect(14, footer + 12, 7, 7, connection[2], 3.5)
  view.text(connection[1], 27, footer + 6, nil, nil, 13, connection[2])
  view.text(withVersion(state.version), 14, footer + 23, 130, 18, 12.5, "muted", "mono")
  button(view, "refresh", "↻", 150, footer + 8, 30, "quiet",
    navEnabled and actions.available.refresh and state.catalogStatus ~= "loading", actions.refresh)
end

local function transfer(view, record, x, y, w, enabled, id, cancel, arg, stacked)
  local fraction = record.fraction
  if type(fraction) ~= "number" or fraction ~= fraction then fraction = 0
  else fraction = math.max(0, math.min(1, fraction)) end
  local label = ("%s %d%%"):format(record.label or "下载安装包", progress.percent(fraction))
  local complete = record.stage == "complete"
  local cancellable = record.cancellable ~= false
  local contentWidth = cancellable and w - 70 or w
  local lowerCancel = stacked and cancellable
  view.text(label, x, y, lowerCancel and w or contentWidth, 22, 13, complete and "success" or "warning", "mono")
  view.progress(x, y + (lowerCancel and 37 or 23), contentWidth, fraction, complete)
  if cancellable then
    button(view, id, "取消", x + w - 60, y + (lowerCancel and 24 or -2), 60, "neutral", enabled, cancel, arg)
  end
end

local function selfUpdate(view, state, actions, x, y, w)
  local offer = state.selfUpdate
  if not offer then return y end
  local complete = offer.progress and offer.progress.stage == "complete"
  view.rect(x, y, w, 44, complete and "successFill" or "accentSoft", 10)
  if offer.pending or offer.progress then
    local record = offer.progress or progress.record("downloading")
    transfer(view, record, x + 12, y + 8, w - 24, actions.available.cancelSelfUpdate,
      "cancel-companion", actions.cancelSelfUpdate)
  else
    view.text("伴侣有新版本 " .. withVersion(offer.version), x + 12, y + 12, w - 130, 22, 14, "ink", "bold")
    button(view, "update-companion", "更新伴侣", x + w - 100, y + 7, 90, "primary",
      actions.available.startSelfUpdate, actions.startSelfUpdate)
  end
  return y + 54
end

local function statistics(item, placeholders)
  local stats = {}
  if item.github_stars ~= nil or placeholders then
    stats[#stats + 1] = "★ " .. (item.github_stars or "—") .. " Star"
  end
  if item.downloads ~= nil or placeholders then
    stats[#stats + 1] = "↓ " .. (item.downloads or "—") .. " 安装"
  end
  return table.concat(stats, "  ")
end

local function canInstall(state, actions)
  return actions.available.install and state.installed ~= nil and state.catalogStatus == "ready"
end

local function discoverCard(view, state, actions, item, x, y, w, h)
  if not view.visible(x, y, w, h) then return end
  local id = item.id
  local record = state.installed and state.installed[id]
  local update = record and state.updates[id]
  view.rect(x, y, w, h, view.hovered(x, y, w, h) and "hover" or "card", 13)
  appIcon(view, actions, item, id, x + 12, y + 12, 48)
  view.text(item.name, x + 70, y + 12, w - 82, 22, 16, "ink", "bold")
  local category = model.categoryLabels[item.category]
  local chipWidth = category and view.measure(category, 12.5, "mono").x + 12 or 0
  local subtitleWidth = w - 82
  local authorWidth = math.max(0, subtitleWidth - chipWidth - (category and 6 or 0))
  view.text(item.author, x + 70, y + 38, authorWidth, 19, 13, "muted")
  if category then
    local chipX = x + 70
    if item.author then chipX = chipX + math.min(authorWidth, view.measure(item.author, 13).x) + 6 end
    view.pill(category, chipX, y + 36, math.min(subtitleWidth, chipWidth), 21)
  end
  local summaryHeight = math.min(42, view.measure("简介\n简介", 14).y)
  view.text(item.summary, x + 12, y + 67, w - 24, summaryHeight, 14, "body", nil, true)

  local active = state.progress[id]
  if active then
    transfer(view, active, x + 12, y + h - 57, w - 24, actions.available.cancelUpdate,
      "cancel/" .. id, actions.cancelUpdate, id, true)
  else
    view.text(statistics(item), x + 12, y + h - 59, w - 24, 19, 12.5, "muted", "mono")
    if item.blocked then
      view.text("未通过安全审核", x + 12, y + h - 33, w - 24, 20, 14, "danger")
    elseif update then
      button(view, "update/" .. id, "更新", x + w - 82, y + h - 40, 70, "primary",
        actions.available.startUpdate, actions.startUpdate, id)
    elseif record then
      view.pill("已安装", x + w - 82, y + h - 38, 70, 26, "successFill", "success")
    else
      button(view, "install/" .. id, "安装", x + w - 82, y + h - 40, 70, "primary",
        canInstall(state, actions), actions.install, id)
    end
  end
  if view.hit("detail/" .. id, x, y, w, h, true) then actions.openDetail(id) end
end

local function drawDiscoverToolbar(view, state, actions, x, y, w)
  title(view, "发现货架", x, y)
  y = y + 34
  local searchWidth = w - 152
  local hasQuery = state.query ~= ""
  local value = view.input("search", "搜索插件、作者或标签", state.query, x, y, searchWidth - (hasQuery and 36 or 0))
  if value ~= state.query then actions.setQuery(value) end
  if hasQuery then button(view, "clear", "×", x + searchWidth - 30, y, 30, "neutral", true, actions.clearQuery) end
  local sort = state.sort == "downloads" and "排序：最多安装" or "排序：最多 Star"
  button(view, "sort", sort, x + w - 142, y, 142, "neutral", true, actions.toggleSort)
  return y + 46
end

local function drawDiscover(view, state, actions, x, y, w)
  if state.catalogStatus == "loading" then
    y = paragraph(view, "正在同步货架…", x, y, w, "muted") + 8
  elseif state.catalogStatus == "error" then
    y = paragraph(view, "同步失败，请稍后再试。", x, y, w, "danger") + 8
    button(view, "retry-catalog", "重新同步", x, y, 94, "neutral", actions.available.refresh, actions.refresh)
    return y + 46
  end

  local matching = model.visibleItems(state)
  if #matching == 0 and state.catalogStatus ~= "loading" then
    if #state.items == 0 then
      local message = state.catalogStatus == "idle" and "连接市场后，这里会显示插件。" or "货架上暂时没有插件。"
      return paragraph(view, message, x, y, w, "muted") + 12
    end
    y = paragraph(view, "没找到符合条件的插件", x, y, w, "muted") + 8
    if state.query ~= "" then
      button(view, "clear-empty", "清空搜索", x, y, 94, "neutral", true, actions.clearQuery)
      y = y + 36
    end
    return y + 8
  end
  local cardW, cardH = math.floor((w - gap) / 2), 170
  for i, item in ipairs(matching) do
    local column, row = (i - 1) % 2, math.floor((i - 1) / 2)
    discoverCard(view, state, actions, item, x + column * (cardW + gap), y + row * (cardH + gap), cardW, cardH)
  end
  return y + math.ceil(#matching / 2) * (cardH + gap)
end

local function drawDetail(view, state, actions, item, x, y, w)
  local id = item.id
  local record = state.installed and state.installed[id]
  local update = record and state.updates[id]
  button(view, "back", "← 返回货架", x, y, 112, "neutral", true, actions.closeDetail)
  local category = model.categoryLabels[item.category]
  if category then
    view.pill(category, x + 122, y + 3, view.measure(category, 12.5, "mono").x + 16, 24)
  end
  y = y + 44
  local active = state.progress[id]
  local actionWidth = active and 0 or update and 178 or 90
  local heroWidth = w - 70 - actionWidth
  appIcon(view, actions, item, id, x, y, 58)
  view.text(item.name, x + 70, y, heroWidth, 26, 20, "ink", "bold")
  view.text(item.author, x + 70, y + 27, heroWidth, 20, 14, "body")
  view.text(withVersion(item.version) .. "  ·  " .. (item.license or "—"),
    x + 70, y + 47, heroWidth, 20, 13, "muted", "mono")
  if active then
    transfer(view, active, x, y + 74, w, actions.available.cancelUpdate, "cancel/" .. id, actions.cancelUpdate, id)
    y = y + 34
  else
    if record then
      button(view, "uninstall/" .. id, "卸载", x + w - 78, y + 16, 78, "neutral",
        actions.available.uninstall, actions.requestUninstall, id)
    end
    if update then
      button(view, "update/" .. id, "更新", x + w - 166, y + 16, 78, "primary",
        actions.available.startUpdate, actions.startUpdate, id)
    elseif not record and not item.blocked then
      button(view, "install/" .. id, "安装", x + w - 78, y + 16, 78, "primary",
        canInstall(state, actions), actions.install, id)
    elseif record then
      view.pill("已安装", x + w - 78, y + 51, 78, 24, "successFill", "success")
    end
  end

  y = y + 80
  if item.blocked and not active then y = paragraph(view, "未通过安全审核", x, y, w, "danger") + 8 end
  view.text("完整介绍", x, y, nil, nil, 16, "ink", "bold")
  y = paragraph(view, item.summary ~= "" and item.summary or "暂无介绍。", x, y + 26, w, "body") + 12
  if item.tags and #item.tags > 0 then
    y = paragraph(view, table.concat(item.tags, "  ·  "), x, y, w, "muted", 13, "mono") + 10
  end

  local review = securityLabels[item.security] or "—"
  local facts = {
    { "独立分类", category or "—" },
    { "真实热度", statistics(item, true), "mono" },
    { "安装目录", record and record.target or item.target or "—", "mono" },
    { "安全扫描与来源", review .. (item.source and (" · " .. item.source) or ""), nil, securityTones[item.security] },
  }
  local cellWidth = math.floor((w - gap) / 2)
  for i = 1, #facts, 2 do
    local height = 64
    for j = i, i + 1 do
      local field = facts[j]
      height = math.max(height, math.ceil(view.measure(field[2], 13, field[3], cellWidth - 24).y) + 41)
    end
    for j = i, i + 1 do
      local field, cellX = facts[j], x + (j - i) * (cellWidth + gap)
      view.rect(cellX, y, cellWidth, height, "card", 10)
      view.text(field[1], cellX + 12, y + 8, nil, nil, 13, "muted")
      view.text(field[2], cellX + 12, y + 30, cellWidth - 24, height - 34, 13, field[4] or "ink", field[3], true)
    end
    y = y + height + gap
  end
  return y + 4
end

local function drawInstalledToolbar(view, state, actions, installedCount, updateCount, x, y, w)
  title(view, "已安装插件", x, y)
  local pending = model.pendingUpdates(state)
  local label = state.installed and ("已装 %d 款，%d 款可一键热更新"):format(installedCount, updateCount)
    or state.installedError and "无法读取本地插件记录。" or "正在等待本地插件记录。"
  view.text(label, x, y + 32, w - 148, 24, 14, state.installedError and "danger" or "muted")
  button(view, "update-all", ("全部更新 (%d)"):format(#pending), x + w - 132, y + 25, 132, "primary",
    actions.available.updateAll and not state.batchUpdate and #pending > 0, actions.updateAll)
  local batch = state.batchUpdate
  if batch then
    local record = batch
    if batch.id then
      local item = state.progress[batch.id] or progress.record("downloading")
      -- ASS-184's stage percentages apply per package. In the batch toolbar,
      -- weight each package equally and reserve 100% for an all-success result.
      record = {
        label = ("%d/%d · %s"):format(batch.position, batch.total, item.label),
        fraction = math.min(0.99, (batch.position - 1 + item.fraction) / batch.total),
        cancellable = false,
      }
    end
    transfer(view, record, x, y + 62, w)
    return y + 100
  end
  return y + 68
end

local function drawInstalled(view, state, actions, ids, x, y, w)
  if state.installed and #ids == 0 then return paragraph(view, "还没有安装插件。", x, y, w, "muted") + 12 end
  for _, id in ipairs(ids) do
    local record, item, update, active = state.installed[id], model.findItem(state, id), state.updates[id], state.progress[id]
    local height = active and 109 or 70
    if view.visible(x, y, w, height) then
      view.rect(x, y, w, height, "card", 12)
      appIcon(view, actions, item, id, x + 12, y + 11, 48)
      local buttonSpace = (update and 164 or 86)
      local width = w - 84 - (active and 0 or buttonSpace)
      local name = appName(record, item, id)
      local hasBadge = update or not active
      local nameWidth = hasBadge and width - 74 or width
      view.text(name, x + 72, y + 11, nameWidth, 23, 16, "ink", "bold")
      if hasBadge then
        local badgeX = x + 72 + math.min(nameWidth, view.measure(name, 16, "bold").x) + 6
        view.pill(update and "可更新" or "已安装", badgeX, y + 10, 61, 22,
          update and "warningFill" or "successFill", update and "warning" or "success")
      end
      local version = withVersion(record.version)
      if update then version = version .. " → " .. withVersion(update) end
      view.text(version, x + 72, y + 38, width, 22, 13, "muted", "mono")
      if active then
        transfer(view, active, x + 12, y + 68, w - 24, actions.available.cancelUpdate,
          "cancel/" .. id, actions.cancelUpdate, id)
      else
        button(view, "uninstall/" .. id, "卸载", x + w - (update and 164 or 82), y + 20, 70, "neutral",
          actions.available.uninstall, actions.requestUninstall, id)
        if update then
          button(view, "update/" .. id, "热更新", x + w - 84, y + 20, 72, "primary",
            actions.available.startUpdate, actions.startUpdate, id)
        end
      end
    end
    y = y + height + 8
  end
  return y + 8
end

local function drawSettings(view, state, actions, x, y, w, effectiveScale)
  title(view, "设置与下载镜像", x, y)
  y = y + 38
  view.text("界面缩放", x, y, nil, nil, 16, "ink", "bold")
  local percent = math.floor(effectiveScale * 100 + 0.5)
  if state.uiScaleMode ~= "auto" and percent ~= state.uiScaleMode * 100 then
    view.text(("当前 · %d%%"):format(percent), x + 80, y + 2, nil, nil, 13, "muted")
  end
  y = y + 26
  local optionX = x
  for _, mode in ipairs(scale.modes) do
    local selected = state.uiScaleMode == mode
    local label = mode == "auto" and (selected and ("自动 · %d%%"):format(percent) or "自动 (DPI)")
      or ("%d%%"):format(mode * 100)
    local width = mode == "auto" and 102 or 54
    button(view, "ui-scale/" .. mode, label, optionX, y, width, selected and "selected" or "neutral",
      actions.available.setUiScaleMode, actions.setUiScaleMode, mode)
    optionX = optionX + width + 6
  end
  y = y + 46
  if #state.mirrors == 0 then y = paragraph(view, "暂无镜像配置。", x, y, w, "muted") + 10 end
  for _, mirror in ipairs(state.mirrors) do
    view.rect(x, y, w, 54, "card", 10)
    view.text(mirror.name or mirrorNames[mirror.id] or mirror.id, x + 12, y + 7, w - 78, 20, 14, "ink", "bold")
    view.text(("优先级 %s · %s"):format(mirror.priority or "—", mirror.region or "—"),
      x + 12, y + 29, w - 78, 19, 13, "muted", "mono")
    if view.toggle("mirror/" .. mirror.id, mirror.enabled, x + w - 50, y + 16, actions.available.setMirrorEnabled) then
      actions.setMirrorEnabled(mirror.id, not mirror.enabled)
    end
    y = y + 62
  end

  view.text("自定义镜像前缀", x, y + 4, nil, nil, 16, "ink", "bold")
  y = y + 31
  local prefix = view.input("mirror-prefix", "输入 HTTPS 镜像前缀", state.mirrorPrefix, x, y, w - 80)
  if prefix ~= state.mirrorPrefix then actions.setMirrorPrefix(prefix) end
  button(view, "check-prefix", "检查", x + w - 68, y, 68, "neutral", true, actions.checkMirrorPrefix)
  y = paragraph(view, "只允许白名单里的域名，禁止使用 api.github.com。", x, y + 37, w, "muted")
  if state.mirrorCheck then
    y = paragraph(view, state.mirrorCheck.message, x, y + 4, w, state.mirrorCheck.valid and "success" or "danger")
  end

  y = y + 18
  view.text("市场源", x, y, nil, nil, 16, "ink", "bold")
  y = y + 28
  if #state.sources == 0 then y = paragraph(view, "暂时无法读取市场源配置。", x, y, w, "muted") end
  for _, source in ipairs(state.sources) do
    local name = source.id == "acmods-official" and "ACMods 官方源" or source.name or source.id
    y = paragraph(view, name, x, y, w, "body")
    y = paragraph(view, source.url, x, y, w, "muted", 13, "mono") + 8
  end
  if state.sourceDraft == nil then
    button(view, "edit-source", "添加自定义源", x, y, 122, "neutral", actions.available.addSource, actions.openSourceEditor)
  else
    local url = view.input("source", "输入市场源 HTTPS 地址", state.sourceDraft, x, y, w - 150)
    if url ~= state.sourceDraft then actions.setSourceDraft(url) end
    button(view, "cancel-source", "取消", x + w - 138, y, 64, "neutral", true, actions.closeSourceEditor)
    button(view, "add-source", "添加", x + w - 64, y, 64, "primary",
      actions.available.addSource and url:find("%S") ~= nil, actions.addSource)
  end
  y = y + 44

  button(view, "diagnostics", state.diagnosticsOpen and "− 诊断日志" or "+ 诊断日志",
    x, y, 112, "neutral", true, actions.toggleDiagnostics)
  y = y + 38
  if state.diagnosticsOpen then
    if #state.diagnostics == 0 then y = paragraph(view, "暂无诊断记录。", x, y, w, "muted") end
    for _, message in ipairs(state.diagnostics) do
      y = paragraph(view, message, x, y, w, "muted", 13, "mono") + 4
    end
  end
  return y + 10
end

local function drawConfirmation(view, state, actions, x, y, w)
  local id = state.uninstallConfirm.id
  local name = appName(state.installed and state.installed[id], model.findItem(state, id), id)
  view.rect(x, y, w, 135, "card", 14)
  view.text("卸载" .. name .. "？", x + 14, y + 12, w - 28, 32, 20, "ink", "bold")
  view.text("会移除这个插件的文件，并更新本地安装记录。", x + 14, y + 52, w - 28, 25, 14, "body")
  button(view, "cancel-uninstall", "取消", x + w - 180, y + 91, 72, "neutral", true, actions.cancelUninstall)
  button(view, "confirm-uninstall", "确认卸载", x + w - 100, y + 91, 86, "primary", true, actions.confirmUninstall)
  return y + 150
end

function ui.renderer(view)
  return function(state, actions)
    if state.cspStatus == "below_baseline" then
      return view.notice("请将 CSP 升级至 0.3.1 build 4302 或更新版本。")
    end
    if not view.ready then
      return view.notice("无法使用伴侣界面。需要 CSP 0.3.1 build 4302 或更新版本。")
    end

    local width, height, effectiveScale = view.begin()
    if not width then return end
    local ids, updateCount = {}, 0
    for id in pairs(state.installed or {}) do
      ids[#ids + 1] = id
      if state.updates[id] then updateCount = updateCount + 1 end
    end
    table.sort(ids)
    view.rect(0, 0, width, height, "paper")
    drawRail(view, state, actions, height, #ids, updateCount)
    local detail = state.tab == "discover" and state.detail and model.findItem(state, state.detail)
    local key = state.uninstallConfirm and "confirmation" or detail and ("detail/" .. detail.id) or state.tab
    local canvasWidth = width - railWidth
    local x, y, w = railWidth + padding, padding, canvasWidth - 2 * padding
    if not state.uninstallConfirm then
      y = selfUpdate(view, state, actions, x, y, w)
      if state.tab == "discover" and not detail then
        y = drawDiscoverToolbar(view, state, actions, x, y, w)
      elseif state.tab == "installed" then
        y = drawInstalledToolbar(view, state, actions, #ids, updateCount, x, y, w)
      end
      if state.feedback then
        local tone = state.feedback.tone == "cool" and "success" or state.feedback.tone == "warning" and "danger" or "muted"
        y = paragraph(view, state.feedback.text, x, y, w, tone) + 8
      end
    end

    view.canvas(key, railWidth, y, canvasWidth, height - y, function()
      local x, y = padding, 0
      if state.uninstallConfirm then return drawConfirmation(view, state, actions, x, y, w) end
      if state.tab == "discover" then
        if state.catalogStale then
          view.text("正在显示上次同步的目录。", x, y + 4, w - 106, 24, 14, "warning")
          button(view, "retry-stale", "重新同步", x + w - 94, y, 94, "neutral", actions.available.refresh, actions.refresh)
          y = y + 38
        end
        if detail then return drawDetail(view, state, actions, detail, x, y, w) end
        return drawDiscover(view, state, actions, x, y, w)
      elseif state.tab == "installed" then
        return drawInstalled(view, state, actions, ids, x, y, w)
      end
      return drawSettings(view, state, actions, x, y, w, effectiveScale)
    end)
  end
end

return ui
