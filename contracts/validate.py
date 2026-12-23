#!/usr/bin/env python3
"""OpenShelf v1 contract validator.

Validates JSON Schemas (Draft 2020-12), security rules, canonical examples,
semantic invariants, and repository-wide forbidden legacy token checks.

Usage:
    python contracts/validate.py
"""

from __future__ import annotations

import hashlib
import json
import re
import sys
from datetime import datetime
from ipaddress import AddressValueError, IPv6Address
from pathlib import Path
from typing import Any
from urllib.parse import unquote_to_bytes, urlparse

from jsonschema import Draft202012Validator, FormatChecker
from referencing import Registry, Resource
from referencing.jsonschema import DRAFT202012

CONTRACTS_DIR = Path(__file__).resolve().parent
REPO_ROOT = CONTRACTS_DIR.parent
SCHEMAS_DIR = CONTRACTS_DIR / "schemas"
RULES_DIR = CONTRACTS_DIR / "rules"
EXAMPLES_DIR = CONTRACTS_DIR / "examples"

DRAFT_2020_12_URI = "https://json-schema.org/draft/2020-12/schema"
FORBIDDEN_TOKEN = "extract" + "_" + "subpath"
DISALLOWED_HOSTS = frozenset({"api.github.com"})

SEMVER_RE = re.compile(
    r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)"
    r"(?:-((?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*)"
    r"(?:\.(?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*))*))?"
    r"(?:\+([0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*))?$"
)
INDEX_SCHEMA_VERSION_RE = re.compile(r"1\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
GITHUB_REPO_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
REGISTRY_URL_RE = re.compile(
    r"https://(?P<host>[^/?]{1,253})(?:[/?](?:[A-Za-z0-9._~:/?@!$&'()*+,;=-]|%[0-9A-Fa-f]{2})*)?"
)
DNS_LABEL_RE = re.compile(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?")
URL_SUFFIX = r"(?:[A-Za-z0-9._~:/?@!$&'()*+,;=-]|%[0-9A-Fa-f]{2})*"
SOURCE_URL_RE = re.compile(
    r"https://(?:(?:[A-Za-z0-9._~!$&'()*+,;=-]|%[0-9A-Fa-f]{2})+"
    r"|\[(?P<literal>[A-Za-z0-9._~!$&'()*+,;=:-]+)\])(?::[0-9]+)?"
    rf"(?:[/?]{URL_SUFFIX})?(?:#{URL_SUFFIX})?"
)
IP_FUTURE_RE = re.compile(r"[vV][0-9A-Fa-f]+\.[A-Za-z0-9._~!$&'()*+,;=:-]+")
PERCENT_ESCAPE_RE = re.compile(rb"%[0-9A-Fa-f]{2}")
SHA256_RE = re.compile(r"^[a-f0-9]{64}$")
MD5_RE = re.compile(r"^[a-f0-9]{32}$")
RFC3339_RE = re.compile(
    r"^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:[Zz]|[+-]\d{2}:\d{2})$"
)

SKIP_DIRS = frozenset({".git", "__pycache__", ".pytest_cache", ".venv", "venv", "node_modules"})


def _registry_url_error(url: object) -> str | None:
    if not isinstance(url, str):
        return "expected an HTTPS URL"
    match = REGISTRY_URL_RE.fullmatch(url)
    if not match:
        return "expected an HTTPS URL with valid characters and percent escapes"
    labels = match["host"].split(".")
    if len(labels) < 2 or any(not DNS_LABEL_RE.fullmatch(label) for label in labels):
        return "expected a dotted DNS hostname without a port or credentials"

    # Match the companion's registry.host policy for encoded forwarding URLs.
    encoded = url.encode("ascii")
    for _ in range(4):
        if b"api.github.com" in encoded.lower():
            break
        decoded = unquote_to_bytes(encoded)
        if decoded == encoded:
            return None
        encoded = decoded
    if b"api.github.com" in encoded.lower():
        return "disallowed hostname api.github.com in URL"
    if PERCENT_ESCAPE_RE.search(encoded):
        return "URL remains percent-encoded after four decoding passes"
    return None


def _source_url_error(url: object) -> str | None:
    # Match schema.httpsUrl, which checks link syntax without applying transport policy.
    match = SOURCE_URL_RE.fullmatch(url) if isinstance(url, str) else None
    if not match:
        return "expected an HTTPS URL with valid characters and percent escapes"
    literal = match["literal"]
    if literal and not IP_FUTURE_RE.fullmatch(literal):
        try:
            IPv6Address(literal)
        except AddressValueError:
            return "expected a valid IPv6 address or IPvFuture literal"
    return None


def build_format_checker() -> FormatChecker:
    """Create a FormatChecker using only the Python standard library."""
    checker = FormatChecker()

    @checker.checks("date-time", ValueError)
    def _check_datetime(value: object) -> bool:
        if not isinstance(value, str):
            return True
        if not RFC3339_RE.match(value):
            return False
        normalized = value[:-1] + "+00:00" if value.endswith(("Z", "z")) else value
        datetime.fromisoformat(normalized)
        return True

    @checker.checks("uri", ValueError)
    def _check_uri(value: object) -> bool:
        if not isinstance(value, str):
            return True
        parsed = urlparse(value)
        return bool(parsed.scheme and parsed.netloc)

    @checker.checks("openshelf-icon-url")
    @checker.checks("openshelf-registry-url")
    def _check_registry_url(value: object) -> bool:
        return not isinstance(value, str) or _registry_url_error(value) is None

    @checker.checks("openshelf-source-url")
    def _check_source_url(value: object) -> bool:
        return not isinstance(value, str) or _source_url_error(value) is None

    return checker


FORMAT_CHECKER = build_format_checker()


def load_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def load_schema_registry(schemas_dir: Path = SCHEMAS_DIR) -> tuple[dict[str, dict[str, Any]], Registry]:
    """Load all *.schema.json files into a referencing Registry keyed by $id."""
    schemas: dict[str, dict[str, Any]] = {}
    registry: Registry = Registry()

    for schema_path in sorted(schemas_dir.glob("*.schema.json")):
        schema = load_json(schema_path)
        Draft202012Validator.check_schema(schema)
        if schema.get("$schema") != DRAFT_2020_12_URI:
            raise ValueError(f"{schema_path.name}: $schema must be {DRAFT_2020_12_URI}")
        schema_id = schema.get("$id")
        if not isinstance(schema_id, str) or not schema_id.startswith("https://"):
            raise ValueError(f"{schema_path.name}: missing or non-HTTPS $id")
        schemas[schema_path.name] = schema
        resource = Resource.from_contents(schema, default_specification=DRAFT202012)
        registry = registry.with_resource(schema_id, resource)

    return schemas, registry


def validate_against_schema(
    instance: Any,
    schema_name: str,
    schemas: dict[str, dict[str, Any]],
    registry: Registry,
) -> list[str]:
    """Return a list of schema validation error strings (empty if valid)."""
    validator = Draft202012Validator(
        schemas[schema_name],
        registry=registry,
        format_checker=FORMAT_CHECKER,
    )
    errors = sorted(validator.iter_errors(instance), key=lambda err: list(err.absolute_path))
    formatted: list[str] = []
    for err in errors:
        location = ".".join(str(part) for part in err.absolute_path) or "<root>"
        formatted.append(f"{schema_name} @ {location}: {err.message}")
    return formatted


def _check_https_url(url: str, field: str) -> list[str]:
    errors: list[str] = []
    parsed = urlparse(url)
    if parsed.scheme != "https" or not parsed.netloc:
        errors.append(f"{field}: URL must use https:// with a valid host (got {url!r})")
        return errors
    host = (parsed.hostname or "").lower()
    if host in DISALLOWED_HOSTS:
        errors.append(f"{field}: disallowed host {host!r} in {url!r}")
    return errors


def _is_safe_relative_path(path_value: str) -> bool:
    if not path_value or path_value.startswith(("/", "\\")):
        return False
    if "\\" in path_value:
        return False
    parts = path_value.split("/")
    return all(part not in ("", ".", "..") for part in parts)


def validate_index_semantics(index_data: dict[str, Any], *, phase1_only: bool = True) -> list[str]:
    """Validate semantic invariants on an index.json payload."""
    errors: list[str] = []
    meta = index_data.get("$meta", {})
    apps = index_data.get("apps", [])
    schema_version = meta.get("schemaVersion")
    version_match = (
        INDEX_SCHEMA_VERSION_RE.fullmatch(schema_version) if isinstance(schema_version, str) else None
    )
    if not version_match:
        errors.append(f"$meta.schemaVersion: expected a canonical v1 version (got {schema_version!r})")
    supports_v1_1_fields = version_match is not None and version_match[1] != "0"
    supports_v1_2_fields = version_match is not None and version_match[1] not in ("0", "1")
    supports_v1_3_fields = version_match is not None and version_match[1] not in ("0", "1", "2")

    if "source" in meta and isinstance(meta["source"], str):
        errors.extend(_check_https_url(meta["source"], "$meta.source"))

    if "selfUpdate" in meta and not supports_v1_1_fields:
        errors.append(
            "$meta.selfUpdate requires $meta.schemaVersion >= 1.1.0 and < 2.0.0 "
            f"(got {schema_version!r})"
        )

    self_update = meta.get("selfUpdate")
    if isinstance(self_update, dict):
        su_url = self_update.get("download_url")
        if isinstance(su_url, str):
            errors.extend(_check_https_url(su_url, "$meta.selfUpdate.download_url"))
        su_version = self_update.get("version")
        if isinstance(su_version, str) and not SEMVER_RE.match(su_version):
            errors.append(f"$meta.selfUpdate.version: invalid semver {su_version!r}")
        su_min_version = self_update.get("min_version")
        if isinstance(su_min_version, str) and not SEMVER_RE.match(su_min_version):
            errors.append(f"$meta.selfUpdate.min_version: invalid semver {su_min_version!r}")
        su_sha256 = self_update.get("whole_sha256")
        if isinstance(su_sha256, str) and not SHA256_RE.match(su_sha256):
            errors.append(f"$meta.selfUpdate.whole_sha256: invalid 64-hex sha256 {su_sha256!r}")

    if "count" in meta and meta["count"] != len(apps):
        errors.append(f"$meta.count ({meta['count']}) does not match len(apps) ({len(apps)})")

    enforce_phase1 = phase1_only or meta.get("phase") == 1
    seen_ids: set[str] = set()

    for idx, app in enumerate(apps):
        prefix = f"apps[{idx}]"
        app_id = app.get("id")
        if app_id in seen_ids:
            errors.append(f"{prefix}.id: duplicate app id {app_id!r}")
        elif isinstance(app_id, str):
            seen_ids.add(app_id)

        version = app.get("version", "")
        if not isinstance(version, str) or not SEMVER_RE.match(version):
            errors.append(f"{prefix}.version: invalid semver {version!r}")

        app_type = app.get("type")
        if enforce_phase1 and app_type != "lua_app":
            errors.append(f"{prefix}.type: phase 1 emits only 'lua_app' (got {app_type!r})")

        install_target = app.get("install_target", "")
        if not isinstance(install_target, str) or not _is_safe_relative_path(install_target):
            errors.append(f"{prefix}.install_target: unsafe path {install_target!r}")

        packaging = app.get("packaging")
        appshelf = packaging == "appshelf_zip"
        source = app.get("source", "github")
        if not (source == "csp_appshelf" and appshelf) or "repo" in app:
            repo = app.get("repo")
            if not isinstance(repo, str) or not GITHUB_REPO_RE.match(repo):
                errors.append(f"{prefix}.repo: expected a GitHub owner/repo identifier")

        if packaging == "release_zip":
            whole_sha = app.get("whole_sha256", "")
            if not isinstance(whole_sha, str) or not SHA256_RE.match(whole_sha):
                errors.append(f"{prefix}.whole_sha256: release_zip requires valid 64-hex sha256")
        elif packaging == "source_zip":
            if not app.get("tag") and not app.get("commit"):
                errors.append(f"{prefix}: source_zip must pin exact tag or commit")
            if "whole_sha256" in app:
                whole_sha = app["whole_sha256"]
                if not isinstance(whole_sha, str) or not SHA256_RE.match(whole_sha):
                    errors.append(f"{prefix}.whole_sha256: invalid 64-hex sha256 {whole_sha!r}")
        elif appshelf:
            whole_sha = app.get("whole_sha256")
            if not isinstance(whole_sha, str) or not SHA256_RE.fullmatch(whole_sha):
                errors.append(f"{prefix}.whole_sha256: appshelf_zip requires valid 64-hex sha256")
            size = app.get("size")
            if type(size) not in (int, float) or size < 1 or size % 1 != 0:
                errors.append(f"{prefix}.size: appshelf_zip requires a positive byte count")
            strip_depth = app.get("strip_outer_dirs")
            if isinstance(strip_depth, bool) or strip_depth != 1:
                errors.append(f"{prefix}.strip_outer_dirs: appshelf_zip requires exactly one outer directory")

        download_url = app.get("download_url", "")
        if appshelf:
            download_error = _registry_url_error(download_url)
            if download_error:
                errors.append(f"{prefix}.download_url: {download_error}")
        elif isinstance(download_url, str):
            errors.extend(_check_https_url(download_url, f"{prefix}.download_url"))

        if "source_url" in app:
            source_error = _source_url_error(app["source_url"])
            if source_error:
                errors.append(f"{prefix}.source_url: {source_error}")

        if "homepage" in app and isinstance(app["homepage"], str):
            errors.extend(_check_https_url(app["homepage"], f"{prefix}.homepage"))

        if not supports_v1_1_fields and ("icon_url" in app or "icon_sha256" in app):
            errors.append(f"{prefix}: icon fields require $meta.schemaVersion >= 1.1.0 within v1")
        if "icon_url" in app:
            icon_error = _registry_url_error(app["icon_url"])
            if icon_error:
                errors.append(f"{prefix}.icon_url: {icon_error}")

        if not supports_v1_2_fields:
            for field in ("category", "github_stars", "downloads"):
                if field in app:
                    errors.append(
                        f"{prefix}.{field} requires $meta.schemaVersion >= 1.2.0 and < 2.0.0 "
                        f"(got {schema_version!r})"
                    )

        if not supports_v1_3_fields and (
            appshelf or any(field in app for field in ("source", "source_url", "min_csp_build", "strip_outer_dirs"))
        ):
            errors.append(f"{prefix}: AppShelf fields and packaging require $meta.schemaVersion >= 1.3.0 within v1")

        security = app.get("security", {})
        rules_ver = security.get("rules_version", "")
        if not isinstance(rules_ver, str) or not SEMVER_RE.match(rules_ver):
            errors.append(f"{prefix}.security.rules_version: invalid semver {rules_ver!r}")

    return errors


def validate_index_md5_semantics(index_bytes: bytes, index_md5_data: dict[str, Any]) -> list[str]:
    """Verify index-md5.json matches the exact UTF-8 bytes of index.json."""
    errors: list[str] = []
    expected_md5 = hashlib.md5(index_bytes).hexdigest()
    actual_md5 = index_md5_data.get("md5")
    if not isinstance(actual_md5, str) or not MD5_RE.match(actual_md5):
        errors.append(f"index-md5.md5: invalid 32-hex md5 {actual_md5!r}")
    elif actual_md5 != expected_md5:
        errors.append(
            f"index-md5.md5 mismatch: expected {expected_md5} for index.json bytes, got {actual_md5}"
        )

    expected_size = len(index_bytes)
    actual_size = index_md5_data.get("size")
    if actual_size != expected_size:
        errors.append(
            f"index-md5.size mismatch: expected {expected_size} bytes, got {actual_size}"
        )

    return errors


def validate_mirrors_semantics(mirrors_data: dict[str, Any]) -> list[str]:
    """Validate mirror ordering, uniqueness, HTTPS URLs, and enabled state."""
    errors: list[str] = []
    mirrors = mirrors_data.get("mirrors", [])
    seen_ids: set[str] = set()
    prev_priority: int | None = None
    enabled_count = 0

    for idx, mirror in enumerate(mirrors):
        prefix = f"mirrors[{idx}]"
        mirror_id = mirror.get("id")
        if mirror_id in seen_ids:
            errors.append(f"{prefix}.id: duplicate mirror id {mirror_id!r}")
        elif isinstance(mirror_id, str):
            seen_ids.add(mirror_id)

        base_url = mirror.get("baseUrl", "")
        if isinstance(base_url, str):
            errors.extend(_check_https_url(base_url, f"{prefix}.baseUrl"))

        priority = mirror.get("priority")
        if isinstance(priority, int):
            if prev_priority is not None and priority <= prev_priority:
                errors.append(
                    f"{prefix}.priority ({priority}) must be strictly greater than previous ({prev_priority})"
                )
            prev_priority = priority

        if mirror.get("enabled") is True:
            enabled_count += 1

    if enabled_count == 0:
        errors.append("mirrors: at least one mirror must be enabled")

    return errors


def validate_manifest_semantics(manifest_data: dict[str, Any]) -> list[str]:
    """Validate local installed-app manifest semantics."""
    errors: list[str] = []
    apps = manifest_data.get("apps", {})

    for app_id, entry in apps.items():
        prefix = f"apps.{app_id}"
        version = entry.get("version", "")
        if not isinstance(version, str) or not SEMVER_RE.match(version):
            errors.append(f"{prefix}.version: invalid semver {version!r}")

        sha256 = entry.get("sha256", "")
        if not isinstance(sha256, str) or not SHA256_RE.match(sha256):
            errors.append(f"{prefix}.sha256: invalid 64-hex sha256 {sha256!r}")

        for f_idx, rel_path in enumerate(entry.get("files", [])):
            if not isinstance(rel_path, str) or not _is_safe_relative_path(rel_path):
                errors.append(f"{prefix}.files[{f_idx}]: unsafe relative path {rel_path!r}")

    return errors


def validate_registry_source_semantics(source_data: dict[str, Any]) -> list[str]:
    """Validate RegistrySource HTTPS URLs and hostAllowlist constraints."""
    errors: list[str] = []
    allowlist = [h.lower() for h in source_data.get("hostAllowlist", []) if isinstance(h, str)]
    allowlist_set = set(allowlist)

    for forbidden in DISALLOWED_HOSTS:
        if forbidden in allowlist_set:
            errors.append(f"hostAllowlist: disallowed host {forbidden!r} must not be allowlisted")

    for field in ("url", "md5Url", "mirrorsUrl"):
        url = source_data.get(field)
        if url is None:
            continue
        if isinstance(url, str):
            errors.extend(_check_https_url(url, field))
            host = (urlparse(url).hostname or "").lower()
            if host and host not in allowlist_set:
                errors.append(f"{field}: host {host!r} is not listed in hostAllowlist")

    return errors


def validate_security_rules_semantics(rules_data: dict[str, Any]) -> list[str]:
    """Validate security rule uniqueness, severity/id alignment, and regex compilation."""
    errors: list[str] = []
    seen_ids: set[str] = set()

    for idx, rule in enumerate(rules_data.get("rules", [])):
        prefix = f"rules[{idx}]"
        rule_id = rule.get("id", "")
        severity = rule.get("severity", "")

        if rule_id in seen_ids:
            errors.append(f"{prefix}.id: duplicate rule id {rule_id!r}")
        elif isinstance(rule_id, str):
            seen_ids.add(rule_id)

        expected_prefix = f"SEC-{severity}-"
        if isinstance(rule_id, str) and not rule_id.startswith(expected_prefix):
            errors.append(
                f"{prefix}.id ({rule_id!r}) does not match severity {severity!r} (expected prefix {expected_prefix!r})"
            )

        pattern = rule.get("pattern", "")
        try:
            re.compile(pattern)
        except re.error as exc:
            errors.append(f"{prefix}.pattern: invalid regex {pattern!r} ({exc})")

    return errors


def scan_forbidden_token(root: Path = REPO_ROOT) -> list[str]:
    """Fail if any text file under root contains the forbidden legacy packaging token."""
    errors: list[str] = []
    needle = FORBIDDEN_TOKEN.lower()

    for path in sorted(root.rglob("*")):
        if any(part in SKIP_DIRS for part in path.parts):
            continue
        if not path.is_file():
            continue
        try:
            content = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            if needle in line.lower():
                rel = path.relative_to(root).as_posix()
                errors.append(f"{rel}:{line_no}: forbidden legacy packaging token found")

    return errors


def validate_all(repo_root: Path = REPO_ROOT) -> list[str]:
    """Run all schema, semantic, and repository checks."""
    errors: list[str] = []
    contracts_dir = repo_root / "contracts"
    schemas_dir = contracts_dir / "schemas"
    rules_path = contracts_dir / "rules" / "security-rules.json"
    examples_dir = contracts_dir / "examples"

    try:
        schemas, registry = load_schema_registry(schemas_dir)
    except Exception as exc:  # noqa: BLE001
        return [f"schema loading failed: {exc}"]

    # Validate security rules
    rules_data = load_json(rules_path)
    errors.extend(validate_against_schema(rules_data, "security-rules.schema.json", schemas, registry))
    errors.extend(validate_security_rules_semantics(rules_data))

    # Validate canonical examples
    example_map = [
        ("index.json", "index.schema.json"),
        ("index-1.2.0.json", "index.schema.json"),
        ("index-1.3.0.json", "index.schema.json"),
        ("index-md5.json", "index-md5.schema.json"),
        ("mirrors.json", "mirrors.schema.json"),
        ("manifest.json", "manifest.schema.json"),
        ("registry-source.json", "registry-source.schema.json"),
        ("packaging-release-zip.json", "packaging.schema.json"),
        ("packaging-source-zip.json", "packaging.schema.json"),
        ("packaging-appshelf-zip.json", "packaging.schema.json"),
    ]
    loaded_examples: dict[str, Any] = {}
    for example_file, schema_name in example_map:
        example_path = examples_dir / example_file
        if not example_path.is_file():
            errors.append(f"missing example file: {example_path.relative_to(repo_root).as_posix()}")
            continue
        data = load_json(example_path)
        loaded_examples[example_file] = data
        errors.extend(validate_against_schema(data, schema_name, schemas, registry))
        if schema_name == "index.schema.json":
            errors.extend(validate_index_semantics(data, phase1_only=True))

    # Remaining semantic checks on canonical examples
    if "index.json" in loaded_examples and "index-md5.json" in loaded_examples:
        index_bytes = (examples_dir / "index.json").read_bytes()
        errors.extend(validate_index_md5_semantics(index_bytes, loaded_examples["index-md5.json"]))
    if "mirrors.json" in loaded_examples:
        errors.extend(validate_mirrors_semantics(loaded_examples["mirrors.json"]))
    if "manifest.json" in loaded_examples:
        errors.extend(validate_manifest_semantics(loaded_examples["manifest.json"]))
    if "registry-source.json" in loaded_examples:
        errors.extend(validate_registry_source_semantics(loaded_examples["registry-source.json"]))

    # Repository-wide forbidden legacy token scan
    errors.extend(scan_forbidden_token(repo_root))

    return errors


def main() -> int:
    errors = validate_all(REPO_ROOT)
    if errors:
        print("OpenShelf v1 contract validation FAILED:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1
    print("OpenShelf v1 contract validation PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
