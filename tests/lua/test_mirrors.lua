local archive = require("lib/archive")
local catalog = require("lib/catalog")
local fixture = require("fake_network")
local hash = require("lib/hash")
local json = require("lib/json")
local mirrors = require("lib/mirrors")
local net = require("lib/net")

local function list()
  return json.array({
    { id = "ghfast", baseUrl = "https://ghfast.top///", priority = 10, region = "CN", enabled = true, mode = "prefix" },
    { id = "proxy", baseUrl = "https://gh-proxy.com", priority = 20, region = "CN", enabled = true, mode = "prefix" },
    { id = "cdn", baseUrl = "https://fastly.jsdelivr.net/gh", priority = 30, region = "GLOBAL", enabled = true, mode = "jsdelivr_gh" },
    { id = "direct", baseUrl = "https://github.com", priority = 40, region = "GLOBAL", enabled = true, mode = "direct" },
  })
end

local function payload(values)
  return assert(json.encode({ schemaVersion = "1.0.0", updatedAt = fixture.generatedAt, mirrors = values }))
end

local function event(events, status, id)
  for _, item in ipairs(events) do
    if item.status == status and (not id or item.mirrorId == id) then return item end
  end
end

local function fetch(client, source, url, values, request)
  local result, err, events
  client.fetchWithMirrors(source, url, values, function(body, failure, diagnostics)
    result, err, events = body, failure, diagnostics
  end, request)
  return result, err, events
end

