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
- `lib/csp_adapter.lua` adapts public CSP file, ZIP, Web, and app lifecycle APIs.
- `lib/download.lua` and `lib/archive.lua` verify downloads and stage safe archive contents.
- `lib/engine.lua`, `lib/install_plan.lua`, and `lib/transaction.lua` manage installed apps and file rollback.
- `lib/selfupdate.lua` gates companion releases and manages the local lock, staged files, and backups.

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

### CSP installation engine

Construct `csp_adapter.new(_G)` to use the CSP APIs and negotiate the W2 follow policy.
The adapter resolves the AC root through `ac.getFolder(ac.FolderID.Root)`. Tests can
inject another environment or supply `{ root = absoluteRoot, appDir = relativeAppDir }`.
The default app directory is `apps/lua/openshelf`. Read `defaults.json` through
`adapter.storage.read("defaults.json")` and pass the decoded defaults to both
`catalog.new(adapter, defaults)` and `engine.new(adapter, defaults, options)`.
The default installed-app manifest is `apps/lua/openshelf/manifest.json`, derived
from the application directory and `defaults.manifestPath`.

`adapter.fs` takes AC-root-relative paths. For tests or another host, inject
`read`, `createFileDir`, `writeAtomic`, `delete`, `scanZip`, and `loadFromZip`.
`read(filename)` returns bytes, `nil` for absence, or `nil, err` for an I/O error.
Mutation methods return `true` on success or `nil, err` on failure. Self-update also
requires `createExclusive(filename, bytes)`, which creates its parent and atomically
claims a new filename. `scanDir` returns names with `isDirectory` and `isReparsePoint`
flags and enables safe use of the native uninstaller. The CSP adapter checks each path
component for reparse points and publishes availability in `adapter.capabilities.fs`.
It writes files through a same-directory temporary file and `io.move` with explicit
replace or no-replace semantics. It uses the documented `io.deleteFile` for file removal.
Supply `clock.nowRFC3339()` for manifest timestamps and `clock.now()` for mirror
cooldowns. The CSP adapter derives both from the supplied environment's OS clock.

Call `client.setCatalog(result)` after catalog synchronization. Pass
`client.snapshot()` to `ui.newState`, then copy `installed`, `updates` and `progress`
from each `options.onState(snapshot)` notification onto the UI state. Wire
`ui.newActions` hooks `install`, `startUpdate`, `cancelUpdate`, `updateAll` and
`uninstall` to `client.install(id, done)`, `client.update(id, done)`,
`client.cancel(id)`, `client.updateAll(ids, done)` and `client.uninstall(id, done)`.
Pass `nil` as `ids` to update every eligible app. Install and update return cancellation
functions. Progress includes `stage`, `fraction`, `label` and `cancellable`. File
commit is synchronous and non-cancellable. Callbacks receive `(result, err, details)`.
Successful transactions include the status, warnings, and network diagnostics. Batch
updates return `succeeded`, `failed`, and `skipped` lists.

Updates and uninstalls require a known idle app. File ownership comes from the installed
manifest. The engine avoids overwriting unowned files, writes the app descriptor after
the payload, then atomically writes the installed manifest. It uses the native directory
uninstaller only after checking that the directory contains declared files and their
parents. Otherwise it removes the declared files individually. Successful installs
notify CSP through `ac.noticeNewApp(id)` when available.

Use `client.isProtected(appOrId)` for the companion, `client.selfUpdateOffer()` for its
eligibility, and `client.selfUpdate(done)` to apply a selected update. The default
registry is the update authority, or set `options.selfUpdateSourceId` explicitly.
Inject `options.currentVersion` as a string or a function when needed. The engine
otherwise reads the companion's `manifest.ini`. For an existing companion without an
ownership record, pass the trusted current release inventory as AC-root-relative
`options.companionFiles` so its shipped files can be replaced. The app cache and
installed manifest are excluded from archive ownership.

The lock and verified backup files are staged under `apps/.openshelf-work`, configurable
through `options.workDir`. Self-update releases the lock before calling the public
`ac.restartApp()`. Absent restart support is reported as a warning. If restoration
itself fails, the backup files remain and the callback reports their location. The
operator handles locks and interrupted transactions left after process termination.
CSP exposes ZIP names and extracted bytes through these APIs, so
the expanded-size limits are checked after CSP returns each individual entry.
