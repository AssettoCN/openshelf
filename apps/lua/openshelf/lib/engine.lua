local archive = require("lib/archive")
local download = require("lib/download")
local index = require("lib/index")
local manifest = require("lib/manifest")
local mirrors = require("lib/mirrors")
local net = require("lib/net")
local path = require("lib/path")
local plan = require("lib/install_plan")
local schema = require("lib/schema")
local selfupdate = require("lib/selfupdate")
local semver = require("lib/semver")
local transaction = require("lib/transaction")
local transferProgress = require("lib/transfer_progress")

local engine = {}
local frameBudget = 0.004
local function noop() end

local function validateApp(app)
  local entry = {}
  for key, value in pairs(app) do
    if key ~= "_sourceId" then entry[key] = value end
  end
  local ok, err = index.validateApp(entry)
  if not ok then return nil, err end
  if entry.security.status == "deny" then return nil, "catalog security review denied this app" end
  return true
end

local function updateEligible(app, old)
  if old and app._sourceId ~= old.source then
    return nil, "installed app updates require its original source"
  end
  local minimumVersion = old and old.version
  if old and old.committedVersion and semver.isNewer(old.committedVersion, minimumVersion) then
    minimumVersion = old.committedVersion
  end
  local order = old and semver.compare(app.version, minimumVersion)
  local appshelf = old and old.packaging == "appshelf_zip" and app.packaging == "appshelf_zip"
  -- The digest identifies the installed archive even when its manifest version
  -- differs from the catalog or the source republishes the same version.
  if order and (order > 0 or (appshelf and order == 0))
    and (not appshelf or old.sha256 ~= app.whole_sha256) then
    return true
  end
  return nil, "no newer installed-app update is available"
end

