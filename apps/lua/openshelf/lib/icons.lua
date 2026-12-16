local archive = require("lib/archive")
local hash = require("lib/hash")
local net = require("lib/net")
local path = require("lib/path")
local registry = require("lib/registry")
local schema = require("lib/schema")
local transaction = require("lib/transaction")

local icons = {}
local maxBytes, maxSide = 1024 * 1024, 1024
local pngHeader = "\137PNG\r\n\26\n\0\0\0\13IHDR"

local function uint32(bytes, at)
  local a, b, c, d = bytes:byte(at, at + 3)
  return ((a * 256 + b) * 256 + c) * 256 + d
end

local function validPng(bytes)
  if type(bytes) ~= "string" or #bytes < 45 or #bytes > maxBytes or bytes:sub(1, 16) ~= pngHeader then
    return false
  end
  local width, height = uint32(bytes, 17), uint32(bytes, 21)
  return width > 0 and height > 0 and width <= maxSide and height <= maxSide
end

local function matches(adapter, bytes, expected)
  if not expected then return true end
  local checksum = adapter.checksum and adapter.checksum.sha256
  if type(checksum) == "function" then
    local ok, actual = pcall(checksum, bytes)
    if ok and schema.hex(actual, 64) then return actual == expected end
  end
  return hash.sha256(bytes) == expected
end

function icons.new(adapter, diagnose)
  local client, installed, remote = {}, {}, {}
  local urlsInFlight, filesInFlight, active = {}, {}, 0
  local fs = adapter.fs or {}
  local root = adapter.appDir or "apps/lua/openshelf"
  local cacheDir = archive.target(root) and path.join(root, "cache/icons")

  local function record(status, host)
    if diagnose then diagnose({ action = "icon", status = status, level = "warn", host = host }) end
  end

  local function imagePath(relative)
    if not fs.imagePath then return relative end
    return transaction.call(fs, "imagePath", relative)
  end

  function client.installedIcon(target, revision)
    if not archive.target(target) then return nil, "fallback" end
    local previous = installed[target]
    if previous and previous.revision == revision then return previous.image, previous.status end
    local filename = path.join(target, "icon.png")
    local bytes, err = transaction.read(fs, filename)
    local image = bytes and #bytes > 0 and imagePath(filename) or nil
    if err or (bytes ~= nil and not image) then record("icon_local") end
    local status = image and "local" or "fallback"
    installed[target] = { revision = revision, image = image, status = status }
    return image, status
  end

  function client.catalogIcon(source, url, expected)
    if url == nil then return nil, "fallback" end
    local host = registry.allows(source, url)
    if not host or (expected ~= nil and not schema.hex(expected, 64)) then
      record("icon_disallowed")
      return nil, "fallback"
    end
    local entries = remote[url]
    if not entries then
      entries = {}
      remote[url] = entries
    end
    local key = expected or ""
    local previous = entries[key]
    if previous then return previous.image, previous.status end
    local function finish(status, image)
      entries[key] = { status = status, image = image }
      return image, status
    end
    local function fail(status)
      record(status, host)
      return finish("fallback")
    end
    if not cacheDir then return fail("icon_cache") end
    if urlsInFlight[url] then return nil, "loading" end
    local filename = path.join(cacheDir, (expected or ("url-" .. hash.sha256(url))) .. ".png")
    if filesInFlight[filename] then return nil, "loading" end
    local bytes, err = transaction.read(fs, filename)
    if err then return fail("icon_cache") end
    if bytes ~= nil then
      local invalid
      if not validPng(bytes) then invalid = "icon_format"
      elseif not matches(adapter, bytes, expected) then invalid = "icon_hash" end
      if not invalid then
        local image = imagePath(filename)
        if not image then return fail("icon_cache") end
        return finish("cache", image)
      end
      record(invalid, host)
      if transaction.call(fs, "delete", filename) ~= true then return fail("icon_cache") end
    end
    if type(fs.writeAtomic) ~= "function" or type(fs.createFileDir) ~= "function" then return fail("icon_cache") end
    if active >= 2 then return nil, "waiting" end
    active = active + 1
    urlsInFlight[url], filesInFlight[filename] = true, true
    net.get(adapter, source, url, function(body)
      active = active - 1
      urlsInFlight[url], filesInFlight[filename] = nil, nil
      if not body then return fail("icon_network") end
      if not validPng(body) then return fail("icon_format") end
      if not matches(adapter, body, expected) then return fail("icon_hash") end
      if not transaction.write(fs, filename, body) then return fail("icon_cache") end
      local image = imagePath(filename)
      if not image then return fail("icon_cache") end
      return finish("download", image)
    end, diagnose)
    local result = entries[key]
    return result and result.image, result and result.status or "loading"
  end

  return client
end

return icons
