# OpenShelf Contract v1 (Normative Specification)

- **Status:** Normative (`schemaVersion: 1.3.0`)
- **Single Source of Truth:** [`contracts/`](../contracts/)
- **Rollout Phase:** Phase 1 (`lua_app` only)
- **Live Catalog API:** `https://openshelf.acmods.cn/api/v1/index.json`

This document defines the public OpenShelf v1 contract shared by the ACMods platform API, Content Manager (`acmanager://`), and the OpenShelf Lua companion (`apps/lua/openshelf/`).

> **Versioning** — This specification starts at v1.0.0. Later minor versions remain additive unless a breaking change is explicitly declared.
>
> Strict 1.0.x validation requires the entire catalog to satisfy the frozen schemas in `contracts/tests/fixtures/v1.0.0/`. The schemas reject unknown fields in `$meta` and `apps[]`, including `$meta.selfUpdate`, `icon_url`, and `icon_sha256`. See [Self-update rollout](#self-update-rollout) and [App icons](#app-icons) for the 1.1.0 fields.
>
> When reading `1.x` catalogs, companion clients MUST ignore optional fields they do not recognize.
>
> This compatibility statement applies to the schemas as updated during the prerelease removal of `screenshots`. The early v1.0.0 schema required `screenshots`. The removal updated the current catalog schema and the v1.0.0 compatibility fixture in the same commit. The example catalog kept its `schemaVersion` at `1.1.0`.

---

## 1. Core Architectural Invariants

1. **One App = One Packaging Unit.** Every catalog entry corresponds to one independent GitHub repository
   (`source_zip`), one standard release archive (`release_zip`), or one CSP AppShelf archive (`appshelf_zip`).
2. **No Nested Subpath Extraction:** OpenShelf v1 completely removes nested subpath slicing from schemas, installers, docs, and tests. Archives are never sliced by arbitrary inner directory paths.
3. **API-Served Catalog (No Git Catalog Repo):** The legacy `openshelf-index` Git catalog repository is retired. Live catalog payloads are served over HTTPS by the platform API.
4. **Zero `api.github.com` Traffic from the Companion:** The in-game Lua companion MUST NEVER issue requests to `api.github.com` (avoiding unauthenticated 60 req/hr rate limits and CN connectivity failures). All metadata comes from the platform API; archives come through ordered mirrors or direct release/archive links.
5. **Phase 1 Scope (`lua_app` Only):** While `index.schema.json` reserves future category names (`python_app`, `csp_script`, `ppfilter`, `sound_mod`, `car`, `track`), Phase 1 strictly emits and accepts only `type: "lua_app"` with `install_target` under `apps/lua/<id>`.

---

## 2. Packaging Modes (`packaging.schema.json`)

Every app entry MUST declare `packaging` as `release_zip`, `source_zip`, or `appshelf_zip`. Catalogs before 1.3.0 support the first two modes.

### 2.1 `release_zip`

- **Source:** Direct HTTPS link to a standard Release `.zip` archive (e.g., `https://github.com/<owner>/<repo>/releases/download/<tag>/<asset>.zip`).
- **Integrity:** MUST include `whole_sha256` (lowercase 64-character hex SHA-256 of the entire `.zip` byte stream) and `size` (bytes).
- **Extraction:** Extracted directly into the Assetto Corsa root / `install_target` with `strip_outer_dirs: 0`.
- **Compatibility:** 100% compatible with Content Manager (`acmanager://`) direct installs and the OpenShelf Lua companion.

### 2.2 `source_zip`

- **Source:** GitHub archive `.zip` pinned to an **exact** `tag` and/or full 40-character `commit` SHA (branch-head archives like `refs/heads/main.zip` are prohibited because their contents are mutable).
- **Extraction:** Installer MUST strip **exactly one** outer top-level directory (`strip_outer_dirs: 1`), aligned with AstrBot `zip_updater.py` archive extraction semantics, and place the resulting contents into `install_target`.
- **Integrity:** `size` is required; `whole_sha256` is strongly recommended and validated as 64-hex whenever present.

### 2.3 `appshelf_zip`

An AppShelf archive requires an HTTPS `download_url`, a platform-verified whole-archive `whole_sha256`, and the exact compressed `size` in bytes. The packaging descriptor and catalog entry MUST specify `strip_outer_dirs: 1`. The installer verifies the digest and size before extraction and maps `<id>/manifest.ini` to `<install_target>/manifest.ini` by stripping the single outer directory.

### 2.4 Packaged App Icon

Authors place `icon.png` in the app installation root. For `release_zip` this is `<install_target>/icon.png`. For `source_zip` and `appshelf_zip` it is `icon.png` at the archive root after stripping one outer directory. If `icon.png` is absent, the scanner may look for `logo.png`.

The image MUST be a square PNG from 64 × 64 to 512 × 512 pixels and at most 256 KB. The recommended size is 256 × 256 pixels. Missing icons do not block review or installation.

---

## 3. Contract Payloads

All schemas use **JSON Schema Draft 2020-12** with strict `additionalProperties: false` to protect contract boundaries.

The seven schemas in `contracts/schemas/` and the two schemas in the v1.0.0 compatibility fixture deliberately retain `https://acmods.cn/schemas/openshelf/v1/` as their `$id` base URI to keep relative `$ref` resolution stable. Any future migration of this base URI MUST update all nine `$id` values together.

### 3.1 Catalog Index (`index.json` — `index.schema.json`)

Top-level object with `$meta` and `apps[]`:

- **`$meta`**: `schemaVersion` (`1.x.y` with ASCII digits, no leading zeroes in `x` or `y`, and no extra characters), `generatedAt` (RFC 3339 UTC timestamp), `source` (HTTPS URL), `phase` (`1`), `count` (MUST equal `len(apps)`), optional `rulesVersion`, and optional `selfUpdate` (introduced in `1.1.0`).
- **`$meta.selfUpdate`** *(optional, `additionalProperties: false`)* describes a companion upgrade with locking and rollback support. If present, `$meta.schemaVersion` MUST be at least `1.1.0` within v1. A `1.0.x` catalog MUST omit this field.
  - `enabled` *(boolean, required)*: Feature gate / kill-switch controlling whether clients may offer or perform a self-update from this descriptor.
  - `version` *(SemVer 2.0.0, required)*: Target companion version.
  - `download_url` *(HTTPS URL, required; never `api.github.com`)*: Release archive URL for the companion update.
  - `whole_sha256` *(64-character lowercase hex SHA-256, required)*: Whole-archive integrity digest; MUST be verified before applying.
  - `size` *(integer ≥ 1, required)*: Exact byte length of the release archive.
  - `min_version` *(SemVer 2.0.0, optional)*: Minimum installed companion version eligible for automatic self-update.
  - `published_at` *(RFC 3339 UTC timestamp, optional)*: Publication timestamp of the self-update package.
  - **Lock & rollback semantics:** Before staging an update, the companion MUST acquire a local update lock to prevent concurrent self-update writes. After downloading over HTTPS and verifying both `size` and `whole_sha256`, the companion stages the update and retains a backup of the previous installation so that any verification, extraction, or swap failure rolls back cleanly to the prior working files and releases the lock.
- **`apps[]`**: Array of entries with globally unique `id`, `name`, `version` (SemVer 2.0.0), `type` (Phase 1: `lua_app`), `install_target`, `packaging` (see [packaging modes](#2-packaging-modes-packagingschemajson)), `repo` (`owner/repo`, conditional), `tag`/`commit`, `download_url` (HTTPS), `whole_sha256` (64-hex), `size` (bytes), `license` (SPDX), and `security` (`status`: `pass` | `warn` | `deny`, `rules_version`, `reviewed_at`, optional `findings`).

#### App provenance

Catalog 1.3.0 adds three optional fields. `source` accepts `github` or `csp_appshelf` and defaults to `github`. `source_url` is the upstream HTTPS details page or homepage. `min_csp_build` is a nonnegative integer such as `3245` for the minimum CSP build. A catalog entry can omit `repo` only when `source` is `csp_appshelf` and `packaging` is `appshelf_zip`. When present, `repo` is a GitHub `owner/repo` identifier.

#### Self-update rollout

`$meta.selfUpdate` is opt-in starting with `1.1.0`. Producers MUST omit the field while serving any strict 1.0.x consumers. They MAY include it only after all consumers of that catalog support 1.1.0.

The strict 1.0.x schema sets `additionalProperties: false` on `$meta`. An unknown `selfUpdate` key therefore causes the validator to reject the **entire catalog**, even when `enabled` is `false`. Producers can continue to omit the field on 1.1.0 and later v1 catalogs.

#### App icons

Each app entry may independently include either or both of these fields starting with `1.1.0` within v1.

- `icon_url` is the HTTPS URL of the app's catalog icon. It uses `packaging.schema.json#/$defs/httpsUrl` and follows the companion's URL restrictions.
  - Use lowercase `https://` and a DNS-style hostname of at most 253 characters with at least two dot-separated labels. Each label is 1–63 ASCII letters, digits, or hyphens and starts and ends with a letter or digit. Explicit ports, embedded credentials, trailing dots, and bracketed IPv6 addresses are forbidden.
  - The optional path and query may contain ASCII letters, digits, `-._~`, `:/?@!$&'()*+,;=`, and percent escapes of the form `%HH` with two hexadecimal digits. Whitespace, raw non-ASCII characters, and fragments are forbidden.
  - The validator rejects any case-insensitive occurrence of `api.github.com` anywhere in the URL, including within a longer hostname, the path, or the query. The `openshelf-icon-url` format checks the original URL and the results of up to four percent-decoding passes and rejects URLs that still contain `%HH` escapes after the fourth pass.
- `icon_sha256` is the SHA-256 digest of the icon bytes as exactly 64 lowercase hexadecimal characters. The companion uses it to invalidate its icon cache when the image changes.

Producers MUST omit both fields in `1.0.x` catalogs and while serving strict 1.0.x validators. Either field causes those validators to reject the entire catalog.

### 3.2 Change Polling Descriptor (`index-md5.json` — `index-md5.schema.json`)

Lightweight polling endpoint so the companion checks for catalog updates without downloading the full `index.json`:

- `md5`: Lowercase 32-character hex MD5 digest of the **exact UTF-8 bytes** of `index.json`.
- `size`: Exact UTF-8 byte length of `index.json`.
- `generatedAt`: RFC 3339 timestamp matching the indexed snapshot.
- `schemaVersion`: `1.x.y`.

### 3.3 Download Mirrors (`mirrors.json` — `mirrors.schema.json`)

Ordered CN-first fallback chain for fetching GitHub release and source archives. The companion fetches archives on other allowlisted hosts directly, without using the mirror circuit breaker.

1. **GHFast** (`region: "CN"`, `priority: 10`)
2. **GH-Proxy.com** (`region: "CN"`, `priority: 20`)
3. **jsDelivr / Fastly** (`region: "GLOBAL"`, `priority: 30`)
4. **GitHub Direct** (`region: "GLOBAL"`, `priority: 40`)

Contract invariants:
- Entries MUST be ordered by strictly ascending `priority` (lower integer = tried first).
- Mirror `id` values MUST be unique, `baseUrl` MUST be HTTPS and never `api.github.com`, and at least one mirror MUST be `enabled: true`.
- Top-level `updatedAt` records the latest mirror list update.

### 3.4 Local Installed-App Manifest (`manifest.json` — `manifest.schema.json`)

Stored locally by the companion to track installed apps and enable clean upgrades and uninstalls:

- `schemaVersion`: `1.x.y`.
- `apps`: Map keyed by app `id`, each storing `version` (SemVer), `source` (registry id), `sha256` (64-hex), `installedAt` (RFC 3339), and `files[]` (unique, strictly relative paths with no leading slash and no `..` traversal).

### 3.5 Registry Source (`RegistrySource` — `registry-source.schema.json`)

Configures a trusted catalog source for the companion:

- `id`, `url` (HTTPS), optional `md5Url` / `mirrorsUrl`, `priority`, `enabled`, and `hostAllowlist`.
- The hostname of `url` (and optional companion URLs) MUST appear in `hostAllowlist`.
- `api.github.com` MUST NEVER appear in `url` or `hostAllowlist`.

### 3.6 Static Security Rules (`contracts/rules/security-rules.json` — `security-rules.schema.json`)

Versioned static analysis rule table evaluated prior to publication:

- **DENY** (automatic rejection): `os.execute` / `io.popen`, privilege escalation & system tampering, obfuscated/encoded dynamic execution or precompiled Lua bytecode, dynamic native library loading (`package.loadlib`, `ffi.load`, Win32 loader APIs), and bundled native executables/DLLs/scripts inside archives.
- **WARN** (manual review required): ordinary own-config file reads/writes (`io.open`, `ac.INIConfig`), environment variable reads (`os.getenv`), and app-directory filesystem operations (`io.filesystem.*`, `os.remove`, `os.rename`).
- Each rule carries `{id, severity, pattern, appliesTo, reason, owner}`. Every `pattern` MUST compile as a valid regular expression.

---

## 4. Validation & CI Gate

All public contract changes are gated in CI (`.github/workflows/contracts-ci.yml`) on Python 3.12 with pinned dependencies:

```bash
python contracts/validate.py
pytest -q contracts/tests
```

A repository-wide gate also guarantees that forbidden legacy subpath fields never enter schemas, docs, code, or tests.
