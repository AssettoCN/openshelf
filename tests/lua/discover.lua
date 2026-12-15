-- Only the offline runner needs directory enumeration. LuaJIT exposes the host's
-- standard filesystem symbols through its built-in C namespace.
local ffi = require("ffi")
local C = ffi.C

local function windowsFiles()
  ffi.cdef[[
    typedef struct {
      uint32_t attributes;
      uint32_t times[6];
      uint32_t sizeAndReserved[4];
      char filename[260];
      char alternateName[14];
    } OpenShelfFindData;
    void *__stdcall FindFirstFileA(const char *pattern, OpenShelfFindData *data);
    int __stdcall FindNextFileA(void *handle, OpenShelfFindData *data);
    int __stdcall FindClose(void *handle);
    uint32_t __stdcall GetLastError(void);
  ]]
  local files, data = {}, ffi.new("OpenShelfFindData[1]")
  local handle = C.FindFirstFileA("tests\\lua\\test_*.lua", data)
  if handle == ffi.cast("void *", -1) then
    return nil, "could not find Lua test files (Win32 error " .. tonumber(C.GetLastError()) .. ")"
  end
  repeat
    if math.floor(data[0].attributes / 16) % 2 == 0 then files[#files + 1] = ffi.string(data[0].filename) end
  until C.FindNextFileA(handle, data) == 0
  local status = C.GetLastError()
  C.FindClose(handle)
  if status ~= 18 then return nil, "could not enumerate Lua test files (Win32 error " .. tonumber(status) .. ")" end
  return files
end

local function posixFiles()
  if ffi.os == "Linux" then
    ffi.cdef[[
      typedef struct {
        size_t count;
        char **paths;
        size_t offsets;
        int flags;
        void *hooks[5];
      } OpenShelfGlob;
    ]]
  elseif ffi.os == "OSX" then
    ffi.cdef[[
      typedef struct {
        size_t count;
        int matches;
        size_t offsets;
        int flags;
        char **paths;
        void *hooks[6];
      } OpenShelfGlob;
    ]]
  else
    return nil, "Lua test discovery is unavailable on " .. ffi.os
  end
  ffi.cdef[[
    int glob(const char *pattern, int flags, int (*onError)(const char *, int), OpenShelfGlob *paths);
    void globfree(OpenShelfGlob *paths);
  ]]
  local files, paths = {}, ffi.new("OpenShelfGlob[1]")
  local status = C.glob("tests/lua/test_*.lua", 0, nil, paths)
  if status == 0 then
    for i = 0, tonumber(paths[0].count) - 1 do
      files[#files + 1] = ffi.string(paths[0].paths[i]):match("([^/]+)$")
    end
  end
  C.globfree(paths)
  if status ~= 0 then return nil, "could not find Lua test files (glob error " .. status .. ")" end
  return files
end

return function()
  local files, err
  if ffi.os == "Windows" then files, err = windowsFiles() else files, err = posixFiles() end
  if not files then return nil, err end
  local suites = {}
  for _, filename in ipairs(files) do
    local name = filename:match("^(test_[A-Za-z0-9_-]+)%.lua$")
    if name then suites[#suites + 1] = name end
  end
  table.sort(suites)
  if #suites == 0 then return nil, "no Lua test suites found" end
  return suites
end
