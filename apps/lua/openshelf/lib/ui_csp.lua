local isUiFunction = require("lib/runtime").isUiFunction
local uiScale = require("lib/ui_scale")

local backend = {}
local palette = {
  paper = { 14, 12, 12 }, rail = { 21, 18, 18 }, card = { 29, 25, 25 }, hover = { 38, 33, 33 },
  well = { 11, 9, 9 }, tonal = { 41, 35, 35 }, rule = { 43, 37, 37 },
  ink = { 245, 240, 240 }, body = { 195, 185, 185 }, muted = { 160, 149, 149 },
  accent = { 194, 36, 43 }, accentHi = { 218, 46, 54 }, accentSoft = { 68, 26, 31 },
  success = { 139, 217, 166 }, successFill = { 14, 45, 27 },
  warning = { 244, 197, 125 }, warningFill = { 55, 37, 18 },
  danger = { 255, 172, 169 }, dangerFill = { 66, 20, 24 },
}

local fonts = {
  regular = { "Microsoft YaHei UI:@System", "Segoe UI:@System" },
  bold = { "Microsoft YaHei UI:@System;Weight=Bold", "Segoe UI:@System;Weight=Bold" },
  mono = { "Consolas:@System", "Segoe UI:@System" },
}
local buttonStyles = {
  primary = { "accent", "accentHi", "ink" },
  selected = { "accentSoft", "accentSoft", "ink" },
  quiet = { "rail", "hover", "body" },
  neutral = { "tonal", "hover", "ink" },
}

