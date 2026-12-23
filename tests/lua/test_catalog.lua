local catalog = require("lib/catalog")
local hash = require("lib/hash")
local index = require("lib/index")
local json = require("lib/json")
local fixture = require("fake_network")

local function sync(client, sources)
  local result, err, report
  client.sync(sources, function(value, failure, details) result, err, report = value, failure, details end)
  return result, err, report
end

local function hasEvent(events, status, message)
  for _, event in ipairs(events) do
    if event.status == status and (not message or (event.message or ""):find(message, 1, true)) then return true end
  end
  return false
end

return {
  acceptsCanonicalScope = function(t)
    local body = t.read("contracts/examples/index.json")
    local data = assert(index.decode(body))
    t.equal(#data.apps, 2)
    t.equal(data["$meta"].selfUpdate.enabled, true)
    local meta = assert(index.decodeFingerprint(t.read("contracts/examples/index-md5.json")))
    t.equal(meta.size, #body)
    t.reject("lua_app", index.decode(t.read("contracts/tests/fixtures/index-phase1-non-lua-type.json")))
    t.reject("duplicate app id", index.decode(t.read("contracts/tests/fixtures/index-duplicate-id.json")))
    t.reject("count", index.decode('{"$meta":{"schemaVersion":"1.0.0","source":"https://a.example","generatedAt":"2026-01-01T00:00:00Z","phase":1,"count":1},"apps":[]}'))
  end,

  appshelfMetadataIsAdditiveAndRepoIsConditional = function(t)
    local legacy = assert(index.decode(t.read("contracts/examples/index-1.2.0.json")))
    local direct = assert(index.decode(t.read("contracts/examples/index-1.3.0.json")))
    local old, app = legacy.apps[1], direct.apps[1]
    t.equal(old.packaging, "source_zip")
    t.equal(old.source, nil)
    assert(old.repo)
    t.equal(app.packaging, "appshelf_zip")
    t.equal(app.repo, nil)
    t.equal(app.source, "csp_appshelf")
    t.equal(app.source_url, "https://acstuff.club/app/sample-appshelf")
    t.equal(app.min_csp_build, 3245)
    t.equal(app.strip_outer_dirs, 1)
    local function decode(data)
      return index.decode(assert(json.encode(data)))
    end
    direct["$meta"].schemaVersion = "1.10.0"
    assert(decode(direct))
    for _, field in ipairs({ "source", "source_url", "min_csp_build", "strip_outer_dirs", "packaging" }) do
      local original = old[field]
      old[field] = app[field]
      t.reject("schemaVersion 1.3.0", decode(legacy))
      old[field] = original
    end
    for _, case in ipairs({
      { "repo", "" }, { "source", "github", "repo" }, { "source", nil, "repo" },
      { "packaging", "release_zip", "repo" }, { "source", "other" },
      { "source_url", "http://acstuff.club/app" }, { "min_csp_build", -1 }, { "min_csp_build", 0.5 },
      { "strip_outer_dirs", 2 }, { "strip_outer_dirs", nil }, { "download_url", "http://acstuff.club/app.zip" },
      { "whole_sha256", nil }, { "size", nil },
    }) do
      local field, original = case[1], app[case[1]]
      app[field] = case[2]
      t.reject("invalid " .. (case[3] or field), decode(direct))
      app[field] = original
    end
    app.source, app.repo = "github", "owner/example"
    app.source_url, app.min_csp_build = nil, 0
    t.equal(assert(decode(direct)).apps[1].min_csp_build, 0)
    t.reject("invalid whole_sha256", index.decode(t.read("contracts/tests/fixtures/index-1.3.0-appshelf-missing-sha256.json")))
  end,

  appshelfUrlsMatchContractValidation = function(t)
    local body = t.read("contracts/examples/index-1.3.0.json")
    local cases = assert(json.decode(t.read("contracts/tests/fixtures/index-1.3.0-url-cases.json")))
    for _, case in ipairs(cases) do
      for _, kind in ipairs({ "download", "source" }) do
        local payload = assert(json.decode(body))
        local field = kind .. "_url"
        payload.apps[1][field] = case.url
        local parsed, err = index.decode(assert(json.encode(payload)))
        if case[kind] then assert(parsed, case.url .. ": " .. tostring(err))
        else t.reject("invalid " .. field, parsed, err) end
      end
    end
  end,

  versionGatesIndependentIconFields = function(t)
    local source = fixture.source("primary", 1)
    local app = fixture.app("example")
    local function decode(version)
      local data = fixture.index(source, { app })
      data["$meta"].schemaVersion = version
      return index.decode(assert(json.encode(data)))
    end
    local url = "https://github.com/example/icon.png"
    local digest = string.rep("a", 64)
    for _, fields in ipairs({ {}, { url }, { nil, digest }, { url, digest } }) do
      app.icon_url, app.icon_sha256 = fields[1], fields[2]
      local parsed = assert(decode("1.1.0")).apps[1]
      t.equal(parsed.icon_url, fields[1])
      t.equal(parsed.icon_sha256, fields[2])
      for _, version in ipairs({ "1.0.0", "1.0.9" }) do
        if fields[1] or fields[2] then t.reject("icon fields require", decode(version))
        else assert(decode(version)) end
      end
    end
    app.icon_url = "http://github.com/example/icon.png"
    t.reject("invalid icon_url", decode("1.1.0"))
    app.icon_url, app.icon_sha256 = url, string.rep("A", 64)
    t.reject("invalid icon_sha256", decode("1.1.0"))
    app.icon_sha256 = "abcd"
    t.reject("invalid icon_sha256", decode("1.1.0"))
    app.icon_sha256 = nil
    for _, invalid in ipairs({
      "https://:443/icon.png", "https://icons.example.com:noport/icon.png", "https://icons.example.com/bad%ZZ.png",
      "https://icons.example.com/an icon.png", "https://user@icons.example.com/icon.png",
      "https://[2001:::1]/icon.png", "https://icons.example.com/icon.png\n",
    }) do
      app.icon_url = invalid
      t.reject("invalid icon_url", decode("1.1.0"))
    end
    for _, eligible in ipairs({
      "https://icons.example.com:8443/assets/icon@2x.png?size=256",
      "https://[2001:db8::1]:8443/icon.png",
      "https://api.github.com/icon.png",
    }) do
      app.icon_url = eligible
      t.equal(assert(decode("1.1.0")).apps[1].icon_url, eligible)
    end
  end,

  versionGatesCategoryAndStatisticsWithoutRequiringThem = function(t)
    local source, app = fixture.source("primary", 1), fixture.app("example")
    local function decode(version)
      local value = fixture.index(source, { app })
      value["$meta"].schemaVersion = version or "1.2.0"
      return index.decode(assert(json.encode(value)))
    end
    for _, version in ipairs({ "1.0.0", "1.1.0", "1.2.0" }) do
      local entry = assert(decode(version)).apps[1]
      t.equal(entry.category, nil)
      t.equal(entry.github_stars, nil)
      t.equal(entry.downloads, nil)
    end
    for _, category in ipairs({ "hud", "driving", "telemetry", "vehicle", "camera", "utility" }) do
      app.category = category
      t.equal(assert(decode()).apps[1].category, category)
    end
    for _, category in ipairs({ "HUD", "", "other", 1, false, json.null, { "hud" } }) do
      app.category = category
      t.reject("invalid category", decode())
    end
    app.category = nil
    for _, field in ipairs({ "github_stars", "downloads" }) do
      for _, invalid in ipairs({ -1, 0.5, "0", false, json.null, {} }) do
        app[field] = invalid
        t.reject("invalid " .. field, decode())
      end
      app[field] = 0
      t.equal(assert(decode()).apps[1][field], 0)
      app[field] = 162
      t.equal(assert(decode("1.10.0")).apps[1][field], 162)
      t.reject("require index schemaVersion 1.2.0", decode("1.1.0"))
      app[field] = nil
    end
  end,

  unknownMetaAndAppFieldsAreIgnoredInCatalogAndCache = function(t)
    local source, fake = fixture.source("primary", 1, true), fixture.new()
    local client = catalog.new(fake.adapter)
    local raw = fixture.app("example")
    raw.optionalFutureField, raw._sourceId = { enabled = true }, "pretend-source"
    raw.security.optionalFutureField = { score = 3 }
    raw.security.findings = { "SEC-WARN-001" }
    for _, version in ipairs({ "1.0.9", "1.1.0", "1.21.0" }) do
      local payload = fixture.index(source, { raw })
      payload["$meta"].schemaVersion, payload["$meta"].optionalFutureField = version, true
      payload.optionalFutureField = { true }
      local body = assert(json.encode(payload))
      local fingerprint = fixture.fingerprint(body)
      fingerprint.schemaVersion = version
      fake.routes[source.url] = { body = body }
      fake.routes[source.md5Url] = { body = assert(json.encode(fingerprint)) }
      local result = assert(sync(client, { source }))
      t.equal(result.apps[1].id, raw.id)
      t.equal(result.apps[1]._sourceId, source.id)
      t.equal(result.apps[1].optionalFutureField, nil)
      t.equal(result.apps[1].security.optionalFutureField, nil)
      t.equal(result.apps[1].security.findings[1], "SEC-WARN-001")
      local normalized = result.bySource[source.id].index
      t.equal(normalized.optionalFutureField, nil)
      t.equal(normalized["$meta"].optionalFutureField, nil)
      t.equal(normalized.apps[1]._sourceId, nil)
      t.equal(assert(sync(client, { source })).fromCache, true)
    end
    local function parse()
      return index.decode(assert(json.encode(fixture.index(source, { raw }))))
    end
    raw.security.status = "unknown"
    t.reject("invalid security review", parse())
    raw.security.status, raw.security.findings = "warn", { "bad" }
    t.reject("invalid security review", parse())
    raw.security.findings, raw.security.reviewed_at = {}, nil
    t.reject("invalid security review", parse())
    raw.security.reviewed_at, raw.license = fixture.generatedAt, nil
    t.reject("invalid license", parse())
  end,

  selfUpdateIgnoresUnknownFieldsAndKeepsVersionGate = function(t)
    local source, fake = fixture.source("primary", 1, true), fixture.new()
    local client = catalog.new(fake.adapter)
    local payload = fixture.index(source, { fixture.app("example"), fixture.app("other") })
    local meta = payload["$meta"]
    local descriptor = {
      enabled = false, version = "2.0.0", min_version = "1.0.0", size = 512,
      download_url = "https://github.com/example/openshelf.zip", whole_sha256 = string.rep("0", 64),
      published_at = fixture.generatedAt, futureOption = { true },
    }
    meta.selfUpdate = descriptor
    local function encode() return assert(json.encode(payload)) end
    for _, version in ipairs({ "1.1.0", "1.2.0", "1.50.0" }) do
      meta.schemaVersion = version
      local bytes = encode()
      local fingerprint = fixture.fingerprint(bytes)
      fingerprint.schemaVersion = version
      fake.routes[source.url] = { body = bytes }
      fake.routes[source.md5Url] = { body = assert(json.encode(fingerprint)) }
      local result, err = sync(client, { source })
      assert(result, err)
      t.equal(#result.apps, 2)
      t.equal(result.apps[1].id, "example")
      t.equal(result.apps[2].id, "other")
      local update = result.bySource[source.id].index["$meta"].selfUpdate
      for key, value in pairs(descriptor) do
        if key ~= "futureOption" then t.equal(update[key], value) end
      end
      t.equal(update.futureOption, nil)
      local cached = assert(sync(client, { source }))
      t.equal(cached.fromCache, true)
      t.equal(cached.bySource[source.id].index["$meta"].selfUpdate.futureOption, nil)
    end
    for _, version in ipairs({ "1.0.0", "1.0.9" }) do
      meta.schemaVersion = version
      t.reject("invalid selfUpdate", index.decode(encode()))
    end
    meta.schemaVersion = "1.2.0"
    for _, case in ipairs({
      { "enabled" }, { "enabled", "false" }, { "version" }, { "version", "v2" },
      { "download_url", "http://github.com/example/openshelf.zip" }, { "whole_sha256", "0" },
      { "size", 0 }, { "min_version", "bad" }, { "published_at", "yesterday" },
    }) do
      local key, previous = case[1], descriptor[case[1]]
      descriptor[key] = case[2]
      t.reject("invalid selfUpdate", index.decode(encode()))
      descriptor[key] = previous
    end
    meta.selfUpdate = json.array({ true })
    t.reject("invalid selfUpdate", index.decode(encode()))
  end,

  sourceArchiveMustPinDeclaredRepoAndRef = function(t)
    local app = fixture.app("demo")
    app.packaging, app.tag = "source_zip", "v1.0.0"
    local root = "https://github.com/" .. app.repo
    for _, url in ipairs({
      root .. "/archive/refs/heads/v1.0.0.zip", root .. "/archive/v1.0.0.zip",
      root .. "/archive/refs/tags/v1.0.1.zip", root .. "/archive/refs/tags/v1.0.0.zip?ref=main",
      "https://github.com/other/demo/archive/refs/tags/v1.0.0.zip",
    }) do
      app.download_url = url
      t.reject("must pin", index.validateApp(app))
    end
    app.download_url = root .. "/archive/refs/tags/v1.0.0.zip"
    assert(index.validateApp(app))
    app.tag, app.download_url = "release/v1.0.0", root .. "/archive/refs/tags/release/v1.0.0.zip"
    assert(index.validateApp(app))
    app.tag, app.commit = nil, string.rep("a", 40)
    app.download_url = root .. "/archive/" .. string.rep("b", 40) .. ".zip"
    t.reject("must pin", index.validateApp(app))
    app.download_url = root .. "/archive/" .. app.commit .. ".zip"
    assert(index.validateApp(app))
    app.download_url = "https://codeload.github.com/" .. app.repo .. "/zip/" .. app.commit
    assert(index.validateApp(app))
    app.packaging, app.download_url = "release_zip", fixture.app("demo").download_url
    assert(index.validateApp(app))
  end,

  md5HitAndChange = function(t)
    local fake = fixture.new()
    local client = catalog.new(fake.adapter)
    local source = fixture.source("primary", 1, true)
    local bytes = fixture.serve(fake, source, { fixture.app("demo") })
    local first = assert(sync(client, { source }))
    local filename = assert(catalog.cachePath(source.id))
    t.equal(first.fromCache, false)
    t.equal(first.stale, false)
    t.equal(first.bySource.primary.index.apps[1]._sourceId, nil)
    t.equal(first.apps[1]._sourceId, source.id)
    t.equal(#fake.requests, 2)
    t.equal(fake.requests[1], source.md5Url)
    t.equal(fake.requests[2], source.url)
    t.equal(fake.writes[1], filename)
    t.equal(assert(json.decode(fake.files[filename])).index, bytes)
    fake.requests = {}
    fake.routes[source.url] = { error = "unexpected catalog request" }
    local hit = assert(sync(catalog.new(fake.adapter), { source }))
    t.equal(hit.fromCache, true)
    t.equal(hit.stale, false)
    t.equal(#fake.requests, 1)
    t.equal(fake.requests[1], source.md5Url)
    t.equal(#fake.writes, 1)
    t.equal(hasEvent(hit.diagnostics, "hit"), true)
    fixture.serve(fake, source, { fixture.app("demo", "1.0.1") })
    local changed = assert(sync(client, { source }))
    t.equal(changed.apps[1].version, "1.0.1")
    t.equal(changed.fromCache, false)
    t.equal(fake.requests[3], source.url)
    t.equal(#fake.writes, 2)
    fixture.assertSafe(t, fake)
  end,

  redirectFollowingCspTransportSyncsAndReportsEveryRequest = function(t)
    local fake = fixture.new({ redirectSafe = false, redirectPolicy = "follow", requestOnly = true })
    local source = fixture.source("primary", 1, true)
    source.mirrorsUrl = "https://primary.example/mirrors.json"
    local client = catalog.new(fake.adapter)
    fixture.serve(fake, source, { fixture.app("demo") })
    fake.routes[source.mirrorsUrl] = { body = t.read("contracts/examples/mirrors.json") }

    local result = assert(sync(client, { source }))
    t.equal(result.apps[1].id, "demo")
    t.equal(result.bySource.primary.mirrors[1].id, "ghfast")
    t.equal(table.concat(fake.requests, ","), table.concat({ source.md5Url, source.url, source.mirrorsUrl }, ","))
    local warnings = 0
    for _, event in ipairs(result.diagnostics) do
      if event.status == "redirect_follow" then
        warnings = warnings + 1
        t.equal(event.sourceId, source.id)
        t.equal(event.host, "primary.example")
        t.equal(event.level, "warn")
      end
    end
    t.equal(warnings, #fake.requests)
    t.equal(#result.warnings, warnings)
    fixture.assertSafe(t, fake)
  end,

  rejectsMismatchedBody = function(t)
    local fake = fixture.new()
    local source = fixture.source("primary", 1, true)
    local client = catalog.new(fake.adapter)
    local body = fixture.serve(fake, source, { fixture.app("demo") })
    local fingerprint = fixture.fingerprint(body)
    fingerprint.size = fingerprint.size + 1
    fake.routes[source.md5Url].body = assert(json.encode(fingerprint))
    local result, err, report = sync(client, { source })
    t.reject("all catalog sources failed", result, err)
    t.equal(hasEvent(report.diagnostics, "failed", "size mismatch"), true)
    fingerprint.size, fingerprint.md5 = #body, string.rep("0", 32)
    fake.routes[source.md5Url].body = assert(json.encode(fingerprint))
    result, err, report = sync(client, { source })
    t.reject("all catalog sources failed", result, err)
    t.equal(hasEvent(report.diagnostics, "failed", "md5 mismatch"), true)
    fingerprint.md5, fingerprint.generatedAt = fixture.fingerprint(body).md5, "2026-12-15T00:00:00Z"
    fake.routes[source.md5Url].body = assert(json.encode(fingerprint))
    result, err, report = sync(client, { source })
    t.reject("all catalog sources failed", result, err)
    t.equal(hasEvent(report.diagnostics, "failed", "snapshot metadata mismatch"), true)
    t.equal(#fake.writes, 0)
    fixture.assertSafe(t, fake)
  end,

  corruptedCacheAndChecksumFallback = function(t)
    local fake = fixture.new()
    local source = fixture.source("primary", 1, true)
    local client = catalog.new(fake.adapter)
    fixture.serve(fake, source, { fixture.app("demo") })
    local path = catalog.cachePath(source.id)
    fake.files[path] = "{bad json"
    fake.adapter.checksum.md5 = function() error("fake native failure") end
    local result = assert(sync(client, { source }))
    t.equal(result.fromCache, false)
    t.equal(hasEvent(result.diagnostics, "invalid"), true)
    t.equal(#fake.requests, 2)
    local saved = assert(json.decode(fake.files[path]))
    saved.index = saved.index:gsub('"demo"', '"test"', 1)
    fake.files[path] = assert(json.encode(saved))
    fake.requests = {}
    result = assert(sync(client, { source }))
    t.equal(result.apps[1].id, "demo")
    t.equal(result.fromCache, false)
    t.equal(#fake.requests, 2)
    t.equal(#fake.writes, 2)
    fixture.assertSafe(t, fake)
  end,

  directFetchAndCacheWriteFailure = function(t)
    local fake = fixture.new({ requestOnly = true })
    local source = fixture.source("primary", 10)
    local client = catalog.new(fake.adapter)
    fixture.serve(fake, source, { fixture.app("demo") })
    fake.failWrites = true
    local result = assert(sync(client, { source }))
    t.equal(#fake.requests, 1)
    t.equal(fake.requests[1], source.url)
    t.equal(result.apps[1].id, "demo")
    t.equal(hasEvent(result.diagnostics, "write_error", "atomic cache write failed"), true)
    t.equal(fake.files[catalog.cachePath(source.id)], nil)
    fixture.assertSafe(t, fake)
  end,

  directFetchChecksAvailableResponseIntegrity = function(t)
    local fake = fixture.new()
    local source = fixture.source("primary", 10)
    local client = catalog.new(fake.adapter)
    local body = fixture.serve(fake, source, { fixture.app("demo") })
    fake.routes[source.url] = { response = { status = 200, body = body, headers = { ["Content-Length"] = "3" } } }
    local result, err, report = sync(client, { source })
    t.reject("no usable cache", result, err)
    t.equal(hasEvent(report.diagnostics, "failed", "response size mismatch"), true)

    fake.routes[source.url].response = {
      status = 200, body = body, headers = { ["Content-MD5"] = "AAAAAAAAAAAAAAAAAAAAAA==" },
    }
    result, err, report = sync(client, { source })
    t.reject("no usable cache", result, err)
    t.equal(hasEvent(report.diagnostics, "failed", "response md5 mismatch"), true)

    fake.routes[source.url].response = { status = 200, body = "abc", headers = { ["Content-MD5"] = "kAFQmDzST7DWlj99KOF/cg==" } }
    result, err, report = sync(client, { source })
    t.reject("no usable cache", result, err)
    t.equal(hasEvent(report.diagnostics, "failed", "JSON byte"), true)

    fake.routes[source.url].response = {
      status = 200, body = body, md5 = hash.md5(body),
      headers = { ["Content-Encoding"] = "gzip", ["Content-Length"] = "3" },
    }
    result = assert(sync(client, { source }))
    t.equal(result.apps[1].id, "demo")
    t.equal(#fake.writes, 1)
    fixture.assertSafe(t, fake)
  end,

  sourcePriorityAndFailureIsolation = function(t)
    local fake = fixture.new()
    local client = catalog.new(fake.adapter)
    local high, low = fixture.source("high", 5), fixture.source("low", 30, true)
    local bad, off = fixture.source("bad", 1), fixture.source("off", 2)
    local parse, wrongType = fixture.source("parse", 3), fixture.source("wrong-type", 4)
    local invalid = fixture.source("invalid", 0)
    off.enabled = false
    fake.routes[bad.url] = { status = 503, body = "upstream down" }
    fake.routes[parse.url] = { body = "{" }
    local wrong = fixture.app("demo")
    wrong.type = "track"
    fixture.serve(fake, wrongType, { wrong })
    fixture.serve(fake, high, { fixture.app("demo", "1.0.1") })
    fixture.serve(fake, low, { fixture.app("demo", "2.0.0"), fixture.app("second") })
    local result = assert(sync(client, { low, off, parse, invalid, high, bad, wrongType }))
    t.equal(#result.sources, 2)
    t.equal(#result.apps, 2)
    t.equal(result.apps[1].version, "1.0.1")
    t.equal(result.apps[1]._sourceId, "high")
    t.equal(result.apps[2]._sourceId, "low")
    t.equal(table.concat(fake.requests, ","), table.concat({ bad.url, parse.url, wrongType.url, high.url, low.md5Url, low.url }, ","))
    t.equal(hasEvent(result.diagnostics, "failed", "HTTP 503"), true)
    t.equal(hasEvent(result.diagnostics, "failed", "JSON byte"), true)
    t.equal(hasEvent(result.diagnostics, "failed", "lua_app"), true)
    t.equal(hasEvent(result.diagnostics, "invalid"), true)
    t.equal(hasEvent(result.diagnostics, "disabled"), true)
    t.equal(#fake.writes, 2)
    assert(fake.files[catalog.cachePath("high")] and fake.files[catalog.cachePath("low")])
    fixture.assertSafe(t, fake)
  end,

  mergeFiltersInvalidAppsWithoutClaimingIds = function(t)
    local badApp = fixture.app("demo")
    badApp.type = "track"
    local goodApp = fixture.app("demo")
    local result = catalog.merge({
      { sourceId = "high", apps = { json.null, badApp, { type = "lua_app" } } },
      { sourceId = "low", apps = { goodApp } },
    })
    t.equal(#result, 1)
    t.equal(result[1]._sourceId, "low")
    t.equal(goodApp._sourceId, nil)
  end,

  staleOnlyWhenAllSourcesFail = function(t)
    local fake = fixture.new()
    local client = catalog.new(fake.adapter)
    local high, low = fixture.source("high", 1, true), fixture.source("low", 2)
    fixture.serve(fake, high, { fixture.app("first") })
    fixture.serve(fake, low, { fixture.app("second") })
    assert(sync(client, { high, low }))
    fake.routes[high.md5Url] = { error = "timed out https://high.example/?token=secret" }
    local partial = assert(sync(client, { high, low }))
    t.equal(#partial.sources, 1)
    t.equal(partial.stale, false)
    t.equal(partial.apps[1].id, "second")
    t.equal(hasEvent(partial.diagnostics, "failed", "network timeout"), true)
    t.equal(assert(json.encode(partial.diagnostics)):find("secret", 1, true), nil)

    fake.routes[low.url] = { status = 500, body = "secret" }
    local stale = assert(sync(client, { high, low }))
    t.equal(stale.stale, true)
    t.equal(stale.fromCache, true)
    t.equal(#stale.apps, 2)
    t.equal(stale.bySource.high.stale, true)
    t.equal(hasEvent(stale.diagnostics, "stale"), true)
    fake.files = {}
    t.reject("no usable cache", sync(client, { high, low }))
    fixture.assertSafe(t, fake)
  end,

  changedSourceCannotReuseOldCache = function(t)
    local fake = fixture.new()
    local client = catalog.new(fake.adapter)
    local source = fixture.source("primary", 1)
    fixture.serve(fake, source, { fixture.app("first") })
    assert(sync(client, { source }))
    source.url = source.url .. "?different=1"
    local result, err, report = sync(client, { source })
    t.reject("no usable cache", result, err)
    t.equal(hasEvent(report.diagnostics, "source_changed"), true)
  end,

  cacheOmitsConfiguredUrlTokens = function(t)
    local fake = fixture.new()
    local source = fixture.source("primary", 1)
    local client = catalog.new(fake.adapter)
    local indexData = fixture.index(source, { fixture.app("demo") })
    source.url = source.url .. "?token=private-key"
    source.md5Url = "https://primary.example/index-md5.json?token=private-md5-key"
    local bytes = assert(json.encode(indexData))
    fake.routes[source.url] = { body = bytes }
    fake.routes[source.md5Url] = { body = assert(json.encode(fixture.fingerprint(bytes))) }
    assert(sync(client, { source }))
    local saved = assert(fake.files[catalog.cachePath(source.id)])
    t.equal(saved:find("private-key", 1, true), nil)
    t.equal(saved:find("private-md5-key", 1, true), nil)
    t.equal(assert(json.decode(saved)).index, bytes)
    fixture.assertSafe(t, fake)
  end,

  ignoresExpiredAndCancelledCallbacks = function(t)
    local fake = fixture.new()
    local client = catalog.new(fake.adapter)
    local old, new = fixture.source("old", 1, true), fixture.source("new", 1)
    fixture.serve(fake, old, { fixture.app("old-app") })
    fixture.serve(fake, new, { fixture.app("new-app") })
    fake.routes[old.url].delay = true
    local oldCompletions = 0
    client.sync({ old }, function() oldCompletions = oldCompletions + 1 end)
    t.equal(#fake.pending, 1)
    local latest = assert(sync(client, { new }))
    t.equal(latest.apps[1].id, "new-app")
    fake.release()
    t.equal(oldCompletions, 0)
    t.equal(#fake.writes, 1)
    t.equal(fake.files[catalog.cachePath(old.id)], nil)

    fake.routes[old.md5Url].delay = true
    client.sync({ old }, function() oldCompletions = oldCompletions + 1 end)
    local requests = #fake.requests
    client.cancel()
    fake.release()
    t.equal(#fake.requests, requests)
    t.equal(oldCompletions, 0)
    fixture.assertSafe(t, fake)
  end,
}
