"""Pytest suite for OpenShelf v1 contracts, validator, rules, and negative fixtures."""

from __future__ import annotations

import copy
import hashlib
import re
import subprocess
import sys
from pathlib import Path

import pytest

CONTRACTS_DIR = Path(__file__).resolve().parent.parent
REPO_ROOT = CONTRACTS_DIR.parent
FIXTURES_DIR = Path(__file__).resolve().parent / "fixtures"
V1_0_SCHEMAS_DIR = FIXTURES_DIR / "v1.0.0"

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


@pytest.mark.parametrize(
    ("schema_dir", "expected_count"),
    [(validate.SCHEMAS_DIR, 7), (V1_0_SCHEMAS_DIR, 2)],
)
def test_schema_ids_use_stable_v1_base_uri(schema_dir, expected_count):
    schemas, _ = validate.load_schema_registry(schema_dir)
    assert len(schemas) == expected_count
    for filename, schema in schemas.items():
        assert schema["$id"].startswith("https://acmods.cn/schemas/openshelf/v1/"), schema_dir / filename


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
        ("index-selfupdate-bad-sha256.json", "index.schema.json"),
        ("index-selfupdate-http-url.json", "index.schema.json"),
        ("index-selfupdate-missing-required.json", "index.schema.json"),
        ("index-selfupdate-unknown-field.json", "index.schema.json"),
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


def _base_index_payload(schema_version: str = "1.1.0") -> dict:
    return {
        "$meta": {
            "schemaVersion": schema_version,
            "generatedAt": "2026-12-14T00:00:00Z",
            "source": "https://openshelf.acmods.cn/api/v1/index.json",
            "phase": 1,
            "count": 0,
        },
        "apps": [],
    }


def _valid_self_update(*, include_optional: bool = True) -> dict:
    payload = {
        "enabled": True,
        "version": "1.0.1-example.1",
        "download_url": "https://example.com/AssettoCN/openshelf/releases/download/v1.0.1-example.1/openshelf-v1.0.1-example.1.zip",
        "whole_sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "size": 49152,
    }
    if include_optional:
        payload["min_version"] = "1.0.0"
        payload["published_at"] = "2026-12-14T00:00:00Z"
    return payload


def test_canonical_index_example_is_1_1_0_with_valid_self_update_and_matching_md5(schema_bundle):
    schemas, registry = schema_bundle
    index_path = CONTRACTS_DIR / "examples" / "index.json"
    index_md5_path = CONTRACTS_DIR / "examples" / "index-md5.json"

    index_data = validate.load_json(index_path)
    md5_data = validate.load_json(index_md5_path)
    index_bytes = index_path.read_bytes()

    assert index_data["$meta"]["schemaVersion"] == "1.1.0"
    assert "selfUpdate" in index_data["$meta"]
    assert all("screenshots" not in app for app in index_data["apps"])
    assert md5_data["schemaVersion"] == "1.1.0"
    assert "selfUpdate" not in md5_data
    assert md5_data["md5"] == hashlib.md5(index_bytes).hexdigest()
    assert md5_data["size"] == len(index_bytes)

    assert validate.validate_against_schema(index_data, "index.schema.json", schemas, registry) == []
    assert validate.validate_index_semantics(index_data, phase1_only=True) == []
    assert validate.validate_against_schema(md5_data, "index-md5.schema.json", schemas, registry) == []
    assert validate.validate_index_md5_semantics(index_bytes, md5_data) == []