function backend.new(ui, vec2, rgbm, requestedScale)
  local view, colors, api = {}, {}, {}
  local styles, vars, flags = ui.StyleColor or {}, ui.StyleVar or {}, ui.WindowFlags or {}
  local alignment = ui.Alignment or {}
  for key, member in pairs(ui) do
    if isUiFunction(member) then api[key] = member end
  end
  local canDraw = vec2 and rgbm and api.drawRectFilled
  local dwrite = api.pushDWriteFont and api.popDWriteFont and api.dwriteDrawText and api.dwriteDrawTextClipped
    and api.measureDWriteText and alignment.Start ~= nil and alignment.Center ~= nil
  view.ready = canDraw and dwrite and api.childWindow and api.windowSize and api.getCursor and api.setCursor
    and api.dummy and api.rectHovered and api.mouseClicked and api.windowHovered
  local origin, clicked, consumed
  local scale = 1
  local imageRevisions, missingImages, fontChoices = {}, {}, {}
  local imageLoadingConfigured
  if rgbm then
    for name, rgb in pairs(palette) do
      colors[name] = rgbm(rgb[1] / 255, rgb[2] / 255, rgb[3] / 255, 1)
    end
  end

  local function point(x, y)
    return vec2(origin.x + x * scale, origin.y + y * scale)
  end

  local function withFont(kind, draw)
    local choices = fonts[kind or "regular"]
    local preferred = fontChoices[choices] or choices[1]
    local pushed = pcall(api.pushDWriteFont, preferred)
    if not pushed then
      pushed = pcall(api.pushDWriteFont, choices[2])
      if pushed then fontChoices[choices] = choices[2] end
    end
    local result = draw()
    if pushed then api.popDWriteFont() end
    return result
  end

  local function styled(values, constants, push, pop, draw)
    local count = 0
    if push and pop then
      for key, value in pairs(values) do
        if constants[key] ~= nil then
          push(constants[key], value)
          count = count + 1
        end
      end
    end
    local result = draw()
    if count > 0 then pop(count) end
    return result
  end

  function view.begin()
    local requested = requestedScale and requestedScale() or 1
    origin = api.getCursor()
    clicked, consumed = api.mouseClicked(), false
    local space = api.availableSpace and api.availableSpace()
    if not space then
      local size = api.windowSize()
      space = vec2(size.x - origin.x, size.y - origin.y)
    end
    if space.x <= 0 or space.y <= 0 then return end
    scale = uiScale.effective(requested, space.x, space.y)
    return space.x / scale, space.y / scale, scale
  end

  function view.rect(x, y, w, h, tone, radius)
    api.drawRectFilled(point(x, y), point(x + w, y + h), colors[tone], radius and radius * scale)
  end

  function view.visible(x, y, w, h)
    return not api.rectVisible or api.rectVisible(point(x, y), point(x + w, y + h))
  end

  function view.hovered(x, y, w, h)
    return api.windowHovered() and api.rectHovered(point(x, y), point(x + w, y + h), true)
  end

  function view.hit(_, x, y, w, h, enabled)
    local inBounds = view.hovered(x, y, w, h)
    if clicked and not consumed and inBounds then
      consumed = true
      return enabled
    end
    return false
  end

  function view.text(label, x, y, w, h, size, tone, font, wrap, center)
    if not label or label == "" then return end
    size = size * scale
    withFont(font, function()
      local color = colors[tone or "body"]
      if w then
        api.dwriteDrawTextClipped(label, size, point(x, y), point(x + w, y + h),
          center and alignment.Center or alignment.Start, center and alignment.Center or alignment.Start, wrap == true, color)
      else
        api.dwriteDrawText(label, size, point(x, y), color)
      end
    end)
  end

  function view.measure(label, size, font, wrapWidth)
    local physical = withFont(font, function()
      return api.measureDWriteText(label, size * scale, wrapWidth and wrapWidth * scale)
    end)
    return vec2(physical.x / scale, physical.y / scale)
  end

  function view.button(id, label, x, y, w, h, tone, enabled)
    local style = buttonStyles[tone or "neutral"]
    local hover = enabled and view.hovered(x, y, w, h)
    view.rect(x, y, w, h, enabled and style[hover and 2 or 1] or "tonal", h / 2)
    view.text(label, x + 3, y, w - 6, h, 14, enabled and style[3] or "muted", nil, false, true)
    return view.hit(id, x, y, w, h, enabled)
  end

  function view.pill(label, x, y, w, h, tone, ink)
    view.rect(x, y, w, h, tone or "tonal", h / 2)
    view.text(label, x + 3, y, w - 6, h, 12.5, ink or "muted", "mono", false, true)
  end

  function view.toggle(id, checked, x, y, enabled)
    view.rect(x, y, 38, 22, checked and "accentSoft" or "tonal", 11)
    view.rect(x + (checked and 19 or 3), y + 3, 16, 16, enabled and (checked and "accentHi" or "body") or "muted", 8)
    return view.hit(id, x - 5, y - 5, 48, 32, enabled)
  end

  function view.input(id, placeholder, value, x, y, w)
    local textFlags = ui.InputTextFlags or {}
    if not api.inputText or not api.setNextItemWidth then
      view.text(value ~= "" and value or placeholder, x, y + 5, w, 22, 14, "muted")
      return value
    end
    api.setCursor(point(x, y))
    api.setNextItemWidth(w * scale)
    -- ASS-184 scales the input frame. CSP's native inputText edits with its
    -- ImGui font, which has no per-call size like the DirectWrite labels.
    local text = styled({ FrameBg = colors.well, FrameBgHovered = colors.tonal,
      FrameBgActive = colors.tonal, Text = colors.ink, TextDisabled = colors.muted },
      styles, api.pushStyleColor, api.popStyleColor, function()
      return styled({ FrameRounding = 14 * scale, FrameBorderSize = 0, FramePadding = vec2(12 * scale, 8 * scale) },
        vars, api.pushStyleVar, api.popStyleVar, function()
        return api.inputText((textFlags.Placeholder and placeholder or "") .. "###" .. id, value, textFlags.Placeholder)
      end)
    end)
    return type(text) == "string" and text or value
  end

  function view.canvas(key, x, y, w, h, draw)
    api.setCursor(point(x, y))
    local saved = origin
    styled({ ScrollbarBg = colors.paper, ScrollbarGrab = colors.tonal, ScrollbarGrabHovered = colors.hover,
      ScrollbarGrabActive = colors.accentSoft }, styles, api.pushStyleColor, api.popStyleColor, function()
      api.childWindow("OpenShelf/" .. key, vec2(w * scale, h * scale), false, (flags.NoBackground or 0) + (flags.ThinScrollbar or 0),
        function()
          origin = api.getCursor()
          local height = draw()
          -- Draw commands don't advance ImGui layout. Reserve the content for native scrolling.
          api.setCursor(point(0, math.max(0, height - 1)))
          api.dummy(vec2(scale, scale))
        end)
    end)
    origin = saved
  end

  function view.progress(x, y, w, fraction)
    view.rect(x, y, w, 4, "rule", 2)
    if fraction then
      if fraction > 0 then view.rect(x, y, w * fraction, 4, "accentHi", 2) end
    else
      local phase = (api.time and api.time() or 0.5) % 1.2 / 1.2
      local segment = w * 0.28
      local offset = (w - segment) * (1 - math.abs(2 * phase - 1))
      view.rect(x + offset, y, segment, 4, "accentHi", 2)
    end
  end

  local function drawImage(filename, revision, x, y, side)
    if not api.isImageReady or (not api.drawImageRounded and not api.drawImage)
      or type(filename) ~= "string" or filename:find("://", 1, true) then return false end
    if not imageLoadingConfigured then
      imageLoadingConfigured = true
      if api.setAsynchronousImagesLoading then pcall(api.setAsynchronousImagesLoading, true) end
    end
    if revision and imageRevisions[filename] ~= revision then
      if imageRevisions[filename] and api.unloadImage then pcall(api.unloadImage, filename) end
      imageRevisions[filename], missingImages[filename] = revision, nil
    end
    if missingImages[filename] then return false end
    local ok, ready = pcall(api.isImageReady, filename)
    if not ok then
      missingImages[filename] = true
      return false
    end
    if ready ~= true then
      if api.imageState then
        local read, state = pcall(api.imageState, filename)
        if read and state == "missing" then missingImages[filename] = true end
      end
      return false
    end
    local top, bottom = point(x, y), point(x + side, y + side)
    if api.drawImageRounded then
      local roundedTop, roundedBottom = top, bottom
      if api.imageSize then
        local measured, size = pcall(api.imageSize, filename)
        if measured and size and size.x > 0 and size.y > 0 and size.x ~= size.y then
          local scale = side / math.max(size.x, size.y)
          local dx, dy = (side - size.x * scale) / 2, (side - size.y * scale) / 2
          roundedTop, roundedBottom = point(x + dx, y + dy), point(x + side - dx, y + side - dy)
        end
      end
      local drawn, result = pcall(api.drawImageRounded, filename, roundedTop, roundedBottom, nil, nil, nil, 7 * scale)
      if drawn and result ~= false then return true end
    end
    if api.drawImage then
      local fit = ui.ImageFit and ui.ImageFit.Fit
      local drawn, result = pcall(api.drawImage, filename, top, bottom, nil, nil, nil, fit)
      if drawn and result ~= false then return true end
    end
    missingImages[filename] = true
    return false
  end

  function view.icon(x, y, size, kind, filename, revision)
    view.rect(x, y, size, size, "well", 11)
    if drawImage(filename, revision, x + 5, y + 5, size - 10) then return end
    local cx, cy = x + size / 2, y + size / 2
    local function line(x1, y1, x2, y2)
      api.drawLine(point(cx + x1, cy + y1), point(cx + x2, cy + y2), colors.ink)
    end
    if kind == "radar" and api.drawCircle and api.drawLine then
      api.drawCircle(point(cx, cy), 11 * scale, colors.muted, 24)
      api.drawCircle(point(cx, cy), 6 * scale, colors.muted, 20)
      line(0, 0, 8, -8)
    elseif kind == "flashlight" and api.drawLine then
      view.rect(cx - 3, cy - 1, 6, 12, "ink", 2)
      line(-7, -1, -4, -7)
      line(4, -7, 7, -1)
      line(-7, -1, 7, -1)
      line(0, -10, 0, -14)
    else
      view.rect(cx - 7, cy - 7, 14, 14, "accent", 4)
    end
  end

  function view.notice(message)
    if canDraw and api.getCursor and api.windowSize and (dwrite or api.drawText) then
      scale = 1
      origin = api.getCursor()
      local size = api.windowSize()
      view.rect(0, 0, size.x, size.y, "paper")
      view.rect(20, 20, size.x - 40, 108, "card", 14)
      if dwrite then
        view.text("OpenShelf", 36, 34, nil, nil, 20, "ink", "bold")
        view.text(message, 36, 72, size.x - 72, 48, 14, "warning", nil, true)
      else
        api.drawText("OpenShelf", point(36, 34), colors.ink)
        api.drawText(message, point(36, 72), colors.warning)
      end
    elseif api.textWrapped then
      api.textWrapped("OpenShelf")
      api.textWrapped(message)
    end
  end

  return view
end

return backend
