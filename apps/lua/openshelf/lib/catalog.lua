local hash = require("lib/hash")
local index = require("lib/index")
local json = require("lib/json")
local mirrors = require("lib/mirrors")
local net = require("lib/net")
local registry = require("lib/registry")
local schema = require("lib/schema")

local catalog = {}
local cacheFields = {
  sourceKey = true, md5 = true, size = true, generatedAt = true, schemaVersion = true, index = true,
}
local base64Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

function catalog.cachePath(sourceId)
  if not schema.id(sourceId, 48) then return nil, "invalid cache source id" end
  return "cache/" .. sourceId .. "-index.json"
end

local function md5(adapter, bytes)
  local checksum = adapter.checksum and adapter.checksum.md5
  if type(checksum) == "function" then
    local ok, digest = pcall(checksum, bytes)
    if ok and schema.hex(digest, 32) then return digest end
  end
  return hash.md5(bytes)
end

local function validateBytes(adapter, bytes, fingerprint)
  if #bytes ~= fingerprint.size then return nil, "index size mismatch" end
  if md5(adapter, bytes) ~= fingerprint.md5 then return nil, "index md5 mismatch" end
  return true
end

local function validateSnapshot(data, fingerprint)
  local meta = data["$meta"]
  if meta.schemaVersion ~= fingerprint.schemaVersion or meta.generatedAt ~= fingerprint.generatedAt then
    return nil, "index snapshot metadata mismatch"
  end
  return true
end

local function sourceKey(source)
  return hash.sha256(source.url .. "\0" .. (source.md5Url or ""))
end

