local json = require("lib/json")
local path = require("lib/path")
local registry = require("lib/registry")
local schema = require("lib/schema")
local semver = require("lib/semver")

local index = {}
local indexFields = { ["$meta"] = true, apps = true }
local metaFields = { schemaVersion = true, generatedAt = true, source = true, phase = true, count = true,
  rulesVersion = true, selfUpdate = true }
local fingerprintFields = { md5 = true, size = true, generatedAt = true, schemaVersion = true }
local updateFields = { enabled = true, version = true, download_url = true, whole_sha256 = true,
  size = true, min_version = true, published_at = true }
local appFields = { id = true, name = true, summary = true, author = true, version = true, type = true,
  install_target = true, packaging = true, repo = true, tag = true, commit = true, download_url = true,
  whole_sha256 = true, size = true, license = true, homepage = true, tags = true, security = true,
  icon_url = true, icon_sha256 = true, category = true, github_stars = true, downloads = true,
  source = true, source_url = true, min_csp_build = true, strip_outer_dirs = true }
local securityFields = { status = true, rules_version = true, reviewed_at = true, findings = true }
local securityStatuses = { pass = true, warn = true, deny = true }
local severities = { DENY = true, WARN = true }
local categories = { hud = true, driving = true, telemetry = true, vehicle = true, camera = true, utility = true }

function index.validCategory(value)
  return type(value) == "string" and categories[value] == true
end

-- Accept future optional catalog fields without exposing them to consumers.
local function knownObject(value, fields)
  if json.kind(value) ~= "object" then return nil end
  local known = json.object()
  for key, member in pairs(value) do
    if fields[key] then known[key] = member end
  end
  return known
end

local function validStrings(values, limit, validator)
  local size = json.arrayLength(values)
  if not size or (limit and size > limit) then return false end
  local seen = {}
  for i = 1, size do
    local value = values[i]
    if type(value) ~= "string" or not validator(value) or seen[value] then return false end
    seen[value] = true
  end
  return true
end

local function finding(value)
  return severities[value:match("^SEC%-([A-Z]+)%-[0-9][0-9][0-9]$")]
end

local function tag(value)
  return #value <= 32 and value:match("^[a-z0-9][a-z0-9-]*$")
end

local function validLicense(value)
  if type(value) ~= "string" then return false end
  local name, pos = value:match("^([A-Za-z0-9.-]+)()")
  if not name then return false end
  while pos <= #value do
    local op
    op, name, pos = value:match("^ ([A-Z]+) ([A-Za-z0-9.-]+)()", pos)
    if op ~= "OR" and op ~= "AND" and op ~= "WITH" then return false end
  end
  return true
end

local function pinnedArchive(app, host, suffix)
  if suffix:find("?", 1, true) then return false end
  local repo, ref
  if host == "github.com" then
    repo, ref = suffix:match("^/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/archive/(.+)%.zip$")
  elseif host == "codeload.github.com" then
    repo, ref = suffix:match("^/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/zip/(.+)$")
  end
  if not repo or repo:lower() ~= app.repo:lower() then return false end
  for name in repo:gmatch("[^/]+") do
    if name == "." or name == ".." then return false end
  end
  if ref == app.commit then return true end
  local tagRef = ref:match("^refs/tags/(.+)$")
  if not tagRef then return false end
  tagRef = tagRef:gsub("%%([0-9A-Fa-f][0-9A-Fa-f])", function(hex)
    return string.char(tonumber(hex, 16))
  end)
  if tagRef ~= app.tag or tagRef:find("[%%?#%c]") then return false end
  for segment in (tagRef .. "/"):gmatch("(.-)/") do
    if segment == "" or segment == "." or segment == ".." then return false end
  end
  return true
end

