local model = require("lib/ui_state")
local ui = {
  newState = model.newState,
  newActions = model.newActions,
  bundledItems = model.bundledItems,
}

local connectionLabels = { offline = "离线", online = "在线", syncing = "同步中" }
local connectionTones = { online = "success", syncing = "warning" }
local transferTones = { failed = "danger", cancelled = "muted", complete = "success" }
local activeStages = { downloading = true, verifying = true, extracting = true, staging = true, writing = true }
local mirrorNames = { ghfast = "GHFast", ["gh-proxy"] = "GH Proxy",
  ["jsdelivr-fastly"] = "jsDelivr / Fastly", ["github-direct"] = "GitHub 直连" }
local icons = { ["csp-radar"] = "radar", ["csp-flashlight"] = "flashlight" }

local function control(label, id, tone, enabled, action, argument)
  return { label = label, id = id, tone = tone, enabled = enabled, action = action, argument = argument }
end

local function buttons(view, ...)
  local selected = view.buttons({ ... })
  if selected and selected.enabled and selected.action then selected.action(selected.argument) end
end

local function versionLine(view, current, candidate)
  if not current and not candidate then return end
  local version = current and ("v" .. current) or ("v" .. candidate)
  if current and candidate then version = version .. " → v" .. candidate end
  view.text(version, "muted", "mono")
end

local function appName(record, item)
  return item and item.name or record and record.name or "未命名插件"
end

local function drawProgress(view, transfer, percentTone)
  local fraction = transfer.fraction
  if type(fraction) == "number" and fraction == fraction then
    fraction = math.max(0, math.min(1, fraction))
    if percentTone then view.text(("%d%%"):format(math.floor(fraction * 100 + 0.5)), percentTone, "mono") end
    view.progress(fraction)
  elseif activeStages[transfer.stage] then
    view.progress()
  end
end

local function drawApp(view, state, actions, id, item, detailed)
  local record = state.installed and state.installed[id]
  local update = record and state.updates[id]
  local transfer = state.progress[id]
  local available = actions.available
  view.card((detailed and "discover/" or "installed/") .. id, update or transfer, function()
    local image, revision
    if not view.iconVisible or view.iconVisible() then image, revision = actions.appIcon(id, item) end
    view.title(appName(record, item), (item and item.icon) or icons[id] or "default", image, revision)
    local transferTone = transfer and (transferTones[transfer.stage] or "warning")
    if transfer then
      view.badges({ transfer.label or (record and "更新中" or "安装中") }, transferTone)
    elseif update then
      view.badges({ "可更新" }, "warning")
    elseif record then
      view.badges({ "已安装" }, "success")
    end
    if detailed and item.summary then view.text(item.summary) end
    versionLine(view, record and record.version, update or (not record and item and item.version))
    if transfer then
      drawProgress(view, transfer, transferTone)
      if transfer.cancellable ~= false then
        buttons(view, control("取消下载", "cancel/" .. id, "outline", available.cancelUpdate, actions.cancelUpdate, id))
      end
    elseif record then
      local uninstall = control("卸载", "uninstall/" .. id, "outline", available.uninstall, actions.requestUninstall, id)
      if update then
        buttons(view, uninstall, control("更新", "update/" .. id, "primary",
          available.startUpdate, actions.startUpdate, id))
      else
        buttons(view, uninstall)
      end
    elseif item and item.blocked then
      view.text("该插件未通过安全审核。", "danger")
    else
      buttons(view, control("安装", "install/" .. id, "primary",
        available.install and state.installed ~= nil and state.catalogStatus == "ready", actions.install, id))
    end
  end)
end

