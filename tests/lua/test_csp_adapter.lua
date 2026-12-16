local csp = require("lib/csp_adapter")
local net = require("lib/net")
local fixture = require("fake_install")
local network = require("fake_network")

local function environment()
  local fake = fixture.new()
  local operations, reparse = {}, {}
  local function relative(filename)
    return assert(filename:match("^C:/AC/(.*)$"), "outside fake AC root")
  end
  local io = {
    load = function(filename) return fake.adapter.fs.read(relative(filename)) end,
    save = function(filename, data) return fake.adapter.fs.writeAtomic(relative(filename), data) end,
    move = function(from, to, replace)
      local source, destination = relative(from), relative(to)
      operations[#operations + 1] = { from = source, to = destination, replace = replace }
      if not replace and fake.bytes(destination) ~= nil then return false end
      local bytes = fake.bytes(source)
      if not bytes then return false end
      fake.put(destination, bytes)
      fake.adapter.fs.delete(source)
      return true
    end,
    deleteFile = function(filename) return fake.adapter.fs.delete(relative(filename)) end,
    createFileDir = function(filename) return fake.adapter.fs.createFileDir(relative(filename)) end,
    dirExists = function(filename) return fake.dirs[relative(filename):lower()] ~= nil end,
    getAttributes = function(filename)
      local name = relative(filename):lower()
      local directory = fake.dirs[name] ~= nil
      return { exists = directory or fake.disk[name] ~= nil or reparse[name] == true,
        isDirectory = directory, isReparsePoint = reparse[name] == true }
    end,
    scanDir = function(filename, _, callback)
      for _, item in ipairs(fake.adapter.fs.scanDir(relative(filename))) do callback(item.name, item) end
    end,
    scanZip = fake.adapter.fs.scanZip,
    loadFromZip = fake.adapter.fs.loadFromZip,
  }
  local env = {
    io = io, clock = { now = function() return 1234 end, nowRFC3339 = function() return fixture.now end },
    ac = { FolderID = { Root = 42 }, getFolder = function(id) if id == 42 then return "C:\\AC\\" end end,
      getPatchVersionCode = function() return 4302 end },
    web = { get = function(_, respond) respond(nil, { status = 200, body = "response" }) end },
  }
  return env, fake, operations, reparse
end

return {
  publicIoUsesSameDirectoryMoveAndAppStorage = function(t)
    local env, fake, calls = environment()
    local adapter = assert(csp.new(env))
    local fs = adapter.fs
    t.equal(adapter.csp.status, "supported")
    t.equal(fs.getRoot(), "C:/AC/")
    t.equal(adapter.capabilities.fs.delete, true)
    t.equal(adapter.capabilities.fs.createExclusive, true)
    assert(adapter.storage.writeAtomic("cache/local.json", "a\0b"))
    t.equal(fake.bytes("apps/lua/openshelf/cache/local.json"), "a\0b")
    t.equal(adapter.storage.read("cache/local.json"), "a\0b")
    t.equal(calls[1].replace, true)
    assert(calls[1].from:find("apps/lua/openshelf/cache/.openshelf-", 1, true) == 1)
    assert(fs.dirExists("apps/lua/openshelf/cache"))
    t.equal(fs.scanDir("apps/lua/openshelf/cache")[1].name, "local.json")
    fake.put("apps/lua/example/icon.png", "image")
    t.equal(fs.imagePath("apps/lua/example/icon.png"), "C:/AC/apps/lua/example/icon.png")
    t.reject("regular image file", fs.imagePath("apps/lua/example/missing.png"))
    assert(fs.createExclusive("apps/.openshelf-work/lock", "owner"))
    t.equal(calls[2].replace, false)
    t.reject("already exists", fs.createExclusive("apps/.openshelf-work/lock", "other"))
    t.equal(fs.read("apps/.openshelf-work/lock"), "owner")
    assert(fs.delete("apps/.openshelf-work/lock"))
    t.equal(fs.read("apps/.openshelf-work/lock"), nil)
    t.reject("unsafe app storage path", adapter.storage.writeAtomic("../file.ini", "escape"))
  end,

  zipApisAndCspRedirectPolicy = function(t)
    local env, fake = environment()
    local requests = 0
    local get = env.web.get
    env.web.get = function(url, respond)
      requests = requests + 1
      get(url, respond)
    end
    local adapter = assert(csp.new(env))
    local body = fake.zip({ ["bundle/main.lua"] = "archive data" })
    t.equal(adapter.fs.scanZip(body)[1], "bundle/main.lua")
    t.equal(adapter.fs.loadFromZip(body, "bundle/main.lua"), "archive data")
    t.reject("ZIP bytes", adapter.fs.loadFromZip("C:/outside.zip", "x"))
    t.equal(adapter.capabilities.web.followsRedirects, false)
    t.equal(adapter.capabilities.web.redirectSafe, false)
    local source = network.source("primary", 1)
    net.get(adapter, source, source.url, function(bytes, err) t.reject("redirect policy", bytes, err) end)
    t.equal(requests, 0)
    env.web.redirectSafe = true
    adapter = assert(csp.new(env))
    t.equal(adapter.capabilities.web.redirectSafe, true)
    net.get(adapter, source, source.url, function(bytes) t.equal(bytes, "response") end)
    t.equal(requests, 1)
    env.web.get = function(_, respond)
      requests = requests + 1
      respond(nil, { status = 302, headers = { location = "https://api.github.com/example" } })
    end
    adapter = assert(csp.new(env))
    net.get(adapter, source, source.url, function(bytes, err) t.reject("HTTP 302", bytes, err) end)
    t.equal(requests, 2)
  end,

  missingCapabilitiesAndReparsePointsRefuseSafely = function(t)
    local env, fake, _, reparse = environment()
    fake.put("apps/lua/other/link/settings.ini", "original data")
    reparse["apps/lua/other/link"] = true
    local adapter = assert(csp.new(env))
    t.reject("reparse point", adapter.fs.writeAtomic("apps/lua/other/link/settings.ini", "would escape"))
    t.reject("reparse point", adapter.fs.delete("apps/lua/other/link/settings.ini"))
    t.reject("reparse point", adapter.fs.imagePath("apps/lua/other/link/icon.png"))
    t.equal(fake.bytes("apps/lua/other/link/settings.ini"), "original data")
    env.io.scanZip, env.io.loadFromZip, env.io.save, env.io.createFileDir, env.io.deleteFile = nil, nil, nil, nil, nil
    adapter = assert(csp.new(env))
    t.equal(adapter.capabilities.fs.scanZip, false)
    t.equal(adapter.capabilities.fs.writeAtomic, false)
    t.equal(adapter.capabilities.fs.delete, false)
    t.equal(adapter.capabilities.ac.uninstallApp, false)
    t.equal(adapter.capabilities.ac.noticeNewApp, false)
    t.equal(adapter.capabilities.ac.restartApp, false)
    t.reject("scanZip", adapter.fs.scanZip("PK\3\4abc"))
    t.reject("loadFromZip", adapter.fs.loadFromZip("PK\3\4abc", "test.lua"))
    t.reject("io.save", adapter.fs.writeAtomic("test.lua", "a"))
    t.reject("createFileDir", adapter.fs.createFileDir("sub/test.lua"))
    t.reject("deleteFile", adapter.fs.delete("test.lua"))
    t.reject("root is unavailable", assert(csp.new({})).fs.getRoot())
  end,
}
