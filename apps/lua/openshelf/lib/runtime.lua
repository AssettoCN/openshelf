local hash = require("lib/hash")

-- CSP exposes its restricted FFI namespace globally. Standalone LuaJIT loads it as a module.
local uiFfi = ffi
if not uiFfi then
  local ok, module = pcall(require, "ffi")
  if ok then uiFfi = module end
end

local runtime = { baseline = { version = "0.3.1", build = 4302 } }
local functions = {
  web = { "get", "post", "request" },
  io = { "scanZip", "loadFromZip", "load", "save", "createFileDir", "dirExists", "scanDir",
    "deleteFile", "move", "getAttributes" },
  ac = { "uninstallApp", "restartApp", "noticeNewApp", "getPatchVersionCode", "checksumMD5", "checksumSHA256",
    "getFolder", "isLuaAppRunning", "pauseFilesWatching", "getUI", "getSim", "accessAppWindow" },
  ui = {
    "windowSize", "windowHovered", "availableSpace", "setCursor", "rectHovered", "mouseClicked",
    "pushDWriteFont", "popDWriteFont", "measureDWriteText", "dwriteDrawText", "dwriteDrawTextClipped",
    "header", "text", "separator", "textWrapped", "offsetCursorY", "textDisabled",
    "button", "inputText", "setNextItemWidth", "checkbox", "progressBar", "time",
    "childWindow", "availableSpaceX", "sameLine", "getCursor", "getCursorX", "setCursorX",
    "dummy", "beginGroup", "endGroup", "measureText", "itemRectMin", "itemRectMax",
    "drawRect", "drawRectFilled", "drawLine", "drawCircle", "drawText",
    "drawImage", "drawImageRounded", "imageSize", "isImageReady", "imageState", "rectVisible",
    "unloadImage", "setAsynchronousImagesLoading",
    "pushStyleColor", "popStyleColor", "pushStyleVar", "popStyleVar", "pushFont", "popFont",
    "pushDisabled", "popDisabled", "modalDialog",
  },
  storage = { "read", "writeAtomic" },
  clock = { "now", "nowRFC3339" },
}

local function index(value, key)
  return value[key]
end

local function field(value, key)
  local kind = type(value)
  if kind == "table" or kind == "userdata" or kind == "cdata" then
    local ok, result = pcall(index, value, key)
    if ok then return result end
  end
  return nil
end

function runtime.isUiFunction(member)
  local kind = type(member)
  if kind == "function" then return true end
  if kind ~= "cdata" or not uiFfi or type(uiFfi.typeof) ~= "function" then return false end

  -- LuaJIT prints C functions as ctype<R ()> and function pointers as ctype<R (*)()>.
  -- Inspect the type before comparing the value, so unrelated cdata cannot run metamethods.
  local signature = tostring(uiFfi.typeof(member))
  local isFunction = signature:match("^ctype<[^()]+%(%)>$")
    or signature:match("^ctype<[^()]+%(%*[%w_ ]*%)%(%)>$")
  -- Null pointers compare equal to nil and ctype constructors convert to numeric IDs.
  return isFunction ~= nil and member ~= nil and tonumber(member) == nil
end

local function isAvailableFunction(group, member, name)
  if group == "ui" or (group == "ac" and (name == "getUI" or name == "getSim")) then
    return runtime.isUiFunction(member)
  end
  return type(member) == "function"
end

local function normalizeDigest(value, size)
  if type(value) ~= "string" then return nil end
  if #value == size * 2 and not value:find("[^0-9a-fA-F]") then return value:lower() end
  if #value == size then
    return (value:gsub(".", function(byte) return string.format("%02x", byte:byte()) end))
  end
  return nil
end

local function nativeDigest(fn, size, bytes)
  local ok, value = pcall(fn, bytes)
  if ok then return normalizeDigest(value, size) end
  return nil
end

local function selectDigest(fn, size, expected, fallback)
  -- Use a binary input to test digest encoding and confirm NUL bytes are preserved.
  if not fn or nativeDigest(fn, size, "a\0b") ~= expected then return fallback, false end
  return function(bytes, checkpoint)
    if type(bytes) ~= "string" then return fallback(bytes) end
    return nativeDigest(fn, size, bytes) or fallback(bytes, checkpoint)
  end, true
end

local function callResult(label, ok, ...)
  if ok then return ... end
  return nil, label .. " failed: " .. tostring((...))
end

function runtime.new(environment, options)
  local adapter = { capabilities = { checksum = {} }, checksum = {} }
  for group, names in pairs(functions) do
    local namespace = field(environment, group)
    local available, api = {}, {}
    for _, name in ipairs(names) do
      local member = field(namespace, name)
      available[name] = isAvailableFunction(group, member, name)
      if available[name] then api[name] = member end
    end
    adapter.capabilities[group], adapter[group] = available, api
  end
  local webCapabilities = adapter.capabilities.web
  webCapabilities.redirectSafe = field(field(environment, "web"), "redirectSafe") == true
  webCapabilities.followsRedirects = not webCapabilities.redirectSafe and field(options, "redirectPolicy") == "follow"

  local ui = field(environment, "ui")
  for _, name in ipairs({ "StyleColor", "StyleVar", "Font", "WindowFlags", "InputTextFlags", "ImageFit", "Alignment" }) do
    local values = field(ui, name)
    adapter.capabilities.ui[name] = type(values) == "table"
    if adapter.capabilities.ui[name] then adapter.ui[name] = values end
  end
  local scriptOrigin = tonumber(field(field(field(environment, "ac"), "FolderID"), "ScriptOrigin"))
  adapter.capabilities.ac.scriptOrigin = scriptOrigin ~= nil
  adapter.ac.scriptOrigin = scriptOrigin

  local ini = field(field(environment, "ac"), "INIConfig")
  adapter.ac.FolderID = field(field(environment, "ac"), "FolderID")
  local hasIni = type(ini) == "function" or type(field(ini, "load")) == "function"
  adapter.capabilities.ac.INIConfig = hasIni
  if hasIni then adapter.ac.INIConfig = ini end

  function adapter.call(group, name, ...)
    local label = tostring(group) .. "." .. tostring(name)
    local fn = field(field(adapter, group), name)
    if not isAvailableFunction(group, fn, name) then return nil, label .. " is unavailable" end
    return callResult(label, pcall(fn, ...))
  end

  local build = adapter.call("ac", "getPatchVersionCode")
  local status = "unknown"
  if type(build) == "number" and build > 0 and build % 1 == 0 then
    status = build >= runtime.baseline.build and "supported" or "below_baseline"
  else
    build = nil
  end
  adapter.csp = { build = build, status = status }

  adapter.checksum.md5, adapter.capabilities.checksum.md5 = selectDigest(
    adapter.ac.checksumMD5, 16, "70350f6027bce3713f6b76473084309b", hash.md5)
  adapter.checksum.sha256, adapter.capabilities.checksum.sha256 = selectDigest(
    adapter.ac.checksumSHA256, 32, "59b271ae1bbcb1d31d41929817f4b16fb439eb4f31520b5ad1d5ce98920a7138", hash.sha256)
  return adapter
end

return runtime
