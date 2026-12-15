local json = require("lib/json")
local path = require("lib/path")
local semver = require("lib/semver")

local manifest = {}
local manifestFields = { schemaVersion = true, updatedAt = true, apps = true }
local appFields = {
  version = true, source = true, packaging = true, installTarget = true,
  sha256 = true, installedAt = true, files = true,
}
local monthLengths = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

local function validDateTime(value)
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

local function validId(id)
  return type(id) == "string" and #id >= 2 and #id <= 64 and id:match("^[a-z0-9][a-z0-9_-]+$")
end

local function checkObject(value, fields, name)
  if json.kind(value) ~= "object" then return nil, name .. " must be an object" end
  for field in next, value do
    if not fields[field] then return nil, name .. " has an unknown field: " .. tostring(field) end
  end
  return true
end

function manifest.normalizeFiles(files)
  local size = json.arrayLength(files)
  if not size or size == 0 then return nil, "files must be a non-empty array" end
  local normalized, seen = json.array(), {}
  for i = 1, size do
    local filename, err = path.normalize(files[i])
    if not filename then return nil, "files[" .. i .. "]: " .. err end
    local key = path.caseKey(filename)
    if seen[key] and seen[key] ~= filename then
      return nil, "file path collision: " .. seen[key] .. " and " .. filename
    end
    if not seen[key] then
      normalized[#normalized + 1] = filename
      seen[key] = filename
    end
  end
  table.sort(normalized)
  return normalized
end

-- Validates stored records as written and adds their ownership to the index.
local function inspectRecord(id, app, owners)
  if not validId(id) then return nil, "invalid app id: " .. tostring(id) end
  local name = "apps." .. id
  local ok, err = checkObject(app, appFields, name)
  if not ok then return nil, err end
  if not semver.parse(app.version) then return nil, name .. ".version must be SemVer" end
  local sourceLength = json.utf8Length(app.source)
  if not sourceLength or sourceLength < 1 or sourceLength > 128 then
    return nil, name .. ".source must have 1 to 128 characters"
  end
  if app.packaging ~= nil and app.packaging ~= "source_zip" and app.packaging ~= "release_zip" then
    return nil, name .. ".packaging must be source_zip or release_zip"
  end
  if app.installTarget ~= nil then
    local target = path.normalize(app.installTarget)
    if not target or target ~= app.installTarget or not target:match("^[A-Za-z0-9_-]+/") then
      return nil, name .. ".installTarget must be a safe relative installation directory"
    end
  end
  if type(app.sha256) ~= "string" or #app.sha256 ~= 64 or app.sha256:find("[^a-f0-9]") then
    return nil, name .. ".sha256 must be 64 lowercase hex digits"
  end
  if not validDateTime(app.installedAt) then return nil, name .. ".installedAt must be RFC 3339 date-time" end

  local size = json.arrayLength(app.files)
  if not size or size == 0 then return nil, name .. ".files must be a non-empty array" end
  for i = 1, size do
    local filename = app.files[i]
    local normalized = path.normalize(filename)
    if not normalized or normalized ~= filename then
      return nil, name .. ".files[" .. i .. "] must be a safe relative path with '/' separators"
    end
  end
  local files
  files, err = path.checkUnique(app.files)
  if not files then return nil, name .. ".files: " .. err end
  for key, filename in pairs(files) do
    if owners[key] and owners[key] ~= id then
      return nil, name .. ".files: " .. filename .. " is already owned by " .. owners[key]
    end
    owners[key] = id
  end
  return true
end

local function inspect(model)
  local ok, err = checkObject(model, manifestFields, "manifest")
  if not ok then return nil, err end
  local version = semver.parse(model.schemaVersion)
  if not version or version.major ~= "1" or version.prerelease or version.build then
    return nil, "manifest.schemaVersion must be 1.x.y"
  end
  if model.updatedAt ~= nil and not validDateTime(model.updatedAt) then
    return nil, "manifest.updatedAt must be RFC 3339 date-time"
  end
  if json.kind(model.apps) ~= "object" then return nil, "manifest.apps must be an object" end
  local owners = {}
  for id, app in next, model.apps do
    ok, err = inspectRecord(id, app, owners)
    if not ok then return nil, err end
  end
  return owners
end

function manifest.validate(model)
  local owners, err = inspect(model)
  if not owners then return nil, err end
  return true
end

function manifest.new(schemaVersion, updatedAt)
  if schemaVersion == nil then schemaVersion = "1.0.0" end
  local model = json.object({ schemaVersion = schemaVersion, updatedAt = updatedAt, apps = json.object() })
  local ok, err = manifest.validate(model)
  if not ok then return nil, err end
  return model
end

function manifest.upsert(model, id, record, updatedAt)
  local owners, err = inspect(model)
  if not owners then return nil, err end
  if not validId(id) then return nil, "invalid app id: " .. tostring(id) end
  if updatedAt ~= nil and not validDateTime(updatedAt) then return nil, "updatedAt must be RFC 3339 date-time" end
  local ok
  ok, err = checkObject(record, appFields, "apps." .. id)
  if not ok then return nil, err end
  local files
  files, err = manifest.normalizeFiles(record.files)
  if not files then return nil, "apps." .. id .. ": " .. err end

  local copy = json.object()
  for key, value in next, record do copy[key] = value end
  copy.files = files
  ok, err = inspectRecord(id, copy, owners)
  if not ok then return nil, err end
  model.apps[id] = copy
  if updatedAt ~= nil then model.updatedAt = updatedAt end
  return true
end

function manifest.remove(model, id, updatedAt)
  local ok, err = manifest.validate(model)
  if not ok then return nil, err end
  if not validId(id) then return nil, "invalid app id: " .. tostring(id) end
  if updatedAt ~= nil and not validDateTime(updatedAt) then return nil, "updatedAt must be RFC 3339 date-time" end
  if model.apps[id] then
    model.apps[id] = nil
    if updatedAt ~= nil then model.updatedAt = updatedAt end
  end
  return true
end

function manifest.compareVersion(model, id, candidate)
  local ok, err = manifest.validate(model)
  if not ok then return nil, err end
  local app = model.apps[id]
  if not app then return nil, "app is not installed: " .. tostring(id) end
  return semver.compare(candidate, app.version)
end

function manifest.ownerOf(model, relative)
  local owners, err = inspect(model)
  if not owners then return nil, err end
  local key
  key, err = path.caseKey(relative)
  if not key then return nil, err end
  return owners[key]
end

function manifest.serialize(model)
  local ok, err = manifest.validate(model)
  if not ok then return nil, err end
  return json.encode(model)
end

function manifest.deserialize(bytes)
  local model, err = json.decode(bytes)
  if model == nil then return nil, err end
  local ok
  ok, err = manifest.validate(model)
  if not ok then return nil, err end
  return model
end

function manifest.loadManifest(storage, filename)
  if type(storage) ~= "table" or type(storage.read) ~= "function" then
    return nil, "manifest storage.read is unavailable"
  end
  local ok, bytes, err = pcall(storage.read, filename)
  if not ok then return nil, "manifest read failed: " .. tostring(bytes) end
  if type(bytes) ~= "string" then return nil, "manifest read failed: " .. tostring(err or "expected bytes") end
  return manifest.deserialize(bytes)
end

-- The adapter stages a temporary file and replaces the destination atomically.
function manifest.saveManifest(storage, filename, model)
  if type(storage) ~= "table" or type(storage.writeAtomic) ~= "function" then
    return nil, "manifest storage.writeAtomic is unavailable"
  end
  local bytes, err = manifest.serialize(model)
  if not bytes then return nil, err end
  local ok, written
  ok, written, err = pcall(storage.writeAtomic, filename, bytes)
  if not ok then return nil, "manifest write failed: " .. tostring(written) end
  if written ~= true then return nil, "manifest write failed: " .. tostring(err or "expected true") end
  return true
end

return manifest