local function contentMd5(value)
  if type(value) ~= "string" or #value ~= 24 or value:sub(-2) ~= "==" then return nil end
  local hex, accumulator, bits = {}, 0, 0
  for i = 1, 22 do
    local digit = base64Alphabet:find(value:sub(i, i), 1, true)
    if not digit then return nil end
    accumulator, bits = accumulator * 64 + digit - 1, bits + 6
    if bits >= 8 then
      bits = bits - 8
      local remainder = 2 ^ bits
      hex[#hex + 1] = string.format("%02x", math.floor(accumulator / remainder))
      accumulator = accumulator % remainder
    end
  end
  if accumulator == 0 then return table.concat(hex) end
  return nil
end

local function checkResponseBytes(adapter, body, response)
  local size, digest = response.size, response.md5
  local headers = {}
  if type(response.headers) == "table" then
    for key, value in pairs(response.headers) do
      if type(key) == "string" then headers[key:lower()] = value end
    end
  end
  local encoding = headers["content-encoding"]
  if encoding == nil or (type(encoding) == "string" and encoding:lower() == "identity") then
    if size == nil and headers["transfer-encoding"] == nil and headers["content-length"] ~= nil then
      local length = headers["content-length"]
      if type(length) ~= "string" or not length:match("^[0-9]+$") then return nil, "invalid Content-Length" end
      size = tonumber(length)
    end
    if digest == nil and headers["content-md5"] ~= nil then
      digest = contentMd5(headers["content-md5"])
      if not digest then return nil, "invalid Content-MD5" end
    end
  end
  if size ~= nil and size ~= #body then return nil, "index response size mismatch" end
  if digest ~= nil and (not schema.hex(digest, 32) or md5(adapter, body) ~= digest) then
    return nil, "index response md5 mismatch"
  end
  return true, digest
end

local function readCache(adapter, source)
  local read = adapter.storage and adapter.storage.read
  if type(read) ~= "function" then return nil, "missing" end
  local ok, bytes = pcall(read, catalog.cachePath(source.id))
  if not ok then return nil, "read_error" end
  if bytes == nil then return nil, "missing" end
  local record = json.decode(bytes)
  if not schema.object(record, cacheFields) then return nil, "invalid" end
  if record.sourceKey ~= sourceKey(source) then return nil, "source_changed" end
  if not schema.hex(record.md5, 32) or type(record.index) ~= "string"
    or not validateBytes(adapter, record.index, record) then return nil, "invalid" end
  local data = index.decode(record.index)
  if not data or not validateSnapshot(data, record) then return nil, "invalid" end
  return { data = data, record = record }
end

local function writeCache(adapter, source, body, data, digest)
  local write = adapter.storage and adapter.storage.writeAtomic
  if type(write) ~= "function" then return nil, "cache storage writeAtomic is unavailable" end
  local meta = data["$meta"]
  local encoded = json.encode({
    sourceKey = sourceKey(source), md5 = digest or md5(adapter, body),
    size = #body, generatedAt = meta.generatedAt, schemaVersion = meta.schemaVersion, index = body,
  })
  if not encoded then return nil, "cache serialization failed" end
  local ok, result = pcall(write, catalog.cachePath(source.id), encoded)
  if not ok or result ~= true then return nil, "atomic cache write failed" end
  return true
end

local function sourceResult(source, data, fromCache, stale)
  return { sourceId = source.id, source = source, index = data, apps = data.apps, fromCache = fromCache, stale = stale }
end

local function syncSource(adapter, source, defaults, active, emit, complete)
  local cached, checked
  local function localCache()
    if not checked then
      local status
      cached, status = readCache(adapter, source)
      checked = true
      if status and status ~= "missing" then
        emit({ sourceId = source.id, action = "cache", status = status, level = "warn", message = "cached index is unusable" })
      end
    end
    return cached
  end

  local function fail(message)
    emit({ sourceId = source.id, action = "sync", status = "failed", level = "warn", message = message })
    local fallback = localCache()
    complete(nil, fallback and sourceResult(source, fallback.data, true, true))
  end

  local function use(data, fromCache)
    local selected = sourceResult(source, data, fromCache, false)
    mirrors.resolve(adapter, source, defaults, function(list, diagnostics)
      if not active() then return end
      selected.mirrors = list
      for _, item in ipairs(diagnostics) do emit(item) end
      complete(selected)
    end)
  end

  local function loadIndex(fingerprint)
    net.get(adapter, source, source.url, function(body, err, _, response)
      if not active() then return end
      if not body then return fail("index: " .. err) end
      local digest
      if fingerprint then
        local ok
        ok, err = validateBytes(adapter, body, fingerprint)
        if not ok then return fail(err) end
        digest = fingerprint.md5
      else
        local ok
        ok, digest = checkResponseBytes(adapter, body, response)
        if not ok then return fail(digest) end
      end
      local data
      data, err = index.decode(body)
      if not data then return fail("index: " .. err) end
      if fingerprint then
        local ok
        ok, err = validateSnapshot(data, fingerprint)
        if not ok then return fail(err) end
      end
      local written
      if not active() then return end
      written, err = writeCache(adapter, source, body, data, digest)
      if not active() then return end
      if not written then
        emit({ sourceId = source.id, action = "cache", status = "write_error", level = "warn", message = err })
      end
      emit({ sourceId = source.id, action = "sync", status = "updated", level = "info", cached = false })
      use(data, false)
    end, emit)
  end

  if not source.md5Url then return loadIndex() end
  net.get(adapter, source, source.md5Url, function(body, err)
    if not active() then return end
    if not body then return fail("index-md5: " .. err) end
    local fingerprint
    fingerprint, err = index.decodeFingerprint(body)
    if not fingerprint then return fail("index-md5: " .. err) end
    local cache = localCache()
    if cache and cache.record.md5 == fingerprint.md5 and cache.record.size == fingerprint.size then
      local ok
      ok, err = validateSnapshot(cache.data, fingerprint)
      if not ok then return fail(err) end
      emit({ sourceId = source.id, action = "cache", status = "hit", level = "info", cached = true })
      return use(cache.data, true)
    end
    loadIndex(fingerprint)
  end, emit)
end

-- Results must be in source priority order. The original catalog objects retain their wire shape.
function catalog.merge(results)
  local apps, seen = json.array(), {}
  for _, result in ipairs(results) do
    if schema.id(result.sourceId, 48) then
      for _, app in ipairs(result.apps) do
        if index.validateApp(app) and not seen[app.id] then
          local copy = {}
          for key, value in pairs(app) do copy[key] = value end
          copy._sourceId = result.sourceId
          apps[#apps + 1], seen[app.id] = copy, true
        end
      end
    end
  end
  return apps
end

function catalog.new(adapter, defaults)
  local defaultMirrors = defaults and defaults.defaultMirrors
  local generation, client = 0, {}

  function client.cancel()
    generation = generation + 1
  end

  function client.sync(sources, callback)
    generation = generation + 1
    local token = generation
    local function active() return token == generation end
    local diagnostics, warnings = {}, {}
    local function emit(event)
      net.record(adapter, diagnostics, event)
      if event.level == "warn" then warnings[#warnings + 1] = event.message or event.status end
    end
    if sources == nil then sources = (defaults and { defaults.defaultRegistry }) or {} end
    local ordered, events = registry.select(sources)
    if not ordered then return callback(nil, events, { diagnostics = diagnostics, warnings = warnings }) end
    for _, event in ipairs(events) do emit(event) end
    local current, stale = {}, {}

    local function finish()
      local results, isStale = current, #current == 0 and #stale > 0
      if isStale then
        emit({ action = "sync", status = "stale", level = "warn", message = "all sources failed; using cached catalogs" })
        results = stale
        for _, result in ipairs(results) do
          local fallbackEvents = {}
          result.mirrors = mirrors.defaultsFor(result.source, defaultMirrors, fallbackEvents)
          for _, event in ipairs(fallbackEvents) do emit(event) end
        end
      end
      if #results == 0 then
        local message = #ordered == 0 and "no valid enabled catalog sources"
          or "all catalog sources failed and no usable cache exists"
        return callback(nil, message, { diagnostics = diagnostics, warnings = warnings })
      end
      local bySource, fromCache = {}, true
      for _, result in ipairs(results) do
        bySource[result.sourceId] = result
        fromCache = fromCache and result.fromCache
      end
      callback({ apps = catalog.merge(results), sources = results, bySource = bySource, fromCache = fromCache,
        stale = isStale, warnings = warnings, diagnostics = diagnostics })
    end

    local position, waiting, running = 0, false, false
    local function advance()
      -- Synchronous adapters can complete a source during this loop.
      if running then return end
      running = true
      while active() and not waiting do
        position = position + 1
        local source = ordered[position]
        if not source then
          finish()
          break
        end
        waiting = true
        syncSource(adapter, source, defaultMirrors, active, emit, function(result, fallback)
          if not active() then return end
          if result then current[#current + 1] = result end
          if fallback then stale[#stale + 1] = fallback end
          waiting = false
          advance()
        end)
      end
      running = false
    end
    advance()
  end

  return client
end

return catalog
