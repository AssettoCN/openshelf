# OpenShelf Lua Companion (`apps/lua/openshelf`)

OpenShelf brings catalog discovery, installation, and hot updates to CSP Lua apps.
The 780 × 540 companion uses DirectWrite typography and separates discovery, installed apps,
and network settings. It requires CSP 0.3.1 build 4302 or newer.

Use **设置与镜像 → 界面缩放** to switch between automatic DPI scaling and
100%, 125%, 150%, 175%, or 200%. Automatic mode uses CSP DPI and physical render
resolution. The resize limit uses 85% of a single screen, converted to CSP's
DPI-adjusted window units. The first launch and each scale change can enlarge
an older saved window to fit the layout. A narrow or short window reduces the rendered scale
to keep controls accessible. The companion stores the selection and migration
marker in its local `ui-settings.json`.

- `manifest.ini` describes the CSP Lua app.
- `defaults.json` defines the default v1 `RegistrySource` and CN-first mirrors.
- `openshelf.lua` initializes the companion once and renders the active state each frame.
- `lib/controller.lua` and `lib/ui_feedback.lua` connect catalog and engine callbacks to the view and translate diagnostics.
- `lib/ui.lua`, `lib/ui_state.lua`, and `lib/ui_csp.lua` provide the store view, actions, and CSP renderer.
- `companion-files.txt` is the shared release inventory for packaging and self-update.
- `lib/json.lua` and `lib/semver.lua` provide typed JSON containers, deterministic encoding, and SemVer precedence.
- `lib/path.lua` and `lib/manifest.lua` validate Windows-relative paths and track installed-app ownership.
- `lib/runtime.lua` and `lib/hash.lua` expose injected CSP capabilities and binary-safe MD5/SHA-256.
- `lib/registry.lua` validates sources and authorizes exact HTTPS hostnames.
- `lib/index.lua` and `lib/schema.lua` validate catalog metadata, app entries, and shared contract fields.
- `lib/catalog.lua` synchronizes sources and caches verified catalog snapshots.
- `lib/icons.lua` resolves installed and shelf icons through the injected filesystem and transport.
- `lib/net.lua` and `lib/mirrors.lua` handle HTTP requests, mirror selection, and cooldowns.
- `lib/csp_adapter.lua` adapts public CSP file, ZIP, Web, and app lifecycle APIs.
- `lib/download.lua` and `lib/archive.lua` verify downloads and stage safe archive contents.
- `lib/engine.lua`, `lib/install_plan.lua`, and `lib/transaction.lua` manage installed apps and file rollback.
- `lib/selfupdate.lua` gates companion releases and manages the local lock, staged files, and backups.

### Local verification and build

Run these commands from the repository root after installing the contract test dependencies.

```sh
luajit tests/lua/run.lua
python contracts/validate.py
python -m pytest -q contracts/tests
python scripts/build_companion.py
```

The build reads `[ABOUT] VERSION` from `manifest.ini` and prints the ZIP size and SHA-256.
The output is `dist/openshelf-<VERSION>.zip` with all files under `apps/lua/openshelf/`.
The builder verifies the entries against `companion-files.txt`, checks that the bundled AGPL-3.0
`LICENSE` matches the repository copy, and writes stored entries in sorted order with fixed
timestamps and permissions. Stored entries make the ZIP independent of the platform's
compression library. Compare the reported byte count and SHA-256 with the ZIP from the
Companion CI artifact. Extract the ZIP into the AC root so the manifest ends up at
`apps/lua/openshelf/manifest.ini`. The Companion CI workflow runs the same checks and
publishes the ZIP as a workflow artifact.

### Runtime and capability checks

The baseline is CSP 0.3.1 build 4302. Older builds display an upgrade prompt. Missing
filesystem or Web capabilities surface as readable errors or warnings while the window
remains usable. The catalog starts on the first window render and keeps a verified stale
catalog visible when all sources fail. The discovery list comes from the catalog and the
installed list comes from the local manifest. Custom market sources and mirror toggles
apply for the current companion session.
Catalog 1.2.0 can include an independent category, GitHub stars, and OpenShelf install
counts. The detail page shows the catalog summary and facts from the same index.
Catalog 1.3.0 supports direct CSP AppShelf archives. The companion checks their exact
byte size and SHA-256 before stripping one outer directory into the installation
target. For managed AppShelf apps, the version in the local `manifest.ini` is used
for update checks when it can be read. Versions such as `0.09` and `1.0` compare as
`0.9.0` and `1.0.0`.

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

The Lua reader skips unknown optional keys in v1 catalog objects, metadata,
self-update descriptors, app entries, and their security reviews. It validates
recognized keys, including security findings, and discards wire values for
the internal `_sourceId`.