@pytest.mark.parametrize(
    ("schema_version", "schema_dir"),
    [
        ("1.0.0", validate.SCHEMAS_DIR),
        ("1.0.1", validate.SCHEMAS_DIR),
        ("1.0.42", validate.SCHEMAS_DIR),
        ("1.1.0", validate.SCHEMAS_DIR),
        ("1.0.0", V1_0_SCHEMAS_DIR),
        ("1.0.1", V1_0_SCHEMAS_DIR),
        ("1.0.42", V1_0_SCHEMAS_DIR),
    ],
)
def test_index_rejects_screenshots_as_additional_property(schema_version, schema_dir):
    bundle = validate.load_schema_registry(schema_dir)
    payload = validate.load_json(CONTRACTS_DIR / "examples" / "index.json")
    payload["$meta"]["schemaVersion"] = schema_version
    if schema_version.startswith("1.0."):
        del payload["$meta"]["selfUpdate"]
    assert validate.validate_against_schema(payload, "index.schema.json", *bundle) == []

    payload["apps"][0]["screenshots"] = ["https://openshelf.acmods.cn/assets/screenshots/example.png"]
    errors = validate.validate_against_schema(payload, "index.schema.json", *bundle)
    assert errors == [
        "index.schema.json @ apps.0: Additional properties are not allowed ('screenshots' was unexpected)"
    ]


def test_index_compatibility_with_strict_1_0_schema(schema_bundle):
    legacy_bundle = validate.load_schema_registry(V1_0_SCHEMAS_DIR)
    payload = validate.load_json(CONTRACTS_DIR / "examples" / "index.json")

    # The strict reader rejects the entire 1.1.0 catalog solely because of the new key.
    errors = validate.validate_against_schema(payload, "index.schema.json", *legacy_bundle)
    assert len(errors) == 1
    assert "$meta" in errors[0] and "selfUpdate" in errors[0]
    del payload["$meta"]["selfUpdate"]
    assert validate.validate_against_schema(payload, "index.schema.json", *legacy_bundle) == []

    payload["$meta"]["schemaVersion"] = "1.0.0"
    assert validate.validate_against_schema(payload, "index.schema.json", *legacy_bundle) == []
    assert validate.validate_against_schema(payload, "index.schema.json", *schema_bundle) == []
    assert validate.validate_index_semantics(payload) == []


@pytest.fixture
def index_without_self_update():
    payload = validate.load_json(CONTRACTS_DIR / "examples" / "index.json")
    del payload["$meta"]["selfUpdate"]
    return payload


@pytest.fixture
def index_v1_2():
    return validate.load_json(CONTRACTS_DIR / "examples" / "index-1.2.0.json")


def test_index_1_2_0_example_with_zero_counts(schema_bundle, index_v1_2):
    assert index_v1_2["$meta"]["schemaVersion"] == "1.2.0"
    app = index_v1_2["apps"][0]
    assert app["category"] == "hud"
    assert app["github_stars"] == app["downloads"] == 0
    assert validate.validate_against_schema(index_v1_2, "index.schema.json", *schema_bundle) == []
    assert validate.validate_index_semantics(index_v1_2) == []


@pytest.fixture
def index_v1_3():
    return validate.load_json(CONTRACTS_DIR / "examples" / "index-1.3.0.json")


@pytest.mark.parametrize("version", ["1.3.0", "1.10.0"])
def test_index_accepts_appshelf_without_repo(schema_bundle, index_v1_3, version):
    index_v1_3["$meta"]["schemaVersion"] = version
    app = index_v1_3["apps"][0]
    assert "repo" not in app
    assert app["source"] == "csp_appshelf"
    assert app["min_csp_build"] == 3245
    assert validate.validate_against_schema(index_v1_3, "index.schema.json", *schema_bundle) == []
    assert validate.validate_index_semantics(index_v1_3) == []


def test_appshelf_fixture_without_hash_fails(schema_bundle):
    payload = validate.load_json(FIXTURES_DIR / "index-1.3.0-appshelf-missing-sha256.json")
    assert any("whole_sha256" in error for error in
               validate.validate_against_schema(payload, "index.schema.json", *schema_bundle))
    assert any("whole_sha256" in error for error in validate.validate_index_semantics(payload))


