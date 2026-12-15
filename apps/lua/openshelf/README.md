# OpenShelf Lua Companion (`apps/lua/openshelf`)

Minimal CSP Lua companion aligned with OpenShelf Contract v1.

- `manifest.ini` describes the CSP Lua app.
- `defaults.json` defines the default v1 `RegistrySource` and CN-first mirrors.
- `openshelf.lua` loads the placeholder window.
- `lib/json.lua` and `lib/semver.lua` provide typed JSON containers, deterministic encoding, and SemVer precedence.
- `lib/path.lua` and `lib/manifest.lua` validate Windows-relative paths and track installed-app ownership.
- `lib/runtime.lua` and `lib/hash.lua` expose injected CSP capabilities and binary-safe MD5/SHA-256.
- `lib/registry.lua` validates sources and authorizes exact HTTPS hostnames.
- `lib/index.lua` and `lib/schema.lua` validate catalog metadata, app entries, and shared contract fields.
- `lib/catalog.lua` synchronizes sources and caches verified catalog snapshots.
- `lib/net.lua` and `lib/mirrors.lua` handle injected HTTP GET, mirror selection, and cooldowns.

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

### Catalog and mirror APIs

Decode `defaults.json` with `registry.decodeDefaults(bytes)`, then call
`catalog.new(adapter, defaults).sync(sources, callback)`. Pass `nil` for `sources`
to sync the default registry. The callback receives `(result, err, report)`.
Successful results expose `apps`, `bySource`, `fromCache`, `stale`, `warnings`,
and `diagnostics`. Each app copy has `_sourceId` for looking up its source and mirror
list in `result.bySource`. The lowest priority number wins duplicate IDs, and stale
snapshots are used when every enabled source fails. `client.cancel()` and a new
`client.sync(...)` both discard older callbacks.

Each `cache/<source-id>-index.json` record is written via `writeAtomic` and holds the
original index text, fingerprint, size, a hash of the source endpoints, and snapshot metadata together.
An unchanged verified MD5 descriptor avoids the index request.

Use `mirrors.candidates(source, appOrUrl, list)` to inspect ordered candidates.
`mirrors.new(adapter, options).fetchWithMirrors(source, appOrUrl, list, callback)`
returns a cancellation function. Its callback receives `(response, err, diagnostics)`
and a successful response includes a binary `body` and `mirrorId`. The caller verifies
archive integrity before installation. The default circuit opens after two failures
and cools down for 300 seconds using the injected `clock.now()` in seconds.
The jsDelivr rule handles raw GitHub content pinned to a full commit SHA.

### Redirect policy

For a no-follow transport, set `environment.web.redirectSafe = true` and call
`runtime.new(environment)`. The adapter reports `capabilities.web.redirectSafe = true`.
Its `web.get(url, callback)` or `web.request("GET", url, callback)` returns a 3xx response
for OpenShelf to reject without requesting the redirect target.

CSP's built-in Web API follows redirects. To opt in, pass it through
`runtime.new({ web = web, io = io, ac = ac, storage = storage, clock = clock }, { redirectPolicy = "follow" })`.
Check `adapter.capabilities.web.get` or `adapter.capabilities.web.request` for method
availability and `adapter.capabilities.web.followsRedirects` for the selected policy.
A transport marked `redirectSafe` takes precedence over the follow option.

Both policies check each initial HTTPS URL against the exact source host allowlist
and block `api.github.com` before sending it to the transport. In follow mode, CSP
controls subsequent requests and OpenShelf cannot verify their destinations. Every
dispatched follow-mode request emits a `redirect_follow` warning in catalog or mirror
diagnostics. Calls to `net.get` in follow mode require a diagnostic callback as the
fifth argument. A transport with neither policy configured is unavailable to the
network layer. The offline suites exercise both policies with injected transports.
