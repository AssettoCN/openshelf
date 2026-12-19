local json = require("lib/json")

local scale = {
  modes = { "auto", 1, 1.25, 1.5, 1.75, 2 },
  width = 780, height = 540,
}
local settingsFile = "ui-settings.json"
local windowId = "IMGUI_LUA_openshelf_main"

local function validMode(mode)
  for _, allowed in ipairs(scale.modes) do
    if mode == allowed then return true end
  end
  return false
end

local function positive(value)
  return type(value) == "number" and value > 0 and value < math.huge and value or nil
end

local function readDisplay(ac)
  if not ac then return 1 end
  local uiOk, dpi = pcall(function() return positive(ac.getUI().uiScale) end)
  local simOk, width, height, triple = pcall(function()
    local sim = ac.getSim()
    local size = sim.windowSize
    return size and positive(size.x), size and positive(size.y), sim.isTripleMode
  end)
  if not uiOk then dpi = nil end
  if not simOk then width, height = nil, nil end

  -- ASS-184 uses the render resolution in physical pixels, before CSP UI scaling.
  local resolution = math.max(1, math.min(2, (height or 1080) / 1080))
  local auto = math.floor(math.min(2, math.max(dpi or 1, resolution)) * 4 + 0.5) / 4
  if not dpi or not width or not height then return auto end

  -- CSP 0.3.x applies UI scale to ImGui window accessors (see the
  -- 0.3.0-preview110 changelog). Convert the single-screen size to their units.
  local screenWidth = triple and width / 3 or width
  return auto, screenWidth / dpi, height / dpi
end

local function initializeWindow(ac, vec2, screenWidth, screenHeight, requested)
  if not ac or not ac.accessAppWindow or not vec2 or not screenWidth or not screenHeight then return end
  local targetW = math.floor(math.min(scale.width * requested, screenWidth * 0.85))
  local targetH = math.floor(math.min(scale.height * requested, screenHeight * 0.85))
  if targetW < 1 or targetH < 1 then return end
  local ok, initialized = pcall(function()
    local window = ac.accessAppWindow(windowId)
    if not window then return false end
    local size = window:size()
    if not size or not positive(size.x) or not positive(size.y) then return false end
    if size.x < targetW or size.y < targetH then
      return window:resize(vec2(targetW, targetH)) ~= false
    end
    return true
  end)
  return ok and initialized
end

function scale.new(adapter, vec2, onSaveError)
  local ac, storage = adapter and adapter.ac, adapter and adapter.storage
  local settings = { uiScaleMode = "auto", scaledWindowInitialized = false }
  if storage and storage.read then
    local ok, bytes = pcall(storage.read, settingsFile)
    local saved = ok and bytes and json.decode(bytes)
    if json.kind(saved) == "object" and validMode(saved.uiScaleMode) then
      settings.uiScaleMode = saved.uiScaleMode
      settings.scaledWindowInitialized = saved.scaledWindowInitialized == true
    end
  end

  local pending = not settings.scaledWindowInitialized
  local function save()
    local bytes = assert(json.encode(settings))
    local ok, written = pcall(function() return storage and storage.writeAtomic(settingsFile, bytes) end)
    if (not ok or written ~= true) and onSaveError then onSaveError() end
  end

  return {
    mode = function() return settings.uiScaleMode end,
    setMode = function(mode)
      if not validMode(mode) or mode == settings.uiScaleMode then return end
      settings.uiScaleMode, settings.scaledWindowInitialized, pending = mode, false, true
      save()
    end,
    requested = function()
      local auto, screenWidth, screenHeight = readDisplay(ac)
      local mode = settings.uiScaleMode
      local requested = mode == "auto" and auto or mode
      if pending then
        -- Leave the disk marker unset if CSP can't access the window this session.
        pending = false
        if initializeWindow(ac, vec2, screenWidth, screenHeight, requested) then
          settings.scaledWindowInitialized = true
          save()
        end
      end
      return requested
    end,
  }
end

function scale.effective(requested, width, height)
  -- ASS-184's 640 dp width guard also needs the ASS-182 minimum logical height
  -- on short windows, otherwise the category buttons overlap the pinned footer.
  return math.min(requested, width / 640, height / 460)
end

return scale
