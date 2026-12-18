# OpenShelf

OpenShelf is the open-source Assetto Corsa Lua plugin store companion and the public v1 contract source of truth.

OpenShelf 是开源的 Assetto Corsa（神力科莎）Lua 插件商店伴侣客户端与公开 v1 契约规范仓库。

## 玩家 5 分钟上手

准备好正版 **Assetto Corsa（神力科莎）** 和 **Custom Shaders Patch（CSP）0.3.x**。OpenShelf 的兼容基线是 **0.3.1 build 4302+**。

1. 打开 [OpenShelf 商店](https://openshelf.acmods.cn/)。可以直接浏览。要收藏插件或投稿，点击登录，选择「使用 GitHub 一键登录」并完成授权。
2. 按用途浏览六个主分类，分别是仪表与 HUD、驾驶辅助、圈速与遥测、摄影与画面、车辆与调校、实用工具。网页「分类」栏按当前插件的标签筛选，名称可能略有不同。也可以直接搜索「雷达」，打开详情查看版本、安装目录和扫描结果。
3. 根据版本选择下面一种方式安装。进入赛道后，把鼠标移到屏幕右侧，在应用栏打开插件。

| 安装方式 | 操作 |
| --- | --- |
| Content Manager 一键安装 | 适用于「标准直装」。在详情页点「用 Content Manager 一键安装」，允许浏览器打开 Content Manager，再确认安装。 |
| 直接下载 ZIP | 点「查看原仓库」，在对应版本的 Releases → Assets 下载插件安装包，例如[雷达的标准包](https://github.com/AssettoCN/app-csp-radar/releases/tag/v0.9.2-cn.1)。将 ZIP 拖进 Content Manager，或把包内的 `apps/` 解压到游戏根目录。不要选 GitHub 自动生成的 Source code。 |
| 游戏内伴侣 | 正式版尚未发布。已按[构建说明](apps/lua/openshelf/README.md)安装测试版的玩家可在游戏中打开 OpenShelf，在「发现货架」选中插件，点击「安装」，再到「已安装」确认。仅提供源码包的版本可通过伴侣安装。 |

### 常见问题

- **在哪里看 CSP 版本？** 在 Content Manager 的「设置 → Custom Shaders Patch」查看已安装版本。使用 OpenShelf 伴侣需要 CSP 0.3.x，请确认达到 0.3.1 build 4302 或更高版本。单个插件的额外要求见原仓库说明。
- **一键安装没反应？** 先确认安装了 Content Manager 并允许浏览器打开外部程序，也可以按上表直接下载标准包。
- **进游戏找不到插件？** 检查路径是否为 `assettocorsa/apps/lua/<app-id>/`。例如雷达的 `manifest.ini` 和 `csp-radar.lua` 应直接放在 `apps/lua/csp-radar/` 下。去掉多套的压缩包目录，重新进入赛道。

## 作者投稿

1. 阅读 [OpenShelf 应用模板的中文上手说明](https://github.com/AssettoCN/openshelf-app-template#readme)，用模板创建公开仓库，改好主脚本名、应用信息和图标。
2. 推送与 `manifest.ini` 版本对应的标签（如 `v1.0.0`），等 GitHub Actions 生成带标准 ZIP 和校验文件的 Release。
3. 用 GitHub 登录 [投稿页](https://openshelf.acmods.cn/author/new)，授权 GitHub App 读取仓库。选好仓库，在「高级选项」中指定标签，核对解析出的插件标识，选择主分类、填写关键词与许可后提交扫描和审核。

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
