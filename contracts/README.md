# OpenShelf Contracts (v1)

This directory is the single source of truth for public OpenShelf v1 contracts.

## Layout

- `schemas/` — JSON Schema (Draft 2020-12) definitions for `index.json`, `index-md5.json`, `mirrors.json`, `manifest.json`, `RegistrySource`, `packaging`, and `security-rules`.
- `rules/` — versioned static security scan rules table (`security-rules.json`).
- `examples/` — canonical valid v1 example payloads.
- `tests/` — pytest suite and negative fixtures (`tests/fixtures/`).
- `validate.py` — standalone validator entrypoint used locally and in CI.

## Packaging Invariant

v1 strictly prohibits nested subpath extraction. Every app is packaged as either one independent GitHub repository (`source_zip`, stripping exactly one outer directory) or one standard Release `.zip` (`release_zip`, verified by `whole_sha256`).

## Local Validation

```bash
python contracts/validate.py
pytest -q contracts/tests
```
