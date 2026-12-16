local engine = require("lib/engine")
local hash = require("lib/hash")
local manifest = require("lib/manifest")
local network = require("fake_network")

local fixture = {
  target = "apps/lua/openshelf",
  manifestPath = "apps/lua/openshelf/manifest.json",
  lockPath = "apps/.openshelf-work/self-update.lock",
  now = "2026-12-15T00:00:00Z",
}

function fixture.new()
  local fake, serial = network.new(), 0
  fake.disk, fake.dirs, fake.zips, fake.events, fake.running = {}, {}, {}, {}, {}
  local fs = {}
  local function event(action, filename, bytes)
    fake.events[#fake.events + 1] = { action = action, path = filename, bytes = bytes }
    return fake.fail and fake.fail(action, filename, bytes)
  end
  local function dirs(filename)
    local parent = filename and filename:match("^(.*)/[^/]+$")
    while parent do
      fake.dirs[parent:lower()] = parent
      parent = parent:match("^(.*)/[^/]+$")
    end
  end
  function fake.put(filename, bytes)
    dirs(filename)
    fake.disk[filename:lower()] = { name = filename, bytes = bytes }
  end
  function fake.bytes(filename)
    local file = fake.disk[filename:lower()]
    return file and file.bytes
  end
  function fs.read(filename)
    if fake.fail and fake.fail("read", filename) then return nil, "injected read failure" end
    if fake.dirs[filename:lower()] then return nil, "expected a file" end
    return fake.bytes(filename)
  end
  function fs.createFileDir(filename)
    if event("mkdir", filename) then return nil, "injected mkdir failure" end
    dirs(filename)
    return true
  end
  function fs.writeAtomic(filename, bytes)
    if event("write", filename, bytes) then return nil, "injected write failure" end
    fake.put(filename, bytes)
    return true
  end
  function fs.createExclusive(filename, bytes)
    if event("exclusive", filename, bytes) then return nil, "injected exclusive-create failure" end
    if fake.disk[filename:lower()] then return nil, "locked" end
    fake.put(filename, bytes)
    return true
  end
  function fs.delete(filename)
    if event("delete", filename) then return nil, "injected delete failure" end
    fake.disk[filename:lower()] = nil
    return true
  end
  function fs.scanDir(directory)
    local prefix, result = directory:lower() .. "/", {}
    local function collect(name, isDirectory)
      local lower = name:lower()
      if lower:sub(1, #prefix) ~= prefix then return end
      local leaf = name:sub(#prefix + 1)
      if leaf:find("/", 1, true) then return end
      result[#result + 1] = { name = leaf, isDirectory = isDirectory, isReparsePoint = false }
    end
    for _, name in pairs(fake.dirs) do collect(name, true) end
    for _, file in pairs(fake.disk) do collect(file.name, false) end
    return result
  end
  function fs.scanZip(body)
    local zip = fake.zips[body]
    return zip and zip.entries
  end
  function fs.loadFromZip(body, entry)
    local zip = fake.zips[body]
    return zip and zip.files[entry]
  end
  function fake.zip(files, entries)
    serial = serial + 1
    local body = "PK\3\4fixture-" .. string.format("%04d", serial)
    if not entries then
      entries = {}
      for name in pairs(files) do entries[#entries + 1] = name end
      table.sort(entries)
    end
    fake.zips[body] = { files = files, entries = entries }
    return body
  end

  fake.adapter.fs = fs
  fake.adapter.appDir = fixture.target
  fake.adapter.clock.nowRFC3339 = function() return fixture.now end
  local rawCall = fake.adapter.call
  local capabilities = fake.adapter.capabilities.ac
  capabilities.noticeNewApp, capabilities.restartApp, capabilities.isLuaAppRunning = true, true, true
  capabilities.pauseFilesWatching, capabilities.uninstallApp = true, true
  fake.adapter.call = function(group, name, ...)
    if group ~= "ac" then return rawCall(group, name, ...) end
    local value = ...
    if name == "isLuaAppRunning" then return fake.running[value] == true end
    event(name, value)
    if name == "uninstallApp" then
      if fake.nativeUninstall then return fake.nativeUninstall(value) end
      local prefix = "apps/lua/" .. value:lower() .. "/"
      for key in pairs(fake.disk) do
        if key:sub(1, #prefix) == prefix then fake.disk[key] = nil end
      end
      return true
    end
    if name == "noticeNewApp" then return true end
  end

  fake.source = network.source("primary", 1)
  fake.mirrors = { { id = "direct", baseUrl = "https://github.com", priority = 10, region = "GLOBAL",
    enabled = true, mode = "direct" } }

  function fake.serveArchive(app, body, optionalHash)
    app.size = #body
    if not optionalHash then app.whole_sha256 = hash.sha256(body) else app.whole_sha256 = nil end
    fake.routes[app.download_url] = { body = body }
    return app
  end

  function fake.catalog(apps, descriptor, version)
    local route = { sourceId = fake.source.id, source = fake.source, mirrors = fake.mirrors,
      index = network.index(fake.source, apps) }
    route.index["$meta"].selfUpdate = descriptor
    route.index["$meta"].schemaVersion = version or "1.1.0"
    return { apps = apps, sources = { route }, bySource = { [fake.source.id] = route } }
  end

  function fake.client(apps, options, descriptor, version)
    local client = assert(engine.new(fake.adapter, { manifestPath = "manifest.json", defaultRegistry = fake.source }, options))
    client.setCatalog(fake.catalog(apps, descriptor, version))
    return client
  end

  function fake.installed(records)
    local state = assert(manifest.new())
    for id, record in pairs(records) do assert(manifest.upsert(state, id, record)) end
    fake.put(fixture.manifestPath, assert(manifest.serialize(state)))
  end

  return fake
end

function fixture.app(id, version)
  local app = network.app(id, version)
  app._sourceId = "primary"
  return app
end

function fixture.appManifest(version)
  return "[ABOUT]\nNAME=Test app\nVERSION=" .. (version or "1.0.0") .. "\n[WINDOW_...]\nFUNCTION_MAIN=windowMain\n"
end

function fixture.runnable(app, files)
  local target = app.install_target .. "/"
  local folder = app.install_target:match("([^/]+)$")
  files[target .. "manifest.ini"] = files[target .. "manifest.ini"] or fixture.appManifest(app.version)
  files[target .. folder .. ".lua"] = files[target .. folder .. ".lua"] or "function script.windowMain() end"
  return files
end

function fixture.record(id, files, version, target)
  return { version = version or "1.0.0", source = "primary", packaging = "release_zip", installedAt = fixture.now,
    installTarget = target or ("apps/lua/" .. id), sha256 = string.rep("a", 64), files = files }
end

function fixture.operation(client, name, arg)
  local result, err, details
  local function done(value, failure, report) result, err, details = value, failure, report end
  if arg == nil then client[name](done) else client[name](arg, done) end
  return result, err, details
end

function fixture.count(fake, action, filename)
  local count = 0
  for _, event in ipairs(fake.events) do
    if event.action == action and (filename == nil or event.path == filename) then count = count + 1 end
  end
  return count
end

return fixture
