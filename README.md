# Venera Netmatic

**简体中文** | [English](README.en.md)

> **非官方修改版 / Unofficial modified derivative of Venera**

[![License: GPL v3](https://img.shields.io/badge/License-GPL%20v3-blue.svg)](LICENSE)
[![Flutter](https://img.shields.io/badge/Flutter-multiplatform-02569B?logo=flutter)](https://flutter.dev/)

Venera Netmatic 是基于开源漫画阅读器 [Venera](https://github.com/venera-app/venera) 的修改版本，支持阅读本地漫画和通过 JavaScript 漫画源访问网络内容。

本项目不是 Venera 官方版本，与原项目维护者不存在隶属、认可或支持关系。遇到本修改版的问题，请在本仓库反馈，不要向原项目维护者寻求支持。

本修改版目前保留了上游仓库随源码提供的应用图标。该图标随本项目继续在 GPL-3.0 条款下分发；本项目不主张对 “Venera” 名称或原图标拥有任何商标权，也不以它们暗示官方身份。

## 项目来源与修改声明

- 上游项目：[venera-app/venera](https://github.com/venera-app/venera)
- 上游状态：原仓库已于 2026 年 4 月 5 日归档，并在 README 中明确欢迎继续 fork。
- 本修改版维护者：[Piaomobai](https://github.com/Piaomobai)
- 修改时间：2026 年至今；具体修改以本仓库的 Git 历史为准。
- 仓库关系：本仓库最初从已经修改过的工作目录建立，因此当前 Git 历史不保留上游的完整提交历史。这里的“修改版”表示代码来源关系，不冒充上游官方发行版。

## 创建初衷

原版 Venera 已经提供了优秀的本地漫画阅读体验，但没有覆盖我实际需要的更多本地网络存储连接方式。在 Android、iOS、macOS、Windows 等多个平台分别下载相同内容，不仅需要重复操作，也会占用大量重复的存储空间。

因此，本项目加入了 NAS 连接、远程媒体库、上传与同步能力，并进一步增加定时任务，让漫画的下载、扫描、上传和整理能够按计划执行。目标是尽量只维护一份集中存放的漫画资源，让不同系统上的设备通过 NAS 共享和使用，减少重复下载与空间浪费。

相较上游版本，本仓库目前包含的主要修改包括：

- NAS 连接、远程媒体库及同步能力；
- 定时任务系统及任务执行历史；
- 排行监控、增量下载和下载计划功能；
- Android、iOS、macOS、Windows 和 Linux 的兼容性调整；
- 针对实际使用场景的界面、稳定性及启动时序修复。

## 功能

版本变更见 [更新记录](CHANGELOG.md)。

Linux 无桌面部署和 AI HTTP 接入：[Docker 与 Headless 服务](doc/docker_headless.md)；脚本命令：[Headless CLI](doc/headless_doc.md)；AI 助手通过 MCP 或 HTTP 接入：[AI 接入 Headless](doc/headless_ai.md)。

- 阅读本地漫画；
- 使用 JavaScript 创建和加载漫画源；
- 阅读网络漫画并管理收藏；
- 多标签模糊搜索：同时搜索多个标签，自动扩展繁简写法、同义词和标签中英对照，跨漫画源合并结果，多个漫画源时按源分行预览、点进查看分页结果；阅读时点击标签或分类进入的页面也可再“筛选标签”（例如点“全彩”后再筛“连裤丝袜”），自动处理与当前标签、分类的冲突；可自动从最少见的标签开始搜索、边找边显示、暂停后继续扫描、列出部分符合的结果，并对批量请求限速与退避重试；GUI 各平台与 Headless（`multi-search` 命令及 `search`/`tags search`/`categories get` 的 `--filter`）均可使用，详见 [多标签模糊搜索](doc/multi_tag_search.md)；
- 下载漫画；
- 在漫画源支持时查看评论、标签等信息；
- 在漫画源支持时登录、评论和评分；
- 连接 NAS、管理远程媒体库并执行同步任务；
- 与常用阅读器协议互通：内置 OPDS 服务（含 OPDS-PSE 逐页串流和即时打包 CBZ），让 KOReader、Panels、Chunky 等直接读取本地书库与 NAS 书库，已下载内容无需转换；并可把 Komga、Kavita 或任意 OPDS 目录添加为远程书库，像漫画源一样浏览、搜索（含聚合搜索与多标签搜索）、阅读和下载。GUI 各平台与 Headless/Docker 均可使用，详见 [OPDS 服务与远程书库](doc/opds_and_remote_library.md)；
- 创建定时扫描、排行监控和增量下载任务；
- AI 接入 Headless：MCP（stdio 与 HTTP）、等待结果、安全重试、按漫画源节流与限流冷却、长扫描续跑，以及默认关闭的可选输出规则和只读 token；Linux、macOS、Windows 与 Docker 均可运行，详见 [AI 接入 Headless](doc/headless_ai.md)。

## 多设备使用入门

1. **同步漫画到 NAS**。在设置中添加连接并测试，先上传一本书。在另一台设备打开 NAS 书库、刷新并下载，检查章节及首尾页。两台设备独立导入的本地书可以使用相同的数字编号，应用会按书的 UUID 区分。
2. **同步收藏和阅读进度**。在「设置 → 应用 → 数据同步」填写独立的 WebDAV 目录。选择「保存」只记录连接，选择「上传」或「下载」执行一次操作。首次迁移建议先关闭自动同步，从主设备上传，再由另一台设备下载核对。
3. **设置排行监控**。创建定时任务，选择漫画源、榜单和每轮上限。先只开自动收藏，运行两轮检查结果。以后打开自动下载仍能处理这些书。遇到失败可在任务记录查看详情失败数和操作失败数。

升级前保留漫画文件及应用数据的独立副本，并暂停旧客户端的定时写入。NAS 书库中的 `_venera/app-data.venera` 仍可能包含明文漫画源账号和会话，请限制目录访问。遇到写锁、旧版备份、缺页或同步冲突，参阅[多设备同步与故障恢复](doc/webdav_sync.md)。

## 从源码构建

安装 [Flutter](https://docs.flutter.dev/get-started/install) 和 [Rust](https://rustup.rs/)，并准备目标平台的工具链。CI 使用 Flutter 3.47.3，Rust 版本由 [rust-toolchain.toml](rust-toolchain.toml) 固定为 1.85.1。Android 构建还需要 JDK 17 和 NDK `28.2.13676358`。

```bash
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --no-pub
```

其他平台可使用对应的 Flutter 构建命令，例如 `flutter build macos`、`flutter build ios`、`flutter build windows` 或 `flutter build linux`。Linux 测试机需提供 SQLite 动态库，Ubuntu 可安装 `libsqlite3-dev`。

Windows 构建还需要带 C++ 工作负载的 Visual Studio 和 [NuGet](https://www.nuget.org/downloads)，并在系统设置中开启开发者模式（Flutter 需要创建符号链接）。

本机没有空间安装 Xcode 时，可以[使用云端 Mac 构建 iOS 和 macOS 版](doc/cloud_mac_build.md)。

### 应用标识与升级说明

- Android、iOS、macOS 与 Linux 应用标识为 `com.piaomobai.veneranetmatic`；Dart/Linux 包名为 `venera_netmatic`，面向用户的名称仍为 **Venera Netmatic**。
- Android Debug 使用独立的 `com.piaomobai.veneranetmatic.debug`，可与使用发布密钥签名的 Release 版本同时安装。
- 本项目与上游 Venera 使用不同的应用标识和 Windows 安装器 GUID，因此可以并存，也不会删除或覆盖上游安装。

## 漫画源与文档

每份文档都有简体中文版和英文版，可用页面开头的链接切换。中文文件名为 `名称.md`，英文文件名为 `名称.en.md`，修改文档时请同时更新两个版本。

本仓库中的漫画源开发、漫画导入、Headless 模式等既有文档，主要继承自原项目 Venera 及相关社区衍生版本，并在本项目的功能演进中继续补充和修改。原始思想、接口设计与早期文档工作的功劳属于相应的原作者和贡献者；具体变更可参考本仓库文件内容与 Git 历史。

这些文档可能尚未完全覆盖本修改版的行为。如果在使用漫画源、开发接口或其他功能时发现文档错误、兼容性问题，或希望补充说明，可以直接在本项目的 [Issues](https://github.com/Piaomobai/venera-netmatic/issues) 中提出，无需向已经归档的上游项目反馈。

- [漫画源开发文档](doc/comic_source.md)
- [漫画源 JavaScript API](doc/js_api.md)
- [多设备同步与故障恢复](doc/webdav_sync.md)
- [定时任务文档](doc/scheduled_tasks.md)
- [Headless 模式文档](doc/headless_doc.md)
- [OPDS 服务与远程书库](doc/opds_and_remote_library.md)
- [Headless 漫画源登录](doc/headless_auth.md)
- [AI 接入 Headless](doc/headless_ai.md)
- [下载队列](doc/downloads.md)
- [本地书库、下载位置与 NAS 页面](doc/library_ui.md)
- [使用云端 Mac 构建 iOS 和 macOS 版](doc/cloud_mac_build.md)
- [在云主机上构建 Windows、Linux 和 Android 版](doc/cloud_build.md)
- [导入漫画与恢复本地下载](doc/import_comic.md)（含[旧版重复章节清理方法](doc/import_comic.md#清理旧版扫描产生的重复章节)）
- [2.7.2 修复验收清单](doc/review_2.7.2.md)（历史记录）

各平台构建和发布都依赖同一提交的静态分析、Flutter 回归测试及 Python 网关与客户端测试。为节省 Actions 额度，推送和 PR 不会自动触发任何工作流；`Analyze` 和 `Headless Docker` 需要时在 Actions 页面手动运行，发布工作流运行时会自动先跑 `Analyze`。手动运行 [多平台发布工作流](.github/workflows/test-release.yml) 时，选择要构建的提交并填入与 `pubspec.yaml` 一致的 `v<主版本>.<次版本>.<修订号>` 标签。`CHANGELOG.md` 必须有对应版本条目。已有标签须指向本次构建的提交；若同名 Release 已存在，工作流会直接失败中止，不会修改或覆盖既有 Release 及附件。发布新代码时请使用新版本和标签。

## AI 辅助开发声明

本项目在功能开发、代码修改、问题排查和文档整理过程中使用了 AI 辅助的 **vibe coding** 工作方式。AI 是开发工具之一，不改变本项目的开源许可证、来源说明及维护者对所提交修改承担的责任。维护者会尽力进行测试和审查，但无法保证所有实现均不存在错误或风险。

**如果你介意由 AI 辅助开发的软件，请勿使用本项目或其构建产物。**

## 许可证与版权

上游 Venera 及本修改版本均依据 **GNU General Public License v3.0（GPL-3.0）** 分发，完整条款见 [LICENSE](LICENSE)。

- 原始代码的版权归 Venera 原作者及其贡献者所有；
- 后续修改的版权归相应修改者和贡献者所有；
- 本修改版整体继续在 GPL-3.0 条款下提供，不附带任何明示或默示担保；
- 如果向他人分发 APK、安装包或其他二进制版本，必须同时以 GPL-3.0 允许的方式提供对应源代码，并保留许可证、版权与修改声明；
- 再分发或继续修改本项目时，派生作品仍须遵守 GPL-3.0 的相关要求。

本节是对项目来源和许可证义务的说明，不构成法律意见；发生疑问时应以 [GPL-3.0 正文](LICENSE)为准。

## 致谢

我个人长期且频繁地使用 Venera，也非常欣赏原作在跨平台漫画阅读、漫画源扩展能力和简洁体验上的设计。原项目被归档令人惋惜；Venera Netmatic 的维护初衷，正是希望在个人仍有实际使用需求的情况下，让这份优秀的开源作品能够继续运行、适配新的环境，并逐步补充我所需要的功能。

本项目能够继续存在，首先应归功于 Venera 原作者和历届贡献者所完成的大量基础工作。本修改版不会将上游成果据为己有，也无意取代或冒充原项目。

- [Venera](https://github.com/venera-app/venera) 的原作者与所有贡献者；
- 在 Venera 归档前后继续研究、维护、记录或分享相关实现与文档的社区衍生项目及其贡献者；
- [EhTagTranslation](https://github.com/EhTagTranslation/Database)，本项目使用了其漫画标签中文翻译数据；
- 所有为本修改版提供代码、测试与反馈的贡献者。
