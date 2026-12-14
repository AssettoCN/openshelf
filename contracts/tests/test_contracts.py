"""Pytest suite for OpenShelf v1 contracts, validator, rules, and negative fixtures."""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

import pytest

CONTRACTS_DIR = Path(__file__).resolve().parent.parent
REPO_ROOT = CONTRACTS_DIR.parent
FIXTURES_DIR = Path(__file__).resolve().parent / "fixtures"

if str(CONTRACTS_DIR) not in sys.path:
    sys.path.insert(0, str(CONTRACTS_DIR))

import validate  # noqa: E402


@pytest.fixture(scope="module")
def schema_bundle():
    return validate.load_schema_registry()


def test_all_schemas_load_and_are_draft_2020_12(schema_bundle):
    schemas, _ = schema_bundle
    expected = {
        "index.schema.json",
        "index-md5.schema.json",
        "mirrors.schema.json",
        "manifest.schema.json",
        "registry-source.schema.json",
        "packaging.schema.json",
        "security-rules.schema.json",
    }
    assert expected.issubset(schemas.keys())


def test_canonical_examples_and_repo_pass_all_checks():
    errors = validate.validate_all(REPO_ROOT)
    assert errors == []


def test_cli_validator_exits_zero():
    result = subprocess.run(
        [sys.executable, str(CONTRACTS_DIR / "validate.py")],
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode == 0, result.stderr
    assert "PASSED" in result.stdout


@pytest.mark.parametrize(
    ("fixture_name", "schema_name"),
    [
        ("index-bad-semver.json", "index.schema.json"),
        ("index-bad-sha256.json", "index.schema.json"),
        ("index-http-url.json", "index.schema.json"),
        ("index-source-zip-missing-ref.json", "index.schema.json"),
        ("index-unknown-field.json", "index.schema.json"),
        ("manifest-path-traversal.json", "manifest.schema.json"),
        ("packaging-bad-strip-depth.json", "packaging.schema.json"),
    ],
)
def test_negative_fixtures_fail_schema_validation(schema_bundle, fixture_name, schema_name):
    schemas, registry = schema_bundle
    data = validate.load_json(FIXTURES_DIR / fixture_name)
    errors = validate.validate_against_schema(data, schema_name, schemas, registry)
    assert errors, f"Expected schema errors for {fixture_name}"


def test_negative_fixture_duplicate_app_id(schema_bundle):
    schemas, registry = schema_bundle
    data = validate.load_json(FIXTURES_DIR / "index-duplicate-id.json")
    assert validate.validate_against_schema(data, "index.schema.json", schemas, registry) == []
    errors = validate.validate_index_semantics(data, phase1_only=True)
    assert any("duplicate app id" in err for err in errors)


def test_negative_fixture_phase1_rejects_non_lua_type(schema_bundle):
    schemas, registry = schema_bundle
    data = validate.load_json(FIXTURES_DIR / "index-phase1-non-lua-type.json")
    # Future category is reserved in schema enum, so schema passes...
    assert validate.validate_against_schema(data, "index.schema.json", schemas, registry) == []
    # ...but Phase 1 semantic enforcement rejects non-lua_app entries.
    errors = validate.validate_index_semantics(data, phase1_only=True)
    assert any("phase 1 emits only 'lua_app'" in err for err in errors)


def test_negative_fixture_api_github_disallowed(schema_bundle):
    schemas, registry = schema_bundle
    data = validate.load_json(FIXTURES_DIR / "index-api-github-url.json")
    errors = validate.validate_index_semantics(data, phase1_only=True)
    assert any("disallowed host 'api.github.com'" in err for err in errors)


def test_negative_fixture_index_md5_mismatch(schema_bundle):
    schemas, registry = schema_bundle
    md5_data = validate.load_json(FIXTURES_DIR / "index-md5-mismatch.json")
    assert validate.validate_against_schema(md5_data, "index-md5.schema.json", schemas, registry) == []
    index_bytes = (CONTRACTS_DIR / "examples" / "index.json").read_bytes()
    errors = validate.validate_index_md5_semantics(index_bytes, md5_data)
    assert any("md5 mismatch" in err for err in errors)
    assert any("size mismatch" in err for err in errors)


def test_negative_fixture_mirrors_unsorted_priority(schema_bundle):
    schemas, registry = schema_bundle
    data = validate.load_json(FIXTURES_DIR / "mirrors-unsorted-priority.json")
    assert validate.validate_against_schema(data, "mirrors.schema.json", schemas, registry) == []
    errors = validate.validate_mirrors_semantics(data)
    assert any("strictly greater" in err for err in errors)


def test_negative_fixture_registry_source_host_not_allowlisted(schema_bundle):
    schemas, registry = schema_bundle
    data = validate.load_json(FIXTURES_DIR / "registry-source-host-not-allowlisted.json")
    assert validate.validate_against_schema(data, "registry-source.schema.json", schemas, registry) == []
    errors = validate.validate_registry_source_semantics(data)
    assert any("not listed in hostAllowlist" in err for err in errors)


def test_negative_fixture_security_rules_invalid_regex(schema_bundle):
    schemas, registry = schema_bundle
    data = validate.load_json(FIXTURES_DIR / "security-rules-invalid-regex.json")
    assert validate.validate_against_schema(data, "security-rules.schema.json", schemas, registry) == []
    errors = validate.validate_security_rules_semantics(data)
    assert any("invalid regex" in err for err in errors)


def test_forbidden_legacy_token_scanner_detects_violation(tmp_path):
    bad_file = tmp_path / "bad.json"
    forbidden_key = "extract" + "_" + "subpath"
    bad_file.write_text(f'{{"{forbidden_key}": "apps/lua/demo"}}\n', encoding="utf-8")
    errors = validate.scan_forbidden_token(tmp_path)
    assert len(errors) == 1
    assert "bad.json:1" in errors[0]


@pytest.mark.parametrize(
    ("sample", "expected_severity", "expected_rule_id"),
    [
        ('os.execute("calc.exe")', "DENY", "SEC-DENY-001"),
        ('Start-Process powershell -Verb RunAs', "DENY", "SEC-DENY-002"),
        ('loadstring(base64.decode(payload))', "DENY", "SEC-DENY-003"),
        ('local lib = ffi.load("evil.dll")', "DENY", "SEC-DENY-004"),
        ('apps/lua/demo/native.dll', "DENY", "SEC-DENY-005"),
        ('local f = io.open("settings.ini", "r")', "WARN", "SEC-WARN-001"),
        ('local home = os.getenv("USERPROFILE")', "WARN", "SEC-WARN-002"),
        ('io.filesystem.mkdir("cache")', "WARN", "SEC-WARN-003"),
    ],
)
def test_security_rules_match_expected_samples(sample, expected_severity, expected_rule_id):
    rules_data = validate.load_json(CONTRACTS_DIR / "rules" / "security-rules.json")
    matched = [
        rule
        for rule in rules_data["rules"]
        if re.search(rule["pattern"], sample)
    ]
    assert any(
        rule["id"] == expected_rule_id and rule["severity"] == expected_severity
        for rule in matched
    ), f"Expected {expected_rule_id} ({expected_severity}) to match {sample!r}"


def test_companion_skeleton_conforms_to_v1_contracts(schema_bundle):
    schemas, registry = schema_bundle
    companion_dir = REPO_ROOT / "apps" / "lua" / "openshelf"
    defaults = validate.load_json(companion_dir / "defaults.json")

    reg_errors = validate.validate_against_schema(
        defaults["defaultRegistry"], "registry-source.schema.json", schemas, registry
    )
    reg_errors.extend(validate.validate_registry_source_semantics(defaults["defaultRegistry"]))
    assert reg_errors == []

    mirrors_payload = {
        "schemaVersion": defaults["schemaVersion"],
        "updatedAt": "2026-12-14T00:00:00Z",
        "mirrors": defaults["defaultMirrors"],
    }
    mirror_errors = validate.validate_against_schema(
        mirrors_payload, "mirrors.schema.json", schemas, registry
    )
    mirror_errors.extend(validate.validate_mirrors_semantics(mirrors_payload))
    assert mirror_errors == []

    lua_src = (companion_dir / "openshelf.lua").read_text(encoding="utf-8")
    rules_data = validate.load_json(CONTRACTS_DIR / "rules" / "security-rules.json")
    lua_findings = [
        rule["id"]
        for rule in rules_data["rules"]
        if ("lua" in rule["appliesTo"] or "all" in rule["appliesTo"])
        and re.search(rule["pattern"], lua_src)
    ]
    assert lua_findings == []