function engine.new(adapter, defaults, options)
  defaults, options = defaults or {}, options or {}
  local fs = adapter.fs
  if type(fs) ~= "table" then return nil, "engine filesystem adapter is unavailable" end
  local appDir = adapter.appDir or "apps/lua/openshelf"
  local workDir = options.workDir or "apps/.openshelf-work"
  local manifestName = defaults.manifestPath or "manifest.json"
  if not archive.target(appDir) or path.normalize(manifestName) ~= manifestName
    or path.normalize(workDir) ~= workDir or plan.overlaps(workDir, "apps/lua") then
    return nil, "invalid companion, manifest or work directory"
  end
  local manifestPath = appDir .. "/" .. manifestName
  local mirrorClient, err = mirrors.new(adapter, options.mirrors)
  if not mirrorClient then return nil, err end

  local client, catalog, active = {}, nil, {}
  local ready = {}
  local writing, pendingRestart
  local frameClock = options.frameClock
  local primary = options.selfUpdateSourceId or (defaults.defaultRegistry and defaults.defaultRegistry.id)
  local companionId = "openshelf"
  local acCapabilities = adapter.capabilities and adapter.capabilities.ac or {}
  local adopt = {}
  for _, filename in ipairs(options.companionFiles or {}) do
    if not plan.under(filename, appDir) then return nil, "companion inventory contains an out-of-scope file" end
    adopt[path.caseKey(filename)] = true
  end

  local function blocked(filename)
    return plan.overlaps(filename, manifestPath) or plan.overlaps(filename, appDir .. "/cache")
      or plan.overlaps(filename, workDir)
  end

  local function callAc(name, ...)
    if not acCapabilities[name] or type(adapter.call) ~= "function" then return nil, "ac." .. name .. " is unavailable" end
    local ok, value, err = pcall(adapter.call, "ac", name, ...)
    if not ok then return nil, "ac." .. name .. " failed" end
    return value, err
  end

  local function writable()
    local capabilities = adapter.capabilities and adapter.capabilities.fs or {}
    for _, method in ipairs({ "createFileDir", "writeAtomic", "delete" }) do
      if capabilities[method] == false or type(fs[method]) ~= "function" then
        return nil, "filesystem " .. method .. " is unavailable"
      end
    end
    return true
  end

  local function readManifest()
    local bytes, failure = transaction.read(fs, manifestPath)
    if failure then return nil, "manifest read failed: " .. failure end
    if bytes == nil then return manifest.new() end
    local model, parseError = manifest.loadManifest({ read = function() return bytes end }, manifestPath)
    return model, parseError, bytes
  end

  local function observedRecord(id, record)
    if not record or record.packaging ~= "appshelf_zip" then return record end
    local target = plan.target(id, record)
    if not archive.target(target) then return record end
    local ini = transaction.read(fs, target .. "/manifest.ini")
    local version = archive.manifestVersion(ini, true)
    if not version or version == record.version then return record end
    local observed = {}
    for key, value in pairs(record) do observed[key] = value end
    observed.committedVersion = record.version
    observed.version = version
    return observed
  end

  local manifestStorage = { writeAtomic = function(filename, bytes) return transaction.write(fs, filename, bytes) end }
  local function timestamp()
    local fn = adapter.clock and adapter.clock.nowRFC3339
    if type(fn) ~= "function" then return nil, "RFC 3339 clock is unavailable" end
    local ok, value = pcall(fn)
    if not ok or not schema.dateTime(value) then return nil, "RFC 3339 clock returned invalid time" end
    return value
  end

  local function currentApp(id)
    for _, app in ipairs(catalog and catalog.apps or {}) do
      if app.id == id then return app end
    end
  end

  function client.isProtected(app)
    if type(app) == "string" then return app == companionId end
    if type(app) ~= "table" then return false end
    return app.id == companionId or path.caseKey(app.install_target or app.installTarget) == path.caseKey(appDir)
  end

  function client.snapshot()
    local model, failure = readManifest()
    local updates, progress, status = {}, {}, {}
    local installed = model and model.apps
    if installed then
      for id, record in pairs(installed) do installed[id] = observedRecord(id, record) end
      for _, app in ipairs(catalog and catalog.apps or {}) do
        local old = installed[app.id]
        local eligible = old and not client.isProtected(app) and not client.isProtected(old)
          and app.security and app.security.status ~= "deny" and updateEligible(app, old)
        if eligible then updates[app.id] = app.version end
        status[app.id] = eligible and "update_available" or (old and "installed" or "not_installed")
      end
    end
    for id, op in pairs(active) do progress[id] = op.progress end
    return { installed = installed, updates = updates, progress = progress, status = status, error = failure }
  end

  local function publish()
    if type(options.onState) == "function" then pcall(options.onState, client.snapshot()) end
  end

  function client.setCatalog(result)
    catalog = result
    publish()
  end

  local function running(folder, mustKnow)
    if not acCapabilities.isLuaAppRunning then
      if mustKnow then return nil, "running-state detection is unavailable" end
      return true
    end
    local value, failure = callAc("isLuaAppRunning", folder)
    if value == true then return nil, "target app is running; close it before making changes" end
    if value ~= false then return nil, failure or "target app running state is unknown" end
    return true
  end

  local function progress(op, value)
    if active[op.id] ~= op then return end
    if value.stage == "downloading" and not op.downloadStart and frameClock then op.downloadStart = frameClock() end
    local previous = op.progress
    -- Keep the percentage reached during verification while a replacement
    -- mirror downloads. The label still describes the current stage.
    if previous and previous.fraction > value.fraction then
      value.fraction = previous.fraction
    end
    op.progress = value
    publish()
  end

  local function finish(op, result, failure)
    if active[op.id] ~= op then return end
    op.work = nil
    if writing == op then writing = nil end
    if result and result.status == "uninstalled" then op.progress = nil
    else
      local stage = result and "complete" or (failure == "cancelled" and "cancelled" or "failed")
      op.progress = transferProgress.record(stage, result and result.status)
    end
    if op.lock then
      local ok, lockError = op.lock.release()
      if ok ~= true then op.warnings[#op.warnings + 1] = lockError or "self-update lock release failed" end
    end
    if result then
      result.warnings, result.diagnostics = op.warnings, op.diagnostics or {}
      if not op.self and result.status ~= "uninstalled" then
        local record = result.record
        local cspId = record.packaging == "appshelf_zip" and archive.target(record.installTarget) or op.id
        local noticed, noticeError = callAc("noticeNewApp", cspId)
        if noticed ~= true then op.warnings[#op.warnings + 1] = noticeError or "CSP did not reload the installed app" end
      end
    end
    publish()
    active[op.id] = nil
    publish()
    local function notify()
      if result and op.self then
        local restarted, restartError = callAc("restartApp")
        if restartError or restarted == false then
          op.warnings[#op.warnings + 1] = (restartError or "ac.restartApp returned false") .. "; restart manually"
        end
      end
      op.done(result, failure, { warnings = op.warnings, diagnostics = op.diagnostics or {} })
    end
    if result and op.self and options.holdSelfRestart and frameClock then
      pendingRestart = { at = frameClock() + transferProgress.holdSeconds, notify = notify }
    else
      notify()
    end
  end

  function client.updateFrame()
    if pendingRestart and not next(active) and frameClock() >= pendingRestart.at then
      local restart = pendingRestart.notify
      pendingRestart = nil
      restart()
    end
    if frameClock and next(active) then
      local now = frameClock()
      for _, op in pairs(active) do
        local record = op.progress
        if op.downloadStart and record and record.stage == "downloading" and not record.hasBytes then
          local fraction = transferProgress.elapsed(now - op.downloadStart)
          if transferProgress.percent(fraction) > transferProgress.percent(record.fraction) then
            local advanced = transferProgress.record("downloading")
            advanced.fraction = fraction
            progress(op, advanced)
          end
        end
      end
    end
    while #ready > 0 do
      local op = table.remove(ready, 1)
      local work = op.work
      if work then
        op.deadline = frameClock() + frameBudget
        local ok, failure = coroutine.resume(work)
        if not ok then
          finish(op, nil, "installation failed: " .. tostring(failure))
        elseif op.work == work then
          if coroutine.status(work) == "dead" then
            op.work = nil
          else
            ready[#ready + 1] = op
          end
        end
        return
      end
    end
  end

  function client.cancel(id)
    local op = active[id]
    if not op or not op.progress or not op.progress.cancellable then return nil, "operation cannot be cancelled" end
    if op.cancelNetwork then op.cancelNetwork() end
    finish(op, nil, "cancelled")
    return true
  end

  local function begin(id, done, isSelf)
    done = done or noop
    if not schema.id(id, 64) then
      done(nil, "invalid app id")
      return nil
    end
    if writing or active[id] or (isSelf and pendingRestart) then
      done(nil, "another operation is in progress")
      return nil
    end
    local op = { id = id, done = done, self = isSelf, warnings = {} }
    active[id] = op
    return op
  end

  local function cleanStaging(op, cleanup, applied, checkpoint)
    for _, err in ipairs(cleanup(applied, checkpoint)) do op.warnings[#op.warnings + 1] = err end
  end

  local function writingProgress(op)
    progress(op, transferProgress.record("writing"))
  end

  local function commit(op, model, apply, cleanup)
    writing = op
    if not op.progress or op.progress.stage ~= "writing" then writingProgress(op) end
    local paused = false
    if acCapabilities.pauseFilesWatching then
      local result, pauseError = callAc("pauseFilesWatching", true)
      paused = not pauseError and result ~= false
      if not paused then op.warnings[#op.warnings + 1] = pauseError or "CSP file watching could not be paused" end
    end

    -- The rollback journal lives in this script. Keep live changes and rollback in the same frame.
    local job = transaction.new(fs)
    local ok, applied, failure = pcall(function()
      local installed, installError = apply(job)
      if not installed then return nil, installError end
      return manifest.saveManifest(manifestStorage, manifestPath, model)
    end)
    if not ok then
      failure, applied = tostring(applied), nil
    end
    local rollbackErrors = {}
    if not applied then rollbackErrors = job.rollback() end
    if #rollbackErrors > 0 then
      failure = (failure or "file transaction failed") .. "; rollback incomplete: " .. table.concat(rollbackErrors, ", ")
      if cleanup then failure = failure .. "; recovery files kept at " .. op.lock.directory end
    elseif cleanup then
      -- Keep watching paused until cleanup is complete and the lock can be released.
      cleanStaging(op, cleanup, applied)
    end
    if paused then
      local resumed, resumeError = callAc("pauseFilesWatching", false)
      if resumeError or resumed == false then op.warnings[#op.warnings + 1] = resumeError or "CSP file watching could not be resumed" end
    end
    return applied, failure
  end

  local function checkSelfOffer(app)
    local offer, failure = client.selfUpdateOffer()
    if not offer then return nil, failure end
    if offer.version ~= app.version or offer.download_url ~= app.download_url
      or offer.size ~= app.size or offer.whole_sha256 ~= app.whole_sha256 then
      return nil, "self-update offer changed during download"
    end
    return true
  end

  local function applyInstallation(op, app, prepared, status, source)
    while writing and op.nextFrame do op.nextFrame() end
    if writing then return finish(op, nil, "another file transaction is in progress") end
    writing = op
    local checkpoint = op.checkpoint
    if op.self then
      progress(op, transferProgress.record("staging"))
      if op.nextFrame then op.nextFrame() end
    end
    local model, failure, manifestBytes = readManifest()
    if not model then return finish(op, nil, failure) end
    local old = model.apps[app.id]
    if op.self then
      local offered
      offered, failure = checkSelfOffer(app)
      if not offered then return finish(op, nil, failure) end
      local complete
      complete, failure = selfupdate.validatePackage(fs, prepared, appDir, app.version)
      if not complete then return finish(op, nil, failure) end
    else
      if status == "installed" and old then return finish(op, nil, "app is already installed") end
      if status == "updated" then
        local eligible, reason = updateEligible(app, observedRecord(app.id, old))
        if not eligible then return finish(op, nil, reason) end
      end
      local ok
      ok, failure = running(archive.target(app.install_target), old ~= nil)
      if not ok then return finish(op, nil, failure) end
    end
    local runnable
    runnable, failure = archive.validateRunnable(prepared, app.install_target)
    if not runnable then return finish(op, nil, failure) end
    local job
    job, failure = plan.install(fs, model, app, prepared, blocked, op.self and not old and adopt, checkpoint)
    if not job then return finish(op, nil, failure) end
    local now
    now, failure = timestamp()
    if not now then return finish(op, nil, failure) end
    local record = { version = app.version, source = old and not op.self and old.source or app._sourceId,
      packaging = app.packaging,
      installTarget = app.install_target, sha256 = prepared.sha256, installedAt = now, files = prepared.files }
    local ok
    ok, failure = manifest.upsert(model, app.id, record, now)
    if not ok then return finish(op, nil, failure) end

    local cleanup
    if op.self then
      cleanup, failure = selfupdate.stage(fs, op.lock.directory, job, manifestBytes, checkpoint)
      if not cleanup then return finish(op, nil, failure) end
    end
    writingProgress(op)
    if op.nextFrame then op.nextFrame() end

    -- The offer can change while the staging coroutine is suspended.
    if op.self and op.nextFrame then ok, failure = checkSelfOffer(app) end
    if ok then
      ok, failure = commit(op, model, function(journal)
        if not op.self then
          local idle, runningError = running(archive.target(app.install_target), old ~= nil)
          if not idle then return nil, runningError end
        end
        for _, item in ipairs(job.deletes) do
          local done, stepError = journal.delete(item.name, item.bytes)
          if not done then return nil, stepError end
        end
        for _, item in ipairs(job.writes) do
          local done, stepError = journal.write(item.name, item.bytes, item.previous)
          if not done then return nil, stepError end
        end
        return true
      end, cleanup)
    elseif cleanup then
      cleanStaging(op, cleanup, false, checkpoint)
    end
    if not ok then return finish(op, nil, failure) end
    -- Use the route captured when this transfer started, even if a sync replaced the catalog.
    -- Batch updates call the same update path, so each committed app is reported once.
    if status == "installed" or status == "updated" then
      local event = net.reportInstall(adapter, source, op.id)
      if event then
        op.diagnostics = op.diagnostics or {}
        net.record(adapter, op.diagnostics, event)
      end
    end
    return finish(op, { id = op.id, status = status, record = model.apps[op.id],
      backupPath = op.self and op.lock.directory or nil })
  end

  local function transfer(op, app, route, status)
    local schedule
    if frameClock then
      schedule = function(work)
        op.work = coroutine.create(work)
        ready[#ready + 1] = op
      end
      op.nextFrame = coroutine.yield
      op.checkpoint = function()
        if frameClock() >= op.deadline then coroutine.yield() end
      end
    end
    local ok, cancel = pcall(download.prepare, adapter, mirrorClient, route, app, {
      active = function() return active[op.id] == op end,
      progress = function(value) progress(op, value) end,
      limits = options.limits,
      schedule = schedule,
      checkpoint = op.checkpoint,
      nextFrame = op.nextFrame,
    }, function(prepared, failure, diagnostics)
      if active[op.id] ~= op then return end
      op.diagnostics = diagnostics
      if not prepared then return finish(op, nil, failure) end
      local applied, unexpected = pcall(applyInstallation, op, app, prepared, status, route.source)
      if not applied and active[op.id] == op then
        finish(op, nil, "installation failed: " .. tostring(unexpected))
      end
    end)
    if not ok then
      if active[op.id] == op then finish(op, nil, "installation failed: " .. tostring(cancel)) end
      return noop
    end
    op.cancelNetwork = cancel
    if active[op.id] ~= op and cancel then cancel() end
    return function() if active[op.id] == op then return client.cancel(op.id) end end
  end

  local function startApp(id, status, done)
    local op = begin(id, done)
    if not op then return noop end
    local app = currentApp(id)
    if client.isProtected(id) or client.isProtected(app) then
      finish(op, nil, "companion is protected; use selfUpdate")
      return noop
    end
    if not app then finish(op, nil, "catalog app is unavailable"); return noop end
    local ok, failure = validateApp(app)
    if ok then ok, failure = writable() end
    if not ok then finish(op, nil, failure); return noop end
    local model
    model, failure = readManifest()
    if not model then finish(op, nil, failure); return noop end
    local old = model.apps[id]
    if client.isProtected(old) then finish(op, nil, "companion installation target is protected"); return noop end
    if status == "installed" and old then finish(op, nil, "app is already installed"); return noop end
    if status == "updated" then
      ok, failure = updateEligible(app, observedRecord(id, old))
      if not ok then finish(op, nil, failure); return noop end
    end
    ok, failure = running(archive.target(app.install_target), old ~= nil)
    if not ok then finish(op, nil, failure); return noop end
    local route = catalog.bySource and catalog.bySource[app._sourceId]
    if not route or not route.source or route.source.id ~= app._sourceId then
      finish(op, nil, "catalog source is unavailable")
      return noop
    end
    return transfer(op, app, route, status)
  end

  function client.install(id, done) return startApp(id, "installed", done) end
  function client.update(id, done) return startApp(id, "updated", done) end

  function client.uninstall(id, done)
    local op = begin(id, done)
    if not op then return end
    if client.isProtected(id) then return finish(op, nil, "companion is protected; use selfUpdate") end
    local model, failure = readManifest()
    if not model then return finish(op, nil, failure) end
    local old = model.apps[id]
    if not old then return finish(op, nil, "app is not installed") end
    local target = plan.target(id, old)
    if client.isProtected(old) then return finish(op, nil, "companion installation target is protected") end
    local ok
    if not archive.target(target) then return finish(op, nil, "invalid installed target") end
    ok, failure = plan.checkTarget(model, id, target)
    if ok then ok, failure = running(archive.target(target), true) end
    if ok then ok, failure = writable() end
    if not ok then return finish(op, nil, failure) end
    local backups, owned = plan.snapshots(fs, old, target, blocked)
    if not backups then return finish(op, nil, owned) end
    local now
    now, failure = timestamp()
    if not now then return finish(op, nil, failure) end
    ok, failure = manifest.remove(model, id, now)
    if not ok then return finish(op, nil, failure) end

    local cspId = old.packaging == "appshelf_zip" and archive.target(target) or id
    local native = acCapabilities.uninstallApp and path.caseKey(target) == path.caseKey("apps/lua/" .. cspId)
      and plan.canRecycle(fs, target, owned)
    if not native then
      op.warnings[#op.warnings + 1] = "CSP directory uninstall is unavailable or unsafe; removing declared files only"
    end
    ok, failure = commit(op, model, function(journal)
      local idle, runningError = running(archive.target(target), true)
      if not idle then return nil, runningError end
      if native and not plan.canRecycle(fs, target, owned) then
        native = false
        op.warnings[#op.warnings + 1] = "app directory changed; removing declared files only"
      end
      if native then
        for _, item in ipairs(backups) do
          if item.bytes ~= nil then journal.remember(item.name, item.bytes) end
        end
        local removed, nativeError = callAc("uninstallApp", cspId)
        if removed ~= true then return nil, nativeError or "ac.uninstallApp failed" end
      end
      for _, item in ipairs(backups) do
        local previous, readError = transaction.read(fs, item.name)
        if readError then return nil, readError end
        local removed, deleteError = journal.delete(item.name, previous)
        if not removed then return nil, deleteError end
      end
      return true
    end)
    if not ok then return finish(op, nil, failure) end
    return finish(op, { id = id, status = "uninstalled", native = native == true })
  end

  function client.updateAll(ids, done, onItem)
    if type(ids) == "function" then done, ids = ids, nil end
    done = done or noop
    local snapshot = client.snapshot()
    if not snapshot.installed then return done(nil, snapshot.error) end
    local selected, summary = {}, { succeeded = {}, failed = {}, skipped = {} }
    if ids then
      local seen = {}
      for _, id in ipairs(ids) do
        if not seen[id] then selected[#selected + 1], seen[id] = id, true end
      end
    else
      for id in pairs(snapshot.updates) do selected[#selected + 1] = id end
      table.sort(selected)
    end
    local i, pending, inside = 0, false, false
    local function advance()
      if inside then return end
      inside = true
      while not pending do
        i = i + 1
        local id = selected[i]
        if not id then done(summary); break end
        local app = currentApp(id)
        local runnable, reason
        if active[id] then reason = "operation already in progress"
        elseif client.isProtected(id) or client.isProtected(app) then reason = "companion is protected"
        elseif not app then reason = "no newer installed-app update is available"
        elseif not snapshot.updates[id] then
          local _, eligibilityError = updateEligible(app, snapshot.installed[id])
          reason = eligibilityError or "no eligible installed-app update is available"
        else runnable, reason = running(archive.target(app.install_target), true) end
        if not runnable then
          summary.skipped[#summary.skipped + 1] = { id = id, reason = reason }
        else
          pending = true
          if onItem then onItem(id, i, #selected) end
          client.update(id, function(result, failure)
            if result then summary.succeeded[#summary.succeeded + 1] = result
            else summary.failed[#summary.failed + 1] = { id = id, error = failure } end
            pending = false
            advance()
          end)
        end
      end
      inside = false
    end
    advance()
  end

  local function companionVersion()
    local version = options.currentVersion
    if type(version) == "function" then
      local ok, value = pcall(version)
      version = ok and value or nil
    end
    if version ~= nil then return version end
    return archive.manifestVersion(transaction.read(fs, appDir .. "/manifest.ini"))
  end

  function client.selfUpdateOffer()
    local model, failure = readManifest()
    if not model then return nil, failure end
    local route = catalog and catalog.bySource and catalog.bySource[primary]
    return selfupdate.offer(route, companionVersion())
  end

  function client.selfUpdate(done)
    done = done or noop
    local offer, failure = client.selfUpdateOffer()
    if not offer then done({ status = "skipped", reason = failure }); return noop end
    local op = begin(companionId, done, true)
    if not op then return noop end
    local ok
    ok, failure = writable()
    if not ok then finish(op, nil, failure); return noop end
    op.lock, failure = selfupdate.lock(fs, workDir)
    if not op.lock then finish(op, nil, failure); return noop end
    local route = catalog.bySource[primary]
    local app = { id = companionId, version = offer.version, packaging = "release_zip",
      install_target = appDir, download_url = offer.download_url, size = offer.size,
      whole_sha256 = offer.whole_sha256, _sourceId = route.source.id }
    return transfer(op, app, route, "self_updated")
  end

  return client
end

return engine