function index.validateApp(app)
  local ok, err = schema.object(app, appFields)
  if not ok then return nil, err end
  if not schema.id(app.id, 64) then return nil, "invalid id" end
  if app.type ~= "lua_app" then return nil, "phase 1 requires lua_app" end
  if not schema.text(app.name, 1, 120) then return nil, "invalid name" end
  if not semver.parse(app.version) then return nil, "invalid version" end
  if app.summary ~= nil and not schema.text(app.summary, 0, 300) then return nil, "invalid summary" end
  if app.author ~= nil and not schema.text(app.author, 1, 100) then return nil, "invalid author" end
  if app.homepage ~= nil and not registry.host(app.homepage) then return nil, "invalid homepage" end
  if app.icon_url ~= nil and not schema.httpsUrl(app.icon_url) then return nil, "invalid icon_url" end
  if app.icon_sha256 ~= nil and not schema.hex(app.icon_sha256, 64) then return nil, "invalid icon_sha256" end
  if app.tags ~= nil and not validStrings(app.tags, 10, tag) then return nil, "invalid tags" end
  if app.category ~= nil and not index.validCategory(app.category) then return nil, "invalid category" end
  if app.github_stars ~= nil and not schema.integer(app.github_stars, 0) then return nil, "invalid github_stars" end
  if app.downloads ~= nil and not schema.integer(app.downloads, 0) then return nil, "invalid downloads" end
  if app.source ~= nil and app.source ~= "github" and app.source ~= "csp_appshelf" then return nil, "invalid source" end
  if app.source_url ~= nil and not schema.httpsUrl(app.source_url) then return nil, "invalid source_url" end
  if app.min_csp_build ~= nil and not schema.integer(app.min_csp_build, 0) then return nil, "invalid min_csp_build" end
  if not validLicense(app.license) then return nil, "invalid license" end
  if not schema.integer(app.size, 1) then return nil, "invalid size" end

  local target = path.normalize(app.install_target)
  local folder = target and target:match("^apps/lua/([A-Za-z0-9][A-Za-z0-9._-]*)$")
  if target ~= app.install_target or not folder or #folder > 64 then return nil, "invalid install_target" end
  local appshelf = app.packaging == "appshelf_zip"
  local optionalRepo = appshelf and app.source == "csp_appshelf"
  if (not optionalRepo or app.repo ~= nil)
    and (type(app.repo) ~= "string" or not app.repo:match("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")) then
    return nil, "invalid repo"
  end
  local downloadHost, downloadPath = registry.host(app.download_url)
  if not downloadHost then return nil, "invalid download_url" end
  if app.tag ~= nil and (not schema.text(app.tag, 1, 128) or app.tag:find("[%s%z~^:?*%[%]\\]")) then
    return nil, "invalid tag"
  end
  if app.commit ~= nil and not schema.hex(app.commit, 40) then return nil, "invalid commit" end
  if (app.whole_sha256 ~= nil or app.packaging == "release_zip" or appshelf) and not schema.hex(app.whole_sha256, 64) then
    return nil, "invalid whole_sha256"
  end
  if (appshelf and app.strip_outer_dirs ~= 1) or (not appshelf and app.strip_outer_dirs ~= nil) then
    return nil, "invalid strip_outer_dirs"
  end
  if app.packaging == "source_zip" then
    if not app.tag and not app.commit then return nil, "source_zip requires a tag or commit" end
    if not pinnedArchive(app, downloadHost, downloadPath) then
      return nil, "source_zip download_url must pin the declared GitHub repo and tag or commit"
    end
  elseif app.packaging ~= "release_zip" and not appshelf then
    return nil, "invalid packaging"
  end

  local review = app.security
  if not schema.object(review, securityFields) or not securityStatuses[review.status]
    or not semver.parse(review.rules_version) or not schema.dateTime(review.reviewed_at)
    or (review.findings ~= nil and not validStrings(review.findings, nil, finding)) then
    return nil, "invalid security review"
  end
  return true
end

local function validUpdate(update)
  return schema.object(update, updateFields) and type(update.enabled) == "boolean"
    and semver.parse(update.version) and registry.host(update.download_url)
    and schema.hex(update.whole_sha256, 64) and schema.integer(update.size, 1)
    and (update.min_version == nil or semver.parse(update.min_version))
    and (update.published_at == nil or schema.dateTime(update.published_at))
end

function index.decode(bytes)
  local data, err = json.decode(bytes)
  if data == nil then return nil, err end
  data = knownObject(data, indexFields)
  if not data then return nil, "index: expected an object" end
  local meta = knownObject(data["$meta"], metaFields)
  if not meta then return nil, "$meta: expected an object" end
  data["$meta"] = meta
  local version = schema.v1(meta.schemaVersion)
  if not version then return nil, "invalid index schemaVersion" end
  if meta.phase ~= 1 then return nil, "index must use phase 1" end
  if not schema.dateTime(meta.generatedAt) then return nil, "invalid index generatedAt" end
  if not registry.host(meta.source) then return nil, "invalid index source URL" end
  if meta.rulesVersion ~= nil and not semver.parse(meta.rulesVersion) then return nil, "invalid index rulesVersion" end
  if meta.selfUpdate ~= nil then
    local update = knownObject(meta.selfUpdate, updateFields)
    if version.minor == "0" or not validUpdate(update) then
      return nil, "invalid selfUpdate metadata for index schemaVersion"
    end
    meta.selfUpdate = update
  end
  if json.kind(data.apps) ~= "array" then return nil, "index apps must be an array" end
  if meta.count ~= #data.apps then return nil, "index count does not match apps" end
  local seen = {}
  for i, raw in ipairs(data.apps) do
    local app = knownObject(raw, appFields)
    if not app then return nil, "apps[" .. i .. "]: expected an object" end
    app.security = knownObject(app.security, securityFields)
    if version.minor == "0" and (app.icon_url ~= nil or app.icon_sha256 ~= nil) then
      return nil, "apps[" .. i .. "]: icon fields require index schemaVersion 1.1.0 or newer"
    end
    if (version.minor == "0" or version.minor == "1")
      and (app.category ~= nil or app.github_stars ~= nil or app.downloads ~= nil) then
      return nil, "apps[" .. i .. "]: category and statistics require index schemaVersion 1.2.0 or newer"
    end
    if (version.minor == "0" or version.minor == "1" or version.minor == "2")
      and (app.source ~= nil or app.source_url ~= nil or app.min_csp_build ~= nil
        or app.strip_outer_dirs ~= nil or app.packaging == "appshelf_zip") then
      return nil, "apps[" .. i .. "]: AppShelf fields and packaging require index schemaVersion 1.3.0 or newer"
    end
    local ok, appError = index.validateApp(app)
    if not ok then return nil, "apps[" .. i .. "]: " .. appError end
    if seen[app.id] then return nil, "duplicate app id" end
    seen[app.id] = true
    data.apps[i] = app
  end
  return data
end

function index.decodeFingerprint(bytes)
  local data, err = json.decode(bytes)
  if data == nil then return nil, err end
  local ok
  ok, err = schema.object(data, fingerprintFields)
  if not ok then return nil, "index-md5: " .. err end
  if not schema.hex(data.md5, 32) then return nil, "invalid index-md5 digest" end
  if not schema.integer(data.size, 0) then return nil, "invalid index-md5 size" end
  if not schema.dateTime(data.generatedAt) then return nil, "invalid index-md5 generatedAt" end
  if not schema.v1(data.schemaVersion) then return nil, "invalid index-md5 schemaVersion" end
  return data
end

return index
