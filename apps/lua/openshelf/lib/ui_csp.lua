local isUiFunction = require("lib/runtime").isUiFunction

local backend = {}

-- P3d dark palette. Semantic pairs and floating surfaces use the dark OKLCH tokens in sRGB.
local palette = {
  paper = { 13, 12, 12 }, card = { 22, 20, 20 }, well = { 17, 15, 15 },
  tonalHi = { 31, 28, 28 }, tonalDeep = { 40, 36, 36 }, surfaceFloat = { 29, 23, 23 },
  ink = { 242, 239, 239 }, body = { 189, 184, 184 }, muted = { 146, 140, 140 }, rule = { 41, 37, 37 },
  accent = { 196, 38, 42 }, accentHi = { 214, 52, 54 }, accentInk = { 253, 251, 251 },
  accentContainer = { 56, 26, 28 }, accentContainerHi = { 76, 25, 24 }, accentContainerInk = { 247, 217, 216 },
  successSurface = { 5, 38, 20 }, success = { 139, 217, 166 },
  warningSurface = { 54, 34, 2 }, warning = { 244, 197, 125 },
  dangerSurface = { 63, 20, 20 }, danger = { 255, 172, 169 },
}

local iconSize, iconRadius, imageInset = 36, 10, 5
local toneAliases = { cool = "success", status = "success" }
local badgeSurfaces = { success = "successSurface", warning = "warningSurface", danger = "dangerSurface" }

local function has(ui, ...)
  for i = 1, select("#", ...) do
    if not isUiFunction(ui[select(i, ...)]) then return false end
  end
  return true
end

