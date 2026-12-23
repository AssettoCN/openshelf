# OpenShelf Contracts (v1)

This directory is the single source of truth for public OpenShelf v1 contracts.

## Layout

- `schemas/` — JSON Schema (Draft 2020-12) definitions for `index.json`, `index-md5.json`, `mirrors.json`, `manifest.json`, `RegistrySource`, `packaging`, and `security-rules`.
- `rules/` — versioned static security scan rules table (`security-rules.json`).
- `examples/` — canonical valid v1 example payloads.
- `tests/` — pytest suite and fixtures. The schemas in `tests/fixtures/v1.0.0/` are based on commit `cae636e`. The index fixture preserves the strict 1.0.x app-entry and metadata fields for offline compatibility tests.
- `validate.py` — standalone validator entrypoint used locally and in CI.

## Catalog compatibility

`$meta.selfUpdate` is opt-in and requires `$meta.schemaVersion` of `1.1.0` or later within v1. Producers MUST omit it while serving strict 1.0.x consumers, which reject the entire catalog if the key is present. Emit it only after all consumers of the catalog support 1.1.0. See [Self-update rollout](../docs/contract-v1.md#self-update-rollout).

The optional app fields `icon_url` and `icon_sha256` also require `1.1.0` or later within v1. See [App icons](../docs/contract-v1.md#app-icons).

### Catalog 1.2.0

Starting with `$meta.schemaVersion` 1.2.0, each app can include any combination of three optional fields. Omit all three in 1.0.x and 1.1.x catalogs.

| Field | Meaning |
| --- | --- |
| `category` | One primary category from `hud`, `driving`, `telemetry`, `vehicle`, `camera`, or `utility`. The platform supplies it for every app. |
| `github_stars` | Nonnegative integer from the upstream GitHub repository's `stargazers_count`. Before the first sync, omit it or use `0`. |
| `downloads` | Nonnegative integer counting downloads and installs recorded by OpenShelf. |

`tags` remains optional and accepts up to 10 unique lowercase slugs for search and display. Use `category` alone for category navigation and filtering.

See [the 1.2.0 example](examples/index-1.2.0.json) for a catalog with zero counts. The [1.1.0 example](examples/index.json) and its [fingerprint](examples/index-md5.json) remain available for compatibility tests.

### Catalog 1.3.0

An app may declare `source`, `source_url`, and `min_csp_build` starting with 1.3.0. The `repo` field may be omitted for a CSP AppShelf entry packaged as `appshelf_zip`. See the [1.3.0 example](examples/index-1.3.0.json) and [app provenance rules](../docs/contract-v1.md#app-provenance).

## Packaging Invariant

v1 strictly prohibits nested subpath extraction. A `release_zip` keeps its archive paths. A `source_zip` or `appshelf_zip` strips exactly one outer directory into `install_target`. An `appshelf_zip` requires a verified digest and byte size and an explicit `strip_outer_dirs: 1`. See the [AppShelf packaging example](examples/packaging-appshelf-zip.json).

## Local Validation

```bash
python contracts/validate.py
pytest -q contracts/tests
```