local function drawDiscover(view, state, actions)
  local query = view.input("search", "搜索插件，比如「雷达」", state.query)
  if query ~= state.query then actions.setQuery(query) end
  if state.query ~= "" then
    buttons(view, control("清空搜索", "clear", nil, true, actions.clearQuery))
  end

  if state.catalogStatus == "loading" then
    view.text("正在同步货架…", "muted")
  elseif state.catalogStatus == "error" then
    view.text("同步失败，请稍后再试。", "danger")
    if actions.available.refresh then
      buttons(view, control("重新同步", "retry-catalog", nil, true, actions.refresh))
    end
  elseif state.catalogStatus == "bundled" then
    view.text("目录尚未同步，以下是内置工具介绍。", "muted")
  end

  if #state.items == 0 then
    if state.catalogStatus == "ready" then
      view.text("货架上暂时没有插件。", "muted")
    elseif state.catalogStatus == "idle" then
      view.text("连接市场后，这里会显示插件。", "muted")
    end
    return
  end

  local matching = model.visibleItems(state)
  if #matching == 0 then
    view.card("empty-search", false, function()
      view.title("没找到符合条件的插件")
      view.text("试试「雷达」或「手电筒」，也可以清空搜索。", "muted")
      buttons(view, control("清空搜索", "clear-empty", nil, true, actions.clearQuery))
    end)
    return
  end
  for _, item in ipairs(matching) do drawApp(view, state, actions, item.id, item, true) end
end