Source archives must pin the declared GitHub repository and exact tag or 40-character
commit. Accepted forms are GitHub `/archive/refs/tags/<tag>.zip` and
`/archive/<commit>.zip`, or the matching codeload `/zip/refs/tags/<tag>` and
`/zip/<commit>` paths. Branch archives and short refs are rejected.

Each `cache/<source-id>-index.json` record is written via `writeAtomic` and holds the
original index text, fingerprint, size, a hash of the source endpoints, and snapshot metadata together.
An unchanged verified MD5 descriptor avoids the index request.

### Plugin icons

For an installed plugin, both tabs use `<installed target>/icon.png` from the local
manifest. A missing or unreadable icon uses the geometric fallback without a request.
Uninstalled shelf entries can provide optional `icon_url` and `icon_sha256` in v1.1.0
or later within v1. A digest can be supplied alone, and a URL is required to fetch an icon.
Shelf downloads accept PNG images up to 1 MiB and 1024 pixels per side. CSP draws the
local filename in the existing icon slot and shows the geometric fallback if the texture
is unavailable.

`icons.new(adapter, diagnose)` exposes `installedIcon(target, revision)` and
`catalogIcon(source, url, sha256)`. They return a verified local image filename
when available and a status. Shelf lookups start when the entry is drawn and allow at
most two concurrent GETs, with one in flight per URL. Paths are scoped through the
filesystem adapter. The persistent cache lives under `cache/icons/` inside the
companion. SHA-256 entries use `<digest>.png` and are checked on read and download.
Without a digest, `url-<sha256 of URL>.png` stays valid for the same URL until the
cache file is cleared. Downloads and cache reads check PNG chunk boundaries,
critical chunk order, and CRCs. A truncated PNG or mismatched digest invalidates
the cache file before a fresh fetch. Failed cache deletion or download uses the
default icon for the session. Updating the supplied digest selects a new cache entry.

