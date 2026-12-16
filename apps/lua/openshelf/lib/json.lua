local json = { null = {} }
local arrayType, objectType = {}, {}
local maxDepth = 128
local escapes = {
  ['"'] = '"', ['\\'] = '\\', ['/'] = '/',
  b = '\b', f = '\f', n = '\n', r = '\r', t = '\t',
}

function json.array(values)
  return setmetatable(values or {}, arrayType)
end

function json.object(values)
  return setmetatable(values or {}, objectType)
end

function json.arrayLength(values)
  if type(values) ~= "table" or values == json.null or getmetatable(values) == objectType then return nil end
  local count, last = 0, 0
  for key in next, values do
    if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return nil end
    count = count + 1
    last = math.max(last, key)
  end
  if count == last then return count end
  return nil
end

function json.kind(value)
  if value == json.null then return "null" end
  if type(value) ~= "table" then return type(value) end
  local tag = getmetatable(value)
  if tag == arrayType then return "array" end
  if tag == objectType or next(value) == nil then return "object" end
  return json.arrayLength(value) and "array" or "object"
end

-- Counts Unicode scalar values and rejects malformed byte sequences.
function json.utf8Length(value)
  if type(value) ~= "string" then return nil end
  local count, pos = 0, 1
  while pos <= #value do
    local lead = value:find("[\128-\255]", pos)
    if not lead then return count + #value - pos + 1 end
    count = count + lead - pos + 1
    local first, second = value:byte(lead, lead + 1)
    local width
    if first >= 194 and first <= 223 then width = 2
    elseif first >= 224 and first <= 239 then width = 3
    elseif first >= 240 and first <= 244 then width = 4
    else return nil end
    if not second or (first == 224 and second < 160) or (first == 237 and second >= 160)
      or (first == 240 and second < 144) or (first == 244 and second >= 144) then
      return nil
    end
    for i = lead + 1, lead + width - 1 do
      local byte = value:byte(i)
      if not byte or byte < 128 or byte > 191 then return nil end
    end
    pos = lead + width
  end
  return count
end

local function utf8(code)
  local char, floor = string.char, math.floor
  if code < 128 then return char(code) end
  if code < 2048 then return char(192 + floor(code / 64), 128 + code % 64) end
  if code < 65536 then
    return char(224 + floor(code / 4096), 128 + floor(code / 64) % 64, 128 + code % 64)
  end
  return char(240 + floor(code / 262144), 128 + floor(code / 4096) % 64,
    128 + floor(code / 64) % 64, 128 + code % 64)
end

local function finite(value)
  return value and value == value and value > -math.huge and value < math.huge
end

