local hash = require("lib/hash")
local json = require("lib/json")
local path = require("lib/path")
local schema = require("lib/schema")
local semver = require("lib/semver")

local archive = {}
local MiB = 1024 * 1024
local packagingKinds = { release_zip = true, source_zip = true, appshelf_zip = true }

local function validatePackaging(app)
  if not packagingKinds[app.packaging] then return nil, "invalid packaging" end
  if app.packaging == "appshelf_zip" and app.strip_outer_dirs ~= 1 then
    return nil, "appshelf_zip requires strip_outer_dirs = 1"
  end
  return true
end

function archive.target(value)
  if type(value) ~= "string" or path.normalize(value) ~= value then return nil end
  local folder = value:match("^apps/lua/([A-Za-z0-9][A-Za-z0-9._-]*)$")
  if folder and #folder <= 64 then return folder end
  return nil
end

function archive.verify(adapter, app, body, limits, checkpoint)
  limits = limits or {}
  if type(body) ~= "string" or not schema.integer(app.size, 1) or #body ~= app.size then
    return nil, "archive size mismatch"
  end
  if #body > (limits.archiveBytes or 128 * MiB) then return nil, "archive exceeds compressed size limit" end
  local ok, err = validatePackaging(app)
  if not ok then return nil, err end
  local expected = app.whole_sha256
  if (expected ~= nil or app.packaging ~= "source_zip") and not schema.hex(expected, 64) then
    return nil, "invalid or missing whole_sha256"
  end
  if checkpoint then checkpoint() end
  local digest
  local checksum = adapter.checksum and adapter.checksum.sha256
  if type(checksum) == "function" then
    local ok, value = pcall(checksum, body, checkpoint)
    if ok and schema.hex(value, 64) then digest = value end
  end
  digest = digest or hash.sha256(body, checkpoint)
  if expected and digest ~= expected then return nil, "archive SHA-256 mismatch" end
  return digest
end

local function zipCall(fs, method, ...)
  if type(fs[method]) ~= "function" then return nil, method .. " is unavailable" end
  local ok, value, err = pcall(fs[method], ...)
  if not ok then return nil, method .. " failed" end
  return value, err
end

