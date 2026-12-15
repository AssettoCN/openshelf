local semver = {}

local function identifiers(value, prerelease)
  if value == "" or value:find("[^0-9A-Za-z.-]") or value:find("..", 1, true)
    or value:sub(1, 1) == "." or value:sub(-1) == "." then
    return nil
  end
  local parts = {}
  for part in value:gmatch("[^.]+") do
    if prerelease and part:match("^0[0-9]+$") then return nil end
    parts[#parts + 1] = part
  end
  return parts
end

function semver.parse(version)
  if type(version) ~= "string" then return nil, "version must be a string" end
  local major, minor, patch, suffix = version:match("^([0-9]+)%.([0-9]+)%.([0-9]+)(.*)$")
  if not major or major:match("^0.") or minor:match("^0.") or patch:match("^0.") then
    return nil, "invalid SemVer core version"
  end

  local prerelease, build
  local plus = suffix:find("+", 1, true)
  if plus then
    build = identifiers(suffix:sub(plus + 1), false)
    if not build then return nil, "invalid SemVer build metadata" end
    suffix = suffix:sub(1, plus - 1)
  end
  if suffix ~= "" then
    if suffix:sub(1, 1) == "-" then prerelease = identifiers(suffix:sub(2), true) end
    if not prerelease then return nil, "invalid SemVer prerelease" end
  end

  -- Decimal strings preserve precedence for components larger than Lua numbers can represent.
  return { major = major, minor = minor, patch = patch, prerelease = prerelease, build = build }
end

local function compareAscii(left, right)
  for i = 1, math.min(#left, #right) do
    local a, b = left:byte(i), right:byte(i)
    if a ~= b then return a < b and -1 or 1 end
  end
  if #left == #right then return 0 end
  return #left < #right and -1 or 1
end

local function compareDecimal(left, right)
  if #left ~= #right then return #left < #right and -1 or 1 end
  return compareAscii(left, right)
end

function semver.compare(left, right)
  local a, err = semver.parse(left)
  if not a then return nil, "left version: " .. err end
  local b
  b, err = semver.parse(right)
  if not b then return nil, "right version: " .. err end

  for _, key in ipairs({ "major", "minor", "patch" }) do
    local order = compareDecimal(a[key], b[key])
    if order ~= 0 then return order end
  end

  local ap, bp = a.prerelease, b.prerelease
  if not ap then return bp and 1 or 0 end
  if not bp then return -1 end
  for i = 1, math.min(#ap, #bp) do
    local numericA = ap[i]:match("^[0-9]+$") ~= nil
    local numericB = bp[i]:match("^[0-9]+$") ~= nil
    if numericA ~= numericB then return numericA and -1 or 1 end
    local order = numericA and compareDecimal(ap[i], bp[i]) or compareAscii(ap[i], bp[i])
    if order ~= 0 then return order end
  end
  if #ap == #bp then return 0 end
  return #ap < #bp and -1 or 1
end

function semver.isNewer(candidate, installed)
  local order, err = semver.compare(candidate, installed)
  if order == nil then return nil, err end
  return order > 0
end

return semver
