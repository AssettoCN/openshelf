local json = require("lib/json")
local net = require("lib/net")
local path = require("lib/path")
local registry = require("lib/registry")
local schema = require("lib/schema")

local mirrors = {}
local payloadFields = { schemaVersion = true, updatedAt = true, mirrors = true }
local mirrorFields = { id = true, name = true, baseUrl = true, priority = true, region = true, enabled = true, mode = true }
local modes = { prefix = true, jsdelivr_gh = true, direct = true }
local githubHosts = {
  ["github.com"] = true,
  ["raw.githubusercontent.com"] = true,
  ["objects.githubusercontent.com"] = true,
  ["codeload.github.com"] = true,
}

function mirrors.validateList(list)
  local size = json.arrayLength(list)
  if not size or size == 0 then return nil, "mirrors must be a non-empty array" end
  local lastPriority, seen, anyEnabled = 0, {}, false
  for i = 1, size do
    local mirror = list[i]
    local ok, err = schema.object(mirror, mirrorFields)
    if not ok then return nil, "mirror " .. i .. ": " .. err end
    if not schema.id(mirror.id, 48) or seen[mirror.id] then return nil, "invalid or duplicate mirror id" end
    if not schema.integer(mirror.priority, 1, 1000) or mirror.priority <= lastPriority then
      return nil, "mirror priority must be strictly ascending"
    end
    if not registry.host(mirror.baseUrl) then return nil, "invalid mirror baseUrl" end
    if mirror.name ~= nil and (not schema.text(mirror.name, 1, 80) or registry.containsBlockedHost(mirror.name)) then
      return nil, "invalid mirror name"
    end
    if mirror.region ~= "CN" and mirror.region ~= "GLOBAL" then return nil, "invalid mirror region" end
    if type(mirror.enabled) ~= "boolean" then return nil, "mirror enabled must be boolean" end
    if mirror.mode ~= nil and not modes[mirror.mode] then return nil, "invalid mirror mode" end
    anyEnabled = anyEnabled or mirror.enabled
    lastPriority, seen[mirror.id] = mirror.priority, true
  end
  if not anyEnabled then return nil, "at least one mirror must be enabled" end
  return true
end

function mirrors.parse(bytes)
  local payload, err = json.decode(bytes)
  if payload == nil then return nil, err end
  local ok
  ok, err = schema.object(payload, payloadFields)
  if not ok then return nil, "mirrors payload: " .. err end
  if payload.schemaVersion ~= nil and not schema.v1(payload.schemaVersion) then return nil, "invalid mirrors schemaVersion" end
  if not schema.dateTime(payload.updatedAt) then return nil, "invalid mirrors updatedAt" end
  ok, err = mirrors.validateList(payload.mirrors)
  if not ok then return nil, err end
  return payload.mirrors
end

local function event(source, mirror, action, status, level, message)
  return {
    sourceId = source.id, mirrorId = mirror and mirror.id, action = action,
    status = status, level = level, message = message,
  }
end

