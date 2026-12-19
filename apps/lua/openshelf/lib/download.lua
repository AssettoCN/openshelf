local archive = require("lib/archive")
local transfer = require("lib/transfer_progress")

local download = {}

function download.prepare(adapter, mirrorClient, route, app, options, callback)
  local stopped = false
  local currentStage
  local function active() return not stopped and (not options.active or options.active()) end
  local function progress(stage)
    if stage == currentStage then return end
    currentStage = stage
    if options.progress then options.progress(transfer.record(stage)) end
  end
  local function nextStage(stage)
    progress(stage)
    if active() and options.nextFrame then options.nextFrame() end
    return active()
  end
  local function complete(prepared, err, diagnostics)
    stopped = true
    callback(prepared, err, diagnostics)
  end
  local function downloading() progress("downloading") end
  downloading()
  if not active() then return function() end end
  local cancel = mirrorClient.fetchWithMirrors(route.source, app, route.mirrors, function(response, err, diagnostics)
    if not active() then return end
    if not response then return complete(nil, err, diagnostics) end
    if not nextStage("extracting") then return end
    local prepared
    prepared, err = archive.prepare(adapter.fs, app, response.body, options.limits, options.checkpoint)
    if not prepared then return complete(nil, err, diagnostics) end
    prepared.sha256 = response.validated
    if active() then complete(prepared, nil, diagnostics) end
  end, {
    active = active,
    onAttempt = downloading,
    -- CSP 0.3.x lib_web.lua only reports the final response. A transport
    -- with byte callbacks can forward loaded/total to this request hook.
    onProgress = function(loaded, total)
      if not active() or currentStage ~= "downloading" or not options.progress then return end
      local fraction = transfer.fromBytes(loaded, total)
      if fraction then
        local record = transfer.record("downloading")
        record.fraction, record.hasBytes = fraction, true
        options.progress(record)
      end
    end,
    schedule = options.schedule,
    validate = function(body)
      if nextStage("verifying") then
        return archive.verify(adapter, app, body, options.limits, options.checkpoint)
      end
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