@pytest.mark.parametrize("field", ["whole_sha256", "size", "download_url", "strip_outer_dirs"])
def test_appshelf_requires_integrity_and_extraction_fields(schema_bundle, index_v1_3, field):
    packaging = validate.load_json(CONTRACTS_DIR / "examples" / "packaging-appshelf-zip.json")
    del packaging[field]
    del index_v1_3["apps"][0][field]
    assert validate.validate_against_schema(packaging, "packaging.schema.json", *schema_bundle)
    assert any(field in error for error in validate.validate_against_schema(index_v1_3, "index.schema.json", *schema_bundle))
    assert any(field in error for error in validate.validate_index_semantics(index_v1_3))


@pytest.mark.parametrize(("field", "value"), [
    ("download_url", "http://acstuff.club/app.zip"),
    ("download_url", "https:///app.zip"),
    ("download_url", "https://acstuff.club/app.zip\n"),
    ("whole_sha256", "A" * 64),
    ("whole_sha256", "a" * 64 + "\n"),
    ("size", 0),
    ("size", True),
    ("strip_outer_dirs", 0),
    ("strip_outer_dirs", 2),
    ("strip_outer_dirs", True),
])
def test_appshelf_requires_valid_integrity_and_extraction_fields(schema_bundle, index_v1_3, field, value):
    packaging = validate.load_json(CONTRACTS_DIR / "examples" / "packaging-appshelf-zip.json")
    packaging[field] = index_v1_3["apps"][0][field] = value
    assert validate.validate_against_schema(packaging, "packaging.schema.json", *schema_bundle)
    assert any(field in error for error in validate.validate_against_schema(index_v1_3, "index.schema.json", *schema_bundle))


@pytest.mark.parametrize(("source", "packaging", "repo", "valid"), [
    ("csp_appshelf", "appshelf_zip", None, True),
    ("csp_appshelf", "appshelf_zip", "owner/repo", True),
    ("csp_appshelf", "appshelf_zip", "", False),
    ("csp_appshelf", "release_zip", None, False),
    ("csp_appshelf", "source_zip", None, False),
    ("github", "appshelf_zip", None, False),
    ("github", "appshelf_zip", "", False),
    ("github", "appshelf_zip", "owner/repo", True),
    (None, "appshelf_zip", None, False),
    (None, "release_zip", None, False),
    (None, "release_zip", "owner/repo", True),
])
def test_index_repo_required_except_for_direct_appshelf(schema_bundle, index_v1_3, source, packaging, repo, valid):
    app = index_v1_3["apps"][0]
    app["packaging"] = packaging
    if packaging != "appshelf_zip":
        del app["strip_outer_dirs"]
    if packaging == "source_zip":
        app["tag"] = "v0.9.0"
    if source is None:
        del app["source"]
    else:
        app["source"] = source
    if repo is not None:
        app["repo"] = repo
    schema_errors = validate.validate_against_schema(index_v1_3, "index.schema.json", *schema_bundle)
    semantic_errors = validate.validate_index_semantics(index_v1_3)
    if valid:
        assert schema_errors == semantic_errors == []
    else:
        assert any("repo" in error for error in schema_errors)
        assert any(".repo:" in error for error in semantic_errors)


@pytest.mark.parametrize(("field", "value"), [
    ("source", "other"),
    ("source_url", "http://acstuff.club/app"),
    ("source_url", "https://#upstream"),
    ("min_csp_build", -1),
    ("min_csp_build", 1.5),
    ("min_csp_build", True),
])
def test_index_rejects_invalid_1_3_metadata(schema_bundle, index_v1_3, field, value):
    index_v1_3["apps"][0][field] = value
    assert any(field in error for error in validate.validate_against_schema(index_v1_3, "index.schema.json", *schema_bundle))


