local hash = { pure = {} }
local floor = math.floor
local wordSize = 2 ^ 32
local powers = {}
for i = 0, 32 do powers[i] = 2 ^ i end

-- Small lookup tables implement 32-bit operations using exact Lua numbers.
local xorNibble, andNibble = {}, {}
for a = 0, 15 do
  for b = 0, 15 do
    local left, right, common = a, b, 0
    for bit = 0, 3 do
      common = common + (left % 2) * (right % 2) * powers[bit]
      left, right = floor(left / 2), floor(right / 2)
    end
    xorNibble[a * 16 + b] = a + b - 2 * common
    andNibble[a * 16 + b] = common
  end
end

local function nibbleOp(lookup, a, b)
  local result = 0
  for bit = 0, 28, 4 do
    result = result + lookup[(a % 16) * 16 + b % 16] * powers[bit]
    a, b = floor(a / 16), floor(b / 16)
  end
  return result
end

local arithmetic = {
  band = function(a, b) return nibbleOp(andNibble, a, b) end,
  bxor = function(a, b, c)
    local result = nibbleOp(xorNibble, a, b)
    if c ~= nil then return nibbleOp(xorNibble, result, c) end
    return result
  end,
  bnot = function(a) return wordSize - 1 - a end,
  rshift = function(a, n) return floor(a / powers[n]) end,
  ror = function(a, n) return floor(a / powers[n]) + (a % powers[n]) * powers[32 - n] end,
  rol = function(a, n) return floor(a / powers[32 - n]) + (a % powers[32 - n]) * powers[n] end,
}

local md5Constants = {
  0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
  0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
  0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
  0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
  0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
  0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
  0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
  0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
}
local md5Rotations = { 7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21 }

local shaConstants = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local function wordBytes(word, littleEndian)
  local a, b = word % 256, floor(word / 256) % 256
  local c, d = floor(word / 65536) % 256, floor(word / 16777216) % 256
  if littleEndian then return string.char(a, b, c, d) end
  return string.char(d, c, b, a)
end

local function eachBlock(bytes, littleEndian, process, checkpoint)
  local length = #bytes
  local tailLength = length % 64
  for i = 1, length - tailLength, 64 do
    -- Check time every 16 blocks, including when Lua bit operations are unavailable.
    if checkpoint and (i - 1) % 1024 == 0 then checkpoint() end
    process(bytes, i)
  end

  local low = wordBytes(length * 8 % wordSize, littleEndian)
  local high = wordBytes(floor(length * 8 / wordSize), littleEndian)
  local size = littleEndian and (low .. high) or (high .. low)
  local tail = bytes:sub(length - tailLength + 1) .. "\128" .. string.rep("\0", (55 - tailLength) % 64) .. size
  for i = 1, #tail, 64 do process(tail, i) end
end

local function readWords(words, bytes, pos, littleEndian)
  for i = 0, 15 do
    local a, b, c, d = bytes:byte(pos, pos + 3)
    if littleEndian then a, b, c, d = d, c, b, a end
    words[i] = ((a * 256 + b) * 256 + c) * 256 + d
    pos = pos + 4
  end
end

local function hex(state, littleEndian)
  local parts = {}
  for i, word in ipairs(state) do
    local a, b, c, d = wordBytes(word, littleEndian):byte(1, 4)
    parts[i] = string.format("%02x%02x%02x%02x", a, b, c, d)
  end
  return table.concat(parts)
end

local function makeMd5(bitops)
  local band, bxor, bnot, rol = bitops.band, bitops.bxor, bitops.bnot, bitops.rol
  return function(bytes)
    if type(bytes) ~= "string" then return nil, "MD5 input must be a byte string" end
    local state = { 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476 }
    local words = {}
    eachBlock(bytes, true, function(block, pos)
      readWords(words, block, pos, true)
      local a, b, c, d = state[1], state[2], state[3], state[4]
      for i = 0, 63 do
        local f, g
        if i < 16 then
          f, g = bxor(d, band(b, bxor(c, d))), i
        elseif i < 32 then
          f, g = bxor(c, band(d, bxor(b, c))), (5 * i + 1) % 16
        elseif i < 48 then
          f, g = bxor(b, c, d), (3 * i + 5) % 16
        else
          f, g = bxor(c, bnot(band(bnot(b), d))), (7 * i) % 16
        end
        local rotation = md5Rotations[floor(i / 16) * 4 + i % 4 + 1]
        local sum = (a + f + md5Constants[i + 1] + words[g]) % wordSize
        a, b, c, d = d, (b + rol(sum, rotation)) % wordSize, b, c
      end
      state[1], state[2] = (state[1] + a) % wordSize, (state[2] + b) % wordSize
      state[3], state[4] = (state[3] + c) % wordSize, (state[4] + d) % wordSize
    end)
    return hex(state, true)
  end
