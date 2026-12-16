local json = require("lib/json")
local semver = require("lib/semver")

local schema = {}
local monthLengths = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

function schema.dateTime(value)
  if type(value) ~= "string" then return false end
  local year, month, day, hour, minute, second, zone =
    value:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[Tt](%d%d):(%d%d):(%d%d)(.*)$")
  if not year then return false end
  year, month, day = tonumber(year), tonumber(month), tonumber(day)
  local days = monthLengths[month]
  if not days or year == 0 then return false end
  if month == 2 and year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0) then days = 29 end
  if day < 1 or day > days or tonumber(hour) > 23 or tonumber(minute) > 59 or tonumber(second) > 59 then
    return false
  end
  zone = zone:match("^%.[0-9]+(.*)$") or zone
  if zone == "Z" or zone == "z" then return true end
  local offsetHour, offsetMinute = zone:match("^[+-](%d%d):(%d%d)$")
  return offsetHour ~= nil and tonumber(offsetHour) <= 23 and tonumber(offsetMinute) <= 59
end

function schema.v1(value)
  local version = semver.parse(value)
  if version and version.major == "1" and not version.prerelease and not version.build then return version end
  return nil
end

function schema.object(value, fields)
  if json.kind(value) ~= "object" then return nil, "expected an object" end
  for key in next, value do
    if not fields[key] then return nil, "unknown field" end
  end
  return true
end

function schema.integer(value, minimum, maximum)
  return type(value) == "number" and value % 1 == 0
    and value >= minimum and (not maximum or value <= maximum)
end

function schema.id(value, limit)
  return type(value) == "string" and #value >= 2 and #value <= limit and value:match("^[a-z0-9][a-z0-9_-]+$") ~= nil
end

function schema.hex(value, length)
  return type(value) == "string" and #value == length and value:find("[^a-f0-9]") == nil
end

function schema.text(value, minimum, maximum)
  local length = json.utf8Length(value)
  return length ~= nil and length >= minimum and length <= maximum
end

local function ipv6Groups(value)
  if value == "" then return 0 end
  if value:sub(1, 1) == ":" or value:sub(-1) == ":" or value:find("::", 1, true) then return nil end
  local groups = 0
  for word in value:gmatch("[^:]+") do
    if #word > 4 or word:find("[^%x]") then return nil end
    groups = groups + 1
  end
  return groups
end

local function ipLiteral(value)
  if value:match("^[vV]%x+%.[A-Za-z0-9._~!$&'()*+,;=:-]+$") then return true end
  if value:find(".", 1, true) then
    local prefix, ipv4 = value:match("^(.*:)(%d+%.%d+%.%d+%.%d+)$")
    if not prefix then return false end
    for octet in ipv4:gmatch("%d+") do
      if #octet > 3 or (#octet > 1 and octet:sub(1, 1) == "0") or tonumber(octet) > 255 then return false end
    end
    value = prefix .. "0:0"
  end
  local left, right = value:match("^(.-)::(.*)$")
  if not left then return ipv6Groups(value) == 8 end
  local before, after = ipv6Groups(left), ipv6Groups(right)
  return before ~= nil and after ~= nil and before + after < 8
end

-- Checks wire syntax; registry.allows controls actual requests.
function schema.httpsUrl(value)
  if type(value) ~= "string" then return false end
  local authority, suffix = value:match("^https://([^/?#]+)(.*)$")
  if not authority or authority:find("@", 1, true)
    or suffix:find("[^A-Za-z0-9._~:/?@!$&'()*+,;=%%#-]") or suffix:match("#.*#")
    or value:gsub("%%%x%x", ""):find("%", 1, true) then return false end
  local host, port
  if authority:sub(1, 1) == "[" then
    host, port = authority:match("^%[([^%]]+)%](.*)$")
    if not host or not ipLiteral(host) then return false end
  else
    host, port = authority:match("^([^:]+)(.*)$")
    if not host or host:find("[^A-Za-z0-9._~!$&'()*+,;=%%-]") then return false end
  end
  return port == "" or port:match("^:[0-9]+$") ~= nil
end

return schema
