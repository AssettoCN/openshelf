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

## Packaging Invariant

v1 strictly prohibits nested subpath extraction. Every app is packaged as either one independent GitHub repository (`source_zip`, stripping exactly one outer directory) or one standard Release `.zip` (`release_zip`, verified by `whole_sha256`).

## Local Validation

```bash
python contracts/validate.py
pytest -q contracts/tests
```