local function drawInstalled(view, state, actions, updateCount)
  local ids = {}
  for id in pairs(state.installed or {}) do
    ids[#ids + 1] = id
  end
  table.sort(ids)
  if state.installed then
    view.text(("已安装 %d · 可更新 %d"):format(#ids, updateCount), "muted")
  elseif state.installedError then
    view.text("无法读取本地插件记录。", "danger")
  else
    view.text("正在等待本地插件记录。", "muted")
  end
  buttons(view, control("全部更新", "update-all", "primary",
    actions.available.updateAll and #model.pendingUpdates(state) > 0, actions.updateAll))
  if state.installed and #ids == 0 then view.text("还没有安装插件。", "muted") end
  for _, id in ipairs(ids) do drawApp(view, state, actions, id, model.findItem(state, id), false) end
end

local function drawAdvanced(view, state, actions)
  view.line()
  buttons(view, control(state.advancedOpen and "− 高级网络设置" or "+ 高级网络设置",
    "advanced", nil, true, actions.toggleAdvanced))
  if not state.advancedOpen then return end

  view.title("市场源")
  view.card("market-source", false, function()
    local source = state.source
    local custom = source and source.id and source.id ~= "acmods-official"
    view.text(custom and source.name or "ACMods 官方源")
    if state.source and state.source.url then view.text(state.source.url, "muted", "mono") end
    if not state.source then view.text("暂时无法读取市场源配置。", "muted") end
    for _, configured in ipairs(state.sources) do
      if source and configured.id ~= source.id then view.text(configured.url, "muted", "mono") end
    end
    if state.sourceDraft == nil then
      buttons(view, control("添加自定义源", "edit-source", nil, true, actions.openSourceEditor))
    else
      local url = view.input("source", "输入市场源 HTTPS 地址", state.sourceDraft)
      if url ~= state.sourceDraft then actions.setSourceDraft(url) end
      buttons(view, control("取消", "cancel-source", "outline", true, actions.closeSourceEditor),
        control("添加", "add-source", "primary", actions.available.addSource and url:find("%S") ~= nil, actions.addSource))
      if not actions.available.addSource then view.text("目录服务接入后可以添加自定义源。", "muted") end
    end
  end, "well")

  view.title("下载镜像")
  if #state.mirrors == 0 then view.text("暂无镜像配置。", "muted") end
  for _, mirror in ipairs(state.mirrors) do
    view.text(mirrorNames[mirror.id] or mirror.name or "自定义镜像")
    view.text(("优先级 %s · %s"):format(mirror.priority or "—", mirror.region or "—"), "muted")
    if view.checkbox("启用", "mirror/" .. mirror.id, mirror.enabled, actions.available.setMirrorEnabled) then
      actions.setMirrorEnabled(mirror.id, not mirror.enabled)
    end
    view.line()
  end

  view.title("自定义镜像前缀")
  local prefix = view.input("mirror-prefix", "输入 HTTPS 镜像前缀", state.mirrorPrefix)
  if prefix ~= state.mirrorPrefix then actions.setMirrorPrefix(prefix) end
  buttons(view, control("检查", "check-prefix", nil, true, actions.checkMirrorPrefix))
  view.text("只允许白名单里的域名，禁止使用 api.github.com。", "muted")
  if state.mirrorCheck then
    view.text(state.mirrorCheck.message, state.mirrorCheck.valid and "success" or "danger")
  end

  view.title("诊断日志")
  view.card("diagnostics", false, function()
    if #state.diagnostics == 0 then view.text("暂无诊断记录。", "muted") end
    for _, message in ipairs(state.diagnostics) do view.text(message, "muted") end
  end, "well")
end

local function drawSelfUpdate(view, state, actions)
  local update = state.selfUpdate
  if not update then return end
  view.card("companion-update", true, function()
    view.title("伴侣有新版本 v" .. update.version)
    if update.pending or update.progress then
      local transfer = update.progress or {}
      view.text(transfer.label or "正在更新伴侣…", transferTones[transfer.stage] or "warning")
      drawProgress(view, transfer)
      if actions.available.cancelSelfUpdate and transfer.cancellable == true then
        buttons(view, control("取消下载", "cancel-companion", "outline", true, actions.cancelSelfUpdate))
      end
    else
      buttons(view, control("更新伴侣", "update-companion", "primary",
        actions.available.startSelfUpdate, actions.startSelfUpdate))
    end
  end)
end

local function drawConfirmation(view, state, actions, confirmation)
  local item = model.findItem(state, confirmation.id)
  local record = state.installed and state.installed[confirmation.id]
  return function()
    if state.uninstallConfirm ~= confirmation then return true end
    view.title("卸载" .. appName(record, item) .. "？")
    view.text("会移除这个插件的文件，并更新本地安装记录。")
    buttons(view, control("取消", "cancel-uninstall", "outline", true, actions.cancelUninstall),
      control("确认卸载", "confirm-uninstall", "primary", true, actions.confirmUninstall))
    return state.uninstallConfirm ~= confirmation
  end
end

-- All drawing goes through the injected view. Only actions change the model.
function ui.renderer(view)
  return function(state, actions)
    local confirmation = state.uninstallConfirm
    if confirmation and view.modal then
      view.modal(confirmation, drawConfirmation(view, state, actions, confirmation), function()
        if state.uninstallConfirm == confirmation then actions.cancelUninstall() end
      end)
    end
    view.panel(function()
      view.brand("OpenShelf", "神力科莎开源插件商店")
      if confirmation and not view.modal then
        view.card("uninstall-confirm", true, drawConfirmation(view, state, actions, confirmation))
        return
      end
      view.badges({ connectionLabels[state.connection] or connectionLabels.offline }, connectionTones[state.connection])
      if state.catalogStale then
        view.text("正在显示上次同步的目录。", "warning")
        if actions.available.refresh then buttons(view, control("重新同步", "retry-stale", nil, true, actions.refresh)) end
      end
      if state.feedback then
        local tone = state.feedback.tone
        view.text(state.feedback.text, tone == "warning" and "danger" or tone)
      end
      drawSelfUpdate(view, state, actions)
      local updateCount = 0
      for id in pairs(state.installed or {}) do
        if state.updates[id] then updateCount = updateCount + 1 end
      end
      buttons(view, control(("发现货架 %d"):format(#state.items), "tab-discover",
        state.tab == "discover" and "tab-active" or "tab", true, actions.setTab, "discover"),
        control("已安装 / 可更新 " .. (state.installed and updateCount or "—"), "tab-installed",
          state.tab == "installed" and "tab-active" or "tab", true, actions.setTab, "installed"))
      view.line()
      if state.tab == "installed" then
        drawInstalled(view, state, actions, updateCount)
      else
        drawDiscover(view, state, actions)
      end
      drawAdvanced(view, state, actions)
    end)
  end
end

return ui
