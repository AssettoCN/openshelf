local json = require("lib/json")
local hash = require("lib/hash")
local runtime = require("lib/runtime")

local fixtures = { generatedAt = "2026-12-14T00:00:00Z" }

function fixtures.new(options)
  options = options or {}
  local fake = { routes = {}, requests = {}, files = {}, writes = {}, pending = {}, time = 1000 }
  local function get(url, callback)
    fake.requests[#fake.requests + 1] = url
    assert(not url:lower():find("api.github.com", 1, true), "forbidden request reached fake transport")
    local route = fake.routes[url] or { error = "route unavailable" }
    local function finish()
      callback(route.error, route.response or { status = route.status or 200, body = route.body })
    end
    if route.delay then fake.pending[#fake.pending + 1] = finish else finish() end
  end
  fake.release = function(number)
    local callback = assert(table.remove(fake.pending, number or 1))
    callback()
  end
  local transport = { redirectSafe = options.redirectSafe ~= false }
  if options.requestOnly then
    transport.request = function(method, url, callback)
      assert(method == "GET")
      get(url, callback)
    end
  else
    transport.get = get
  end
  fake.adapter = runtime.new({
    web = transport,
    clock = { now = function() return fake.time end },
    storage = {
      read = function(filename) return fake.files[filename] end,
      writeAtomic = function(filename, bytes)
        fake.writes[#fake.writes + 1] = filename
        if fake.failWrites then return nil, "fake disk failure" end
        fake.files[filename] = bytes
        return true
      end,
    },
  }, { redirectPolicy = options.redirectPolicy })
  return fake
end

function fixtures.source(id, priority, withMd5)
  local root = "https://" .. id .. ".example"
  return {
    id = id, priority = priority, enabled = true, url = root .. "/index.json",
    md5Url = withMd5 and (root .. "/index-md5.json") or nil,
    hostAllowlist = { id .. ".example", "github.com", "ghfast.top", "gh-proxy.com", "fastly.jsdelivr.net" },
  }
end

function fixtures.app(id, version)
  return {
    id = id, version = version or "1.0.0", name = id, type = "lua_app", install_target = "apps/lua/" .. id,
    packaging = "release_zip", repo = "Example/" .. id,
    download_url = "https://github.com/Example/" .. id .. "/releases/download/v1/app.zip",
    whole_sha256 = string.rep("a", 64), size = 512, license = "MIT",
    security = { status = "pass", rules_version = "1.0.0", reviewed_at = fixtures.generatedAt },
  }
end

function fixtures.index(source, apps)
  return json.object({
    ["$meta"] = { schemaVersion = "1.1.0", generatedAt = fixtures.generatedAt, source = source.url, phase = 1, count = #apps },
    apps = json.array(apps),
  })
end

function fixtures.fingerprint(body)
  return { md5 = hash.md5(body), size = #body, schemaVersion = "1.1.0", generatedAt = fixtures.generatedAt }
end

function fixtures.serve(fake, source, apps)
  local bytes = assert(json.encode(fixtures.index(source, apps)))
  fake.routes[source.url] = { body = bytes }
  if source.md5Url then fake.routes[source.md5Url] = { body = assert(json.encode(fixtures.fingerprint(bytes))) } end
  return bytes
end

function fixtures.assertSafe(t, fake)
  for _, url in ipairs(fake.requests) do t.equal(url:lower():find("api.github.com", 1, true), nil) end
end

return fixtures
