local csp = require("lib/csp_adapter")
local controller = require("lib/controller")
local ui = require("lib/ui")
local backend = require("lib/ui_csp")

local adapter, err = csp.new(_G)
local app = controller.new(adapter, { initError = err, frameClock = os.preciseClock or os.clock, vec2 = vec2 })
local render = ui.renderer(backend.new(adapter and adapter.ui or {}, vec2, rgbm, app.requestedUiScale))

function script.windowMain(dt)
  app.start()
  render(app.state, app.actions)
end

function script.update()
  app.updateFrame()
end
