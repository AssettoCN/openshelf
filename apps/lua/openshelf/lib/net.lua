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

local function redirectDiagnostic(source, host, action, appId)
  return {
    sourceId = source.id, host = host, action = action, appId = appId, level = "warn", status = "redirect_follow",
    message = "transport follows redirects; only the initial URL is validated",
  }
end

function net.reportInstall(adapter, source, id)
  if type(source) ~= "table" or not schema.id(id, 64) then return end
  local host, suffix = registry.host(source.url)
  if not host or suffix ~= "/api/v1/index.json" or not registry.allows(source, source.url) then return end
  local capabilities = adapter.capabilities and adapter.capabilities.web
  if not capabilities or (not capabilities.post and not capabilities.request) then return end
  local follows = capabilities.redirectSafe ~= true and capabilities.followsRedirects == true
  if capabilities.redirectSafe ~= true and not follows then return end

  local url = "https://" .. host .. "/api/v1/apps/" .. id .. "/install-event"
  -- No status, body or transport error is needed by the installation flow.
  local function ignore() end
  if capabilities.post then
    pcall(adapter.call, "web", "post", url, nil, "", ignore)
  else
    pcall(adapter.call, "web", "request", "POST", url, nil, "", ignore)
  end
  if follows then return redirectDiagnostic(source, host, "install-event", id) end
end

function net.get(adapter, source, url, callback, recordDiagnostic)
  local host, err = registry.allows(source, url)
  if not host then return callback(nil, err) end
  local capabilities = adapter.capabilities and adapter.capabilities.web
  if not capabilities or (not capabilities.get and not capabilities.request) then
    return callback(nil, "web GET is unavailable")
  end
  if capabilities.redirectSafe ~= true then
    if capabilities.followsRedirects ~= true then return callback(nil, "web redirect policy is unconfigured") end
    if type(recordDiagnostic) ~= "function" then return callback(nil, "redirect-following requests require diagnostics") end
    recordDiagnostic(redirectDiagnostic(source, host, "request"))
  end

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
