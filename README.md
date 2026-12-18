# OpenShelf

OpenShelf is the open-source Assetto Corsa Lua plugin store companion and the public v1 contract source of truth.

OpenShelf 是开源的 Assetto Corsa（神力科莎）Lua 插件商店伴侣客户端与公开 v1 契约规范仓库。

## Highlights / 核心特性

- **Public v1 Contracts (`contracts/`):** JSON Schema (Draft 2020-12), versioned static security rules, canonical examples, validator, and test suite. / 公开 v1 契约（JSON Schema 2020-12、静态安全规则、标准示例与自动化校验）。
- **Normative Specification (`docs/contract-v1.md`):** 1 App = 1 GitHub repo (`source_zip`) or 1 standard Release `.zip` (`release_zip`), CN-first mirror fallback, zero `api.github.com` requests from the companion, Phase 1 `lua_app` only. / 规范文档：单应用对应独立仓库或标准 Release 压缩包，国内优先镜像回退，客户端零 `api.github.com` 请求，一期仅支持 `lua_app`。
- **Lua Companion**. The widescreen store supports catalog discovery, installation, and hot updates on CSP 0.3.1 build 4302 and newer. / 宽屏 Lua 伴侣支持目录浏览、安装与热更新，最低要求 CSP 0.3.1 build 4302。[Build and offline tests](apps/lua/openshelf/README.md)
- **Live Catalog API:** Served at `https://openshelf.acmods.cn/api/v1/index.json` (the legacy `openshelf-index` Git catalog repo is retired). / 实时索引由平台 API 提供，旧版 Git 索引仓库已退役。

## Catalog compatibility / 索引兼容性

[`$meta.selfUpdate`](docs/contract-v1.md#self-update-rollout) is opt-in and requires `$meta.schemaVersion` of `1.1.0` or later within v1. Producers MUST omit it until all consumers of the catalog support 1.1.0. Strict 1.0.x validators reject the entire catalog if the field is present.

`$meta.selfUpdate` 为可选字段，仅适用于 `$meta.schemaVersion` 为 `1.1.0` 及以上的 v1 索引。在所有使用该索引的客户端都支持 1.1.0 之前，发布方必须省略此字段。严格按 1.0.x 校验的客户端会拒绝包含此字段的整个索引。

The optional app fields `icon_url` and `icon_sha256` are available starting with `1.1.0` within v1. Producers MUST omit both from `1.0.x` catalogs. See [App icons](docs/contract-v1.md#app-icons).

应用条目的可选字段 `icon_url` 和 `icon_sha256` 从 v1 的 `1.1.0` 起可用。发布方必须在 `1.0.x` 索引中省略这两个字段。详见[应用图标规范](docs/contract-v1.md#app-icons)。

## Quick Verification / 本地校验

```bash
pip install jsonschema==4.23.0 pytest==8.3.4
python contracts/validate.py
pytest -q contracts/tests
```

## Links / 相关文档

- Contract specification: [docs/contract-v1.md](docs/contract-v1.md)
- Contracts directory: [contracts/README.md](contracts/README.md)
- Security policy: [SECURITY.md](SECURITY.md)
- Contributing guide: [CONTRIBUTING.md](CONTRIBUTING.md)
- Store / platform: <https://openshelf.acmods.cn/>
- License: [MIT](LICENSE)
