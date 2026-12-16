local backend = {}

-- Pit Lane v2 palette converted from OKLCH to sRGB.
local palette = {
  paper = { 13, 16, 19 }, card = { 21, 25, 28 }, well = { 6, 8, 11 },
  ink = { 236, 239, 242 }, body = { 199, 203, 208 }, muted = { 160, 165, 171 },
  rule = { 45, 49, 53 }, strongRule = { 100, 106, 112 },
  accent = { 201, 13, 35 }, deep = { 165, 0, 19 }, warning = { 255, 110, 104 },
  accentInk = { 248, 250, 253 }, redSoft = { 57, 23, 21 },
  cool = { 184, 198, 212 }, coolSoft = { 28, 33, 38 },
}

local function has(ui, ...)
  for i = 1, select("#", ...) do
    if type(ui[select(i, ...)]) ~= "function" then return false end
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
  local canDrawImages = canDraw and has(ui, "drawImage", "isImageReady")
  local canDrawCards = canDraw and has(ui, "availableSpaceX", "beginGroup", "endGroup", "drawRect",
    "getCursorX", "setCursorX", "offsetCursorY", "itemRectMax")
  local previousCards, currentCards = {}, {}
  local dialogKey, rightEdge, imageLoadingConfigured
  local imageRevisions, missingImages = {}, {}
  if rgbm then
    for name, rgb in pairs(palette) do
      colors[name] = rgbm(rgb[1] / 255, rgb[2] / 255, rgb[3] / 255, 1)
    end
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
      withColors({ Text = tone or "body" }, function()
        if rightEdge and ui.textWrapped and ui.getCursorX then
          ui.textWrapped(value, ui.getCursorX() + width())
        else
          draw(value)
        end
      end)
    end)
  end

  local panelColors = {
    ChildBg = "paper", Text = "ink", TextDisabled = "muted", Border = "rule", Separator = "rule",
    FrameBg = "well", FrameBgHovered = "card", FrameBgActive = "coolSoft",
    CheckMark = "cool", PlotHistogram = "accent", NavHighlight = "cool",
  }

  function view.panel(draw)
    previousCards, currentCards = currentCards, {}
    withColors(panelColors, function()
      withVars({ FrameRounding = 6, FrameBorderSize = 1, ItemSpacing = vec2 and vec2(8, 6),
        WindowPadding = vec2 and vec2(12, 12) }, function()
        if vec2 and ui.childWindow and flags.AlwaysUseWindowPadding then
          ui.childWindow("OpenShelf panel", vec2(0, 0), false, flags.AlwaysUseWindowPadding, draw)
        else
          draw()
        end
      end)
    end)
  end

  function view.line()
    if ui.separator then ui.separator() end
  end

  local function stripe(w, h)
    local cursor = ui.getCursor()
    ui.drawRectFilled(cursor, vec2(cursor.x + w, cursor.y + h), colors.accent)
    ui.dummy(vec2(w, h))
  end

  function view.brand(title, subtitle)
    if canDraw and width() > 0 then stripe(width(), 2) end
    if canDraw and ui.sameLine and width() >= 130 then
      stripe(4, 19)
      ui.sameLine()
    end
    view.text(title, "ink", "Title")
    view.text(subtitle, "muted")
  end

  function view.iconVisible()
    if not canDrawImages or width() < 30 then return false end
    if not ui.rectVisible then return true end
    local cursor = ui.getCursor()
    return ui.rectVisible(cursor, vec2(cursor.x + 30, cursor.y + 30))
  end

  local function drawIcon(filename, revision, top, bottom)
    if not canDrawImages or type(filename) ~= "string" or filename:find("://", 1, true) then return false end
    if not imageLoadingConfigured then
      imageLoadingConfigured = true
      if ui.setAsynchronousImagesLoading then pcall(ui.setAsynchronousImagesLoading, true) end
    end
    if revision and imageRevisions[filename] ~= revision then
      if imageRevisions[filename] and ui.unloadImage then pcall(ui.unloadImage, filename) end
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
      if ui.imageState then
        local read, state = pcall(ui.imageState, filename)
        if read and state == "missing" then missingImages[filename] = true end
      end
      return false
    end
    local fit = ui.ImageFit and ui.ImageFit.Fit
    local drawn, result = pcall(ui.drawImage, filename, top, bottom, nil, nil, nil, fit)
    if drawn and result ~= false then return true end
    missingImages[filename] = true
    return false
  end

  function view.title(title, icon, image, revision)
    if icon and canDraw and has(ui, "drawRect", "drawLine", "drawCircle") then
      local cursor = ui.getCursor()
      local function point(x, y) return vec2(cursor.x + x, cursor.y + y) end
      local function line(x, y, endX, endY) ui.drawLine(point(x, y), point(endX, endY), colors.ink) end
      if width() >= 30 then
        ui.drawRectFilled(cursor, point(30, 30), colors.well, 5)
        ui.drawRect(cursor, point(30, 30), colors.rule, 5)
        if not drawIcon(image, revision, point(2, 2), point(28, 28)) then
          if icon == "radar" then
            ui.drawCircle(point(15, 15), 9, colors.muted, 24)
            ui.drawCircle(point(15, 15), 5, colors.muted, 20)
            line(15, 15, 21, 9)
          elseif icon == "flashlight" then
            ui.drawRect(point(12, 14), point(18, 24), colors.ink, 1)
            line(10, 14, 13, 10)
            line(20, 14, 17, 10)
            line(10, 14, 20, 14)
            line(15, 9, 15, 6)
          else
            ui.drawRect(point(10, 10), point(20, 20), colors.muted, 2)
          end
        end
        ui.dummy(vec2(30, 30))
        if ui.sameLine and width() >= 135 then ui.sameLine() end
      end
    end
    view.text(title, "ink")
  end

  function view.card(key, warning, draw, surface)
    local outer = width()
    if not canDrawCards or outer < 64 then
      view.line()
      draw()
      return
    end
    local start = ui.getCursor()
    local pad = 10
    local last = previousCards[key]
    -- Reuse the last measured height for the fill. The group sizes itself from
    -- its wrapped content each frame, leaving scrolling to the outer panel.
    if last and last.width == outer then
      ui.drawRectFilled(start, vec2(start.x + outer, start.y + last.height), colors[surface or "card"], 10)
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
    ui.drawRect(start, vec2(start.x + outer, start.y + height), colors.rule, 10)
    if warning then
      ui.drawRectFilled(vec2(start.x, start.y + 8), vec2(start.x + 2, start.y + height - 8), colors.accent, 1)
    end
  end

  function view.badges(labels, tone)
    local ink, fill = "muted", "paper"
    if tone == "warning" then ink, fill = "warning", "redSoft" end
    if tone == "status" then ink, fill = "cool", "coolSoft" end
    local room = width()
    for i, label in ipairs(labels) do
      local size = ui.measureText and ui.measureText(label)
      if canDraw and ui.drawText and size and size.x + 10 <= width() then
        local w, h = size.x + 10, size.y + 4
        local pos = ui.getCursor()
        local finish = vec2(pos.x + w, pos.y + h)
        ui.drawRectFilled(pos, finish, colors[fill], 4)
        if ui.drawRect then ui.drawRect(pos, finish, colors.rule, 4) end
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
    primary = { Button = "accent", ButtonHovered = "deep", ButtonActive = "deep", Border = "accent", Text = "accentInk" },
    neutral = { Button = "card", ButtonHovered = "coolSoft", ButtonActive = "rule", Border = "strongRule", Text = "ink" },
    tab = { Button = "paper", ButtonHovered = "card", ButtonActive = "coolSoft", Border = "paper", Text = "muted" },
    ["tab-active"] = { Button = "coolSoft", ButtonHovered = "card", ButtonActive = "coolSoft", Border = "rule", Text = "ink" },
  }

  function view.buttons(controls)
    local rowWidth, choice = width(), nil
    local sideBySide = vec2 and ui.sameLine and ui.measureText and #controls == 2
    if sideBySide then
      for _, item in ipairs(controls) do
        if ui.measureText(item.label).x + 16 > (rowWidth - 8) / 2 then sideBySide = false end
      end
    end
    for i, item in ipairs(controls) do
      if sideBySide and i == 2 then ui.sameLine(0, 8) end
      local tone = item.enabled and (item.tone or "neutral") or "neutral"
      local label = item.label .. "###" .. item.id
      local size = sideBySide and vec2(math.floor((rowWidth - 8) / 2), 0) or nil
      if ui.button and withColors(buttonColors[tone], function()
        return withDisabled(item.enabled, function() return ui.button(label, size) end)
      end) then
        choice = item
      elseif not ui.button then
        view.text(item.label, "muted")
      end
      if item.tone == "tab-active" and ui.button and ui.drawLine and vec2 and rgbm
        and has(ui, "itemRectMin", "itemRectMax") then
        local a, b = ui.itemRectMin(), ui.itemRectMax()
        ui.drawLine(vec2(a.x, b.y - 1), vec2(b.x, b.y - 1), colors.accent, 2)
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
    if ui.progressBar and vec2 and width() > 0 then ui.progressBar(fraction, vec2(width(), 4), "") end
  end

  if ui.modalDialog then
    function view.modal(key, draw, dismiss)
      if dialogKey == key then return end
      dialogKey = key
      ui.modalDialog("OpenShelf", function()
        local savedEdge = rightEdge
        if ui.getCursorX then rightEdge = ui.getCursorX() + 280 end
        local closed = withColors(panelColors, draw)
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
