local registry = require("lib/registry")
local schema = require("lib/schema")

local net = {}

function net.now(adapter)
  local clock = adapter.clock and adapter.clock.now
  if type(clock) ~= "function" then return nil end
  local ok, now = pcall(clock)
  if ok and type(now) == "number" and now > -math.huge and now < math.huge then return now end
  return nil
end

function net.record(adapter, events, event)
  event.time = net.now(adapter)
  events[#events + 1] = event
end

local function responseError(err, response)
  if err ~= nil and err ~= false then
    if type(err) == "string" then
      local reason = err:lower()
      if reason:find("timeout", 1, true) or reason:find("timed out", 1, true) then return "network timeout" end
    end
    return "network error"
  end
  if type(response) ~= "table" or not schema.integer(response.status, 100, 599) then
    return "malformed HTTP response"
  end
  local status = response.status
  if status < 200 or status >= 300 then return "HTTP " .. status, status end
  if type(response.body) ~= "string" then return "malformed HTTP response body", status end
  return nil, status
end

-- The injected transport returns 3xx responses without contacting the Location URL.
function net.get(adapter, source, url, callback)
  local host, err = registry.allows(source, url)
  if not host then return callback(nil, err) end
  local capabilities = adapter.capabilities and adapter.capabilities.web
  if not capabilities or not capabilities.redirectSafe then return callback(nil, "redirect-safe web adapter is unavailable") end
  if not capabilities.get and not capabilities.request then return callback(nil, "web GET is unavailable") end

  local starting, received = true, false
  local pendingBody, pendingError, pendingStatus, pendingResponse
  local function respond(transportError, response)
    if received then return end
    received = true
    local failure, status = responseError(transportError, response)
    local body
    if not failure then body = response.body else response = nil end
    if not starting then return callback(body, failure, status, response) end
    pendingBody, pendingError, pendingStatus, pendingResponse = body, failure, status, response
  end

  local ok, handle, startError
  if capabilities.get then
    ok, handle, startError = pcall(adapter.call, "web", "get", url, respond)
  else
    ok, handle, startError = pcall(adapter.call, "web", "request", "GET", url, respond)
  end
  starting = false
  if received then return callback(pendingBody, pendingError, pendingStatus, pendingResponse) end
  if not ok or handle == false or (handle == nil and startError ~= nil) then
    received = true
    return callback(nil, "web adapter could not start GET")
  end
end

return net
