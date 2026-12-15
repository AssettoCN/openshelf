local fixture = require("fake_install")
local hash = require("lib/hash")

local root = fixture.target .. "/"

local function setup(tracked)
  local fake = fixture.new()
  fake.put(root .. "openshelf.lua", "old companion")
  fake.put(root .. "manifest.ini", "[ABOUT]\nVERSION=1.0.0\n")
  fake.put(root .. "cache/current.json", "user cache")
  if tracked then
    fake.installed({ openshelf = fixture.record("openshelf", { root .. "openshelf.lua", root .. "manifest.ini" }) })
  end
  local zip = fake.zip({
    [root .. "openshelf.lua"] = "new companion", [root .. "manifest.ini"] = "[ABOUT]\nVERSION=1.1.0\n",
    [root .. "lib/new.lua"] = "new library",
  })
  local descriptor = { enabled = true, min_version = "1.0.0", version = "1.1.0", size = #zip,
    whole_sha256 = hash.sha256(zip), download_url = "https://github.com/AssettoCN/openshelf/releases/download/v1.1.0/openshelf.zip" }
  fake.routes[descriptor.download_url] = { body = zip }
  return fake, descriptor
end

return {
  descriptorGatesAndTrust = function(t)
    local fake, descriptor = setup(true)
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
    local fake, descriptor = setup(true)
    local client = fake.client({}, nil, descriptor)
    local result = assert(fixture.operation(client, "selfUpdate"))
    t.equal(result.status, "self_updated")
    t.equal(result.record.sha256, descriptor.whole_sha256)
    t.equal(result.record.version, "1.1.0")
    t.equal(fake.bytes(root .. "openshelf.lua"), "new companion")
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
    for name in pairs(fake.disk) do assert(not name:find("apps/.openshelf-work/", 1, true)) end
  end,

  scalesToManuallyInstalledCompanionWithInventory = function(t)
    local fake, descriptor = setup(false)
    fake.adapter.capabilities.ac.restartApp = false
    local without = fake.client({}, nil, descriptor)
    t.reject("unowned file", fixture.operation(without, "selfUpdate"))
    t.equal(fake.bytes(fixture.lockPath), nil)
    local options = { companionFiles = { root .. "openshelf.lua", root .. "manifest.ini" } }
    local result = assert(fixture.operation(fake.client({}, options, descriptor), "selfUpdate"))
    t.equal(result.record.version, "1.1.0")
    t.equal(fake.bytes(root .. "openshelf.lua"), "new companion")
    t.equal(fake.bytes(root .. "cache/current.json"), "user cache")
    assert(result.warnings[1]:find("restart manually", 1, true))
  end,

  lockIsExclusiveAndCancellationReleasesIt = function(t)
    local fake, descriptor = setup(true)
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
    local fake, descriptor = setup(true)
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
    local fake, descriptor = setup(true)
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
      local fake, descriptor = setup(true)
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