@pytest.mark.parametrize("case", validate.load_json(FIXTURES_DIR / "index-1.3.0-url-cases.json"))
def test_index_1_3_urls_match_companion(schema_bundle, index_v1_3, case):
    packaging = validate.load_json(CONTRACTS_DIR / "examples" / "packaging-appshelf-zip.json")
    packaging["download_url"] = case["url"]
    packaging_errors = validate.validate_against_schema(packaging, "packaging.schema.json", *schema_bundle)
    assert (not packaging_errors) == case["download"]

    for kind in ("download", "source"):
        payload = copy.deepcopy(index_v1_3)
        payload["apps"][0][f"{kind}_url"] = case["url"]
        schema_errors = validate.validate_against_schema(payload, "index.schema.json", *schema_bundle)
        semantic_errors = validate.validate_index_semantics(payload)
        assert (not schema_errors) == case[kind]
        assert (not semantic_errors) == case[kind]


@pytest.mark.parametrize("version", ["1.0.9", "1.1.9", "1.2.9"])
@pytest.mark.parametrize(("field", "value"), [
    ("source", "github"),
    ("source_url", "https://acstuff.club/app"),
    ("min_csp_build", 0),
    ("strip_outer_dirs", 1),
    ("packaging", "appshelf_zip"),
])
def test_index_rejects_each_1_3_addition_in_older_catalogs(
    schema_bundle, index_without_self_update, version, field, value
):
    payload = index_without_self_update
    payload["$meta"]["schemaVersion"] = version
    payload["apps"][0][field] = value
    assert any("@ $meta.schemaVersion:" in error for error in
               validate.validate_against_schema(payload, "index.schema.json", *schema_bundle))
    assert any("schemaVersion >= 1.3.0" in error for error in validate.validate_index_semantics(payload))


@pytest.mark.parametrize("schema_version", ["1.2.0", "1.10.0"])
@pytest.mark.parametrize(
    "fields",
    [
        {},
        {"category": "hud"},
        {"category": "driving"},
        {"category": "telemetry"},
        {"category": "vehicle"},
        {"category": "camera"},
        {"category": "utility"},
        {"github_stars": 12},
        {"downloads": 25},
    ],
)
def test_index_accepts_independent_1_2_fields(
    schema_bundle, index_without_self_update, schema_version, fields
):
    payload = index_without_self_update
    payload["$meta"]["schemaVersion"] = schema_version
    del payload["apps"][1]["tags"]
    payload["apps"][1].update(fields)
    assert validate.validate_against_schema(payload, "index.schema.json", *schema_bundle) == []
    assert validate.validate_index_semantics(payload) == []


@pytest.mark.parametrize("schema_version", ["1.0.0", "1.0.42", "1.1.0", "1.1.42", "2.0.0"])
@pytest.mark.parametrize(("field", "value"), [("category", "hud"), ("github_stars", 0), ("downloads", 0)])
def test_index_rejects_1_2_fields_outside_version_range(
    schema_bundle, index_without_self_update, schema_version, field, value
):
    payload = index_without_self_update
    payload["$meta"]["schemaVersion"] = schema_version
    payload["apps"][1][field] = value

    errors = validate.validate_against_schema(payload, "index.schema.json", *schema_bundle)
    assert any("@ $meta.schemaVersion:" in error for error in errors)
    assert any(
        f"apps[1].{field} requires $meta.schemaVersion >= 1.2.0" in error
        for error in validate.validate_index_semantics(payload)
    )


@pytest.mark.parametrize("category", ["other", "HUD", "", ["hud"], None])
def test_index_rejects_invalid_category(schema_bundle, index_v1_2, category):
    index_v1_2["apps"][0]["category"] = category
    errors = validate.validate_against_schema(index_v1_2, "index.schema.json", *schema_bundle)
    assert any("@ apps.0.category:" in error for error in errors)


@pytest.mark.parametrize("field", ["github_stars", "downloads"])
@pytest.mark.parametrize("value", [-1, 0.5, "1", True, None])
def test_index_rejects_invalid_counts(schema_bundle, index_v1_2, field, value):
    index_v1_2["apps"][0][field] = value
    errors = validate.validate_against_schema(index_v1_2, "index.schema.json", *schema_bundle)
    assert any(f"@ apps.0.{field}:" in error for error in errors)


