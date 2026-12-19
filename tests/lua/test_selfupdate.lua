local controller = require("lib/controller")
local fixture = require("fake_install")
local hash = require("lib/hash")
local json = require("lib/json")
local runtime = require("lib/runtime")
local selfupdate = require("lib/selfupdate")

local root = fixture.target .. "/"
local replacement = "function script.windowMain() return 'new companion' end"

local function serve(fake, descriptor, files)
  local zip = fake.zip(files)
  descriptor.size, descriptor.whole_sha256 = #zip, hash.sha256(zip)
  fake.routes[descriptor.download_url] = { body = zip }
end

local function setup(t, tracked)
  local fake = fixture.new()
  local ini = fixture.appManifest()
  local inventory = t.read(root .. "companion-files.txt")
  local legacy = inventory:gsub(root .. "LICENSE\r?\n", "")
  fake.put(root .. "openshelf.lua", "old companion")
  fake.put(root .. "manifest.ini", ini)
  fake.put(root .. "companion-files.txt", legacy)
  fake.put(root .. "lib/engine.lua", "old engine")
  fake.put(root .. "cache/current.json", "user cache")
  local trusted = assert(selfupdate.inventory(legacy, fixture.target))
  if tracked then
    fake.installed({ openshelf = fixture.record("openshelf", trusted) })
  end
  local files = {}
  for filename in inventory:gmatch("[^\r\n]+") do files[filename] = "release file" end
  files[root .. "openshelf.lua"] = replacement
  files[root .. "manifest.ini"] = fixture.appManifest("1.1.0")
  files[root .. "defaults.json"] = t.read(root .. "defaults.json")
  files[root .. "companion-files.txt"] = inventory .. root .. "lib/new.lua\n"
  files[root .. "lib/new.lua"] = "new library"
  local descriptor = { enabled = true, min_version = "1.0.0", version = "1.1.0",
    download_url = "https://github.com/AssettoCN/openshelf/releases/download/v1.1.0/openshelf.zip" }
  serve(fake, descriptor, files)
  return fake, descriptor, files, trusted
end

local function slowFilesystem(fake)
  local elapsed = 0
  local fs = fake.adapter.fs
  for _, method in ipairs({ "read", "scanZip", "loadFromZip", "createExclusive", "writeAtomic", "delete" }) do
    local run = fs[method]
    fs[method] = function(...)
      elapsed = elapsed + 0.002
      return run(...)
    end
  end
  return function() return elapsed end
end

