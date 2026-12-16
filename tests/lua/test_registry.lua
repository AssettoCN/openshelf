local registry = require("lib/registry")
local fixture = require("fake_network")

return {
  exactHosts = function(t)
    local source = fixture.source("primary", 10, true)
    t.equal(registry.allows(source, "https://GHFAST.TOP/https://github.com/demo/file?abc=123"), "ghfast.top")
    t.equal(registry.allows(source, "https://github.com"), "github.com")
    for _, url in ipairs({
      "https://evilghfast.top/x", "https://ghfast.top.evil/x", "https://sub.ghfast.top/x",
      "https://ghfast.top@evil.com/x", "https://evil.com@ghfast.top/x", "https://ghfast.top./x",
      "https://ghfast.top:443/x", "https://ghfast.top:8443/x", "https://ghfast.top\\@evil.com",
      "https://ghfast.top/%ZZ", "https:///ghfast.top", "/ghfast.top", "https://ghfast.top/a b",
      "http://ghfast.top/x", "https://API.GITHUB.COM/x", "https://ghfast.top/path/api.github.com",
      "https://ghfast.top/path?redirect=api.github%2ecom", "https://%61pi.github.com/path",
      "https://ghfast.top/path?redirect=%2561pi.github%252ecom", "https://ghfast.top/\0evil",
    }) do
      t.reject(nil, registry.allows(source, url))
    end
  end,

  validatesEverySourceField = function(t)
    local source = fixture.source("primary", 10, true)
    source.mirrorsUrl = "https://PRIMARY.EXAMPLE/mirrors.json"
    assert(registry.validate(source))
    local invalid = {
      id = "A1", name = "registry api.github.com name", url = "https://evildomain.example/index",
      md5Url = "https://ghfast.top.evil/index-md5", mirrorsUrl = "https://ghfast.top/path/api.github.com",
      enabled = 1, priority = 1001, hostAllowlist = { "primary.example", "api.github.com" },
    }
    for key, value in pairs(invalid) do
      local original = source[key]
      source[key] = value
      t.reject(key == "hostAllowlist" and "hostAllowlist" or nil, registry.validate(source))
      source[key] = original
    end
    source.hostAllowlist = { "primary.example", "primary.example" }
    t.reject("duplicate", registry.validate(source))
    source.hostAllowlist = { "PRIMARY.EXAMPLE" }
    t.reject("hostAllowlist", registry.validate(source))
    source.hostAllowlist = {}
    t.reject("non-empty", registry.validate(source))
    source.hostAllowlist = { "primary.example" }
    source.unknown = true
    t.reject("unknown field", registry.validate(source))
  end,

  defaultsAndOrderedSources = function(t)
    local defaults = assert(registry.decodeDefaults(t.read("apps/lua/openshelf/defaults.json")))
    t.equal(defaults.defaultRegistry.id, "acmods-official")
    t.equal(#defaults.defaultMirrors, 4)
    t.reject("defaultRegistry", registry.decodeDefaults('{"defaultRegistry":5,"defaultMirrors":[]}'))
    local high, low = fixture.source("high", 1), fixture.source("low", 2)
    local duplicate = fixture.source("high", 100)
    local off, invalid = fixture.source("off", 10), fixture.source("bad", 0)
    off.enabled = false
    local selected, diagnostics = registry.select({ low, off, invalid, high, duplicate })
    t.equal(#selected, 2)
    t.equal(selected[1].id, "high")
    t.equal(selected[2].id, "low")
    t.equal(diagnostics[1].status, "disabled")
    t.equal(diagnostics[2].status, "invalid")
    t.equal(diagnostics[3].status, "duplicate")
    high.hostAllowlist[1] = "changed.example"
    t.equal(selected[1].hostAllowlist[1], "high.example")
  end,
}
