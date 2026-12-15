-- OpenShelf v1 Companion Skeleton
-- Minimal loadable CSP Lua app placeholder.
-- The full catalog sync, mirror download, and install engine lands in ASS-162.

local APP_VERSION = "1.0.0-alpha.1"
local CONTRACT_VERSION = "1.0.0"
local DEFAULT_REGISTRY_URL = "https://openshelf.acmods.cn/api/v1/index.json"
local runtime = require("lib/runtime").new(_G)
local ui = runtime.ui

function script.windowMain(dt)
  ui.header("OpenShelf Companion")
  ui.text(string.format("Version: %s (Contract v%s)", APP_VERSION, CONTRACT_VERSION))
  ui.separator()
  ui.textWrapped(
    "This is the minimal loadable OpenShelf v1 companion skeleton. "
      .. "Catalog sync, CN-first mirror downloads, and archive installation "
      .. "will be implemented in the upcoming companion engine milestone."
  )
  ui.offsetCursorY(8)
  ui.textDisabled("Registry: " .. DEFAULT_REGISTRY_URL)
end
