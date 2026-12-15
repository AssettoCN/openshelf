local json = require("lib/json")
local schema = require("lib/schema")

local registry = {}
local fields = { id = true, name = true, url = true, md5Url = true, mirrorsUrl = true,
  priority = true, enabled = true, hostAllowlist = true }
local urlFields = { "url", "md5Url", "mirrorsUrl" }
local blockedHost = "api.github.com"

function registry.containsBlockedHost(value)
  if type(value) ~= "string" then return false end
  -- Account for encoded URLs forwarded by prefix mirrors.
  for _ = 1, 4 do
    if value:lower():find(blockedHost, 1, true) then return true end
    local decoded, count = value:gsub("%%([0-9A-Fa-f][0-9A-Fa-f])", function(hex)
      return string.char(tonumber(hex, 16))
    end)
    if count == 0 then return false end
    value = decoded
  end
  return value:lower():find(blockedHost, 1, true) ~= nil or value:find("%%[0-9A-Fa-f][0-9A-Fa-f]") ~= nil
end

local function isHostname(host)
  if #host > 253 or not host:find(".", 1, true) or host:find("..", 1, true)
    or not host:match("^[a-z0-9][a-z0-9.-]*[a-z0-9]$") then return false end
  for label in host:gmatch("[^.]+") do
    if #label > 63 or label:sub(1, 1) == "-" or label:sub(-1) == "-" then return false end
  end
  return true
end

-- Returns the exact lowercased DNS hostname and the path/query suffix.
function registry.host(url)
  if type(url) ~= "string" or url:sub(1, 8) ~= "https://" then
    return nil, "expected an absolute https:// URL"
  end
  if registry.containsBlockedHost(url) then return nil, "blocked hostname in URL" end
  if url:find("[^A-Za-z0-9%._~:/?@!$&'()*+,;=%%-]")
    or url:gsub("%%[0-9A-Fa-f][0-9A-Fa-f]", ""):find("%", 1, true) then
    return nil, "invalid URL character or escape"
  end
  local authority, suffix = url:match("^https://([^/?]+)(.*)$")
  local host = authority and authority:lower()
  if not host or not isHostname(host) then return nil, "invalid HTTPS hostname" end
  return host, suffix
end

local function allowlistHosts(list)
  local size = json.arrayLength(list)
  if not size or size == 0 then return nil, "hostAllowlist must be a non-empty array" end
  local allowed = {}
  for i = 1, size do
    local host = list[i]
    if type(host) ~= "string" or not isHostname(host) or registry.containsBlockedHost(host) then
      return nil, "invalid or blocked hostAllowlist entry"
    end
    if allowed[host] then return nil, "duplicate hostAllowlist entry" end
    allowed[host] = true
  end
  return allowed
end

function registry.allows(source, url)
  local host, err = registry.host(url)
  if not host then return nil, err end
  local allowed
  allowed, err = allowlistHosts(type(source) == "table" and source.hostAllowlist)
  if not allowed then return nil, err end
  if not allowed[host] then return nil, "host is not on the source allowlist" end
  return host
end

function registry.validate(source)
  local ok, err = schema.object(source, fields)
  if not ok then return nil, "RegistrySource: " .. err end
  if not schema.id(source.id, 48) then return nil, "invalid source id" end
  if not schema.integer(source.priority, 1, 1000) then return nil, "invalid source priority" end
  if type(source.enabled) ~= "boolean" then return nil, "source enabled must be boolean" end
  if source.name ~= nil and (not schema.text(source.name, 1, 80) or registry.containsBlockedHost(source.name)) then
    return nil, "invalid source name"
  end
  local hosts
  hosts, err = allowlistHosts(source.hostAllowlist)
  if not hosts then return nil, err end
  for _, field in ipairs(urlFields) do
    local url = source[field]
    if url ~= nil or field == "url" then
      local host, reason = registry.host(url)
      if not host then return nil, field .. ": " .. reason end
      if not hosts[host] then return nil, field .. ": host is not on the source allowlist" end
    end
  end
  return true
end

function registry.decodeDefaults(bytes)
  local defaults, err = json.decode(bytes)
  if defaults == nil then return nil, err end
  if json.kind(defaults) ~= "object" then return nil, "defaults must be an object" end
  local ok
  ok, err = registry.validate(defaults.defaultRegistry)
  if not ok then return nil, "defaultRegistry: " .. err end
  if json.kind(defaults.defaultMirrors) ~= "array" then return nil, "defaultMirrors must be an array" end
  return defaults
end

function registry.select(sources)
  local size = json.arrayLength(sources)
  if not size then return nil, "sources must be an array" end
  local ordered, diagnostics = {}, {}
  for i = 1, size do
    local source = sources[i]
    local ok, err = registry.validate(source)
    local id = type(source) == "table" and source.id
    if not schema.id(id, 48) then id = nil end
    if not ok or not source.enabled then
      diagnostics[#diagnostics + 1] = {
        sourceId = id, action = "source", status = ok and "disabled" or "invalid",
        level = ok and "info" or "warn", message = err, position = i,
      }
    else
      local copy = {}
      for field, value in pairs(source) do copy[field] = value end
      copy.hostAllowlist = {}
      for n, host in ipairs(source.hostAllowlist) do copy.hostAllowlist[n] = host end
      ordered[#ordered + 1] = { position = i, source = copy }
    end
  end
  table.sort(ordered, function(a, b)
    if a.source.priority == b.source.priority then return a.position < b.position end
    return a.source.priority < b.source.priority
  end)
  local selected, seen = {}, {}
  for _, entry in ipairs(ordered) do
    local id = entry.source.id
    if seen[id] then
      diagnostics[#diagnostics + 1] = { level = "warn", sourceId = id, action = "source", status = "duplicate" }
    else
      selected[#selected + 1] = entry.source
      seen[id] = true
    end
  end
  return selected, diagnostics
end

return registry