def test_index_accepts_ten_search_tags_with_category(schema_bundle, index_v1_2):
    index_v1_2["apps"][0]["tags"] = [f"tag-{i}" for i in range(10)]
    assert validate.validate_against_schema(index_v1_2, "index.schema.json", *schema_bundle) == []


@pytest.mark.parametrize(
    "tags", [["Delta"], ["lap time"], ["lap", "lap"], [f"tag-{i}" for i in range(11)]]
)
def test_index_rejects_invalid_search_tags(schema_bundle, index_v1_2, tags):
    index_v1_2["apps"][0]["tags"] = tags
    errors = validate.validate_against_schema(index_v1_2, "index.schema.json", *schema_bundle)
    assert any("@ apps.0.tags" in error for error in errors)


VALID_ICON_URL = "https://icons.example.com/assets/icon@2x.png?size=256"
VALID_ICON_SHA256 = "a1" * 32


@pytest.mark.parametrize("schema_version", ["1.1.0", "1.2.0"])
@pytest.mark.parametrize(
    "icon_fields",
    [
        {},
        {"icon_url": VALID_ICON_URL},
        {"icon_sha256": VALID_ICON_SHA256},
        {"icon_url": VALID_ICON_URL, "icon_sha256": VALID_ICON_SHA256},
    ],
)
def test_index_accepts_optional_icons_from_1_1_0(
    schema_bundle, index_without_self_update, schema_version, icon_fields
):
    payload = index_without_self_update
    payload["$meta"]["schemaVersion"] = schema_version
    payload["apps"][1].update(icon_fields)

    assert validate.validate_against_schema(payload, "index.schema.json", *schema_bundle) == []
    assert validate.validate_index_semantics(payload) == []


@pytest.mark.parametrize(
    "url",
    [
        "https://ICONS.Example.com",
        "https://icons.example.com?icon=name%20with%20space.png",
        "https://icons.example.com/icons%2Fexample.png?label=%25252541",
        "https://" + ".".join("a" * length for length in (63, 63, 63, 61)) + "/icon.png",
    ],
)
def test_index_accepts_companion_icon_urls(schema_bundle, index_without_self_update, url):
    payload = index_without_self_update
    payload["apps"][1]["icon_url"] = url

    assert validate.validate_against_schema(payload, "index.schema.json", *schema_bundle) == []
    assert validate.validate_index_semantics(payload) == []


@pytest.mark.parametrize(
    "url",
    [
        "http://icons.example.com/icon.png",
        "https://user:password@icons.example.com/icon.png",
        "https://user@icons.example.com/icon.png",
        "https://icons.example.com/an icon.png",
        "https://icons.example.com/icon.png\n",
        "https://:443/icon.png",
        VALID_ICON_URL.replace("icons.example.com", "icons.example.com:8443"),
        "https://icons.example.com:443/icon.png",
        "https://icons.example.com:abc/icon.png",
        "https://icons.example.com/bad%ZZ.png",
        "https://icons.example.com/icon.png#preview",
        "https://icons.example.com\\icon.png",
        "https://localhost/icon.png",
        "https://[2001:db8::1]/icon.png",
        "https://icons_example.com/icon.png",
        "https://icons..example.com/icon.png",
        "https://icons.example.com./icon.png",
        "https://icons.-example.com/icon.png",
        "https://icons.example-.com/icon.png",
        "https://图标.example.com/icon.png",
        "https://" + "a" * 64 + ".example.com/icon.png",
        "https://" + ".".join("a" * length for length in (63, 63, 63, 62)) + "/icon.png",
        "https://api.github.com/icon.png",
        "https://API.GitHub.Com/icon.png",
        "https://cdn.api.github.com.example.com/icon.png",
        "https://icons.example.com/proxy?url=https://api.github.com/icon.png",
        "https://icons.example.com/proxy?url=https%3A%2F%2Fapi%2Egithub%2Ecom%2Ficon.png",
        "https://icons.example.com/%25252561pi.github.com/icon.png",
        "https://icons.example.com/%2525252541.png",
    ],
)
def test_index_rejects_invalid_icon_urls(schema_bundle, index_without_self_update, url):
    payload = index_without_self_update
    payload["apps"][1]["icon_url"] = url

    errors = validate.validate_against_schema(payload, "index.schema.json", *schema_bundle)
    assert any("@ apps.1.icon_url:" in error for error in errors)
    assert any("apps[1].icon_url:" in error for error in validate.validate_index_semantics(payload))


