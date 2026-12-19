local controller = require("lib/controller")
local runtime = require("lib/runtime")
local backend = require("lib/ui_csp")
local scale = require("lib/ui_scale")
local ui = require("lib/ui")
local json = require("lib/json")
local fakeUi = require("fake_ui")
local vec2 = fakeUi.vec2

local function fixture(width, height, dpi, triple)
  local f = { native = fakeUi.new(780, 540), sizes = {}, reads = 0, writes = 0 }
  local ac = {
    getUI = function() return { uiScale = dpi, windowSize = vec2(width / dpi, height / dpi) } end,
    getSim = function() return { isTripleMode = triple, windowSize = vec2(width, height) } end,
    accessAppWindow = function(id)
      assert(id == "IMGUI_LUA_openshelf_main")
      f.reads = f.reads + 1
      return {
        size = function() return vec2(f.native.width, f.native.height) end,
        resize = function(_, target)
          f.sizes[#f.sizes + 1] = target
          f.native.width, f.native.height = target.x, target.y
        end,
      }
    end,
  }
  f.adapter = runtime.new({ ac = ac, ui = f.native.native })
  f.adapter.storage = {
    read = function(name)
      if name == "ui-settings.json" then return f.saved end
    end,
    writeAtomic = function(name, payload)
      assert(name == "ui-settings.json")
      f.writes, f.saved = f.writes + 1, payload
      return true
    end,
  }
  return f
end

local function draw(f, app)
  local view = f.native.instrument(backend.new(f.adapter.ui, vec2, fakeUi.rgbm, app.requestedUiScale))
  local render = ui.renderer(view)
  return function(click) f.native.frame(function() render(app.state, app.actions) end, click) end
end

return {
  autoScaleMatrixAndScreenLimits = function(t)
    for _, row in ipairs({
      { 1920, 1080, 1, false, 1, 780, 540 },
      { 2560, 1440, 1, false, 1.25, 975, 675 },
      { 1920, 1080, 1.64, false, 1.75, 995, 559 },
      { 3840, 2160, 1, false, 2, 1560, 1080 },
      { 3840, 2160, 1.25, false, 2, 1560, 1080 },
      { 3840, 2160, 2, false, 2, 1560, 918 },
      { 7680, 4320, 3, false, 2, 1560, 1080 },
      { 5760, 2160, 2, true, 2, 816, 918 },
      { 3840, 2160, 1.25, true, 2, 870, 1080 },
    }) do
      local f = fixture(unpack(row, 1, 4))
      t.equal(scale.new(f.adapter, vec2).requested(), row[5])
      t.equal(f.native.width, row[6])
      t.equal(f.native.height, row[7])
      t.equal(#f.sizes, row[5] == 1 and 0 or 1)
    end
  end,
  migratesLegacyGeometryOnceAndPersistsManualMode = function(t)
    local f = fixture(3840, 2160, 1.25)
    local uiSize = f.adapter.ac.getUI().windowSize
    t.equal(uiSize.x, 3072)
    t.equal(uiSize.y, 1728)
    f.native.width, f.native.height = 340, 680
    local app = controller.new(f.adapter, { vec2 = vec2 })
    local render = draw(f, app)
    app.actions.setTab("settings")
    render()
    t.equal(f.native.controls["ui-scale/auto"].label, "自动 · 200%")
    t.equal(f.native.labels.OpenShelf[1].size, 40)
    t.equal(f.native.children[1].x, 384)
    t.equal(#f.sizes, 1)
    t.equal(assert(json.decode(f.saved)).scaledWindowInitialized, true)

    f.native.width, f.native.height = 780, 540
    render()
    t.equal(f.native.controls["ui-scale/auto"].label, "自动 · 117%")
    t.equal(#f.sizes, 1)
    render("ui-scale/1.5")
    t.equal(app.state.uiScaleMode, 1.5)
    t.equal(assert(json.decode(f.saved)).scaledWindowInitialized, false)
    render()
    t.equal(#f.sizes, 2)
    t.equal(f.native.width, 1170)
    t.equal(f.native.height, 810)
    t.equal(f.native.labels.OpenShelf[1].size, 30)
    t.equal(assert(json.decode(f.saved)).scaledWindowInitialized, true)

    local reloaded = controller.new(f.adapter, { vec2 = vec2 })
    t.equal(reloaded.state.uiScaleMode, 1.5)
    t.equal(reloaded.requestedUiScale(), 1.5)
    t.equal(f.reads, 2)
    reloaded.actions.setUiScaleMode(1.1)
    t.equal(reloaded.state.uiScaleMode, 1.5)
  end,
  missingRenderResolutionUsesDpiAndSkipsWindowMigration = function(t)
    local f = fixture(3840, 2160, 1.25)
    f.adapter.ac.getSim = function() return { isTripleMode = false } end
    t.equal(scale.new(f.adapter, vec2).requested(), 1.25)
    t.equal(f.reads, 0)
    t.equal(f.writes, 0)
  end,
  narrowAndShortWindowsRenderWithoutResizeCapability = function(t)
    for _, width in ipairs({ 340, 680 }) do
      local f = fixture(3840, 2160, 2)
      f.adapter.ac.accessAppWindow = function() error("window accessor unavailable") end
      f.native.width, f.native.height = width, 460
      local app = controller.new(f.adapter, { vec2 = vec2 })
      local render = draw(f, app)
      render()
      local expected = math.min(1, width / 640)
      t.equal(f.native.labels.OpenShelf[1].size, 20 * expected)
      t.equal(f.native.children[1].x, 192 * expected)
      local last = f.native.controls["category-utility"]
      assert(last.y + last.h <= f.native.controls.refresh.y)
      render("tab-settings")
      render()
      t.equal(f.native.controls["ui-scale/auto"].label, ("自动 · %d%%"):format(math.floor(expected * 100 + 0.5)))
      t.equal(f.writes, 0)
    end
  end,
}
