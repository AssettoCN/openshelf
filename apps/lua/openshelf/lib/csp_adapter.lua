local path = require("lib/path")
local runtime = require("lib/runtime")
local hash = require("lib/hash")

local csp = {}

local function parentOf(filename)
  return filename:match("^(.*)/[^/]+$")
end

local function zipBytes(body)
  return type(body) == "string" and (body:sub(1, 4) == "PK\3\4" or body:sub(1, 4) == "PK\5\6")
end

function csp.new(environment, options)
  environment, options = environment or {}, options or {}
  local appDir = options.appDir or "apps/lua/openshelf"
  if path.normalize(appDir) ~= appDir then return nil, "invalid companion directory" end
  local redirectPolicy = options.redirectPolicy
  if redirectPolicy == nil then redirectPolicy = "follow" end
  if redirectPolicy ~= "follow" and redirectPolicy ~= "strict" then return nil, "invalid CSP redirect policy" end
  -- The P3b exception applies to the public CSP transport after initial URL validation.
  local adapter = runtime.new(environment, { redirectPolicy = redirectPolicy })
  local fs = {}
  local ioCap = adapter.capabilities.io
  local folders = adapter.ac.FolderID
  local root = options.root
  local nonce = hash.sha256(tostring(fs)):sub(1, 16)
  local randomKey = type(environment.math) == "table" and environment.math.randomKey
  if type(randomKey) == "function" then
    local ok, value = pcall(randomKey)
    if ok and type(value) == "number" then nonce = nonce .. "-" .. tostring(value) end
  end
  local serial = 0

  if type(environment.os) == "table" then
    adapter.clock.now = adapter.clock.now or environment.os.time
    if not adapter.clock.nowRFC3339 and environment.os.date and adapter.clock.now then
      adapter.clock.nowRFC3339 = function() return environment.os.date("!%Y-%m-%dT%H:%M:%SZ", adapter.clock.now()) end
    end
  end
  adapter.capabilities.clock.now = type(adapter.clock.now) == "function"
  adapter.capabilities.clock.nowRFC3339 = type(adapter.clock.nowRFC3339) == "function"

  function fs.getRoot()
    if root == nil then
      local ok, token = pcall(function() return folders and folders.Root end)
      if ok and token ~= nil then
        local value, err = adapter.call("ac", "getFolder", token)
        if err then return nil, err end
        root = value
      end
    end
    if type(root) ~= "string" or root:find("%z") then return nil, "AC root is unavailable" end
    local normalized = root:gsub("\\", "/")
    if normalized:sub(1, 1) ~= "/" and not normalized:match("^[A-Za-z]:/") then
      return nil, "AC root must be absolute"
    end
    return normalized
  end

  local function attributes(filename)
    local value, err = adapter.call("io", "getAttributes", filename)
    if value == nil then return nil, err or "file attributes unavailable" end
    local kind = type(value)
    if kind ~= "table" and kind ~= "cdata" and kind ~= "userdata" then return nil, "invalid file attributes" end
    local ok, exists, reparse, directory = pcall(function()
      return value.exists, value.isReparsePoint, value.isDirectory
    end)
    if ok and exists == false then return false end
    if not ok or exists ~= true or type(reparse) ~= "boolean" or type(directory) ~= "boolean" then
      return nil, "file attributes lack reparse-point information"
    end
    if reparse then return nil, "reparse point in destination path" end
    return directory and "dir" or "file"
  end

  -- Check each component below the trusted AC root before opening it.
  local function resolve(relative)
    if type(relative) ~= "string" or path.normalize(relative) ~= relative then return nil, "unsafe relative path" end
    local base, err = fs.getRoot()
    if not base then return nil, err end
    local full = assert(path.join(base, relative))
    local current = base:gsub("/+$", "")
    for segment in relative:gmatch("[^/]+") do
      current = current .. "/" .. segment
      local kind
      kind, err = attributes(current)
      if kind == nil then return nil, err end
      if current == full or kind == false then return full, kind end
      if kind ~= "dir" then return nil, "parent is not a directory" end
    end
  end

  function fs.read(relative)
    local filename, kind = resolve(relative)
    if not filename then return nil, kind end
    if kind == false then return nil end
    if kind ~= "file" then return nil, "expected a regular file" end
    local bytes, err = adapter.call("io", "load", filename)
    if type(bytes) ~= "string" then return nil, err or "file could not be read" end
    return bytes
  end

  function fs.imagePath(relative)
    local filename, kind = resolve(relative)
    if not filename then return nil, kind end
    if kind == "file" then return filename end
    return nil, "expected a regular image file"
  end

  function fs.dirExists(relative)
    local filename, kind = resolve(relative)
    if not filename then return nil, kind end
    local exists, err = adapter.call("io", "dirExists", filename)
    if type(exists) ~= "boolean" then return nil, err or "directory check failed" end
    return exists
  end

  function fs.createFileDir(relative)
    local filename, kind = resolve(relative)
    if not filename then return nil, kind end
    local parent = parentOf(relative)
    if not parent then return true end
    local exists, err = fs.dirExists(parent)
    if exists == nil then return nil, err end
    if exists then return true end
    local created
    created, err = adapter.call("io", "createFileDir", filename)
    if created == true then return true end
    if fs.dirExists(parent) then return true end
    return nil, err or "parent directory could not be created"
  end

  function fs.delete(relative)
    if not ioCap.deleteFile then return nil, "io.deleteFile is unavailable" end
    local filename, kind = resolve(relative)
    if not filename then return nil, kind end
    if kind == false then return true end
    if kind ~= "file" then return nil, "expected a regular file" end
    local ok, err = adapter.call("io", "deleteFile", filename)
    if ok == true then return true end
    return nil, err or "file removal failed"
  end

  local function write(relative, bytes, replaceExisting)
    if not ioCap.save or not ioCap.move or not ioCap.deleteFile then
      return nil, "atomic writes require io.save, io.move and io.deleteFile"
    end
    if type(bytes) ~= "string" then return nil, "file contents must be bytes" end
    local filename, kind = resolve(relative)
    if not filename then return nil, kind end
    if kind == "dir" then return nil, "file destination is a directory" end
    if not replaceExisting and kind then return nil, "file already exists" end
    local ok, err = fs.createFileDir(relative)
    if not ok then return nil, err end
    local prefix = parentOf(relative)
    prefix = prefix and (prefix .. "/") or ""
    local temporary, absolute
    repeat
      serial = serial + 1
      temporary = prefix .. ".openshelf-" .. nonce .. "-" .. serial .. ".tmp"
      absolute, kind = resolve(temporary)
      if not absolute then return nil, kind end
    until kind == false
    ok, err = adapter.call("io", "save", absolute, bytes)
    if ok == true then
      ok, err = adapter.call("io", "move", absolute, filename, replaceExisting)
      if ok == true then return true end
    end
    local cleaned, cleanError = fs.delete(temporary)
    return nil, (err or "atomic file write failed") .. (cleaned and "" or "; temporary cleanup failed: " .. cleanError)
  end

  function fs.writeAtomic(relative, bytes) return write(relative, bytes, true) end
  function fs.createExclusive(relative, bytes) return write(relative, bytes, false) end

  function fs.scanDir(relative)
    local filename, kind = resolve(relative)
    if not filename then return nil, kind end
    if kind == false then return {} end
    if kind ~= "dir" then return nil, "expected a directory" end
    local entries = {}
    local _, err = adapter.call("io", "scanDir", filename, "*", function(name, item)
      entries[#entries + 1] = { name = name, isDirectory = item.isDirectory, isReparsePoint = item.isReparsePoint }
    end)
    if err then return nil, err end
    return entries
  end

  function fs.scanZip(body)
    if not zipBytes(body) then return nil, "expected standard ZIP bytes" end
    return adapter.call("io", "scanZip", body)
  end

  function fs.loadFromZip(body, entry)
    if not zipBytes(body) then return nil, "expected standard ZIP bytes" end
    return adapter.call("io", "loadFromZip", body, entry)
  end

  local function appPath(relative)
    if type(relative) ~= "string" or path.normalize(relative) ~= relative then return nil end
    return appDir .. "/" .. relative
  end
  adapter.storage = {
    read = function(relative)
      local filename = appPath(relative)
      if not filename then return nil, "unsafe app storage path" end
      return fs.read(filename)
    end,
    writeAtomic = function(relative, bytes)
      local filename = appPath(relative)
      if not filename then return nil, "unsafe app storage path" end
      return fs.writeAtomic(filename, bytes)
    end,
  }
  local scoped = ioCap.getAttributes and ioCap.dirExists
  local atomic = scoped and ioCap.createFileDir and ioCap.save and ioCap.move and ioCap.deleteFile
  adapter.capabilities.storage = { read = scoped and ioCap.load, writeAtomic = atomic }
  adapter.capabilities.fs = { read = scoped and ioCap.load, delete = scoped and ioCap.deleteFile,
    writeAtomic = atomic, createExclusive = atomic, createFileDir = scoped and ioCap.createFileDir,
    dirExists = scoped, scanDir = scoped and ioCap.scanDir, scanZip = ioCap.scanZip, loadFromZip = ioCap.loadFromZip }
  adapter.fs, adapter.appDir = fs, appDir
  return adapter
end

return csp