@pytest.mark.parametrize("digest", ["A" * 64, "a" * 63, "a" * 65, "g" * 64, VALID_ICON_SHA256 + "\n"])
def test_index_rejects_invalid_icon_sha256(schema_bundle, index_without_self_update, digest):
    payload = index_without_self_update
    payload["apps"][1]["icon_sha256"] = digest

    errors = validate.validate_against_schema(payload, "index.schema.json", *schema_bundle)
    assert any("@ apps.1.icon_sha256:" in error for error in errors)


@pytest.mark.parametrize("schema_version", ["1.1.0\n", "1.1\u0662.0", "1.1.0\u0662", "1.01.0", "1.1.00"])
@pytest.mark.parametrize("feature", [None, "icon_url", "selfUpdate"])
def test_index_requires_canonical_schema_version(schema_bundle, index_without_self_update, schema_version, feature):
    payload = index_without_self_update
    payload["$meta"]["schemaVersion"] = schema_version
    if feature == "icon_url":
        payload["apps"][1]["icon_url"] = VALID_ICON_URL
    if feature == "selfUpdate":
        payload["$meta"]["selfUpdate"] = _valid_self_update()

    errors = validate.validate_against_schema(payload, "index.schema.json", *schema_bundle)
    assert any("@ $meta.schemaVersion:" in error for error in errors)
    assert any("$meta.schemaVersion:" in error for error in validate.validate_index_semantics(payload))


@pytest.mark.parametrize("schema_version", ["1.0.0", "1.0.1", "1.0.42"])
@pytest.mark.parametrize(
    ("schema_dir", "error_location"),
    [(validate.SCHEMAS_DIR, "$meta.schemaVersion"), (V1_0_SCHEMAS_DIR, "apps.1")],
)
@pytest.mark.parametrize(
    ("field", "value"),
    [("icon_url", VALID_ICON_URL), ("icon_sha256", VALID_ICON_SHA256)],
)
def test_index_rejects_icons_in_1_0_x(
    index_without_self_update, schema_version, schema_dir, error_location, field, value
):
    bundle = validate.load_schema_registry(schema_dir)
    payload = index_without_self_update
    payload["$meta"]["schemaVersion"] = schema_version
    assert validate.validate_against_schema(payload, "index.schema.json", *bundle) == []

    payload["apps"][1][field] = value
    errors = validate.validate_against_schema(payload, "index.schema.json", *bundle)
    assert any(f"@ {error_location}:" in error for error in errors)
    assert any("icon fields require $meta.schemaVersion" in error for error in validate.validate_index_semantics(payload))


@pytest.mark.parametrize("schema_version", ["1.1.0", "1.2.0"])
@pytest.mark.parametrize("include_optional", [True, False])
def test_index_self_update_valid_passes(schema_bundle, schema_version, include_optional):
    schemas, registry = schema_bundle
    payload = _base_index_payload(schema_version)
    payload["$meta"]["selfUpdate"] = _valid_self_update(include_optional=include_optional)

    assert validate.validate_against_schema(payload, "index.schema.json", schemas, registry) == []
    assert validate.validate_index_semantics(payload, phase1_only=True) == []