local function eligible(source, list, diagnostics)
  local selected = json.array()
  for _, mirror in ipairs(list) do
    local host, err = registry.allows(source, mirror.baseUrl)
    if not mirror.enabled then
      diagnostics[#diagnostics + 1] = event(source, mirror, "mirror", "disabled", "info")
    elseif not host then
      diagnostics[#diagnostics + 1] = event(source, mirror, "mirror", "disallowed", "warn", err)
    else
      selected[#selected + 1] = mirror
    end
  end
  return selected
end

function mirrors.defaultsFor(source, defaults, diagnostics)
  local ok, err = mirrors.validateList(defaults)
  if not ok then
    if defaults ~= nil then diagnostics[#diagnostics + 1] = event(source, nil, "mirrors", "invalid_defaults", "warn", err) end
    return json.array()
  end
  return eligible(source, defaults, diagnostics)
end

-- Returns an enabled/allowed list and records why the default list was selected.
function mirrors.resolve(adapter, source, defaults, callback)
  local diagnostics = {}
  if not source.mirrorsUrl then
    local selected = mirrors.defaultsFor(source, defaults, diagnostics)
    for _, item in ipairs(diagnostics) do item.time = net.now(adapter) end
    return callback(selected, diagnostics)
  end
  net.get(adapter, source, source.mirrorsUrl, function(body, err)
    local list
    if body then list, err = mirrors.parse(body) end
    local selected
    if list then
      diagnostics[#diagnostics + 1] = event(source, nil, "mirrors", "remote", "info")
      selected = eligible(source, list, diagnostics)
    else
      diagnostics[#diagnostics + 1] = event(source, nil, "mirrors", "fallback", "warn", err)
      selected = mirrors.defaultsFor(source, defaults, diagnostics)
    end
    for _, item in ipairs(diagnostics) do item.time = net.now(adapter) end
    callback(selected, diagnostics)
  end, function(item)
    diagnostics[#diagnostics + 1] = item
  end)
end

local function cdnPath(origin)
  local host, suffix = registry.host(origin)
  if suffix:find("?", 1, true) then return nil end
  local owner, repo, ref, file
  if host == "raw.githubusercontent.com" then
    owner, repo, ref, file = suffix:match("^/([A-Za-z0-9_-]+)/([A-Za-z0-9._-]+)/([a-f0-9]+)/(.+)$")
  elseif host == "github.com" then
    owner, repo, ref, file = suffix:match("^/([A-Za-z0-9_-]+)/([A-Za-z0-9._-]+)/raw/([a-f0-9]+)/(.+)$")
  end
  if not ref or #ref ~= 40 or not path.normalize(repo) or path.normalize(file) ~= file then return nil end
  return owner .. "/" .. repo .. "@" .. ref .. "/" .. file
end

local function rewrite(mirror, origin)
  if mirror.mode == nil or mirror.mode == "direct" then return origin end
  local _, suffix = registry.host(mirror.baseUrl)
  if suffix:find("?", 1, true) then return nil end
  local base = mirror.baseUrl:gsub("/+$", "")
  if mirror.mode == "prefix" then return base .. "/" .. origin end
  if not base:match("/gh$") then return nil end
  local mapped = cdnPath(origin)
  if mapped then return base .. "/" .. mapped end
  return nil
end

function mirrors.candidates(source, appOrUrl, list)
  local candidates, diagnostics = {}, {}
  local ok, err = registry.validate(source)
  if not ok or not source.enabled then return candidates, diagnostics, err or "source is disabled" end
  local origin = type(appOrUrl) == "table" and appOrUrl.download_url or appOrUrl
  local allowedHost
  allowedHost, err = registry.allows(source, origin)
  if not allowedHost then
    diagnostics[1] = event(source, nil, "candidate", "disallowed", "warn", err)
    return candidates, diagnostics, "original URL rejected: " .. err
  end
  if not githubHosts[allowedHost] then
    return { { mirrorId = "direct", host = allowedHost, url = origin, bypassCircuit = true } }, diagnostics
  end
  ok, err = mirrors.validateList(list)
  if not ok then return candidates, diagnostics, err end

  local seen = {}
  for _, mirror in ipairs(eligible(source, list, diagnostics)) do
    local url = rewrite(mirror, origin)
    if not url then
      diagnostics[#diagnostics + 1] = event(source, mirror, "candidate", "unsupported", "info")
    else
      local host
      host, err = registry.allows(source, url)
      if not host then
        diagnostics[#diagnostics + 1] = event(source, mirror, "candidate", "disallowed", "warn", err)
      elseif not seen[url] then
        candidates[#candidates + 1] = { mirrorId = mirror.id, host = host, url = url }
        seen[url] = true
      else
        diagnostics[#diagnostics + 1] = event(source, mirror, "candidate", "duplicate_url", "info")
      end
    end
  end
  if #candidates == 0 then return candidates, diagnostics, "no eligible mirror candidates" end
  return candidates, diagnostics
end

function mirrors.new(adapter, options)
  options = options or {}
  local threshold = options.failureThreshold or 2
  local cooldown = options.cooldownSeconds or 300
  if not schema.integer(threshold, 1) or not schema.integer(cooldown, 1) then
    return nil, "mirror failureThreshold and cooldownSeconds must be positive integers"
  end
  local circuits, client = {}, {}

  function client.fetchWithMirrors(source, appOrUrl, list, callback, request)
    request = request or {}
    local candidates, diagnostics, err = mirrors.candidates(source, appOrUrl, list)
    for _, item in ipairs(diagnostics) do item.time = net.now(adapter) end
    local stopped = false
    local lastFailure
    local function active() return not stopped and (not request.active or request.active()) end
    local function finish(result, failure)
      stopped = true
      callback(result, failure, diagnostics)
    end
    if err then
      finish(nil, err)
      return function() end
    end

    local function record(candidate, outcome, level, message, status)
      net.record(adapter, diagnostics, {
        sourceId = source.id, mirrorId = candidate.mirrorId, host = candidate.host, action = "download",
        status = outcome, level = level, message = message, httpStatus = status,
      })
    end

    local function attempt(start)
      if not active() then return end
      for i = start, #candidates do
        local candidate = candidates[i]
        local key = not candidate.bypassCircuit and (source.id .. "/" .. candidate.mirrorId .. "/" .. candidate.host)
        local circuit, now = key and circuits[key], net.now(adapter)
        if circuit and circuit.untilTime and now and now < circuit.untilTime then
          record(candidate, "cooldown", "info")
        else
          local function receive(body, failure, status)
            if not active() then return end
            local validated
            if body and #body == 0 then failure = "empty response body" end
            if not failure and request.validate then
              local ok
              ok, validated, failure = pcall(request.validate, body)
              if not active() then return end
              if not ok or not validated then
                failure = ok and type(failure) == "string" and failure or "response payload validation failed"
              end
            end
            if not failure then
              if key then circuits[key] = nil end
              record(candidate, "success", "info", nil, status)
              return finish({ body = body, status = status, mirrorId = candidate.mirrorId,
                sourceId = source.id, host = candidate.host, validated = validated })
            end
            lastFailure = failure
            record(candidate, "failed", "warn", failure, status)
            if key then
              local state = circuits[key] or { failures = 0 }
              circuits[key] = state
              state.failures = state.failures + 1
              local failedAt = net.now(adapter)
              if state.failures >= threshold and failedAt then
                state.untilTime = failedAt + cooldown
                record(candidate, "circuit_open", "warn")
              end
            end
            attempt(i + 1)
          end
          if request.onAttempt then request.onAttempt() end
          if not active() then return end
          net.get(adapter, source, candidate.url, function(body, failure, status)
            if not active() then return end
            if request.schedule then
              request.schedule(function() receive(body, failure, status) end)
            else
              receive(body, failure, status)
            end
          end, function(item)
            item.mirrorId = candidate.mirrorId
            net.record(adapter, diagnostics, item)
          end)
          return
        end
      end
      local failure = "all mirror candidates failed or are in cooldown"
      if lastFailure then failure = failure .. ": " .. lastFailure end
      finish(nil, failure)
    end
    attempt(1)
    return function() stopped = true end
  end
  return client
end

return mirrors
