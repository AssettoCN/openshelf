local model = {
  categories = {
    { "all", "全部分类" }, { "hud", "仪表与 HUD" }, { "driving", "驾驶辅助" },
    { "telemetry", "圈速与遥测" }, { "vehicle", "车辆与调校" }, { "camera", "摄影与画面" },
    { "utility", "实用工具" },
  },
  categoryLabels = {},
}
for _, category in ipairs(model.categories) do model.categoryLabels[category[1]] = category[2] end

function model.newState(initial)
  initial = initial or {}
  return {
    tab = "discover",
    category = "all",
    sort = "downloads",
    detail = nil,
    query = "",
    connection = initial.connection or "offline",
    catalogStatus = initial.catalogStatus or "idle",
    catalogStale = initial.catalogStale,
    items = initial.items or {},
    installed = initial.installed,
    installedError = initial.installedError,
    updates = initial.updates or {},
    progress = initial.progress or {},
    diagnosticsOpen = false,
    source = initial.source,
    sources = initial.sources or {},
    mirrors = initial.mirrors or {},
    diagnostics = initial.diagnostics or {},
    sourceDraft = nil,
    mirrorPrefix = initial.mirrorPrefix or "",
    mirrorCheck = nil,
    uninstallConfirm = nil,
    selfUpdate = initial.selfUpdate,
    feedback = initial.feedback,
    version = initial.version,
    cspStatus = initial.cspStatus,
    uiScaleMode = initial.uiScaleMode or "auto",
  }
end

local function trim(value)
  return value:match("^%s*(.-)%s*$")
end

function model.findItem(state, id)
  for _, item in ipairs(state.items) do
    if item.id == id then return item end
  end
end

