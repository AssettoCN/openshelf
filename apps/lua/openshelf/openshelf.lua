local runtime = require("lib/runtime").new(_G)
local json = require("lib/json")
local ui = require("lib/ui")
local csp = require("lib/ui_csp")

local function readDefaults()
  local folder = runtime.ac.scriptOrigin and runtime.call("ac", "getFolder", runtime.ac.scriptOrigin)
  if type(folder) ~= "string" or folder == "" then return {} end
  local bytes = runtime.call("io", "load", folder .. "/defaults.json")
  if not bytes then return {} end
  local data = json.decode(bytes)
  if json.kind(data) ~= "object" then return {} end
  return data
end

local defaults = readDefaults()
local state = ui.newState({
  items = ui.bundledItems(),
  catalogStatus = "bundled",
  source = json.kind(defaults.defaultRegistry) == "object" and defaults.defaultRegistry or nil,
  mirrors = json.kind(defaults.defaultMirrors) == "array" and defaults.defaultMirrors or nil,
})

-- W2 supplies catalog, connection and network settings snapshots and hooks.
-- W3 supplies installed, updates and progress snapshots and operation hooks.
-- Keep this state table for the window lifetime so local UI choices survive syncs.
local actions = ui.newActions(state)
local render = ui.renderer(csp.new(runtime.ui, vec2, rgbm))

function script.windowMain(dt)
  render(state, actions)
end
