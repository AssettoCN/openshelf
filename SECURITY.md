# Security Policy

## Scope

This repository hosts the **public** OpenShelf v1 contracts (`contracts/`), normative documentation (`docs/`), and open-source CSP Lua companion (`apps/lua/openshelf/`).

It intentionally contains **no** private platform source code, database schemas, or credentials.

## Static Security Rules

Submitted OpenShelf apps are evaluated against the versioned static ruleset in [`contracts/rules/security-rules.json`](contracts/rules/security-rules.json):

- **DENY**: Automatic rejection for `os.execute` / `io.popen`, privilege escalation patterns, obfuscated or bytecode-encoded payloads, dynamic native library loading (`package.loadlib`, `ffi.load`, Win32 loaders), and bundled executables/DLLs/scripts.
- **WARN**: Manual review required for ordinary app-config file reads/writes, `os.getenv`, and app-directory filesystem operations.

## Reporting a Vulnerability

If you discover a security vulnerability in the OpenShelf companion, contract validation logic, or a catalogued app:

1. **Do not** open a public GitHub issue with exploit details.
2. Use GitHub's private Security Advisory ("Report a vulnerability") on `AssettoCN/openshelf`, or contact the maintainers via <https://openshelf.acmods.cn/>.
3. Include reproduction steps, affected version/commit, and impact assessment.

We aim to acknowledge reports within 72 hours.
