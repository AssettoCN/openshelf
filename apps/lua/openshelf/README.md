# OpenShelf Lua Companion (`apps/lua/openshelf`)

Minimal CSP Lua companion aligned with OpenShelf Contract v1.

- `manifest.ini` describes the CSP Lua app.
- `defaults.json` defines the default v1 `RegistrySource` and CN-first mirrors.
- `openshelf.lua` loads the placeholder window.
- `lib/json.lua` and `lib/semver.lua` provide typed JSON containers, deterministic encoding, and SemVer precedence.
- `lib/path.lua` and `lib/manifest.lua` validate Windows-relative paths and track installed-app ownership.
- `lib/runtime.lua` and `lib/hash.lua` expose injected CSP capabilities and binary-safe MD5/SHA-256.

Run the offline suite from the repository root with `luajit tests/lua/run.lua`.

Use `runtime.new(environment)` with CSP globals at the app entry or fake namespaces in tests.
`adapter.capabilities` reports available APIs and `adapter.call("web", "get", ...)` wraps
synchronous errors. `adapter.checksum.md5(bytes)` and `adapter.checksum.sha256(bytes)`
return lowercase hex and use the bundled hashes when native checksums are unavailable.

Pass `adapter.storage` or an equivalent adapter to `manifest.loadManifest(storage, filename)`
and `manifest.saveManifest(storage, filename, model)`. Supply `read(filename)` to return bytes
and `writeAtomic(filename, bytes)` to stage and replace the file, returning `true` on success.
`path.join(trustedRoot, relativePath)` checks lexical containment. The filesystem
adapter must account for symlinks and junctions before file operations.