Published catalogs must omit explicit ports from `icon_url` under the ASS-170
contract. The companion can read legacy or third-party catalogs with a
syntactically valid HTTPS icon URL that includes a port. Shelf icon requests
still require the source's exact HTTPS allowlist and follow the redirect policy
below. An explicit port triggers the geometric fallback without dispatching a
request, and catalog sync continues. Diagnostics show the failure category and
may include the approved hostname. [App icon contract](https://github.com/AssettoCN/openshelf/blob/0963e61103df6502927d56f759601e58c4b8238f/docs/contract-v1.md#app-icons) · [CSP UI SDK](https://github.com/ac-custom-shaders-patch/acc-lua-sdk/blob/main/common/ac_ui.lua)

Use `mirrors.candidates(source, appOrUrl, list)` to inspect ordered candidates.
`mirrors.new(adapter, options).fetchWithMirrors(source, appOrUrl, list, callback, request)`
returns a cancellation function. Its callback receives `(response, err, diagnostics)`
and a successful response includes a binary `body` and `mirrorId`. The optional
`request.validate(body)` returns a truthy value (available as `response.validated`) or
`nil, err`. The installer validates size and SHA-256 for each candidate before clearing
its failure count. An invalid payload counts as a failure and the next mirror is tried.
The default circuit opens after two failures
and cools down for 300 seconds using the injected `clock.now()` in seconds.
The jsDelivr rule handles raw GitHub content pinned to a full commit SHA.
Other allowlisted archive hosts, including `acstuff.club`, are contacted directly
and retries are independent of the mirror circuit breaker.

### Redirect policy

The companion opts into `redirectPolicy = "follow"` under the owner-approved CSP
Web transport exception. It covers GETs for catalog sync, mirror lists, plugin
and self-update archives, and shelf icons. The owner extended the exception
to install-event POSTs in ASS-182. Those POSTs derive
`https://<host>/api/v1/apps/<id>/install-event` from the catalog source's
`https://<host>/api/v1/index.json` address, using the same allowlisted host.
CSP build 4302's public Web API follows redirect hops internally.

Before each initial request, OpenShelf requires HTTPS and an exact hostname match
in the source allowlist. It rejects userinfo, ports, trailing dots, lookalike
domains, and `api.github.com`. OpenShelf cannot verify the hosts visited after
that initial URL. Each GET or install-event POST using the exception records a
`redirect_follow` diagnostic with the approved initial hostname. POST diagnostics
also identify the app. Transport errors, timeouts, and non-2xx POST responses
are silently ignored and leave the installation result unchanged.
[CSP Web SDK](https://github.com/ac-custom-shaders-patch/acc-lua-sdk/blob/main/common/ac_web.lua)
[CSP Web response type](https://github.com/ac-custom-shaders-patch/acc-lua-sdk/blob/main/common/ac_web.d.lua)

An injected no-follow transport can declare `environment.web.redirectSafe = true`
after its behavior is verified. This takes precedence over `follow`. A 3xx then
fails that candidate without requesting the redirect target.
`csp_adapter.new(environment, { redirectPolicy = "strict" })` requires this verified
capability before dispatching requests. Strict mode can replace the exception
once a verified no-follow or redirect-controlled transport is available. Check
`adapter.capabilities.web.redirectSafe` and `followsRedirects` for the active behavior.

### CSP installation engine

Construct `csp_adapter.new(_G)` to use the public CSP APIs with the P3b Web policy above.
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
The player sees 15% while a download starts, up to 62% while waiting, 72% at
verification, 84% at extraction, and 94% during writing and hot reload. Future
transports that report downloaded bytes can map those events from 15% to 70%.
A mirror retry shows the download stage while preserving the percentage already reached. A
successful transfer displays a green 100% bar for one second. Batch updates
show both the overall progress and the individual package stages.
Successful transactions include the status, warnings, and network diagnostics. Batch
updates return `succeeded`, `failed`, and `skipped` lists.
After a committed plugin install or update, the engine sends a single asynchronous
install-event POST to the catalog source's allowlisted HTTPS host if the source
uses `/api/v1/index.json`. POST results are ignored by the installation flow.

Updates and uninstalls require a known idle app. Updates also require a newer version
from the source recorded at installation. Before writing a Lua app, the engine checks
for `manifest.ini` with `[ABOUT] NAME` and a `[WINDOW_*] FUNCTION_MAIN` naming a Lua
function, plus a nonempty `<install_target basename>.lua` at the package root. This
layout matches the Radar and Flashlight releases. The engine compiles that entry as
Lua source and discards the compiled function. Bytecode, syntax errors, and
unavailable compiler support prevent installation or update before any payload
write. File ownership comes from the installed manifest. The engine avoids
overwriting unowned files, writes the app descriptor after
the payload, then atomically writes the installed manifest. It uses the native directory
uninstaller only after checking that the directory contains declared files and their
parents. Otherwise it removes the declared files individually. Successful installs
notify CSP through `ac.noticeNewApp(id)` when available. For AppShelf packages, CSP
receives the installation folder name for notification and native uninstall.
[CSP AppShelf implementation](https://github.com/ac-custom-shaders-patch/acc-lua-internal/blob/main/included-apps/AppShelf/utils.lua)

Use `client.isProtected(appOrId)` for the companion, `client.selfUpdateOffer()` for its
eligibility, and `client.selfUpdate(done)` to apply a selected update. The default
registry is the update authority, or set `options.selfUpdateSourceId` explicitly.
Inject `options.currentVersion` as a string or a function when needed. The engine
otherwise uses `[ABOUT] VERSION` in the companion's installed `manifest.ini` as the
current version. The entry point passes the
AC-root-relative inventory from `companion-files.txt` as `options.companionFiles`
so a manually installed companion can replace its shipped files on its first update.
The candidate ZIP must match its own inventory and contain the package's required
root files and each file recorded in the currently installed release inventory.
It also needs valid defaults, a compilable Lua entry, and exactly one valid
`[ABOUT] VERSION` whose text matches the offer, including any build metadata.
The app cache and installed manifest are excluded from archive ownership. An offer appears in the window only
after a verified current catalog supplies an eligible update.

The lock and verified backup files are staged under `apps/.openshelf-work`, configurable
through `options.workDir`. Self-update releases the lock before calling the public
`ac.restartApp()`. The companion UI shows the completed transfer for one second
and gives any active plugin transfers time to finish before requesting restart.
A successful callback reports `result.backupPath`. The verified
backups stay there across restart, including when restart is unavailable or fails.
An incomplete rollback also reports the retained recovery path. Keep that directory
until the new companion runs successfully, then remove it manually. To recover, close
CSP, remove the files listed in `backup-added.txt`, and restore the originals using
the tab-separated mappings in `backup-index.txt`. Restore the companion record
from `backup-manifest.bin` while preserving unrelated manifest entries. If the old
manifest or companion record was absent, remove the newly added companion record.
The operator handles locks and interrupted transactions left after process termination.
CSP exposes ZIP names and extracted bytes through these APIs, so the expanded-size
limits are checked after CSP returns each individual entry. Live CSP Web behavior,
compiler availability, file moves and hot reload, and DirectWrite and scrolling
at game resolutions need real-machine verification.