local function decode(text)
  if type(text) ~= "string" then error("JSON input must be a string", 0) end
  local pos = 1

  local function fail(message)
    error("JSON byte " .. pos .. ": " .. message, 0)
  end

  local function skipSpace()
    local _, last = text:find("^[ \t\r\n]*", pos)
    pos = last + 1
  end

  local function hexEscape()
    local digits = text:sub(pos, pos + 3)
    if #digits ~= 4 or digits:find("[^0-9A-Fa-f]") then fail("invalid Unicode escape") end
    pos = pos + 4
    return tonumber(digits, 16)
  end

  local function readString()
    pos = pos + 1
    local chunks = {}
    while true do
      local stop = text:find('[%z\1-\31"\\]', pos)
      if not stop then fail("unterminated string") end
      local literal = text:sub(pos, stop - 1)
      if not json.utf8Length(literal) then fail("invalid UTF-8 in string") end
      chunks[#chunks + 1] = literal
      pos = stop
      local token = text:sub(pos, pos)
      if token == '"' then
        pos = pos + 1
        return table.concat(chunks)
      end
      if token ~= '\\' then fail("unescaped control character") end
      local escape = text:sub(pos + 1, pos + 1)
      pos = pos + 2
      if escape == "u" then
        local code = hexEscape()
        if code >= 0xD800 and code <= 0xDBFF then
          if text:sub(pos, pos + 1) ~= '\\u' then fail("missing low surrogate") end
          pos = pos + 2
          local low = hexEscape()
          if low < 0xDC00 or low > 0xDFFF then fail("invalid low surrogate") end
          code = 0x10000 + (code - 0xD800) * 1024 + low - 0xDC00
        elseif code >= 0xDC00 and code <= 0xDFFF then
          fail("unexpected low surrogate")
        end
        chunks[#chunks + 1] = utf8(code)
      elseif escapes[escape] then
        chunks[#chunks + 1] = escapes[escape]
      else
        fail("invalid string escape")
      end
    end
  end

  local function readNumber()
    local start = pos
    local _, last = text:find("^-?[0-9]+", pos)
    if not last then fail("invalid number") end
    if text:find("^-?0[0-9]", pos) then fail("leading zero in number") end
    pos = last + 1
    if text:sub(pos, pos) == "." then
      _, last = text:find("^%.[0-9]+", pos)
      if not last then fail("expected fraction digits") end
      pos = last + 1
    end
    if text:find("^[eE]", pos) then
      _, last = text:find("^[eE][+-]?[0-9]+", pos)
      if not last then fail("expected exponent digits") end
      pos = last + 1
    end
    local value = tonumber(text:sub(start, pos - 1))
    if not finite(value) then fail("number out of range") end
    return value
  end

  local literals = { t = { "true", true }, f = { "false", false }, n = { "null", json.null } }
  local function readValue(depth)
    skipSpace()
    local token = text:sub(pos, pos)
    if token == '"' then return readString() end
    if token == "-" or token:match("[0-9]") then return readNumber() end
    local literal = literals[token]
    if literal and text:sub(pos, pos + #literal[1] - 1) == literal[1] then
      pos = pos + #literal[1]
      return literal[2]
    end
    local object = token == "{"
    if not object and token ~= "[" then fail("expected a value") end
    if depth >= maxDepth then fail("nesting limit exceeded") end
    local result = object and json.object() or json.array()
    local closing = object and "}" or "]"
    pos = pos + 1
    skipSpace()
    if text:sub(pos, pos) ~= closing then
      while true do
        if object then
          if text:sub(pos, pos) ~= '"' then fail("expected an object key") end
          local key = readString()
          if result[key] ~= nil then fail("duplicate object key") end
          skipSpace()
          if text:sub(pos, pos) ~= ":" then fail("expected ':' after object key") end
          pos = pos + 1
          result[key] = readValue(depth + 1)
        else
          result[#result + 1] = readValue(depth + 1)
        end
        skipSpace()
        local nextToken = text:sub(pos, pos)
        if nextToken == closing then break end
        if nextToken ~= "," then fail("expected ',' or '" .. closing .. "'") end
        pos = pos + 1
        skipSpace()
      end
    end
    pos = pos + 1
    return result
  end

  local value = readValue(0)
  skipSpace()
  if pos <= #text then fail("unexpected trailing data") end
  return value
end

local function quote(value)
  if not json.utf8Length(value) then error("cannot encode invalid UTF-8", 0) end
  return '"' .. value:gsub('[%z\1-\31"\\]', function(char)
    if char == '"' or char == '\\' then return '\\' .. char end
    return string.format("\\u%04x", char:byte())
  end) .. '"'
end

local function byteLess(left, right)
  for i = 1, math.min(#left, #right) do
    local a, b = left:byte(i), right:byte(i)
    if a ~= b then return a < b end
  end
  return #left < #right
end

local function encode(value)
  local active = {}
  local function write(item, depth)
    local kind = json.kind(item)
    if kind == "null" then return "null" end
    if kind == "string" then return quote(item) end
    if kind == "boolean" then return tostring(item) end
    if kind == "number" then
      if not finite(item) then error("cannot encode a non-finite number", 0) end
      return (string.format("%.17g", item):gsub(",", "."))
    end
    if kind ~= "array" and kind ~= "object" then error("cannot encode Lua " .. kind, 0) end
    if active[item] then error("cannot encode a cyclic table", 0) end
    if depth >= maxDepth then error("JSON nesting limit exceeded", 0) end
    active[item] = true
    local parts, opening, closing = {}, "{", "}"
    if kind == "array" then
      local length = json.arrayLength(item)
      if not length then error("JSON arrays must be dense", 0) end
      for i = 1, length do parts[i] = write(rawget(item, i), depth + 1) end
      opening, closing = "[", "]"
    else
      local keys = {}
      for key in next, item do
        if type(key) ~= "string" then error("JSON object keys must be strings", 0) end
        keys[#keys + 1] = key
      end
      table.sort(keys, byteLess)
      for i, key in ipairs(keys) do parts[i] = quote(key) .. ":" .. write(rawget(item, key), depth + 1) end
    end
    active[item] = nil
    return opening .. table.concat(parts, ",") .. closing
  end
  return write(value, 0)
end

function json.decode(text)
  local ok, value = pcall(decode, text)
  if not ok then return nil, value end
  return value
end

function json.encode(value)
  local ok, result = pcall(encode, value)
  if not ok then return nil, result end
  return result
end

return json