end

local function makeSha256(bitops)
  local band, bxor, rshift, ror = bitops.band, bitops.bxor, bitops.rshift, bitops.ror
  return function(bytes, checkpoint)
    if type(bytes) ~= "string" then return nil, "SHA-256 input must be a byte string" end
    local state = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }
    local words = {}
    eachBlock(bytes, false, function(block, pos)
      readWords(words, block, pos, false)
      for i = 16, 63 do
        local x, y = words[i - 15], words[i - 2]
        local s0 = bxor(ror(x, 7), ror(x, 18), rshift(x, 3))
        local s1 = bxor(ror(y, 17), ror(y, 19), rshift(y, 10))
        words[i] = (words[i - 16] + s0 + words[i - 7] + s1) % wordSize
      end
      local a, b, c, d = state[1], state[2], state[3], state[4]
      local e, f, g, h = state[5], state[6], state[7], state[8]
      for i = 0, 63 do
        local s1 = bxor(ror(e, 6), ror(e, 11), ror(e, 25))
        local choice = bxor(g, band(e, bxor(f, g)))
        local t1 = h + s1 + choice + shaConstants[i + 1] + words[i]
        local s0 = bxor(ror(a, 2), ror(a, 13), ror(a, 22))
        local majority = bxor(band(a, b), band(c, bxor(a, b)))
        a, b, c, d, e, f, g, h = (t1 + s0 + majority) % wordSize, a, b, c, (d + t1) % wordSize, e, f, g
      end
      state[1], state[2] = (state[1] + a) % wordSize, (state[2] + b) % wordSize
      state[3], state[4] = (state[3] + c) % wordSize, (state[4] + d) % wordSize
      state[5], state[6] = (state[5] + e) % wordSize, (state[6] + f) % wordSize
      state[7], state[8] = (state[7] + g) % wordSize, (state[8] + h) % wordSize
    end, checkpoint)
    return hex(state, false)
  end
end

local function makeCrc32(bitops)
  local band, bxor, rshift = bitops.band, bitops.bxor, bitops.rshift
  local lookup = {}
  for byte = 0, 255 do
    local crc = byte
    for _ = 1, 8 do
      local remainder = band(crc, 1)
      crc = rshift(crc, 1)
      if remainder ~= 0 then crc = bxor(crc, 0xedb88320) end
    end
    lookup[byte] = crc
  end
  -- Return an unsigned CRC-32, optionally over an inclusive byte range.
  return function(bytes, first, last)
    if type(bytes) ~= "string" then return nil, "CRC-32 input must be a byte string" end
    local crc = 0xffffffff
    for i = first or 1, last or #bytes do
      local index = band(bxor(crc, bytes:byte(i)), 255)
      crc = bxor(rshift(crc, 8), lookup[index])
    end
    return bxor(crc, 0xffffffff) % wordSize
  end
end

hash.pure.crc32 = makeCrc32(arithmetic)
hash.pure.md5 = makeMd5(arithmetic)
hash.pure.sha256 = makeSha256(arithmetic)

-- Standard LuaJIT preloads its bit library during startup.
local bitops = package.loaded and package.loaded.bit
local hasBit = type(bitops) == "table" and type(bitops.band) == "function" and type(bitops.bxor) == "function"
  and type(bitops.bnot) == "function" and type(bitops.rol) == "function"
  and type(bitops.ror) == "function" and type(bitops.rshift) == "function"
hash.md5 = hasBit and makeMd5(bitops) or hash.pure.md5
hash.sha256 = hasBit and makeSha256(bitops) or hash.pure.sha256
hash.crc32 = hasBit and makeCrc32(bitops) or hash.pure.crc32

return hash
