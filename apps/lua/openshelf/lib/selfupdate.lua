local archive = require("lib/archive")
local hash = require("lib/hash")
local path = require("lib/path")
local registry = require("lib/registry")
local schema = require("lib/schema")
local semver = require("lib/semver")
local transaction = require("lib/transaction")

local selfupdate = {}
local sequence = 0
local rootFiles = { ["LICENSE"] = true, ["README.md"] = true, ["companion-files.txt"] = true,
  ["defaults.json"] = true, ["icon.png"] = true, ["manifest.ini"] = true, ["openshelf.lua"] = true }

function selfupdate.inventory(bytes, appDir)
  if type(bytes) ~= "string" then return nil end
  local prefix, files = appDir .. "/", {}
  local includesInventory = false
  for filename in bytes:gmatch("[^\r\n]+") do
    local relative = filename:sub(#prefix + 1)
    if filename:sub(1, #prefix) ~= prefix or path.normalize(filename) ~= filename
      or not (rootFiles[relative] or relative:match("^lib/[a-z_][a-z0-9_]*%.lua$")) then return nil end
    if relative == "companion-files.txt" then includesInventory = true end
    files[#files + 1] = filename
  end
  if includesInventory and path.checkUnique(files) then return files end
end

function selfupdate.validatePackage(fs, prepared, appDir, expectedVersion)
  local inventoryPath = appDir .. "/companion-files.txt"
  local current, err = transaction.read(fs, inventoryPath)
  if err then return nil, "companion inventory read failed: " .. err end
  local trusted = selfupdate.inventory(current, appDir)
  if not trusted then return nil, "current companion inventory is unavailable or invalid" end
  local present = {}
  for _, filename in ipairs(prepared.files) do present[filename] = true end
  for name in pairs(rootFiles) do
    if not present[appDir .. "/" .. name] then return nil, "self-update package is missing " .. name end
  end
  for _, filename in ipairs(trusted) do
    if not present[filename] then return nil, "self-update package is missing " .. filename end
  end
  local packaged = selfupdate.inventory(prepared.read(inventoryPath), appDir)
  if not packaged or #packaged ~= #prepared.files then return nil, "self-update inventory does not match archive" end
  for _, filename in ipairs(packaged) do
    if not present[filename] then return nil, "self-update inventory does not match archive" end
    if not prepared.read(filename):find("%S") then return nil, "self-update package contains an empty file: " .. filename end
  end
  if not registry.decodeDefaults(prepared.read(appDir .. "/defaults.json")) then
    return nil, "self-update package contains invalid defaults.json"
  end
  local version = archive.manifestVersion(prepared.read(appDir .. "/manifest.ini"))
  if not version then return nil, "self-update manifest.ini requires a valid [ABOUT] VERSION" end
  if version ~= expectedVersion then return nil, "self-update manifest.ini VERSION does not match the offer" end
  return true
end

function selfupdate.offer(route, current)
  local meta = route and route.index and route.index["$meta"]
  local version = meta and schema.v1(meta.schemaVersion)
  if not version or version.minor == "0" then return nil, "self-update requires catalog schema 1.1.0 or newer" end
  local offer = meta.selfUpdate
  if type(offer) ~= "table" then return nil, "self-update is not advertised" end
  if offer.enabled ~= true then return nil, "self-update is disabled" end
  if not semver.parse(current) then return nil, "current companion version is unavailable" end
  if offer.min_version then
    local order = semver.compare(current, offer.min_version)
    if not order or order < 0 then return nil, "current companion version is below min_version" end
  end
  if semver.isNewer(offer.version, current) ~= true then return nil, "companion is already current or newer" end
  if not registry.allows(route.source, offer.download_url) then return nil, "self-update URL is not allowed" end
  if not schema.integer(offer.size, 1) or not schema.hex(offer.whole_sha256, 64) then
    return nil, "invalid self-update integrity metadata"
  end
  return offer
end

function selfupdate.lock(fs, directory)
  sequence = sequence + 1
  local token = hash.sha256(tostring({}) .. "/" .. sequence .. "/" .. directory):sub(1, 24)
  local lockfile = assert(path.join(directory, "self-update.lock"))
  local ok, err = transaction.call(fs, "createExclusive", lockfile, token)
  if ok ~= true then return nil, "self-update lock could not be acquired: " .. (err or "locked") end
  return {
    directory = directory .. "/self-" .. token,
    release = function()
      local value, readError = transaction.read(fs, lockfile)
      if value ~= token then return nil, readError or "self-update lock ownership changed" end
      return transaction.call(fs, "delete", lockfile)
    end,
  }
end

-- Keep a numbered backup/staging set outside the live app directory.
function selfupdate.stage(fs, directory, job, manifestBytes, checkpoint)
  local files = {}
  local backupCount = 0
  local function clean(keepBackups, cleanupCheckpoint)
    local errors = {}
    for i = #files, keepBackups and backupCount + 1 or 1, -1 do
      if cleanupCheckpoint then cleanupCheckpoint() end
      local ok, err = transaction.call(fs, "delete", files[i])
      if ok ~= true then errors[#errors + 1] = err or "temporary file could not be removed" end
    end
    return errors
  end
  local function stageFile(name, bytes)
    if checkpoint then checkpoint() end
    local filename = directory .. "/" .. name
    local ok, err = transaction.call(fs, "createExclusive", filename, bytes)
    if not ok then return nil, err end
    files[#files + 1] = filename
    local saved
    saved, err = transaction.read(fs, filename)
    if saved ~= bytes then return nil, err or "staged content mismatch" end
    return filename
  end
  local function abort(message, err)
    local errors = clean(false, checkpoint)
    if #errors > 0 then err = err .. "; temporary cleanup failed: " .. table.concat(errors, ", ") end
    return nil, message .. err
  end

  local inventory = {}
  for i, old in ipairs(job.backups) do
    if old.bytes ~= nil then
      local filename, err = stageFile("backup-" .. i .. ".bin", old.bytes)
      if not filename then return abort("self-update backup failed: ", err) end
      inventory[#inventory + 1] = filename .. "\t" .. old.name
    end
  end
  if manifestBytes ~= nil then
    local filename, err = stageFile("backup-manifest.bin", manifestBytes)
    if not filename then return abort("self-update manifest backup failed: ", err) end
  end
  local inventoryFile, err = stageFile("backup-index.txt", table.concat(inventory, "\n"))
  if not inventoryFile then return abort("self-update backup index failed: ", err) end

  local added = {}
  for _, item in ipairs(job.writes) do
    if item.previous == nil then added[#added + 1] = item.name end
  end
  local addedFile
  addedFile, err = stageFile("backup-added.txt", table.concat(added, "\n"))
  if not addedFile then return abort("self-update backup index failed: ", err) end
  backupCount = #files

  for i, item in ipairs(job.writes) do
    local filename
    filename, err = stageFile("new-" .. i .. ".bin", item.bytes)
    if not filename then return abort("self-update staging failed: ", err) end
  end
  return clean
end

return selfupdate