return {
  descriptorGatesAndTrust = function(t)
    local fake, descriptor = setup(t, true)
    local function status(version)
      return assert(fixture.operation(fake.client({}, { currentVersion = version }, descriptor), "selfUpdate"))
    end
    descriptor.enabled = false
    t.equal(status("1.0.0").reason, "self-update is disabled")
    descriptor.enabled = true
    descriptor.min_version = "1.0.1"
    assert(status("1.0.0").reason:find("min_version", 1, true))
    descriptor.min_version = "1.0.0"
    assert(status("1.1.0").reason:find("already current", 1, true))
    local old = fake.client({}, { currentVersion = "1.0.0" }, descriptor, "1.0.5")
    assert(assert(fixture.operation(old, "selfUpdate")).reason:find("1.1.0", 1, true))
    descriptor.download_url = "https://api.github.com/repos/openshelf/zipball"
    assert(status("1.0.0").reason:find("not allowed", 1, true))
    t.equal(#fake.requests, 0)
    t.equal(fixture.count(fake, "exclusive"), 0)
  end,

  appliesStagedUpdateThenRestarts = function(t)
    local fake, descriptor = setup(t, true)
    fake.source.url = "https://primary.example/api/v1/index.json"
    local previous = fake.bytes(fixture.manifestPath)
    local client = fake.client({}, nil, descriptor)
    local result = assert(fixture.operation(client, "selfUpdate"))
    t.equal(result.status, "self_updated")
    t.equal(#fake.posts, 0)
    t.equal(result.record.sha256, descriptor.whole_sha256)
    t.equal(result.record.version, "1.1.0")
    t.equal(fake.bytes(root .. "openshelf.lua"), replacement)
    t.equal(fake.bytes(root .. "cache/current.json"), "user cache")
    t.equal(fake.bytes(fixture.lockPath), nil)
    t.equal(fixture.count(fake, "restartApp"), 1)
    t.equal(fixture.count(fake, "pauseFilesWatching"), 2)
    local acquired, backedUp, staged, committed, released, restart
    for i, item in ipairs(fake.events) do
      if item.action == "exclusive" and item.path == fixture.lockPath then acquired = i end
      if item.action == "exclusive" and item.path:find("/backup-", 1, true) then backedUp = i end
      if item.action == "exclusive" and item.path:find("/new-", 1, true) then staged = i end
      if item.action == "write" and item.path == fixture.manifestPath then committed = i end
      if item.action == "delete" and item.path == fixture.lockPath then released = i end
      if item.action == "restartApp" then restart = i; t.equal(item.path, nil) end
    end
    assert(acquired < backedUp and backedUp < staged and staged < committed and committed < released and released < restart)
    t.equal(fake.bytes(result.backupPath .. "/backup-manifest.bin"), previous)
    local index = assert(fake.bytes(result.backupPath .. "/backup-index.txt"))
    for backup, name in index:gmatch("([^\t\r\n]+)\t([^\r\n]+)") do
      if name == root .. "openshelf.lua" then t.equal(fake.bytes(backup), "old companion") end
      if name == root .. "lib/engine.lua" then t.equal(fake.bytes(backup), "old engine") end
    end
    assert(index:find(root .. "openshelf.lua", 1, true))
    assert(index:find(root .. "lib/engine.lua", 1, true))
    assert(fake.bytes(result.backupPath .. "/backup-added.txt"):find(root .. "lib/new.lua", 1, true))
    for name in pairs(fake.disk) do assert(not name:find(result.backupPath .. "/new-", 1, true)) end
  end,

  scheduledUpdateSlicesStagingAndCommitsOrRollsBackInOneFrame = function(t)
    for _, failManifest in ipairs({ false, true }) do
      local fake, descriptor, files = setup(t, true)
      local previous = {}
      for name, record in pairs(fake.disk) do previous[name] = record.bytes end
      local clock = slowFilesystem(fake)
      local frame, watching = 0, false
      local staged = {}
      local commitFrame, manifestFrame, rollbackFrame, releasedFrame
      local liveWrites, cleanups, restored = 0, 0, 0
      fake.fail = function(action, name)
        if action == "pauseFilesWatching" then watching = name end
        if action == "exclusive" and name ~= fixture.lockPath then staged[frame] = true end
        if action == "write" and name ~= fixture.manifestPath then
          commitFrame = commitFrame or frame
          t.equal(frame, commitFrame)
          t.equal(watching, true)
          liveWrites = liveWrites + 1
        end
        if action == "write" and name == fixture.manifestPath then
          manifestFrame = frame
          return failManifest
        end
        if action == "delete" and name:sub(1, #root) == root then
          rollbackFrame = frame
          t.equal(watching, true)
          restored = restored + 1
        end
        if action == "delete" and name:find("/new-", 1, true) then
          t.equal(frame, commitFrame)
          t.equal(watching, true)
          cleanups = cleanups + 1
        end
        if action == "delete" and name == fixture.lockPath then releasedFrame = frame end
      end
      local client = fake.client({}, { frameClock = clock }, descriptor)
      local result, failure, finished
      local cancel = client.selfUpdate(function(value, err) result, failure, finished = value, err, true end)
      assert(fake.bytes(fixture.lockPath))
      t.equal(client.snapshot().progress.openshelf.stage, "downloading")
      t.equal(next(staged), nil)
      t.equal(liveWrites, 0)

      local sawStaging, sawWriting
      for i = 1, 200 do
        frame = i
        local start = clock()
        client.updateFrame()
        if finished then break end
        assert(clock() - start < 0.025, "too much simulated filesystem work before commit")
        t.equal(liveWrites, 0)
        t.equal(fake.bytes(fixture.manifestPath), previous[fixture.manifestPath])
        for name in pairs(files) do t.equal(fake.bytes(name), previous[name]) end
        assert(fake.bytes(fixture.lockPath))
        local transfer = client.snapshot().progress.openshelf
        if transfer.stage == "staging" and not sawStaging then
          sawStaging = true
          t.reject("operation cannot be cancelled", cancel())
          t.reject("in progress", fixture.operation(client, "install", "csp-radar"))
        elseif transfer.stage == "writing" then
          sawWriting = true
        end
      end
      assert(finished and sawStaging and sawWriting)
      assert(next(staged, assert(next(staged))), "staging ran in a single frame")
      assert(liveWrites > 1 and cleanups > 1)
      t.equal(commitFrame, frame)
      t.equal(manifestFrame, frame)
      t.equal(releasedFrame, frame)
      t.equal(fixture.count(fake, "pauseFilesWatching"), 2)
      t.equal(watching, false)
      t.equal(fake.bytes(fixture.lockPath), nil)
      if failManifest then
        assert(restored > 1)
        t.equal(rollbackFrame, frame)
        t.reject("manifest", result, failure)
        for name, bytes in pairs(previous) do t.equal(fake.bytes(name), bytes) end
        for name in pairs(fake.disk) do assert(previous[name], "rollback left " .. name) end
        t.equal(fixture.count(fake, "restartApp"), 0)
        fake.fail = nil
        assert(fixture.operation(fake.client({}, nil, descriptor), "selfUpdate"))
      else
        assert(result, failure)
        for name, bytes in pairs(files) do t.equal(fake.bytes(name), bytes) end
        t.equal(fake.bytes(result.backupPath .. "/backup-manifest.bin"), previous[fixture.manifestPath])
        t.equal(result.record.sha256, descriptor.whole_sha256)
        t.equal(fixture.count(fake, "restartApp"), 1)
      end
    end
  end,

  controllerAdvancesACompanionUpdateOutsideTheWindow = function(t)
    local fake, descriptor = setup(t, true)
    local index = fake.catalog({}, descriptor).sources[1].index
    fake.routes[fake.source.url] = { body = assert(json.encode(index)) }
    fake.routes[descriptor.download_url].delay = true
    fake.files["defaults.json"] = assert(json.encode({ defaultRegistry = fake.source, defaultMirrors = fake.mirrors }))
    fake.files["companion-files.txt"] = fake.bytes(root .. "companion-files.txt")
    local diskClock, elapsed = slowFilesystem(fake), 0
    local app = controller.new(fake.adapter, { frameClock = function() return diskClock() + elapsed end })
    app.start()
    t.equal(app.state.selfUpdate.version, descriptor.version)
    app.actions.startSelfUpdate()
    t.equal(app.state.selfUpdate.progress.label, "下载安装包")
    t.equal(app.state.selfUpdate.progress.fraction, 0.15)
    fake.release()
    t.equal(app.state.selfUpdate.pending, true)
    for _ = 1, 200 do
      app.updateFrame()
      if app.state.selfUpdate.progress.stage == "complete" then break end
    end
    t.equal(app.state.selfUpdate.progress.label, "更新完成")
    t.equal(app.state.selfUpdate.progress.fraction, 1)
    t.equal(fixture.count(fake, "restartApp"), 0)
    t.equal(fake.bytes(fixture.lockPath), nil)
    elapsed = 0.9
    app.updateFrame()
    t.equal(app.state.selfUpdate.progress.fraction, 1)
    t.equal(fixture.count(fake, "restartApp"), 0)
    elapsed = 1.1
    app.updateFrame()
    t.equal(fixture.count(fake, "restartApp"), 1)
    t.equal(app.state.feedback.text, "伴侣已更新。")
    t.equal(fake.bytes(root .. "openshelf.lua"), replacement)
    t.equal(app.state.selfUpdate, nil)
  end,

  cancelledHashDiscardsTheScheduledResponseAndCanRetry = function(t)
    local fake, descriptor = setup(t, true)
    local response = fake.routes[descriptor.download_url]
    local bytes = response.body .. ("a\0b"):rep(8192)
    fake.zips[bytes] = fake.zips[response.body]
    response.body, response.delay = bytes, true
    descriptor.size, descriptor.whole_sha256 = #bytes, hash.sha256(bytes)
    -- The native probe succeeds but hashing the downloaded body uses the fallback.
    local hashAttempts = 0
    fake.adapter.checksum = runtime.new({ ac = { checksumSHA256 = function(input)
      if input == "a\0b" then return hash.sha256(input) end
      hashAttempts = hashAttempts + 1
      return nil
    end } }).checksum
    local clock = 0
    local client = fake.client({}, { frameClock = function()
      clock = clock + 0.001
      return clock
    end }, descriptor)
    local result, failure, completions = nil, nil, 0
    local function done(value, err) result, failure, completions = value, err, completions + 1 end
    local cancel = client.selfUpdate(done)
    fake.release()
    t.equal(client.snapshot().progress.openshelf.stage, "downloading")
    client.updateFrame()
    t.equal(client.snapshot().progress.openshelf.stage, "verifying")
    t.equal(hashAttempts, 0)
    client.updateFrame()
    t.equal(client.snapshot().progress.openshelf.stage, "verifying")
    t.equal(hashAttempts, 1)
    t.equal(completions, 0)
    assert(cancel())
    client.updateFrame()
    t.reject("cancelled", result, failure)
    t.equal(completions, 1)
    t.equal(fake.bytes(fixture.lockPath), nil)
    t.equal(fixture.count(fake, "write"), 0)
    t.equal(fixture.count(fake, "exclusive"), 1)

    client.selfUpdate(done)
    fake.release()
    for _ = 1, 250 do
      client.updateFrame()
      if completions == 2 then break end
    end
    t.equal(completions, 2)
    assert(result, failure)
    t.equal(result.record.sha256, descriptor.whole_sha256)
  end,

  stagedUpdateRechecksOfferBeforeLiveWrites = function(t)
    local fake, descriptor = setup(t, true)
    local client = fake.client({}, { frameClock = slowFilesystem(fake) }, descriptor)
    local result, failure
    client.selfUpdate(function(value, err) result, failure = value, err end)
    for _ = 1, 100 do
      client.updateFrame()
      if fixture.count(fake, "exclusive") > 1 then break end
    end
    assert(fixture.count(fake, "exclusive") > 1)
    t.equal(fixture.count(fake, "write"), 0)
    descriptor.enabled = false
    client.setCatalog(fake.catalog({}, descriptor))
    for _ = 1, 200 do
      client.updateFrame()
      if failure then break end
    end
    t.reject("self-update is disabled", result, failure)
    t.equal(fixture.count(fake, "write"), 0)
    t.equal(fixture.count(fake, "restartApp"), 0)
    t.equal(fake.bytes(fixture.lockPath), nil)
    for name in pairs(fake.disk) do assert(not name:find("apps/.openshelf-work/", 1, true)) end
  end,

  scalesToManuallyInstalledCompanionWithInventory = function(t)
    local fake, descriptor, _, trusted = setup(t, false)
    fake.adapter.capabilities.ac.restartApp = false
    local without = fake.client({}, nil, descriptor)
    t.reject("unowned file", fixture.operation(without, "selfUpdate"))
    t.equal(fake.bytes(fixture.lockPath), nil)
    local options = { companionFiles = trusted }
    local result = assert(fixture.operation(fake.client({}, options, descriptor), "selfUpdate"))
    t.equal(result.record.version, "1.1.0")
    t.equal(fake.bytes(root .. "openshelf.lua"), replacement)
    t.equal(fake.bytes(root .. "cache/current.json"), "user cache")
    assert(result.warnings[1]:find("restart manually", 1, true))
    assert(fake.bytes(result.backupPath .. "/backup-index.txt"))
  end,

  checksActualVersionAndRejectsUnusablePayloads = function(t)
    local noVersion = fixture.appManifest():gsub("VERSION=[^\n]+\n", "")
    local cases = {
      { "manifest.ini", fixture.appManifest(), "VERSION does not match the offer" },
      { "manifest.ini", fixture.appManifest("1.1.0+other"), "VERSION does not match the offer" },
      { "manifest.ini", noVersion, "requires a valid [ABOUT] VERSION" },
      { "manifest.ini", fixture.appManifest("1.bad"), "requires a valid [ABOUT] VERSION" },
      { "manifest.ini", fixture.appManifest("1.1.0") .. "[ABOUT]\nVERSION=1.1.0\n", "requires a valid [ABOUT] VERSION" },
      { "openshelf.lua", "function script.windowMain(", "invalid syntax" },
    }
    for _, case in ipairs(cases) do
      local fake, descriptor, files = setup(t, true)
      local backup = "apps/.openshelf-work/self-old/backup-index.txt"
      fake.put(backup, "old backups")
      local originalManifest, originalIni = fake.bytes(fixture.manifestPath), fake.bytes(root .. "manifest.ini")
      files[root .. case[1]] = case[2]
      serve(fake, descriptor, files)
      t.reject(case[3], fixture.operation(fake.client({}, nil, descriptor), "selfUpdate"))
      t.equal(#fake.requests, 1)
      t.equal(fake.bytes(fixture.manifestPath), originalManifest)
      t.equal(fake.bytes(root .. "manifest.ini"), originalIni)
      t.equal(fake.bytes(root .. "openshelf.lua"), "old companion")
      t.equal(fake.bytes(backup), "old backups")
      t.equal(fake.bytes(fixture.lockPath), nil)
      t.equal(fixture.count(fake, "exclusive"), 1)
      t.equal(fixture.count(fake, "write"), 0)
      t.equal(fixture.count(fake, "restartApp"), 0)
    end
  end,

  oldManifestRecordCannotHideAnUpdate = function(t)
    local fake, descriptor, _, trusted = setup(t, true)
    fake.installed({ openshelf = fixture.record("openshelf", trusted, descriptor.version) })
    fake.put(root .. "manifest.ini", "\239\187\191" .. fixture.appManifest():gsub("VERSION=1.0.0", "version = 1.0.0 ; installed"))
    local client = fake.client({}, nil, descriptor)
    local offer, failure = client.selfUpdateOffer()
    assert(offer, failure)
    t.equal(offer.version, descriptor.version)
    local result = assert(fixture.operation(client, "selfUpdate"))
    t.equal(result.status, "self_updated")
    t.equal(fake.bytes(root .. "manifest.ini"), fixture.appManifest(descriptor.version))
    t.reject("already current", client.selfUpdateOffer())
  end,

  incompleteReleaseKeepsRunningFilesAndPreviousBackups = function(t)
    local cases = {
      { "defaults.json", nil, "missing defaults.json" },
      { "lib/engine.lua", nil, "missing " .. root .. "lib/engine.lua" },
      { "lib/icons.lua", nil, "missing " .. root .. "lib/icons.lua" },
      { "lib/ui.lua", "  \n", "empty file" },
      { "icon.png", nil, "missing icon.png" },
      { "defaults.json", "{}", "invalid defaults.json" },
    }
    for _, case in ipairs(cases) do
      local fake, descriptor, files = setup(t, true)
      local existingBackup = "apps/.openshelf-work/self-previous/backup-index.txt"
      fake.put(existingBackup, "previous recovery")
      local previous = fake.bytes(fixture.manifestPath)
      files[root .. case[1]] = case[2]
      if case[2] == nil then
        local inventoryPath = root .. "companion-files.txt"
        files[inventoryPath] = files[inventoryPath]:gsub(root .. case[1] .. "\r?\n", "")
      end
      local zip = fake.zip(files)
      descriptor.size, descriptor.whole_sha256 = #zip, hash.sha256(zip)
      fake.routes[descriptor.download_url].body = zip
      t.reject(case[3], fixture.operation(fake.client({}, nil, descriptor), "selfUpdate"))
      t.equal(fake.bytes(root .. "openshelf.lua"), "old companion")
      t.equal(fake.bytes(root .. "lib/engine.lua"), "old engine")
      t.equal(fake.bytes(fixture.manifestPath), previous)
      t.equal(fake.bytes(existingBackup), "previous recovery")
      t.equal(fake.bytes(fixture.lockPath), nil)
      t.equal(fixture.count(fake, "exclusive"), 1)
      t.equal(fixture.count(fake, "write"), 0)
      t.equal(fixture.count(fake, "restartApp"), 0)
    end
  end,

  lockIsExclusiveAndCancellationReleasesIt = function(t)
    local fake, descriptor = setup(t, true)
    local client, second = fake.client({}, nil, descriptor), fake.client({}, nil, descriptor)
    fake.routes[descriptor.download_url].delay = true
    local responses = 0
    local cancel = client.selfUpdate(function(result, err)
      responses = responses + 1
      t.reject("cancelled", result, err)
    end)
    assert(fake.bytes(fixture.lockPath))
    t.reject("in progress", fixture.operation(client, "selfUpdate"))
    t.reject("lock could not be acquired", fixture.operation(second, "selfUpdate"))
    t.equal(#fake.requests, 1)
    assert(cancel())
    t.equal(fake.bytes(fixture.lockPath), nil)
    fake.release()
    t.equal(responses, 1)
    t.equal(fake.bytes(root .. "openshelf.lua"), "old companion")
    fake.routes[descriptor.download_url].delay = false
    assert(fixture.operation(second, "selfUpdate"))
    t.equal(fake.bytes(fixture.lockPath), nil)
  end,

  killSwitchChangeDuringDownloadPreventsWrites = function(t)
    local fake, descriptor = setup(t, true)
    local client = fake.client({}, nil, descriptor)
    fake.routes[descriptor.download_url].delay = true
    local failure
    client.selfUpdate(function(_, err) failure = err end)
    assert(fake.bytes(fixture.lockPath))
    descriptor.enabled = false
    client.setCatalog(fake.catalog({}, descriptor))
    fake.release()
    t.equal(failure, "self-update is disabled")
    t.equal(fake.bytes(fixture.lockPath), nil)
    t.equal(fake.bytes(root .. "openshelf.lua"), "old companion")
    t.equal(fixture.count(fake, "write"), 0)
    t.equal(fixture.count(fake, "restartApp"), 0)
  end,

  incompleteRollbackKeepsVerifiedBackups = function(t)
    local fake, descriptor = setup(t, true)
    fake.fail = function(action, filename, data)
      return action == "write" and (filename == root .. "manifest.ini"
        or (filename == root .. "openshelf.lua" and data == "old companion"))
    end
    local outcome, failure = fixture.operation(fake.client({}, nil, descriptor), "selfUpdate")
    t.reject("rollback incomplete", outcome, failure)
    assert(failure:find("recovery files kept", 1, true))
    local retained
    for filename, record in pairs(fake.disk) do
      if filename:find("apps/.openshelf-work/self-", 1, true) and filename:find("/backup-", 1, true)
        and record.bytes == "old companion" then retained = true end
    end
    t.equal(retained, true)
    t.equal(fake.bytes(fixture.lockPath), nil)
    t.equal(fixture.count(fake, "restartApp"), 0)
  end,

  integrityStagingAndCommitFailuresPreservePreviousVersion = function(t)
    for _, failure in ipairs({ "size", "sha", "target", "state", "incomplete", "backup", "stage", "write", "manifest" }) do
      local fake, descriptor = setup(t, true)
      local original = fake.bytes(fixture.manifestPath)
      if failure == "size" then descriptor.size = descriptor.size + 1
      elseif failure == "sha" then descriptor.whole_sha256 = string.rep("0", 64)
      elseif failure == "target" or failure == "state" or failure == "incomplete" then
        local filename = failure == "target" and "apps/lua/another/app.lua" or fixture.manifestPath
        local files = { [filename] = "foreign", [root .. "openshelf.lua"] = "new companion", [root .. "manifest.ini"] = "ini" }
        if failure == "incomplete" then files[root .. "manifest.ini"], files[filename] = nil, nil end
        local zip = fake.zip(files)
        descriptor.size, descriptor.whole_sha256 = #zip, hash.sha256(zip)
        fake.routes[descriptor.download_url].body = zip
      elseif failure == "backup" or failure == "stage" then
        local marker = failure == "backup" and "/backup-" or "/new-"
        fake.fail = function(action, path) return action == "exclusive" and path:find(marker, 1, true) end
      else
        local filename = failure == "write" and root .. "manifest.ini" or fixture.manifestPath
        fake.fail = function(action, path) return action == "write" and path == filename end
      end
      local client = fake.client({}, nil, descriptor)
      t.reject(nil, fixture.operation(client, "selfUpdate"))
      t.equal(fake.bytes(root .. "openshelf.lua"), "old companion")
      t.equal(fake.bytes(root .. "lib/new.lua"), nil)
      t.equal(fake.bytes(fixture.manifestPath), original)
      t.equal(fake.bytes(fixture.lockPath), nil)
      t.equal(fixture.count(fake, "restartApp"), 0)
    end
  end,
}
