local archive = require("lib/archive")
local catalog = require("lib/catalog")
local engine = require("lib/engine")
local feedback = require("lib/ui_feedback")
local hash = require("lib/hash")
local icons = require("lib/icons")
local index = require("lib/index")
local plan = require("lib/install_plan")
local registry = require("lib/registry")
local schema = require("lib/schema")
local selfupdate = require("lib/selfupdate")
local semver = require("lib/semver")
local transfer = require("lib/transfer_progress")
local ui = require("lib/ui")
local uiScale = require("lib/ui_scale")

local controller = {}
local companionId = "openshelf"
local appDir = "apps/lua/openshelf"
local defaultIcons = { ["csp-radar"] = "radar", ["csp-flashlight"] = "flashlight" }
local successLabels = { installed = "插件已安装。", updated = "插件已更新。",
  uninstalled = "插件已卸载。", self_updated = "伴侣已更新。" }

local function readBundled(adapter, name)
  local read = adapter and adapter.storage and adapter.storage.read
  if type(read) ~= "function" then return nil, "storage read is unavailable" end
  local ok, bytes, err = pcall(read, name)
  if not ok or type(bytes) ~= "string" then return nil, err or "bundled file is unavailable" end
  return bytes
end

local function readInventory(adapter)
  return selfupdate.inventory(readBundled(adapter, "companion-files.txt"), appDir)
end

local function copy(record)
  local result = {}
  for key, value in pairs(record) do result[key] = value end
  return result
end

local function publicSource(source)
  if not source then return nil end
  return { id = source.id, name = source.name, url = source.url:match("^[^?]+"), hostAllowlist = source.hostAllowlist }
end