local function register(tree, relative, directory)
  local current = ""
  local folded = path.caseKey(relative)
  for segment in relative:gmatch("[^/]+") do
    current = current == "" and segment or current .. "/" .. segment
    local key = folded:sub(1, #current)
    local final = current == relative
    local isFile = final and not directory
    local existing = tree[key]
    if existing then
      if existing.name ~= current or existing.file ~= isFile or (final and existing.explicit) then
        return nil, "duplicate or conflicting archive path"
      end
      if final then existing.explicit = true end
    else
      tree[key] = { name = current, file = isFile, explicit = final }
    end
  end
  return true
end

local function destination(app, normalized, directory, root)
  if app.packaging == "release_zip" then
    local target = app.install_target
    if normalized:sub(1, #target + 1) == target .. "/" then return normalized end
    if directory and (normalized == target or target:sub(1, #normalized + 1) == normalized .. "/") then
      return normalized
    end
    return nil, "release entry is outside install_target"
  end
  local outer, inner = normalized:match("^([^/]+)/(.+)$")
  outer = outer or normalized
  if root and root ~= outer then return nil, "archive has multiple outer directories" end
  if not inner and not directory then return nil, "archive contains a root file" end
  return inner and (app.install_target .. "/" .. inner) or app.install_target, nil, outer
end

-- Read each safe entry into bounded staging before the first filesystem mutation.
function archive.prepare(fs, app, body, limits, checkpoint)
  limits = limits or {}
  if not archive.target(app.install_target) then return nil, "invalid install_target" end
  local ok, err = validatePackaging(app)
  if not ok then return nil, err end
  if type(body) ~= "string" or #body == 0 then return nil, "empty archive body" end
  if #body > (limits.archiveBytes or 128 * MiB) then return nil, "archive exceeds compressed size limit" end
  if checkpoint then checkpoint() end
  local entries
  entries, err = zipCall(fs, "scanZip", body)
  if err then return nil, err end
  local count = json.arrayLength(entries)
  if not count or count == 0 then return nil, "empty or malformed ZIP directory" end
  if count > (limits.entries or 5000) then return nil, "archive exceeds entry limit" end

  local tree, bindings, files, content = {}, {}, {}, {}
  local root
  for _, entry in ipairs(entries) do
    if checkpoint then checkpoint() end
    if type(entry) ~= "string" or #entry > 512 or entry:find("\\", 1, true) then
      return nil, "unsafe archive entry"
    end
    local directory = entry:sub(-1) == "/"
    local relative = directory and entry:sub(1, -2) or entry
    local normalized = path.normalize(relative)
    if not normalized then return nil, "unsafe archive entry" end
    local ok
    ok, err = register(tree, normalized, directory)
    if not ok then return nil, err end
    local target, nextRoot
    target, err, nextRoot = destination(app, normalized, directory, root)
    if not target then return nil, err end
    root = nextRoot or root
    bindings[#bindings + 1] = { entry = entry, target = target, directory = directory }
  end

  local total = 0
  for _, binding in ipairs(bindings) do
    if checkpoint then checkpoint() end
    local bytes
    bytes, err = zipCall(fs, "loadFromZip", body, binding.entry)
    if err then return nil, err end
    if binding.directory then
      if bytes ~= nil and bytes ~= "" then return nil, "ZIP directory entry contains data" end
    else
      if type(bytes) ~= "string" then return nil, "ZIP file could not be extracted" end
      total = total + #bytes
      if #bytes > (limits.fileBytes or 32 * MiB) or total > (limits.expandedBytes or 256 * MiB) then
        return nil, "archive exceeds expanded size limit"
      end
      files[#files + 1], content[binding.target] = binding.target, bytes
    end
  end
  if #files == 0 then return nil, "ZIP contains no files" end
  local unique
  unique, err = path.checkUnique(files)
  if not unique then return nil, err end
  table.sort(files)
  return { files = files, size = total, read = function(filename) return content[filename] end }
end

local function manifestFields(ini)
  if type(ini) ~= "string" or #ini > 64 * 1024 or ini:find("%z") then return nil end
  local fields, section = {}
  ini = ini:gsub("^\239\187\191", "")
  for line in ini:gmatch("[^\r\n]+") do
    line = line:gsub("[;#].*$", "")
    local heading = line:match("^%s*%[([^%]]+)%]%s*$")
    if heading then section = heading:upper() end
    local key, value = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
    if key and section then
      key = key:upper()
      if section == "ABOUT" and key == "NAME" then
        fields.name = value
      elseif section == "ABOUT" and key == "VERSION" then
        if fields.version ~= nil then fields.duplicateVersion = true end
        fields.version = value
      elseif section:match("^WINDOW_.+$") and key == "FUNCTION_MAIN"
        and value:match("^[A-Za-z_][A-Za-z0-9_]*$") then
        fields.main = true
      end
    end
  end
  return fields
end

function archive.manifestVersion(ini, allowShortVersion)
  local fields = manifestFields(ini)
  if not fields or fields.duplicateVersion or not fields.version then return nil end
  local version = fields.version
  if semver.parse(version) then return version end
  if not allowShortVersion then return nil end
  local major, minor = version:match("^([0-9]+)%.([0-9]+)$")
  if not major then return nil end
  major = major:match("[1-9][0-9]*$") or "0"
  minor = minor:match("[1-9][0-9]*$") or "0"
  return major .. "." .. minor .. ".0"
end

local function compileEntry(source, filename)
  if source and source:byte(1) == 27 then return nil, "archive Lua entry must be source text: " .. filename end
  if not source or not source:find("%S") or source:find("%z") then
    return nil, "archive requires a nonempty main Lua script named " .. filename
  end
  local ok, chunk
  -- Parse text only and discard the resulting function without calling it.
  if type(loadstring) == "function" then
    ok, chunk = pcall(loadstring, source, "@" .. filename, "t")
  elseif type(load) == "function" then
    local function readSource()
      local text = source
      source = nil
      return text
    end
    ok, chunk = pcall(load, readSource, "@" .. filename, "t")
  end
  if not ok then return nil, "Lua source compiler is unavailable" end
  if type(chunk) ~= "function" then return nil, "archive Lua entry has invalid syntax: " .. filename end
  return true
end

function archive.validateRunnable(prepared, target)
  local folder = archive.target(target)
  if not folder then return nil, "invalid install_target" end
  local files = {}
  for _, filename in ipairs(prepared.files) do files[path.caseKey(filename)] = filename end
  local function read(relative)
    local filename = files[path.caseKey(target .. "/" .. relative)]
    return filename and prepared.read(filename)
  end
  local manifest = manifestFields(read("manifest.ini"))
  if not manifest then return nil, "archive requires a usable manifest.ini" end
  if not manifest.name or manifest.name == "" or not manifest.main then
    return nil, "archive manifest.ini requires [ABOUT] NAME and [WINDOW_*] FUNCTION_MAIN"
  end
  local filename = folder .. ".lua"
  return compileEntry(read(filename), filename)
end

return archive