function model.visibleItems(state)
  local query = trim(state.query):lower()
  local items = {}
  for _, item in ipairs(state.items) do
    if state.category == "all" or item.category == state.category then
      local keywords = table.concat({ item.name, item.icon or "", item.summary or "", item.author or "",
        model.categoryLabels[item.category] or "", table.concat(item.tags or {}, " ") }, " "):lower()
      if keywords:find(query, 1, true) then items[#items + 1] = item end
    end
  end
  local field = state.sort
  table.sort(items, function(a, b)
    local left, right = a[field] or -1, b[field] or -1
    if left ~= right then return left > right end
    local nameA, nameB = a.name:lower(), b.name:lower()
    if nameA ~= nameB then return nameA < nameB end
    return a.id < b.id
  end)
  return items
end

function model.categoryCounts(items)
  local counts = { all = #items }
  for _, item in ipairs(items) do
    local category = item.category
    if category and category ~= "all" and model.categoryLabels[category] then
      counts[category] = (counts[category] or 0) + 1
    end
  end
  return counts
end

local function busy(state, id)
  local record = state.progress[id]
  return record and record.stage ~= "complete"
end

function model.pendingUpdates(state)
  local ids = {}
  for id in pairs(state.installed or {}) do
    if state.updates[id] and not busy(state, id) then ids[#ids + 1] = id end
  end
  table.sort(ids)
  return ids
end

function model.checkMirrorPrefix(value, allowlist)
  value = trim(value)
  if value == "" then return nil, "请输入镜像前缀。" end
  local host, path = value:match("^https://([%w%.%-]+)(.*)$")
  if not host or (path ~= "" and path:sub(1, 1) ~= "/") or path:find("[%s%c?#\\]") then
    return nil, "请输入 HTTPS 前缀，不带端口、账号、查询参数或片段。"
  end
  host = host:lower()
  if host == "api.github.com" then return nil, "不允许使用 api.github.com。" end
  for _, allowed in ipairs(allowlist or {}) do
    if host == allowed:lower() then return value, "域名已通过白名单检查。" end
  end
  return nil, "这个域名不在白名单里。"
end

-- Hooks dispatch intents. The engine owns installed records, update eligibility
-- and progress, and publishes a fresh snapshot after handling an intent.
function model.newActions(state, hooks)
  hooks = hooks or {}
  local actions = { available = {} }
  for _, name in ipairs({
    "install", "startUpdate", "cancelUpdate", "updateAll", "uninstall", "addSource", "setMirrorEnabled",
    "refresh", "startSelfUpdate", "cancelSelfUpdate", "setUiScaleMode",
  }) do
    actions.available[name] = type(hooks[name]) == "function"
  end
  local available = actions.available
  local function installed(id)
    return state.installed and state.installed[id]
  end

  function actions.appIcon(id, item)
    if hooks.appIcon then return hooks.appIcon(id, item) end
  end

  function actions.setTab(tab)
    if tab == "discover" or tab == "installed" or tab == "settings" then
      state.tab, state.detail = tab, nil
    end
  end

  function actions.setCategory(category)
    if state.tab == "discover" and model.categoryLabels[category] then
      state.category, state.detail = category, nil
    end
  end

  function actions.openDetail(id)
    if state.tab == "discover" and model.findItem(state, id) then state.detail = id end
  end

  function actions.closeDetail() state.detail = nil end
  function actions.toggleSort() state.sort = state.sort == "downloads" and "github_stars" or "downloads" end
  function actions.setQuery(query) state.query = query end
  function actions.clearQuery() state.query = "" end
  function actions.toggleDiagnostics() state.diagnosticsOpen = not state.diagnosticsOpen end

  function actions.setUiScaleMode(mode)
    if available.setUiScaleMode then hooks.setUiScaleMode(mode) end
  end

  function actions.install(id)
    local item = model.findItem(state, id)
    if available.install and state.installed and not installed(id) and not state.progress[id]
      and state.catalogStatus == "ready" and item and not item.blocked then
      hooks.install(id)
    end
  end

  function actions.refresh()
    if available.refresh and state.catalogStatus ~= "loading" then hooks.refresh() end
  end

  function actions.startSelfUpdate()
    local update = state.selfUpdate
    if available.startSelfUpdate and update and not update.pending and not update.progress then hooks.startSelfUpdate() end
  end

  function actions.cancelSelfUpdate()
    local update = state.selfUpdate
    if available.cancelSelfUpdate and update and update.progress and update.progress.cancellable ~= false then
      hooks.cancelSelfUpdate()
    end
  end

  function actions.startUpdate(id)
    if available.startUpdate and installed(id) and state.updates[id] and not busy(state, id) then
      hooks.startUpdate(id)
    end
  end

  function actions.cancelUpdate(id)
    local transfer = state.progress[id]
    if available.cancelUpdate and transfer and transfer.cancellable ~= false then hooks.cancelUpdate(id) end
  end

  function actions.updateAll()
    if not available.updateAll or state.batchUpdate then return end
    local ids = model.pendingUpdates(state)
    if #ids > 0 then hooks.updateAll(ids) end
  end

  function actions.requestUninstall(id)
    local record = installed(id)
    if available.uninstall and record and not busy(state, id) and not state.uninstallConfirm then
      state.uninstallConfirm = { id = id, version = record.version }
    end
  end

  function actions.cancelUninstall() state.uninstallConfirm = nil end

  function actions.confirmUninstall()
    local confirmation = state.uninstallConfirm
    actions.cancelUninstall()
    if not confirmation or not available.uninstall then return end
    local record = installed(confirmation.id)
    if record and record.version == confirmation.version and not busy(state, confirmation.id) then
      hooks.uninstall(confirmation.id)
    end
  end

  function actions.openSourceEditor() state.sourceDraft = "" end
  function actions.setSourceDraft(value) state.sourceDraft = value end
  function actions.closeSourceEditor() state.sourceDraft = nil end
  function actions.addSource()
    local url = trim(state.sourceDraft or "")
    if available.addSource and url ~= "" and hooks.addSource(url) then actions.closeSourceEditor() end
  end

  function actions.setMirrorEnabled(id, enabled)
    if not available.setMirrorEnabled then return end
    for _, mirror in ipairs(state.mirrors) do
      if mirror.id == id then
        hooks.setMirrorEnabled(id, enabled)
        return
      end
    end
  end

  function actions.setMirrorPrefix(value)
    state.mirrorPrefix, state.mirrorCheck = value, nil
  end

  function actions.checkMirrorPrefix()
    local value, message = model.checkMirrorPrefix(state.mirrorPrefix, state.source and state.source.hostAllowlist)
    state.mirrorCheck = { valid = value ~= nil, message = message }
  end

  return actions
end

return model
