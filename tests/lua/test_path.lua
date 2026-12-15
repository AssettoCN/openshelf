local path = require("lib/path")

return {
  lexicalJoin = function(t)
    t.equal(path.normalize("apps\\lua/OpenShelf/.config-test_0"), "apps/lua/OpenShelf/.config-test_0")
    t.equal(path.join("C:\\Game\\", "apps/lua/demo.lua"), "C:/Game/apps/lua/demo.lua")
    t.equal(path.join("C:/", "demo.lua"), "C:/demo.lua")
    t.equal(path.join("/", "demo.lua"), "/demo.lua")
    t.equal(path.join("uncache", "demo.lua"), "uncache/demo.lua")
    t.equal(path.join("\\\\server\\share\\", "demo.lua"), "//server/share/demo.lua")
    t.reject("drive-relative", path.join("C:Game", "demo.lua"))
    t.reject("root", path.join("", "demo.lua"))
    t.reject("dot path", path.join("C:/Game", "apps/../demo.lua"))
  end,

  rejectsUnsafePaths = function(t)
    for _, filename in ipairs({
      "", "/root/demo", "\\root\\demo", "\\\\server\\share", "//server/share", "C:/demo", "C:demo",
      "../demo", "a/../demo", "a\\..\\demo", "a/..", "./demo", "a/.", "a///b", "a/",
      "a\0b", "apps/中.lua", "a/contains space", "a/b.txt:stream", "a/%2E%2E",
      "a/.. /b", "a/.../b", "a/config.", "NUL.lua", "tmp/com1.txt", "AUX/dir", "lpt9",
    }) do
      t.reject(nil, path.normalize(filename))
    end
    t.reject("string", path.normalize({}))
    t.equal(path.normalize("a/.config"), "a/.config")
  end,

  windowsDuplicates = function(t)
    t.equal(path.caseKey("Apps\\Lua\\Test.INI"), "apps/lua/test.ini")
    local index = assert(path.checkUnique({ "Apps/Lua/A.lua", "Apps/Lua/B.lua" }))
    t.equal(index["apps/lua/a.lua"], "Apps/Lua/A.lua")
    t.reject("collision", path.checkUnique({ "Apps/Lua/A.lua", "apps\\lua\\a.LUA" }))
    t.reject("collision", path.checkUnique({ "a", "a" }))
    t.reject("dense array", path.checkUnique({ [2] = "b" }))
  end,
}
