local json = require("lib/json")

return {
  primarySourceAndMirrorHosts = function(t)
    local defaults = assert(json.decode(t.read("apps/lua/openshelf/defaults.json")))
    local mirrors = assert(json.decode(t.read("contracts/examples/mirrors.json"))).mirrors
    local registry = assert(json.decode(t.read("contracts/examples/registry-source.json")))
    local api = "https://openshelf.acmods.cn/api/v1/"
    t.equal(defaults.defaultRegistry.url, api .. "index.json")
    t.equal(defaults.defaultRegistry.md5Url, api .. "index-md5.json")
    t.equal(defaults.defaultRegistry.mirrorsUrl, api .. "mirrors.json")
    local allowed = {}
    for _, host in ipairs(defaults.defaultRegistry.hostAllowlist) do
      assert(not allowed[host], "duplicate allowlisted host: " .. host)
      allowed[host] = true
    end
    t.equal(#defaults.defaultRegistry.hostAllowlist, #registry.hostAllowlist)
    t.equal(allowed["openshelf.acmods.cn"], true)
    t.equal(allowed["acstuff.club"], true)
    for _, host in ipairs(registry.hostAllowlist) do t.equal(allowed[host], true) end
    t.equal(#defaults.defaultMirrors, #mirrors)
    for i, mirror in ipairs(mirrors) do
      t.equal(allowed[mirror.baseUrl:match("^https://([^/]+)")], true)
      for _, field in ipairs({ "id", "baseUrl", "priority", "region", "enabled", "mode" }) do
        t.equal(defaults.defaultMirrors[i][field], mirror[field])
      end
    end
  end,
}
