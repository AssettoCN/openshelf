local path = {}

local reserved = { con = true, prn = true, aux = true, nul = true }

local function asciiLower(value)
  return (value:gsub("[A-Z]", function(letter) return string.char(letter:byte() + 32) end))
end

function path.normalize(relative)
  if type(relative) ~= "string" or relative == "" then
    return nil, "relative path must be a non-empty string"
  end
  local normalized = relative:gsub("\\", "/")
  if normalized:find("[^A-Za-z0-9._/-]") then return nil, "invalid relative path character" end
  if normalized:sub(1, 1) == "/" or normalized:sub(-1) == "/" or normalized:find("//", 1, true) then
    return nil, "absolute path or empty path segment"
  end
  for segment in normalized:gmatch("[^/]+") do
    if segment == "." or segment == ".." then return nil, "dot path segment" end
    if segment:sub(-1) == "." then return nil, "Windows path segment has a trailing dot" end
    local stem = asciiLower(segment:match("^[^.]*"))
    if reserved[stem] or stem:match("^com[1-9]$") or stem:match("^lpt[1-9]$") then
      return nil, "reserved Windows path segment"
    end
  end
  return normalized
end

function path.caseKey(relative)
  local normalized, err = path.normalize(relative)
  if not normalized then return nil, err end
  return asciiLower(normalized)
end

-- Returns an index of normalized spellings keyed by case-folded path.
function path.checkUnique(paths)
  if type(paths) ~= "table" then return nil, "paths must be an array" end
  local count, last = 0, 0
  for index in next, paths do
    if type(index) ~= "number" or index < 1 or index % 1 ~= 0 then
      return nil, "paths must be a dense array"
    end
    count = count + 1
    last = math.max(last, index)
  end
  if count ~= last then return nil, "paths must be a dense array" end

  local seen = {}
  for i = 1, count do
    local normalized, err = path.normalize(paths[i])
    if not normalized then return nil, "path " .. i .. ": " .. err end
    local key = asciiLower(normalized)
    if seen[key] then return nil, "path collision: " .. seen[key] .. " and " .. normalized end
    seen[key] = normalized
  end
  return seen
end

-- The caller supplies a trusted root. This checks lexical containment only.
function path.join(root, relative)
  if type(root) ~= "string" or root == "" or root:find("%z") then
    return nil, "invalid target root"
  end
  root = root:gsub("\\", "/")
  if root:match("^[A-Za-z]:") and root:sub(3, 3) ~= "/" then
    return nil, "target root is drive-relative"
  end
  local normalized, err = path.normalize(relative)
  if not normalized then return nil, err end
  return root:gsub("/+$", "") .. "/" .. normalized
end

return path
