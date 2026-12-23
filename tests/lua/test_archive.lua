local archive = require("lib/archive")
local fixture = require("fake_install")
local hash = require("lib/hash")
local semver = require("lib/semver")

return {
  releaseKeepsSafeRootRelativePaths = function(t)
    local fake = fixture.new()
    local app = fixture.app("csp-radar")
    local prefix = "apps/lua/csp-radar/"
    local bytes = fake.zip({ ["apps/"] = "", ["apps/lua/"] = "", [prefix] = "",
      [prefix .. "manifest.ini"] = "ini", [prefix .. "asset.png"] = "binary\0" })
    local prepared = assert(archive.prepare(fake.adapter.fs, app, bytes))
    t.equal(table.concat(prepared.files, ","), prefix .. "asset.png," .. prefix .. "manifest.ini")
    t.equal(prepared.read(prefix .. "asset.png"), "binary\0")
    t.reject("outside install_target", archive.prepare(fake.adapter.fs, app, fake.zip({
      [prefix .. "manifest.ini"] = "ok", ["apps/lua/csp-flashlight/manifest.ini"] = "wrong target",
    })))
    t.reject("outside install_target", archive.prepare(fake.adapter.fs, app, fake.zip({ ["manifest.ini"] = "wrong root" })))
  end,

  sourceStripsExactlyOneOuterDirectory = function(t)
    local fake = fixture.new()
    local app = fixture.app("csp-radar")
    app.packaging = "source_zip"
    local bytes = fake.zip({ ["owner-repo-v1/"] = "", ["owner-repo-v1/lib/main.lua"] = "lua" })
    local prepared = assert(archive.prepare(fake.adapter.fs, app, bytes))
    t.equal(prepared.files[1], "apps/lua/csp-radar/lib/main.lua")
    t.reject("multiple outer", archive.prepare(fake.adapter.fs, app, fake.zip({ ["a/main.lua"] = "a", ["b/main.lua"] = "b" })))
    t.reject("root file", archive.prepare(fake.adapter.fs, app, fake.zip({ ["main.lua"] = "a" })))
  end,

  appshelfVerifiesArchiveAndStripsExactlyOneLevel = function(t)
    local fake = fixture.new()
    local app = fixture.app("sample-appshelf")
    app.packaging, app.strip_outer_dirs = "appshelf_zip", 1
    local body = fake.zip({ ["SampleAppShelf/"] = "", ["SampleAppShelf/manifest.ini"] = fixture.appManifest("0.09"),
      ["SampleAppShelf/lib/icon.png"] = "binary\0" })
    fake.serveArchive(app, body)
    t.equal(archive.verify(fake.adapter, app, body), app.whole_sha256)
    local prepared = assert(archive.prepare(fake.adapter.fs, app, body))
    t.equal(prepared.files[1], app.install_target .. "/lib/icon.png")
    t.equal(prepared.files[2], app.install_target .. "/manifest.ini")
    t.equal(prepared.read(prepared.files[1]), "binary\0")
    t.reject("multiple outer", archive.prepare(fake.adapter.fs, app, fake.zip({
      ["SampleAppShelf/manifest.ini"] = "ini", ["Another/extra.lua"] = "extra",
    })))
    t.reject("root file", archive.prepare(fake.adapter.fs, app, fake.zip({ ["manifest.ini"] = "ini" })))
    app.strip_outer_dirs = 0
    t.reject("strip_outer_dirs", archive.prepare(fake.adapter.fs, app, body))
    app.strip_outer_dirs, app.whole_sha256 = 1, nil
    t.reject("missing whole_sha256", archive.verify(fake.adapter, app, body))
    app.whole_sha256 = string.rep("0", 64)
    t.reject("SHA-256 mismatch", archive.verify(fake.adapter, app, body))
    app.size = #body + 1
    t.reject("size mismatch", archive.verify(fake.adapter, app, body))
    app.size = nil
    t.reject("size mismatch", archive.verify(fake.adapter, app, body))
  end,

  installedManifestNormalizesShortVersionsWithoutChangingSemver = function(t)
    for raw, normalized in pairs({
      ["0.09"] = "0.9.0", ["1.0"] = "1.0.0", ["00.000"] = "0.0.0",
      ["1.09007199254740993"] = "1.9007199254740993.0", ["1.0.0-pre+local"] = "1.0.0-pre+local",
    }) do
      local version = archive.manifestVersion(fixture.appManifest(raw), true)
      t.equal(version, normalized)
      t.equal(semver.compare(version, normalized), 0)
    end
    t.equal(archive.manifestVersion(fixture.appManifest("0.09")), nil)
    t.equal(archive.manifestVersion(fixture.appManifest("0.09.0"), true), nil)
    t.equal(archive.manifestVersion(fixture.appManifest("1.0-preview"), true), nil)
    t.equal(archive.manifestVersion("[ABOUT]\nVERSION=0.09\nVERSION=1.0", true), nil)
  end,

  rejectsUnsafePathsAndAmbiguousDirectories = function(t)
    local fake = fixture.new()
    local app = fixture.app("csp-radar")
    app.packaging = "source_zip"
    for _, name in ipairs({ "../escape", "/etc/app", "C:/path", "C:escape", "//server/a", "\\\\server\\a",
      "root/control\0file", "root//file", "root/./file", "root/../file", "root\\dir/file", "root/NUL.lua",
      "root/file.lua:alt", "root/.. /file", "root/dir./file" }) do
      t.reject("unsafe archive entry", archive.prepare(fake.adapter.fs, app, fake.zip({ [name] = "data" })))
    end
    for _, entries in ipairs({
      { "root/f.lua", "root/f.lua" }, { "root/F.lua", "root/f.lua" },
      { "root/Dir/a", "root/dir/b" }, { "root/f", "root/f/nested" }, { "root/f/", "root/f" },
    }) do
      t.reject("conflicting archive path", archive.prepare(fake.adapter.fs, app, fake.zip({}, entries)))
    end
    t.reject("contains data", archive.prepare(fake.adapter.fs, app, fake.zip({ ["root/"] = "bad", ["root/app"] = "ok" })))
    t.reject("no files", archive.prepare(fake.adapter.fs, app, fake.zip({ ["root/"] = "" })))
    t.reject("empty or malformed", archive.prepare(fake.adapter.fs, app, "not a zip"))
    t.reject("could not be extracted", archive.prepare(fake.adapter.fs, app, fake.zip({}, { "root/file" })))
    t.reject("expanded size", archive.prepare(fake.adapter.fs, app, fake.zip({ ["root/f"] = "large" }), { fileBytes = 2 }))
    t.reject("entry limit", archive.prepare(fake.adapter.fs, app, fake.zip({ ["root/a"] = "", ["root/b"] = "" }), { entries = 1 }))
  end,

  releaseIntegrityAndSourceFallback = function(t)
    local fake = fixture.new()
    local body = "archive\0"
    local app = fixture.app("csp-radar")
    fake.serveArchive(app, body)
    t.equal(archive.verify(fake.adapter, app, body), hash.sha256(body))
    t.reject("size mismatch", archive.verify(fake.adapter, app, "truncated"))
    t.reject("compressed size", archive.verify(fake.adapter, app, body, { archiveBytes = 1 }))
    app.whole_sha256 = string.rep("0", 64)
    t.reject("SHA-256 mismatch", archive.verify(fake.adapter, app, body))
    app.whole_sha256 = nil
    t.reject("missing whole_sha256", archive.verify(fake.adapter, app, body))
    app.packaging = "source_zip"
    fake.adapter.checksum.sha256 = function() error("native unavailable") end
    t.equal(archive.verify(fake.adapter, app, body), hash.sha256(body))
  end,
}
