local fakeUi = {}

function fakeUi.vec2(x, y) return { x = x or 0, y = y or x or 0 } end
function fakeUi.rgbm(r, g, b, a) return { r, g, b, a } end

local vec2 = fakeUi.vec2
local function noop() end

function fakeUi.new(w, h)
  local fake = { width = w or 780, height = h or 540, scrolls = {}, edit = {}, time = 0 }
  local native = {
    Alignment = { Start = 0, Center = 0.5 }, InputTextFlags = { Placeholder = 400 },
    WindowFlags = { NoBackground = 128, ThinScrollbar = 0x80000000 },
    StyleColor = { Text = "Text", FrameBg = "FrameBg", FrameBgActive = "FrameBgActive",
      FrameBgHovered = "FrameBgHovered", ScrollbarBg = "ScrollbarBg", ScrollbarGrab = "ScrollbarGrab" },
    StyleVar = { FramePadding = "FramePadding", FrameRounding = "FrameRounding", FrameBorderSize = "FrameBorderSize" },
    ImageFit = { Fit = 1 },
    button = function() error("native buttons are forbidden") end,
    checkbox = function() error("native checkboxes are forbidden") end,
    text = function() error("native text is forbidden") end,
    drawLine = noop,
  }
  local child, cursor, activeFont
  local scale = 1
  local colors, vars = {}, {}
  local function stack(active)
    local entries = {}
    return function(key, value)
      entries[#entries + 1] = { key, active[key] }
      active[key] = value
    end, function(count)
      for _ = 1, count do
        local entry = assert(table.remove(entries), "unbalanced style stack")
        active[entry[1]] = entry[2]
      end
    end
  end
  native.pushStyleColor, native.popStyleColor = stack(colors)
  native.pushStyleVar, native.popStyleVar = stack(vars)
  local function clear()
    fake.labels, fake.rects, fake.controls, fake.inputs, fake.icons, fake.children = {}, {}, {}, {}, {}, {}
    fake.bars, fake.fallbacks = 0, 0
    cursor = vec2()
    assert(not child and not activeFont and not next(colors) and not next(vars))
  end
  local function record(value, size, from, to, tone)
    local list = fake.labels[value] or {}
    fake.labels[value] = list
    list[#list + 1] = { size = size, font = activeFont, from = from, to = to, color = tone, child = child }
    return list[#list]
  end

  native.getCursor = function() return cursor end
  native.setCursor = function(value) cursor = value end
  native.windowSize = function() return vec2(fake.width, fake.height) end
  native.availableSpace = function() return vec2(fake.width - cursor.x, fake.height - cursor.y) end
  native.childWindow = function(id, size, border, flags, draw)
    assert(not child and not border and flags == native.WindowFlags.NoBackground + native.WindowFlags.ThinScrollbar)
    assert(colors.ScrollbarBg and colors.ScrollbarGrab, "missing scrollbar style")
    local previous = cursor
    child = { id = id, x = cursor.x, y = cursor.y, w = size.x, h = size.y }
    fake.children[#fake.children + 1] = child
    cursor = vec2(0, -(fake.scrolls[id] or 0))
    draw()
    child, cursor = nil, previous
  end
  native.dummy = function(size)
    assert(child and size.x == scale and size.y == scale)
    child.contentHeight = cursor.y + size.y + (fake.scrolls[child.id] or 0)
  end
  native.windowHovered = function()
    if not fake.mouse then return false end
    local x, y = fake.mouse.x, fake.mouse.y
    if child then return x >= child.x and x < child.x + child.w and y >= child.y and y < child.y + child.h end
    return x >= 0 and x < fake.width and y >= 0 and y < fake.height
  end
  native.rectHovered = function(first, last, clip)
    local mouse = fake.mouse
    if not mouse or not clip then return false end
    local x, y = mouse.x - (child and child.x or 0), mouse.y - (child and child.y or 0)
    return x >= first.x and x < last.x and y >= first.y and y < last.y and mouse.y >= 0 and mouse.y < fake.height
  end
  native.mouseClicked = function() return fake.mouse ~= nil end
  native.rectVisible = function(first, last)
    return fake.visible ~= false and first.y < (child and child.h or fake.height) and last.y > 0
  end
  native.time = function() return fake.time end
  native.drawRectFilled = function(first, last, color, radius)
    assert(first.x >= 0 and last.x <= (child and child.w or fake.width) + 1e-9 and last.x > first.x)
    assert(last.y > first.y and color)
    fake.rects[#fake.rects + 1] = { first = first, last = last, color = color, radius = radius, child = child }
    if last.y - first.y == 4 then fake.bars = fake.bars + 1 end
  end
  native.drawCircle = function() fake.fallbacks = fake.fallbacks + 1 end
  native.pushDWriteFont = function(font)
    if fake.unavailableFont and font:find(fake.unavailableFont, 1, true) then error("missing font") end
    assert(not activeFont)
    activeFont = font
  end
  native.popDWriteFont = function() assert(activeFont); activeFont = nil end
  native.measureDWriteText = function(value, size, width)
    local lines, maxWidth = 0, 0
    for line in (value .. "\n"):gmatch("(.-)\n") do
      local _, cjk = line:gsub("[\224-\239][\128-\191][\128-\191]", "")
      local pixels = (#line - cjk * 3) * size * 0.56 + cjk * size
      lines = lines + (width and math.max(1, math.ceil(pixels / width)) or 1)
      maxWidth = math.max(maxWidth, pixels)
    end
    return vec2(width and math.min(width, maxWidth) or maxWidth, lines * math.ceil(size + 3))
  end
  native.dwriteDrawText = function(value, size, pos, tone) record(value, size, pos, nil, tone) end
  native.dwriteDrawTextClipped = function(value, size, from, to, _, _, wrap, tone)
    assert(to.x >= from.x and to.x <= (child and child.w or fake.width) and to.y > from.y, value)
    record(value, size, from, to, tone).wrap = wrap
  end
  native.drawText = function(value, pos, tone) record(value, nil, pos, nil, tone) end
  native.textWrapped = function(value) record(value) end
  local itemWidth
  native.setNextItemWidth = function(value) itemWidth = value end
  native.inputText = function(label, value, flags)
    local placeholder, id = label:match("^(.-)###(.+)$")
    assert(flags == 400 and itemWidth and cursor.x + itemWidth <= (child and child.w or fake.width))
    assert(colors.FrameBg and vars.FramePadding.x == 12 * scale and vars.FramePadding.y == 8 * scale
      and vars.FrameRounding == 14 * scale, "missing input style")
    fake.inputs[id] = {
      placeholder = placeholder, x = cursor.x + (child and child.x or 0), y = cursor.y + (child and child.y or 0),
      w = itemWidth, clicked = native.windowHovered() and native.rectHovered(cursor, vec2(cursor.x + itemWidth, cursor.y + 32), true),
    }
    return fake.edit[id] or value
  end

  function fake.instrument(view)
    local begin = view.begin
    view.begin = function()
      local w, h, effective = begin()
      scale = effective or 1
      return w, h, effective
    end
    local hit, button = view.hit, view.button
    view.hit = function(id, x, y, width, height, enabled)
      local offset = child and child.y - (fake.scrolls[child.id] or 0) or 0
      fake.controls[id] = { x = x * scale + (child and child.x or 0), y = y * scale + offset,
        w = width * scale, h = height * scale, enabled = enabled }
      return hit(id, x, y, width, height, enabled)
    end
    view.button = function(id, label, ...)
      local result = button(id, label, ...)
      fake.controls[id].label = label
      return result
    end
    return view
  end

  function fake.frame(draw, id)
    local control = id and assert(fake.controls[id], "unknown control " .. id)
    if control then fake.mouse = vec2(control.x + control.w / 2, control.y + control.h / 2) end
    clear()
    draw()
    fake.mouse, fake.edit = nil, {}
    assert(not child and not activeFont and not next(colors) and not next(vars))
    return fake.labels
  end
  clear()
  fake.native = native
  return fake
end

return fakeUi
