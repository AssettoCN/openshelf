package.path = "apps/lua/openshelf/?.lua;tests/lua/?.lua;" .. package.path

local ok, suites, discoveryError = pcall(function() return require("discover")() end)
if not ok or not suites then
  io.stderr:write("FAIL test discovery\n" .. tostring(discoveryError or suites) .. "\n")
  os.exit(1)
end
local passed, failed = 0, 0
local checks = {}

function checks.equal(actual, expected)
  assert(actual == expected, ("expected %s (%s), got %s (%s)"):format(
    tostring(expected), type(expected), tostring(actual), type(actual)))
end

function checks.reject(message, value, err)
  assert(value == nil and type(err) == "string", "expected nil plus an error, got " .. tostring(value))
  assert(not message or err:find(message, 1, true), "unexpected error: " .. err)
end

function checks.read(filename)
  local handle = assert(io.open(filename, "rb"))
  local bytes = assert(handle:read("*a"))
  assert(handle:close())
  return bytes
end

local function reportFailure(name, err)
  failed = failed + 1
  io.stderr:write("FAIL " .. name .. "\n" .. tostring(err) .. "\n")
end

for _, suite in ipairs(suites) do
  local ok, tests = xpcall(function() return require(suite) end, debug.traceback)
  if ok and type(tests) == "table" then
    local names = {}
    for name in pairs(tests) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
      local testOk, err = xpcall(function() tests[name](checks) end, debug.traceback)
      if testOk then
        passed = passed + 1
        print("PASS " .. suite .. "." .. name)
      else
        reportFailure(suite .. "." .. name, err)
      end
    end
  elseif ok then
    reportFailure(suite, "suite must return a table of test cases")
  else
    reportFailure(suite, tests)
  end
end

print(("%d passed, %d failed (%d suites)"):format(passed, failed, #suites))
if failed > 0 then os.exit(1) end