return {
  payloadValidation = function(t)
    local remote = assert(mirrors.parse(t.read("contracts/examples/mirrors.json")))
    t.equal(remote[1].id, "ghfast")
    t.equal(remote[4].mode, "direct")
    local values = list()
    values[2].priority = 10
    t.reject("strictly ascending", mirrors.parse(payload(values)))
    values = list()
    values[2].id = "ghfast"
    t.reject("duplicate", mirrors.parse(payload(values)))
    values = list()
    values[2].baseUrl = "https://gh-proxy.com/https://api.github.com"
    t.reject("baseUrl", mirrors.parse(payload(values)))
    values[2].baseUrl = "https://gh-proxy.com"
    for _, mirror in ipairs(values) do mirror.enabled = false end
    t.reject("must be enabled", mirrors.parse(payload(values)))
    t.reject("updatedAt", mirrors.parse('{"mirrors":[]}'))
  end,

  fetchListAndFallback = function(t)
    local source = fixture.source("primary", 1)
    source.mirrorsUrl = "https://primary.example/mirrors.json"
    local fake = fixture.new()
    local remote = list()
    remote[1].enabled = false
    remote[2].baseUrl = "https://gh-proxy.com.evil"
    fake.routes[source.mirrorsUrl] = { body = payload(remote) }
    local selected, events
    local function capture(values, diagnostics) selected, events = values, diagnostics end
    mirrors.resolve(fake.adapter, source, list(), capture)
    t.equal(#selected, 2)
    t.equal(selected[1].id, "cdn")
    t.equal(selected[2].id, "direct")
    assert(event(events, "disabled", "ghfast"))
    assert(event(events, "disallowed", "proxy"))
    t.equal(assert(event(events, "remote")).time, fake.time)

    fake.routes[source.mirrorsUrl] = { body = "[bad payload]" }
    mirrors.resolve(fake.adapter, source, list(), capture)
    t.equal(#selected, 4)
    assert(event(events, "fallback"))
    fake.routes[source.mirrorsUrl] = { error = "timeout" }
    mirrors.resolve(fake.adapter, source, list(), capture)
    t.equal(assert(event(events, "fallback")).message, "network timeout")
    t.equal(#selected, 4)
    fixture.assertSafe(t, fake)
  end,

  candidatesOnlyUseSafeMappedUrls = function(t)
    local source = fixture.source("primary", 1)
    local release = fixture.app("demo")
    local values = list()
    local candidates, diagnostics = mirrors.candidates(source, release, values)
    t.equal(#candidates, 3)
    t.equal(candidates[1].url, "https://ghfast.top/" .. release.download_url)
    t.equal(candidates[2].url, "https://gh-proxy.com/" .. release.download_url)
    t.equal(candidates[3].url, release.download_url)
    assert(event(diagnostics, "unsupported", "cdn"))

    local sha = string.rep("a", 40)
    local origin = "https://github.com/Owner/Repo/raw/" .. sha .. "/folder/pkg.zip"
    candidates = mirrors.candidates(source, origin, values)
    t.equal(#candidates, 4)
    t.equal(candidates[3].url, "https://fastly.jsdelivr.net/gh/Owner/Repo@" .. sha .. "/folder/pkg.zip")
    candidates, diagnostics = mirrors.candidates(source, "https://github.com/Owner/Repo/raw/main/folder/pkg.zip", values)
    t.equal(#candidates, 3)
    assert(event(diagnostics, "unsupported", "cdn"))
    candidates, diagnostics = mirrors.candidates(source, "https://github.com/Owner/Repo/archive/" .. sha .. ".zip", values)
    t.equal(#candidates, 3)
    assert(event(diagnostics, "unsupported", "cdn"))

    values[1].baseUrl = "https://evilghfast.top/"
    candidates, diagnostics = mirrors.candidates(source, release, values)
    t.equal(#candidates, 2)
    assert(event(diagnostics, "disallowed", "ghfast"))
    candidates, diagnostics = mirrors.candidates(source, "https://github.com/api.github.com/archive", values)
    t.equal(#candidates, 0)
    assert(event(diagnostics, "disallowed"))
    candidates, diagnostics = mirrors.candidates(source, "https://github.com.evil/archive", values)
    t.equal(#candidates, 0)
    assert(event(diagnostics, "disallowed"))
  end,

  githubHostsKeepTheirMirrorRoutes = function(t)
    local source, values = fixture.source("primary", 1), list()
    local sha = string.rep("b", 40)
    for host, suffix in pairs({
      ["raw.githubusercontent.com"] = "/Owner/Repo/" .. sha .. "/main.lua",
      ["objects.githubusercontent.com"] = "/github-release-asset/12/34",
      ["codeload.github.com"] = "/Owner/Repo/zip/" .. sha,
    }) do
      source.hostAllowlist[#source.hostAllowlist + 1] = host
      local origin = "https://" .. host .. suffix
      local candidates = mirrors.candidates(source, origin, values)
      t.equal(candidates[1].url, "https://ghfast.top/" .. origin)
      t.equal(candidates[#candidates].url, origin)
      if host == "raw.githubusercontent.com" then
        t.equal(candidates[3].url, "https://fastly.jsdelivr.net/gh/Owner/Repo@" .. sha .. "/main.lua")
      end
    end
  end,

  otherHostsGoDirectWithoutCircuitCooldown = function(t)
    local source, fake, values = fixture.source("primary", 1), fixture.new(), list()
    source.hostAllowlist[#source.hostAllowlist + 1] = "acstuff.club"
    local client = assert(mirrors.new(fake.adapter, { failureThreshold = 1 }))
    local url = "https://acstuff.club/app/app-loader/sample-appshelf.zip"
    local github = fixture.app("demo").download_url
    local proxy = "https://ghfast.top/" .. github
    fake.routes[proxy] = { status = 503, body = "offline" }
    fake.routes["https://gh-proxy.com/" .. github] = { body = "github archive" }
    local response, err, events = fetch(client, source, github, values)
    t.equal(assert(response, err).mirrorId, "proxy")
    assert(event(events, "circuit_open", "ghfast"))

    fake.requests = {}
    local candidates = mirrors.candidates(source, url, { values[1], values[3] })
    t.equal(#candidates, 1)
    t.equal(candidates[1].url, url)
    t.equal(mirrors.candidates(source, source.url, {})[1].url, source.url)
    t.equal(#mirrors.candidates(source, "https://acstuff.club.evil/app.zip", values), 0)

    fake.routes[url] = { status = 503, body = "offline" }
    for _ = 1, 2 do
      response, err, events = fetch(client, source, url, values)
      t.reject("all mirror candidates failed", response, err)
      assert(event(events, "failed", "direct"))
      t.equal(event(events, "circuit_open"), nil)
      t.equal(event(events, "cooldown"), nil)
    end
    fake.routes[url] = { body = "appshelf archive" }
    response, err, events = fetch(client, source, url, values)
    t.equal(assert(response, err).mirrorId, "direct")
    t.equal(#fake.requests, 3)
    for _, request in ipairs(fake.requests) do t.equal(request, url) end

    fake.requests = {}
    response, err, events = fetch(client, source, github, values)
    t.equal(assert(response, err).mirrorId, "proxy")
    assert(event(events, "cooldown", "ghfast"))
    t.equal(fake.requests[1], "https://gh-proxy.com/" .. github)
  end,

  mirrorFallbackAndCircuitBreaker = function(t)
    local source, fake = fixture.source("primary", 1), fixture.new()
    local client = assert(mirrors.new(fake.adapter))
    local url = "https://github.com/Owner/Repo/releases/download/v1/pkg.zip?key=hide-this"
    local first, second = "https://ghfast.top/" .. url, "https://gh-proxy.com/" .. url
    local values = list()
    fake.routes[first] = { status = 503, body = "secret response" }
    fake.routes[second] = { body = "bytes\0", status = 200 }
    local result, err, diagnostics = fetch(client, source, url, values)
    t.equal(err, nil)
    t.equal(result.body, "bytes\0")
    t.equal(result.mirrorId, "proxy")
    t.equal(fake.requests[1], first)
    t.equal(fake.requests[2], second)
    local failed = assert(event(diagnostics, "failed", "ghfast"))
    t.equal(failed.host, "ghfast.top")
    t.equal(failed.httpStatus, 503)
    t.equal(failed.sourceId, source.id)
    t.equal(failed.time, 1000)
    t.equal(assert(json.encode(diagnostics)):find("hide-this", 1, true), nil)

    result, err, diagnostics = fetch(client, source, url, values)
    assert(result)
    assert(event(diagnostics, "circuit_open", "ghfast"))
    fake.time = 1299
    fake.requests = {}
    result, err, diagnostics = fetch(client, source, url, values)
    assert(result)
    t.equal(#fake.requests, 1)
    t.equal(fake.requests[1], second)
    assert(event(diagnostics, "cooldown", "ghfast"))

    fake.time = 1300
    fake.routes[first] = { body = "recovered" }
    fake.requests = {}
    result, err, diagnostics = fetch(client, source, url, values)
    t.equal(result.body, "recovered")
    t.equal(#fake.requests, 1)
    t.equal(fake.requests[1], first)
    fake.routes[first] = { response = { status = 200, body = true } }
    result, err, diagnostics = fetch(client, source, url, values)
    t.equal(result.mirrorId, "proxy")
    t.equal(assert(event(diagnostics, "failed", "ghfast")).message, "malformed HTTP response body")
    t.equal(event(diagnostics, "circuit_open", "ghfast"), nil)
    fixture.assertSafe(t, fake)
  end,

  successfulHttpMustAlsoPassIntegrity = function(t)
    local source, fake = fixture.source("primary", 1), fixture.new()
    local app = fixture.app("example")
    local good = "PK\3\4test archive"
    app.size, app.whole_sha256 = #good, hash.sha256(good)
    local first = "https://ghfast.top/" .. app.download_url
    local second = "https://gh-proxy.com/" .. app.download_url
    local values = list()
    values[3].enabled, values[4].enabled = false, false
    local client = assert(mirrors.new(fake.adapter))
    local request = { validate = function(body) return archive.verify(fake.adapter, app, body) end }
    fake.routes[first], fake.routes[second] = { status = 503 }, { body = good }
    assert(fetch(client, source, app, values, request))
    fake.routes[first] = { body = "error page" }
    local result, err, diagnostics = fetch(client, source, app, values, request)
    t.equal(err, nil)
    t.equal(result.validated, app.whole_sha256)
    t.equal(result.mirrorId, "proxy")
    t.equal(assert(event(diagnostics, "failed", "ghfast")).httpStatus, 200)
    t.equal(assert(event(diagnostics, "failed", "ghfast")).message, "archive size mismatch")
    assert(event(diagnostics, "circuit_open", "ghfast"))
    fake.time = fake.time + 300
    fake.routes[second] = { body = string.rep("x", #good) }
    result, err, diagnostics = fetch(client, source, app, values, request)
    t.reject("archive SHA-256 mismatch", result, err)
    t.equal(assert(event(diagnostics, "failed", "proxy")).message, "archive SHA-256 mismatch")
    t.equal(event(diagnostics, "success"), nil)
    fixture.assertSafe(t, fake)
  end,

  rejectsBlockedRequestsAndRedirects = function(t)
    local source, fake = fixture.source("primary", 1), fixture.new()
    local client = assert(mirrors.new(fake.adapter, { failureThreshold = 1, cooldownSeconds = 10 }))
    t.reject("original URL rejected", fetch(client, source, "https://api.github.com/a", list()))
    t.equal(#fake.requests, 0)
    local url = fixture.app("demo").download_url
    local values = list()
    values[1].baseUrl = "https://ghfast.top/api.github.com"
    t.reject("baseUrl", fetch(client, source, url, values))
    t.equal(#fake.requests, 0)
    fake.routes["https://ghfast.top/" .. url] = {
      response = { status = 302, headers = { Location = "https://api.github.com/a?secret=1" }, body = "" },
    }
    fake.routes["https://gh-proxy.com/" .. url] = { error = "offline" }
    fake.routes[url] = { response = {} }
    local result, err, diagnostics = fetch(client, source, url, list())
    t.reject("all mirror candidates failed", result, err)
    t.equal(#fake.requests, 3)
    t.equal(assert(event(diagnostics, "failed", "ghfast")).message, "HTTP 302")
    t.equal(event(diagnostics, "redirect_follow"), nil)
    t.equal(assert(json.encode(diagnostics)):find("secret", 1, true), nil)
    fixture.assertSafe(t, fake)
  end,

  unguardedTransportFailsClosed = function(t)
    local source = fixture.source("primary", 1)
    local fake = fixture.new({ redirectSafe = false })
    local client = assert(mirrors.new(fake.adapter))
    local result, err, diagnostics = fetch(client, source, fixture.app("demo"), list())
    t.reject("all mirror candidates failed", result, err)
    t.equal(#fake.requests, 0)
    t.equal(assert(event(diagnostics, "failed", "ghfast")).message, "web redirect policy is unconfigured")
  end,

  followsOnlyWithOptInAndReportsInitialHost = function(t)
    local source = fixture.source("primary", 1)
    local fake = fixture.new({ redirectSafe = false, redirectPolicy = "follow" })
    local client = assert(mirrors.new(fake.adapter))
    for _, url in ipairs({
      "http://github.com/archive", "https://github.com.evil/archive", "https://github.com@evil.com/archive",
      "https://github.com:443/archive", "https://github.com./archive", "https://api.github.com/archive",
      "https://github.com/archive?next=api.github.com",
    }) do
      t.reject("original URL rejected", fetch(client, source, url, list()))
    end
    t.equal(#fake.requests, 0)

    local url = fixture.app("demo").download_url .. "?token=private"
    net.get(fake.adapter, source, url, function(body, err) t.reject("require diagnostics", body, err) end)
    t.equal(#fake.requests, 0)

    fake.routes["https://ghfast.top/" .. url] = { status = 503, body = "failed" }
    fake.routes["https://gh-proxy.com/" .. url] = { status = 200, body = "final archive bytes" }
    local result, err, diagnostics = fetch(client, source, url, list())
    t.equal(err, nil)
    t.equal(result.body, "final archive bytes")
    t.equal(result.mirrorId, "proxy")
    t.equal(#fake.requests, 2)
    t.equal(assert(event(diagnostics, "redirect_follow", "ghfast")).host, "ghfast.top")
    local warning = assert(event(diagnostics, "redirect_follow", "proxy"))
    t.equal(warning.host, "gh-proxy.com")
    t.equal(warning.level, "warn")
    t.equal(warning.message, "transport follows redirects; only the initial URL is validated")
    t.equal(assert(json.encode(diagnostics)):find("private", 1, true), nil)
    fixture.assertSafe(t, fake)
  end,

  catalogAttachesMirrorLists = function(t)
    local source, fake = fixture.source("primary", 1), fixture.new()
    source.mirrorsUrl = "https://primary.example/mirrors.json"
    fixture.serve(fake, source, { fixture.app("demo") })
    fake.routes[source.mirrorsUrl] = { body = "<not-json>" }
    local reader = catalog.new(fake.adapter, { defaultRegistry = source, defaultMirrors = list() })
    local result
    reader.sync(nil, function(value) result = value end)
    t.equal(result.bySource.primary.mirrors[1].id, "ghfast")
    t.equal(fake.requests[2], source.mirrorsUrl)
    t.equal(result.diagnostics[#result.diagnostics].status, "fallback")
    fixture.assertSafe(t, fake)
  end,
}
