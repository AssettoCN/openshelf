local fixture = require("fake_install")

local id, target = "csp-radar", "apps/lua/csp-radar/"

local function setup()
  local fake = fixture.new()
  fake.put(target .. "MANIFEST.INI", "ini")
  fake.put(target .. "lib/main.lua", "content")
  fake.installed({ [id] = fixture.record(id, { target .. "manifest.ini", target .. "lib/main.lua", target .. "missing.lua" }) })
  return fake, fake.client({})
end

return {
  prefersNativeAndRemovesTrackedResiduals = function(t)
    local fake, client = setup()
    fake.nativeUninstall = function(appId)
      t.equal(appId, id)
      fake.disk[(target .. "manifest.ini"):lower()] = nil
      return true
    end
    local result = assert(fixture.operation(client, "uninstall", id))
    t.equal(result.native, true)
    t.equal(fixture.count(fake, "uninstallApp", id), 1)
    t.equal(fixture.count(fake, "delete", target .. "lib/main.lua"), 1)
    t.equal(fixture.count(fake, "delete", target .. "missing.lua"), 0)
    t.equal(client.snapshot().installed[id], nil)
  end,

  fallbackPreservesUserAndOtherAppFiles = function(t)
    for _, hasNative in ipairs({ true, false }) do
      local fake, client = setup()
      fake.adapter.capabilities.ac.uninstallApp = hasNative
      fake.put(target .. "settings.ini", "user")
      fake.put("apps/lua/csp-flashlight/main.lua", "other app")
      local result = assert(fixture.operation(client, "uninstall", id))
      t.equal(result.native, false)
      t.equal(fixture.count(fake, "uninstallApp"), 0)
      t.equal(fake.bytes(target .. "MANIFEST.INI"), nil)
      t.equal(fake.bytes(target .. "lib/main.lua"), nil)
      t.equal(fake.bytes(target .. "settings.ini"), "user")
      t.equal(fake.bytes("apps/lua/csp-flashlight/main.lua"), "other app")
      t.equal(client.snapshot().installed[id], nil)
      assert(result.warnings[1]:find("declared files only", 1, true))
    end
  end,

  nativeFailureAndManifestFailureBothRestoreOldState = function(t)
    for _, failure in ipairs({ "native", "manifest", "manual-delete" }) do
      local fake, client = setup()
      local original = fake.bytes(fixture.manifestPath)
      if failure == "native" then
        fake.nativeUninstall = function()
          fake.disk[(target .. "manifest.ini"):lower()] = nil
          return false
        end
      elseif failure == "manifest" then
        fake.fail = function(action, path) return action == "write" and path == fixture.manifestPath end
      else
        fake.adapter.capabilities.ac.uninstallApp = false
        fake.fail = function(action, path) return action == "delete" and path == target .. "manifest.ini" end
      end
      t.reject(nil, fixture.operation(client, "uninstall", id))
      t.equal(fake.bytes(fixture.manifestPath), original)
      t.equal(fake.bytes(target .. "manifest.ini"), "ini")
      t.equal(fake.bytes(target .. "lib/main.lua"), "content")
      t.equal(client.snapshot().installed[id].version, "1.0.0")
    end
  end,
}