@pytest.mark.parametrize(
    ("schema_version", "enabled"),
    [("1.0.1", True), ("1.0.0", False), ("2.0.0", True)],
)
def test_index_self_update_requires_at_least_1_1_0_within_v1(schema_bundle, schema_version, enabled):
    payload = validate.load_json(CONTRACTS_DIR / "examples" / "index.json")
    payload["$meta"]["schemaVersion"] = schema_version
    payload["$meta"]["selfUpdate"]["enabled"] = enabled

    schema_errors = validate.validate_against_schema(payload, "index.schema.json", *schema_bundle)
    assert any("$meta.schemaVersion" in err for err in schema_errors)
    semantic_errors = validate.validate_index_semantics(payload)
    assert any(
        "$meta.selfUpdate requires $meta.schemaVersion >= 1.1.0" in err
        for err in semantic_errors
    )


@pytest.mark.parametrize("schema_version", ["1.0.0", "1.0.1", "1.1.0"])
def test_index_without_self_update_still_passes(schema_bundle, schema_version):
    schemas, registry = schema_bundle
    payload = _base_index_payload(schema_version)

    assert validate.validate_against_schema(payload, "index.schema.json", schemas, registry) == []
    assert validate.validate_index_semantics(payload, phase1_only=True) == []


@pytest.mark.parametrize(
    "missing_field",
    ["enabled", "version", "download_url", "whole_sha256", "size"],
)
def test_index_self_update_missing_required_field_fails(schema_bundle, missing_field):
    schemas, registry = schema_bundle
    payload = _base_index_payload("1.1.0")
    su = _valid_self_update(include_optional=True)
    del su[missing_field]
    payload["$meta"]["selfUpdate"] = su

    errors = validate.validate_against_schema(payload, "index.schema.json", schemas, registry)
    assert errors, f"Expected schema error when selfUpdate.{missing_field} is missing"


@pytest.mark.parametrize(
    ("field", "bad_value"),
    [
        ("enabled", "true"),
        ("version", "v1.0.1"),
        ("download_url", "http://example.com/openshelf.zip"),
        ("whole_sha256", "ABCDEF" + "0" * 58),
        ("size", 0),
        ("min_version", "not-semver"),
        ("published_at", "not-a-timestamp"),
    ],
)
def test_index_self_update_invalid_field_values_fail(schema_bundle, field, bad_value):
    schemas, registry = schema_bundle
    payload = _base_index_payload("1.1.0")
    su = _valid_self_update(include_optional=True)
    su[field] = bad_value
    payload["$meta"]["selfUpdate"] = su

    errors = validate.validate_against_schema(payload, "index.schema.json", schemas, registry)
    assert errors, f"Expected schema error for invalid selfUpdate.{field}={bad_value!r}"


def test_index_self_update_unknown_field_fails(schema_bundle):
    schemas, registry = schema_bundle
    payload = _base_index_payload("1.1.0")
    su = _valid_self_update(include_optional=False)
    su["extra_field"] = "nope"
    payload["$meta"]["selfUpdate"] = su

    errors = validate.validate_against_schema(payload, "index.schema.json", schemas, registry)
    assert errors


def test_index_self_update_api_github_disallowed_semantically(schema_bundle):
    schemas, registry = schema_bundle
    payload = _base_index_payload("1.1.0")
    su = _valid_self_update(include_optional=False)
    su["download_url"] = "https://api.github.com/repos/AssettoCN/openshelf/zipball/v1.0.1"
    payload["$meta"]["selfUpdate"] = su

    assert validate.validate_against_schema(payload, "index.schema.json", schemas, registry) == []
    errors = validate.validate_index_semantics(payload, phase1_only=True)
    assert any("disallowed host 'api.github.com'" in err for err in errors)


def test_index_md5_rejects_self_update_field(schema_bundle):
    schemas, registry = schema_bundle
    md5_data = copy.deepcopy(validate.load_json(CONTRACTS_DIR / "examples" / "index-md5.json"))
    md5_data["selfUpdate"] = _valid_self_update(include_optional=False)

    errors = validate.validate_against_schema(md5_data, "index-md5.schema.json", schemas, registry)
    assert errors
