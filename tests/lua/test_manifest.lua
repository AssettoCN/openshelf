local json = require("lib/json")
local manifest = require("lib/manifest")

local installedAt = "2024-02-29T12:34:56.25+08:00"

local function record(files)
  return {
    version = "1.2.3-alpha.1+build",
    source = "acmods-official",
    sha256 = string.rep("a", 64),
    installedAt = installedAt,
    files = files or { "apps/lua/demo/main.lua" },
  }
end

return {
  canonicalExample = function(t)
    local model = assert(manifest.deserialize(t.read("contracts/examples/manifest.json")))
    t.equal(model.apps.openshelf.packaging, "release_zip")
    t.equal(model.apps.openshelf.installTarget, "apps/lua/openshelf")
    t.equal(manifest.ownerOf(model, "Apps\\Lua\\OpenShelf\\DEFAULTS.JSON"), "openshelf")
    local encoded = assert(manifest.serialize(model))
    t.equal(manifest.serialize(manifest.deserialize(encoded)), encoded)
    t.reject("relative path", manifest.deserialize(t.read("contracts/tests/fixtures/manifest-path-traversal.json")))
  end,

  emptyModelsAndVersions = function(t)
    local model = assert(manifest.new())
    t.equal(manifest.serialize(model), '{"apps":{},"schemaVersion":"1.0.0"}')
    t.equal(assert(manifest.new("1.10.2")).schemaVersion, "1.10.2")
    t.reject("schemaVersion", manifest.new("2.0.0"))
    t.reject("schemaVersion", manifest.new("1.1.0+meta"))
    t.reject("updatedAt", manifest.new(nil, "2023-02-29T12:34:56Z"))
    t.reject("must be an object", manifest.deserialize('{"schemaVersion":"1.0.0","apps":[]}'))
    t.reject("must be an object", manifest.deserialize("false"))
    t.reject("unknown field", manifest.deserialize('{"schemaVersion":"1.0.0","apps":{},"x":0}'))
  end,

  mutationAndOwnership = function(t)
    local model = assert(manifest.new())
    local app = record({ "apps/lua/demo/Z.lua", "apps\\lua\\demo\\A.lua", "apps/lua/demo/A.lua" })
    assert(manifest.upsert(model, "demo", app, installedAt))
    t.equal(model.updatedAt, installedAt)
    t.equal(table.concat(model.apps.demo.files, ","), "apps/lua/demo/A.lua,apps/lua/demo/Z.lua")
    t.equal(#app.files, 3)
    t.equal(manifest.compareVersion(model, "demo", "1.2.3"), 1)
    t.equal(manifest.compareVersion(model, "demo", "1.2.3-alpha.1+other"), 0)
    t.reject("not installed", manifest.compareVersion(model, "missing", "1.2.3"))
    app.version = "1.2.3"
    t.equal(model.apps.demo.version, "1.2.3-alpha.1+build")
    app.files = { "apps/lua/demo/next.lua" }
    assert(manifest.upsert(model, "demo", app))
    t.equal(manifest.ownerOf(model, "apps/lua/demo/A.lua"), nil)
    t.equal(manifest.ownerOf(model, "apps/lua/demo/NEXT.lua"), "demo")

    local previous = assert(manifest.serialize(model))
    t.reject("already owned", manifest.upsert(model, "demo2", record({ "APPS/lua/demo/Next.lua" })))
    t.reject("collision", manifest.upsert(model, "demo", record({ "x/A.lua", "x/a.lua" })))
    t.reject("updatedAt", manifest.remove(model, "demo", "now"))
    t.equal(manifest.serialize(model), previous)
    assert(manifest.remove(model, "demo", "2024-03-01T00:00:00Z"))
    assert(manifest.remove(model, "demo"))
    t.equal(json.kind(model.apps), "object")
    t.equal(manifest.ownerOf(model, "apps/lua/demo/next.lua"), nil)
  end,

  rejectsInvalidRecords = function(t)
    local model = assert(manifest.new())
    local app = record()
    t.reject("invalid app id", manifest.upsert(model, "A", app))
    t.reject("invalid app id", manifest.upsert(model, "a", app))
    local invalid = {
      version = "v1.0.0", source = string.rep("中", 129), packaging = "zip",
      installTarget = "apps/lua/../demo", sha256 = string.rep("A", 64),
      installedAt = "2024-04-31T00:00:00Z", files = json.array(),
    }
    for name, value in pairs(invalid) do
      app = record()
      app[name] = value
      t.reject(name, manifest.upsert(model, "demo", app))
    end
    app = record()
    app.source = string.rep("中", 128)
    app.installedAt = "2000-02-29t00:00:00z"
    assert(manifest.upsert(model, "demo", app))
    model.apps.demo.files = { "apps\\lua\\demo\\main.lua" }
    t.reject("safe relative path", manifest.serialize(model))
    model.apps.demo.files = { "apps/lua/demo/main.lua", "apps/lua/demo/main.lua" }
    t.reject("path collision", manifest.serialize(model))
  end,

  injectedStorage = function(t)
    local model = assert(manifest.new())
    assert(manifest.upsert(model, "demo", record()))
    local disk, writes, fail = {}, 0, false
    local storage = {
      writeAtomic = function(name, bytes)
        writes = writes + 1
        if fail then return nil, "replace failed" end
        disk[name] = bytes
        return true
      end,
      read = function(name) return disk[name], "missing file" end,
    }
    t.reject("missing file", manifest.loadManifest(storage, "manifest.json"))
    assert(manifest.saveManifest(storage, "manifest.json", model))
    local before = disk["manifest.json"]
    t.equal(manifest.serialize(manifest.loadManifest(storage, "manifest.json")), before)
    t.equal(writes, 1)
    t.reject("schemaVersion", manifest.saveManifest(storage, "manifest.json", { apps = {} }))
    t.equal(writes, 1)
    assert(manifest.remove(model, "demo"))
    fail = true
    t.reject("replace failed", manifest.saveManifest(storage, "manifest.json", model))
    t.equal(disk["manifest.json"], before)
    t.reject("writeAtomic", manifest.saveManifest({ save = storage.writeAtomic }, "manifest.json", model))
    t.reject("read", manifest.loadManifest({}, "manifest.json"))
    t.reject("fault", manifest.loadManifest({ read = function() error("fault") end }, "manifest.json"))
    disk["manifest.json"] = "["
    t.reject("JSON byte", manifest.loadManifest(storage, "manifest.json"))
  end,
}
