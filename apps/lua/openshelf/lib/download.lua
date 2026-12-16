local archive = require("lib/archive")

local download = {}

function download.prepare(adapter, mirrorClient, route, app, options, callback)
  local stopped = false
  local function active() return not stopped and (not options.active or options.active()) end
  local function progress(stage, fraction, label)
    if options.progress then options.progress({ stage = stage, fraction = fraction, label = label, cancellable = true }) end
  end
  local function complete(prepared, err, diagnostics)
    stopped = true
    callback(prepared, err, diagnostics)
  end
  progress("downloading", nil, "Downloading")
  if not active() then return function() end end
  local cancel = mirrorClient.fetchWithMirrors(route.source, app, route.mirrors, function(response, err, diagnostics)
    if not active() then return end
    if not response then return complete(nil, err, diagnostics) end
    progress("extracting", 0.65, "Preparing files")
    if not active() then return end
    local prepared
    prepared, err = archive.prepare(adapter.fs, app, response.body, options.limits)
    if not prepared then return complete(nil, err, diagnostics) end
    prepared.sha256 = response.validated
    if active() then complete(prepared, nil, diagnostics) end
  end, {
    active = active,
    validate = function(body)
      progress("verifying", 0.35, "Verifying archive")
      if active() then return archive.verify(adapter, app, body, options.limits) end
      return nil, "cancelled"
    end,
  })
  return function()
    if stopped then return end
    stopped = true
    if cancel then cancel() end
  end
end

return download