function backend.new(ui, vec2, rgbm)
  local view, colors = {}, {}
  local styles, vars, fonts, flags = ui.StyleColor or {}, ui.StyleVar or {}, ui.Font or {}, ui.WindowFlags or {}
  local styler = rgbm and has(ui, "pushStyleColor", "popStyleColor")
  local canSetVars = has(ui, "pushStyleVar", "popStyleVar")
  local canSetFont = has(ui, "pushFont", "popFont")
  local canDraw = vec2 and rgbm and has(ui, "getCursor", "drawRectFilled", "dummy")
  local canDrawImages = canDraw and has(ui, "isImageReady") and (has(ui, "drawImageRounded") or has(ui, "drawImage"))
  local canDrawCards = canDraw and has(ui, "availableSpaceX", "beginGroup", "endGroup",
    "getCursorX", "setCursorX", "offsetCursorY", "itemRectMax")
  local previousCards, currentCards = {}, {}
  local dialogKey, rightEdge, imageLoadingConfigured
  local imageRevisions, missingImages = {}, {}
  if rgbm then
    for name, rgb in pairs(palette) do
      colors[name] = rgbm(rgb[1] / 255, rgb[2] / 255, rgb[3] / 255, 1)
    end
    colors.transparent = rgbm(0, 0, 0, 0)
  end

  local function withColors(theme, draw)
    local count = 0
    if styler then
      for key, tone in pairs(theme) do
        if styles[key] ~= nil then
          ui.pushStyleColor(styles[key], colors[tone])
          count = count + 1
        end
      end
    end
    local result = draw()
    if count > 0 then ui.popStyleColor(count) end
    return result
  end

  local function withVars(values, draw)
    local count = 0
    if canSetVars then
      for key, value in pairs(values) do
        if vars[key] ~= nil then
          ui.pushStyleVar(vars[key], value)
          count = count + 1
        end
      end
    end
    local result = draw()
    if count > 0 then ui.popStyleVar(count) end
    return result
  end

  local function withFont(name, draw)
    if not name or not canSetFont or fonts[name] == nil then return draw() end
    ui.pushFont(fonts[name])
    draw()
    ui.popFont()
  end

  local function withDisabled(enabled, draw)
    local disabled = not enabled and has(ui, "pushDisabled", "popDisabled")
    if disabled then ui.pushDisabled() end
    local clicked = draw()
    if disabled then ui.popDisabled() end
    return enabled and clicked
  end

  local function width()
    local available = ui.availableSpaceX and ui.availableSpaceX() or 0
    if rightEdge and ui.getCursorX then available = math.min(available, rightEdge - ui.getCursorX()) end
    return math.max(0, available)
  end

  function view.text(value, tone, font)
    local draw = ui.textWrapped or ui.text
    if not draw then return end
    withFont(font == "mono" and "Monospace" or font, function()
      withColors({ Text = toneAliases[tone] or tone or "body" }, function()
        if rightEdge and ui.textWrapped and ui.getCursorX then
          ui.textWrapped(value, ui.getCursorX() + width())
        else
          draw(value)
        end
      end)
    end)
  end

  local panelColors = {
    WindowBg = "paper", ChildBg = "paper", PopupBg = "surfaceFloat",
    Text = "ink", TextDisabled = "muted", Border = "rule", BorderShadow = "transparent", Separator = "rule",
    FrameBg = "tonalHi", FrameBgHovered = "tonalDeep", FrameBgActive = "accentContainer",
    CheckMark = "accentHi", PlotHistogram = "accent", NavHighlight = "accentHi",
  }

  local frameVars = { FrameRounding = 10, FrameBorderSize = 0, FramePadding = vec2 and vec2(8, 4),
    ItemSpacing = vec2 and vec2(8, 6) }
  local outlineVars = { FrameBorderSize = 1 }
  local panelVars = { WindowPadding = vec2 and vec2(12, 12) }
  local progressColors = { FrameBg = "rule" }

  function view.panel(draw)
    previousCards, currentCards = currentCards, {}
    withColors(panelColors, function()
      withVars(frameVars, function()
        withVars(panelVars, function()
          if vec2 and ui.childWindow and flags.AlwaysUseWindowPadding then
            ui.childWindow("OpenShelf panel", vec2(0, 0), false, flags.AlwaysUseWindowPadding, draw)
          else
            draw()
          end
        end)
      end)
    end)
  end

  function view.line()
    if ui.separator then ui.separator() end
  end

  function view.brand(title, subtitle)
    view.text(title, "ink", "Title")
    view.text(subtitle, "muted")
  end

  function view.iconVisible()
    if not canDrawImages or width() < iconSize then return false end
    if not ui.rectVisible then return true end
    local cursor = ui.getCursor()
    return ui.rectVisible(cursor, vec2(cursor.x + iconSize, cursor.y + iconSize))
  end

  local function drawIcon(filename, revision, top, bottom)
    if not canDrawImages or type(filename) ~= "string" or filename:find("://", 1, true) then return false end
    if not imageLoadingConfigured then
      imageLoadingConfigured = true
      if has(ui, "setAsynchronousImagesLoading") then pcall(ui.setAsynchronousImagesLoading, true) end
    end
    if revision and imageRevisions[filename] ~= revision then
      if imageRevisions[filename] and has(ui, "unloadImage") then pcall(ui.unloadImage, filename) end
      imageRevisions[filename] = revision
      missingImages[filename] = nil
    end
    if missingImages[filename] then return false end
    local ok, ready = pcall(ui.isImageReady, filename)
    if not ok then
      missingImages[filename] = true
      return false
    end
    if ready ~= true then
      if has(ui, "imageState") then
        local read, state = pcall(ui.imageState, filename)
        if read and state == "missing" then missingImages[filename] = true end
      end
      return false
    end
    if has(ui, "drawImageRounded") then
      local roundedTop, roundedBottom = top, bottom
      -- Unlike drawImage, the rounded variant has no Fit parameter.
      if has(ui, "imageSize") then
        local measured, size = pcall(ui.imageSize, filename)
        if measured and size and size.x > 0 and size.y > 0 and size.x ~= size.y then
          local side = iconSize - 2 * imageInset
          local scale = side / math.max(size.x, size.y)
          local dx, dy = (side - size.x * scale) / 2, (side - size.y * scale) / 2
          roundedTop, roundedBottom = vec2(top.x + dx, top.y + dy), vec2(bottom.x - dx, bottom.y - dy)
        end
      end
      local drawn, result = pcall(ui.drawImageRounded, filename, roundedTop, roundedBottom, nil, nil, nil, 7)
      if drawn and result ~= false then return true end
    end
    if has(ui, "drawImage") then
      local fit = ui.ImageFit and ui.ImageFit.Fit
      local drawn, result = pcall(ui.drawImage, filename, top, bottom, nil, nil, nil, fit)
      if drawn and result ~= false then return true end
    end
    missingImages[filename] = true
    return false
  end

  function view.title(title, icon, image, revision)
    if icon and canDraw and width() >= iconSize then
      local cursor = ui.getCursor()
      local function point(x, y) return vec2(cursor.x + x, cursor.y + y) end
      local function line(x, y, endX, endY) ui.drawLine(point(x, y), point(endX, endY), colors.ink) end
      ui.drawRectFilled(cursor, point(iconSize, iconSize), colors.tonalHi, iconRadius)
      local imageEnd = iconSize - imageInset
      if not drawIcon(image, revision, point(imageInset, imageInset), point(imageEnd, imageEnd)) then
        if icon == "radar" and has(ui, "drawCircle", "drawLine") then
          ui.drawCircle(point(18, 18), 10, colors.muted, 24)
          ui.drawCircle(point(18, 18), 5, colors.muted, 20)
          line(18, 18, 25, 11)
        elseif icon == "flashlight" and has(ui, "drawLine") then
          ui.drawRectFilled(point(15, 17), point(21, 28), colors.ink, 2)
          line(12, 17, 16, 12)
          line(24, 17, 20, 12)
          line(12, 17, 24, 17)
          line(18, 10, 18, 7)
        else
          ui.drawRectFilled(point(12, 12), point(24, 24), colors.muted, 3)
        end
      end
      ui.dummy(vec2(iconSize, iconSize))
      if ui.sameLine and width() >= 135 then ui.sameLine() end
    end
    view.text(title, "ink")
  end

  function view.card(key, _warning, draw, surface)
    local outer = width()
    if not canDrawCards or outer < 64 then
      view.line()
      draw()
      return
    end
    local start = ui.getCursor()
    local pad = 12
    local last = previousCards[key]
    -- Reuse the last measured height for the fill. The group sizes itself from
    -- its wrapped content each frame, leaving scrolling to the outer panel.
    if last and last.width == outer then
      ui.drawRectFilled(start, vec2(start.x + outer, start.y + last.height), colors[surface or "card"], 14)
    end
    ui.beginGroup(outer)
    ui.offsetCursorY(pad)
    ui.setCursorX(start.x + pad)
    ui.beginGroup(outer - pad * 2)
    local savedEdge = rightEdge
    rightEdge = start.x + outer - pad
    draw()
    rightEdge = savedEdge
    ui.endGroup()
    ui.offsetCursorY(pad)
    ui.dummy(vec2(1, 1))
    ui.endGroup()
    local height = ui.itemRectMax().y - start.y
    currentCards[key] = { width = outer, height = height }
  end

  function view.badges(labels, tone)
    local semantic = toneAliases[tone] or tone
    local fill = badgeSurfaces[semantic]
    local ink = fill and semantic or "muted"
    local room = width()
    for i, label in ipairs(labels) do
      local size = ui.measureText and ui.measureText(label)
      if canDraw and ui.drawText and size and size.x + 10 <= width() then
        local w, h = size.x + 10, size.y + 4
        local pos = ui.getCursor()
        local finish = vec2(pos.x + w, pos.y + h)
        ui.drawRectFilled(pos, finish, colors[fill or "tonalHi"], 8)
        ui.drawText(label, vec2(pos.x + 5, pos.y + 2), colors[ink])
        ui.dummy(vec2(w, h))
        room = room - w - 6
        local nextLabel = labels[i + 1]
        if ui.sameLine and nextLabel and ui.measureText(nextLabel).x + 10 <= room then
          ui.sameLine(0, 6)
        else
          room = width()
        end
      else
        view.text(label, ink)
        room = width()
      end
    end
  end

  local buttonColors = {
    primary = { Button = "accent", ButtonHovered = "accentHi", ButtonActive = "accent", Text = "accentInk" },
    neutral = { Button = "tonalHi", ButtonHovered = "tonalDeep", ButtonActive = "card", Text = "ink" },
    outline = { Button = "paper", ButtonHovered = "tonalHi", ButtonActive = "tonalDeep", Text = "ink" },
    tab = { Button = "paper", ButtonHovered = "tonalHi", ButtonActive = "tonalDeep", Text = "muted" },
    ["tab-active"] = { Button = "accentContainer", ButtonHovered = "accentContainerHi",
      ButtonActive = "accentContainer", Text = "accentContainerInk" },
  }

  function view.buttons(controls)
    local halfWidth = math.floor((width() - 8) / 2)
    local choice
    local sideBySide = vec2 and ui.sameLine and ui.measureText and #controls == 2
    if sideBySide then
      for _, item in ipairs(controls) do
        if ui.measureText(item.label).x + 16 > halfWidth then sideBySide = false end
      end
    end
    for i, item in ipairs(controls) do
      if sideBySide and i == 2 then ui.sameLine(0, 8) end
      local tone = item.tone == "outline" and "outline" or item.enabled and item.tone or "neutral"
      local label = item.label .. "###" .. item.id
      local size = sideBySide and vec2(halfWidth, 0) or nil
      if ui.button and withColors(buttonColors[tone], function()
        local function click()
          return withDisabled(item.enabled, function() return ui.button(label, size) end)
        end
        if tone == "outline" then return withVars(outlineVars, click) end
        return click()
      end) then
        choice = item
      elseif not ui.button then
        view.text(item.label, "muted")
      end
    end
    return choice
  end

  function view.input(id, placeholder, value)
    if not ui.inputText then return value end
    local flag = ui.InputTextFlags and ui.InputTextFlags.Placeholder
    if not flag then view.text(placeholder, "muted") end
    if ui.setNextItemWidth and width() > 0 then ui.setNextItemWidth(width()) end
    return ui.inputText((flag and placeholder or "") .. "###" .. id, value, flag)
  end

  function view.checkbox(label, id, checked, enabled)
    if ui.checkbox then
      return withDisabled(enabled, function() return ui.checkbox(label .. "###" .. id, checked) end)
    end
    return view.buttons({ { label = checked and "已启用" or "已停用", id = id, enabled = enabled } }) ~= nil
  end

  function view.progress(fraction)
    local barWidth, height = width(), 4
    if barWidth <= 0 then return end
    if fraction ~= nil and ui.progressBar and vec2 then
      withColors(progressColors, function() ui.progressBar(fraction, vec2(barWidth, height), "") end)
    elseif fraction == nil and canDraw then
      local start = ui.getCursor()
      local segment = barWidth * 0.28
      local phase = (ui.time and ui.time() or 0.5) % 1.2 / 1.2
      local x = start.x + (barWidth - segment) * (1 - math.abs(2 * phase - 1))
      ui.drawRectFilled(start, vec2(start.x + barWidth, start.y + height), colors.rule, height / 2)
      ui.drawRectFilled(vec2(x, start.y), vec2(x + segment, start.y + height), colors.accent, height / 2)
      ui.dummy(vec2(barWidth, height))
    end
  end

  if ui.modalDialog then
    function view.modal(key, draw, dismiss)
      if dialogKey == key then return end
      dialogKey = key
      ui.modalDialog("OpenShelf", function()
        local savedEdge = rightEdge
        if ui.getCursorX then rightEdge = ui.getCursorX() + 280 end
        local closed = withColors(panelColors, function() return withVars(frameVars, draw) end)
        rightEdge = savedEdge
        return closed
      end, true, function()
        if dialogKey == key then dialogKey = nil end
        dismiss()
      end)
    end
  end

  return view
end

return backend
