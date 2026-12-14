# Contributing to OpenShelf

Thank you for contributing to OpenShelf! This repository is the initial v1 public contract and Lua companion repository under the MIT License.

## Ground Rules

1. **Initial v1 only:** Do not import legacy v2 schemas, legacy `openshelf-index` catalog data, or prohibited nested subpath slicing concepts.
2. **Public repository only:** Never commit secrets, tokens, private platform code, or private infrastructure configs.
3. **Pull requests only:** Do not push directly to `main`. Open a pull request and ensure all CI checks are green before merge.
4. **Contract-first changes:** Any change to payload shapes or security rules must update the corresponding JSON Schema in `contracts/schemas/`, canonical examples in `contracts/examples/`, negative fixtures/tests in `contracts/tests/`, and `docs/contract-v1.md`.

## Local Development & Verification

Install pinned validation dependencies (Python 3.12+):

```bash
pip install jsonschema==4.23.0 pytest==8.3.4
```

Run the validator and test suite before opening a PR:

```bash
python contracts/validate.py
pytest -q contracts/tests
```

## Updating `contracts/examples/index.json`

Whenever `contracts/examples/index.json` changes, recompute `md5` and `size` (using LF UTF-8 bytes) and update `contracts/examples/index-md5.json` to match.