function controller.new(adapter, options)
  options = options or {}
  local state, hooks, app = ui.newState(), {}, {}
  state.version = archive.manifestVersion(readBundled(adapter, "manifest.ini"))
  state.cspStatus = adapter and adapter.csp and adapter.csp.status
  local bytes, err = readBundled(adapter, "defaults.json")
  local defaults
  if bytes then defaults, err = registry.decodeDefaults(bytes) end
  local inventory, engineClient, catalogClient, latest
  local started, sequence = false, 0
  local sources, mirrorSettings = {}, {}
  local byId, iconOffers = {}, {}
  local completed, batchExpires = {}, nil
  local clock = options.frameClock or os.preciseClock or os.clock

  local function note(message)
    if not message or state.diagnostics[1] == message then return end
    table.insert(state.diagnostics, 1, message)
    if #state.diagnostics > 20 then table.remove(state.diagnostics) end
  end

  local display = uiScale.new(adapter, options.vec2, function() note("无法保存界面缩放设置。") end)
  state.uiScaleMode = display.mode()
  app.requestedUiScale = display.requested
  hooks.setUiScaleMode = function(mode)
    display.setMode(mode)
    state.uiScaleMode = display.mode()
  end

  local iconClient = icons.new(adapter or {}, function(event) note(feedback.event(event)) end)

  function hooks.appIcon(id, item)
    if not state.installed then return end
    local installed = state.installed[id]
    if installed then
      local filename, status = iconClient.installedIcon(installed.target, installed.iconRevision)
      installed.iconStatus = status
      return filename, installed.iconRevision
    end
    local offer = iconOffers[id]
    if item and offer and state.catalogStatus == "ready" then
      local status = item.iconStatus
      if status ~= "fallback" and status ~= "download" and status ~= "cache" then
        item.iconPath, item.iconStatus = iconClient.catalogIcon(offer.source, offer.url, offer.sha256)
      end
      return item.iconPath
    end
  end

  local function publishEvents(details)
    for _, event in ipairs(details and details.diagnostics or {}) do note(feedback.event(event)) end
  end

  local function showFeedback(message, tone)
    state.feedback = { text = message, tone = tone }
    note(message)
  end

  local function mapSnapshot(snapshot)
    local installed = snapshot.installed and {}
    for id, record in pairs(snapshot.installed or {}) do
      if id ~= companionId and (not engineClient or not engineClient.isProtected(record)) then
        installed[id] = { version = record.version, name = byId[id] and byId[id].name or record.name or id,
          target = plan.target(id, record), iconRevision = table.concat({
            record.version, record.sha256 or "", record.installedAt or "",
          }, "/") }
      end
    end
    state.installed, state.installedError = installed, snapshot.error ~= nil
    state.updates, state.progress = snapshot.updates or {}, {}
    for id, record in pairs(snapshot.progress or {}) do
      local display = feedback.progress(record)
      if record.stage == "complete" then
        completed[id] = completed[id] or { progress = display, expires = clock() + transfer.holdSeconds }
      elseif record.stage ~= "failed" and record.stage ~= "cancelled" then
        completed[id] = nil
        if id == companionId then
          if state.selfUpdate then state.selfUpdate.progress = display end
        else
          state.progress[id] = display
        end
      end
    end
    for id, record in pairs(completed) do
      if id == companionId then
        if state.selfUpdate then state.selfUpdate.progress = record.progress end
      elseif installed and not installed[id] then
        completed[id] = nil
      else
        state.progress[id] = record.progress
      end
    end
  end

  local function refreshOffer()
    if state.selfUpdate and state.selfUpdate.pending then return end
    local offer = engineClient and inventory and latest and not latest.stale and engineClient.selfUpdateOffer()
    state.selfUpdate = offer and { version = offer.version } or nil
  end

  local function applyMirrors()
    local primary = latest and latest.sources[1]
    local displayed = primary and primary.mirrors or defaults.defaultMirrors
    state.mirrors = {}
    for _, original in ipairs(displayed) do
      local mirror = copy(original)
      mirror.enabled = mirror.enabled and mirrorSettings[mirror.id] ~= false
      state.mirrors[#state.mirrors + 1] = mirror
    end
    if not engineClient or not latest then return end
    local result = copy(latest)
    result.bySource = {}
    for id, route in pairs(latest.bySource) do
      local selected = copy(route)
      selected.mirrors = {}
      for _, mirror in ipairs(route.mirrors or {}) do
        if mirror.enabled and mirrorSettings[mirror.id] ~= false then
          selected.mirrors[#selected.mirrors + 1] = mirror
        end
      end
      result.bySource[id] = selected
    end
    engineClient.setCatalog(result)
  end

  local function sync()
    if not catalogClient then return end
    sequence = sequence + 1
    local request = sequence
    state.connection, state.catalogStatus, state.catalogStale = "syncing", "loading", false
    catalogClient.sync(#sources > 1 and sources or nil, function(result, failure, report)
      if request ~= sequence then return end
      publishEvents(result or report)
      if not result then
        state.connection, state.catalogStatus = "offline", "error"
        latest, state.items, byId, iconOffers = nil, {}, {}, {}
        if engineClient then engineClient.setCatalog(nil) end
        note(feedback.reason(failure, "暂时无法同步货架，请稍后重试。"))
      else
        latest, state.items, byId, iconOffers = result, {}, {}, {}
        state.connection, state.catalogStatus, state.catalogStale = result.stale and "offline" or "online", "ready", result.stale
        local primary = result.sources[1]
        state.source = publicSource(primary and primary.source or defaults.defaultRegistry)
        state.sources = { state.source }
        for _, source in ipairs(sources) do
          if source.id ~= state.source.id then state.sources[#state.sources + 1] = publicSource(source) end
        end
        for _, raw in ipairs(result.apps) do
          if raw.id ~= companionId and (not engineClient or not engineClient.isProtected(raw)) then
            local route = result.bySource[raw._sourceId]
            local security = type(raw.security) == "table" and raw.security.status or nil
            local item = { id = raw.id, name = raw.name, version = semver.parse(raw.version) and raw.version or nil,
              summary = schema.text(raw.summary, 0, 300) and raw.summary or nil,
              author = schema.text(raw.author, 1, 100) and raw.author or nil,
              license = type(raw.license) == "string" and raw.license or nil,
              category = index.validCategory(raw.category) and raw.category or nil,
              github_stars = schema.integer(raw.github_stars, 0) and raw.github_stars or nil,
              downloads = schema.integer(raw.downloads, 0) and raw.downloads or nil,
              tags = type(raw.tags) == "table" and raw.tags or {}, icon = defaultIcons[raw.id],
              target = raw.install_target, security = security, blocked = security == "deny",
              source = route and route.source and registry.host(route.source.url) }
            state.items[#state.items + 1], byId[raw.id] = item, item
            if raw.icon_url and route and route.source then
              iconOffers[raw.id] = { source = route.source, url = raw.icon_url, sha256 = raw.icon_sha256 }
            end
          end
        end
      end
      applyMirrors()
      refreshOffer()
    end)
  end

  local function done(result, failure, details)
    publishEvents(result or details)
    local warnings = (result or details or {}).warnings or {}
    for _, message in ipairs(warnings) do note(feedback.reason(message, "CSP 或文件系统返回了提示。")) end
    if not result then
      showFeedback(feedback.reason(failure), failure == "cancelled" and "muted" or "warning")
    elseif result.status == "skipped" then
      showFeedback(feedback.reason(result.reason, "当前没有可用的伴侣更新。"), "muted")
    elseif result.succeeded then
      for _, item in ipairs(result.succeeded) do publishEvents(item) end
      showFeedback(("全部更新 · 成功 %d · 失败 %d · 跳过 %d"):format(#result.succeeded, #result.failed, #result.skipped),
        #result.failed > 0 and "warning" or "cool")
      for _, item in ipairs(result.failed) do note(feedback.reason(item.error, "有插件更新失败。")) end
      for _, item in ipairs(result.skipped) do note(feedback.reason(item.reason, "已跳过暂不可更新的插件。")) end
    else
      local message = successLabels[result.status] or "操作已完成。"
      if #warnings > 0 then message = message .. " " .. feedback.reason(warnings[1], "详情见诊断日志。") end
      showFeedback(message, #warnings > 0 and "warning" or "cool")
    end
    refreshOffer()
  end

  if defaults then
    sources[1] = defaults.defaultRegistry
    state.source = publicSource(sources[1])
    state.sources = { state.source }
    applyMirrors()
  end
  if not defaults or (adapter.csp and adapter.csp.status == "below_baseline") then
    state.catalogStatus, state.installedError = "error", true
    local message = defaults and "请将 CSP 升级至 0.3.1 build 4302 或更新版本。"
      or feedback.reason(options.initError or err, "无法读取伴侣配置。")
    showFeedback(message, "warning")
  else
    inventory = readInventory(adapter)
    if not inventory then note("无法读取伴侣文件清单，自更新暂不可用。") end
    catalogClient = (options.newCatalog or catalog.new)(adapter, defaults)
    engineClient, err = (options.newEngine or engine.new)(adapter, defaults, {
      onState = mapSnapshot, companionFiles = inventory, frameClock = options.frameClock, holdSelfRestart = true,
    })
    if engineClient then
      mapSnapshot(engineClient.snapshot())
      hooks.install = function(id) engineClient.install(id, done) end
      hooks.startUpdate = function(id) engineClient.update(id, done) end
      hooks.cancelUpdate = function(id)
        local ok, failure = engineClient.cancel(id)
        if not ok then showFeedback(feedback.reason(failure), "warning") end
      end
      hooks.updateAll = function(ids)
        engineClient.updateAll(ids, function(result, failure, details)
          if result and result.succeeded and #result.succeeded == #ids then
            state.batchUpdate = transfer.record("complete", "updated")
            batchExpires = clock() + transfer.holdSeconds
          else
            state.batchUpdate = nil
          end
          done(result, failure, details)
        end, function(id, position, total)
          state.batchUpdate = { id = id, position = position, total = total }
        end)
      end
      hooks.uninstall = function(id) engineClient.uninstall(id, done) end
      hooks.startSelfUpdate = function()
        local offer = state.selfUpdate
        offer.pending = true
        engineClient.selfUpdate(function(result, failure, details)
          offer.pending, offer.progress = false, nil
          done(result, failure, details)
        end)
      end
      hooks.cancelSelfUpdate = function() hooks.cancelUpdate(companionId) end
    else
      state.installedError = true
      showFeedback(feedback.reason(err, "安装引擎暂不可用。"), "warning")
    end
    hooks.refresh = sync
    hooks.setMirrorEnabled = function(id, enabled)
      mirrorSettings[id] = enabled
      applyMirrors()
    end
    hooks.addSource = function(url)
      local host = registry.host(url)
      if not host then showFeedback("请输入有效的 HTTPS 市场源。", "warning"); return false end
      for _, source in ipairs(sources) do
        if source.url == url then showFeedback("该市场源已添加。", "muted"); return false end
      end
      local allowlist = { host }
      for _, candidate in ipairs(defaults.defaultRegistry.hostAllowlist) do
        if candidate ~= host then allowlist[#allowlist + 1] = candidate end
      end
      local source = { id = "custom-" .. hash.md5(url), name = host, url = url, hostAllowlist = allowlist,
        priority = 1000, enabled = true }
      if not registry.validate(source) then showFeedback("市场源未通过验证。", "warning"); return false end
      sources[#sources + 1] = source
      state.sources[#state.sources + 1] = publicSource(source)
      sync()
      return true
    end
  end

  app.state, app.actions = state, ui.newActions(state, hooks)
  function app.start()
    if started then return end
    started = true
    sync()
  end
  function app.updateFrame()
    if engineClient then engineClient.updateFrame() end
    if not next(completed) and not batchExpires then return end
    local now = clock()
    for id, record in pairs(completed) do
      if now >= record.expires then
        completed[id] = nil
        if id == companionId then
          state.selfUpdate = nil
          refreshOffer()
        else
          state.progress[id] = nil
        end
      end
    end
    if batchExpires and now >= batchExpires then
      state.batchUpdate, batchExpires = nil, nil
    end
  end
  return app
end

return controller
