# Venera Netmatic

**简体中文** | [English](README.en.md)

> **非官方修改版 / Unofficial modified derivative of Venera**

[![License: GPL v3](https://img.shields.io/badge/License-GPL%20v3-blue.svg)](LICENSE)
[![Flutter](https://img.shields.io/badge/Flutter-multiplatform-02569B?logo=flutter)](https://flutter.dev/)

Venera Netmatic 是基于开源漫画阅读器 [Venera](https://github.com/venera-app/venera) 的修改版本，支持阅读本地漫画和通过 JavaScript 漫画源访问网络内容。

本项目不是 Venera 官方版本，与原项目维护者无隶属关系。遇到问题请在本仓库的 [Issues](https://github.com/Piaomobai/venera-netmatic/issues) 反馈。

应用图标沿用上游，随本项目按 GPL-3.0 分发。

## 项目来源与修改声明

- 上游项目：[venera-app/venera](https://github.com/venera-app/venera)
- 上游状态：原仓库已于 2026 年 4 月 5 日归档，并在 README 中明确欢迎继续 fork。
- 本修改版维护者：[Piaomobai](https://github.com/Piaomobai)
- 修改时间：2026 年至今；具体修改以本仓库的 Git 历史为准。
- 仓库关系：本仓库最初从已经修改过的工作目录建立，因此 Git 历史不包含上游的完整提交历史。

## 创建初衷

原版 Venera 已经提供了优秀的本地漫画阅读体验，但没有覆盖我需要的 NAS 等网络存储连接方式。在 Android、iOS、macOS、Windows 等设备上分别下载相同内容，不仅要重复操作，也占用大量重复的存储空间。

因此，本项目加入了 NAS 连接、远程媒体库、上传与同步能力，并进一步增加定时任务，让漫画的下载、扫描、上传和整理能够按计划执行。目标是尽量只维护一份集中存放的漫画资源，让不同系统上的设备通过 NAS 共享和使用，减少重复下载与空间浪费。

相较上游版本，本仓库目前包含的主要修改包括：

- NAS 连接、远程媒体库及同步能力；
- 定时任务系统及任务执行历史；
- 排行监控、增量下载和下载计划功能；
- Android、iOS、macOS、Windows 和 Linux 的兼容性调整；
- 多标签模糊搜索；
- OPDS 服务与远程书库；
- Headless CLI、HTTP API、Docker 与 AI 接入；
- 界面、稳定性和启动问题的修复。

## 功能

版本变更见 [更新记录](CHANGELOG.md)。

- 阅读本地漫画；
- 安装或编写 JavaScript 漫画源；App 自带一批可直接添加的漫画源，见[内置漫画源](doc/comic_source_collection.md)与[来源与版权](comic_sources/README.md)；
- 阅读网络漫画、管理收藏；
- 下载漫画；
- 在漫画源支持时登录、查看标签和评论、发表评论和评分；
- 多标签模糊搜索：跨漫画源同时按多个标签查找，见[多标签模糊搜索](doc/multi_tag_search.md)；
- 连接 NAS、管理 NAS 书库并同步；
- OPDS：让其他阅读器读取本地与 NAS 书库，也可添加 Komga、Kavita 或 OPDS 目录作为远程书库，见 [OPDS 服务与远程书库](doc/opds_and_remote_library.md)；
- 定时扫描、排行监控和增量下载；任务结果和追更新章节可以推送到 ntfy、Telegram、Bark 或 Webhook，见[任务结果推送](doc/task_notify.md)；
- Headless CLI、HTTP API 与 Docker，可在没有桌面的机器上运行，见 [Headless CLI](doc/headless_doc.md) 和 [Docker 与 Headless 服务](doc/docker_headless.md)；
- AI 助手通过 MCP 或 HTTP 接入，见 [AI 接入 Headless](doc/headless_ai.md)；还可以管理收藏和漫画源、查看漫画页面，见 [Headless 管理命令](doc/headless_manage.md)。
- 脚本和 AI 可以管理网络收藏、查看和发表评论、点赞与评分，见 [Headless 账号互动](doc/headless_account.md)。
- NAS、WebDAV 和 App 设置也可以由脚本和 AI 查看和修改，见 [Headless 设置命令](doc/headless_settings.md)。
- 脚本和 AI 还可以删除、导入、导出本地漫画，暂停和排序下载，见 [Headless 本地书库与下载](doc/headless_library.md)。

## 下载与安装

从 [Releases](https://github.com/Piaomobai/venera-netmatic/releases) 下载。文件名以 `venera-netmatic-v版本号` 开头，按平台选择后缀：

| 平台 | 文件后缀 | 安装方式 |
|---|---|---|
| Android | `-arm64-v8a-release.apk`（多数手机）、`-armeabi-v7a-release.apk`（32 位旧设备）、`-x86_64-release.apk`（x86 设备和模拟器）、`-release.apk`（通用，体积较大） | 直接安装 |
| iOS 15 及以上 | `-ios-unsigned.ipa` | 未签名，需要用自己的方式签名后安装 |
| macOS 12 及以上 | `-macos-arm64-unsigned.zip` | 解压后打开。应用未公证，首次启动可能需要在“系统设置 → 隐私与安全性”中允许 |
| Windows x64 | `-windows-x64.zip` | 解压后运行 `venera-netmatic.exe` |
| Linux x64 | `-linux-x64.tar.gz` | 解压后运行 `bundle/venera_netmatic`，需要 GTK 3 和 WebKitGTK 4.1 |

Android、iOS、macOS 与 Linux 的应用标识为 `com.piaomobai.veneranetmatic`。本项目与上游 Venera 使用不同的应用标识和 Windows 安装器 GUID，两者可以并存，互不覆盖。

## 多设备使用入门

1. **同步漫画到 NAS**。在设置中添加连接并测试，先上传一本书。在另一台设备打开 NAS 书库、刷新并下载，检查章节及首尾页。
2. **同步收藏和阅读进度**。在「设置 → 应用 → 数据同步」填写独立的 WebDAV 目录。选择「保存」只记录连接，选择「上传」或「下载」执行一次操作。首次迁移建议先关闭自动同步，从主设备上传，再由另一台设备下载核对。
3. **设置排行监控**。创建定时任务，选择漫画源、榜单和每轮上限。先只开自动收藏，运行两轮检查结果。之后开启自动下载时，这些书仍会被处理。失败情况可在任务的运行记录中查看。

升级前请备份漫画文件和应用数据。如果还有设备使用 2.7.1 或更早版本，先停掉它的定时写入。NAS 书库中的 `_venera/app-data.venera` 可能包含明文的漫画源账号和会话，请限制该目录的访问权限。遇到写锁、旧版备份、缺页或同步冲突，参阅[多设备同步与故障恢复](doc/webdav_sync.md)。

## 从源码构建

安装 [Flutter](https://docs.flutter.dev/get-started/install) 和 [Rust](https://rustup.rs/)，并准备目标平台的工具链。CI 使用 Flutter 3.47.3，Rust 版本由 [rust-toolchain.toml](rust-toolchain.toml) 固定为 1.85.1。Android 构建还需要 JDK 17 和 NDK `28.2.13676358`。

```bash
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --no-pub
```

其他平台可使用对应的 Flutter 构建命令，例如 `flutter build macos`、`flutter build ios`、`flutter build windows` 或 `flutter build linux`。在 Linux 上运行测试需要 SQLite 动态库，Ubuntu 可安装 `libsqlite3-dev`。

Windows 构建还需要带 C++ 工作负载的 Visual Studio 和 [NuGet](https://www.nuget.org/downloads)，并在系统设置中开启开发者模式（Flutter 需要创建符号链接）。

Android 的 release 构建产出未签名的 APK，需要用自己的密钥签名（例如使用 `apksigner`）后才能安装。

## 文档

每份文档都有简体中文版和英文版，可用页面开头的链接切换。漫画源开发、漫画导入、Headless 等文档主要继承自原项目 Venera 及社区衍生版本。发现错误或需要补充，请在 [Issues](https://github.com/Piaomobai/venera-netmatic/issues) 中提出。

- [漫画源开发文档](doc/comic_source.md)
- [内置漫画源](doc/comic_source_collection.md)（[来源与版权](comic_sources/README.md)）
- [漫画源 JavaScript API](doc/js_api.md)
- [多设备同步与故障恢复](doc/webdav_sync.md)
- [定时任务文档](doc/scheduled_tasks.md)
- [Headless 模式文档](doc/headless_doc.md)
- [OPDS 服务与远程书库](doc/opds_and_remote_library.md)
- [Headless 漫画源登录](doc/headless_auth.md)
- [AI 接入 Headless](doc/headless_ai.md)
- [Headless 管理命令](doc/headless_manage.md)
- [Headless 设置命令：NAS、WebDAV 与 App 设置](doc/headless_settings.md)
- [任务结果推送](doc/task_notify.md)
- [Headless 网络收藏、评论、点赞与评分](doc/headless_account.md)
- [Headless 本地书库、下载队列、历史与图片收藏](doc/headless_library.md)
- [下载队列](doc/downloads.md)
- [本地书库、下载位置与 NAS 页面](doc/library_ui.md)
- [启动与故障诊断](doc/startup.md)
- [数据损坏与恢复](doc/data_recovery.md)
- [导入漫画与恢复本地下载](doc/import_comic.md)（含[旧版重复章节清理方法](doc/import_comic.md#清理旧版扫描产生的重复章节)）

## AI 辅助开发声明

本项目在开发和文档整理中使用了 AI 辅助。

## 许可证与版权

上游 Venera 及本修改版本均依据 **GNU General Public License v3.0（GPL-3.0）** 分发，完整条款见 [LICENSE](LICENSE)。

- 原始代码的版权归 Venera 原作者及其贡献者所有；
- 后续修改的版权归相应修改者和贡献者所有；
- 本修改版整体继续在 GPL-3.0 条款下提供，不附带任何明示或默示担保；
- 如果向他人分发 APK、安装包或其他二进制版本，必须同时以 GPL-3.0 允许的方式提供对应源代码，并保留许可证、版权与修改声明；
- 再分发或继续修改本项目时，派生作品仍须遵守 GPL-3.0 的相关要求。

## 致谢

我个人长期且频繁地使用 Venera，也非常欣赏原作在跨平台漫画阅读、漫画源扩展能力和简洁体验上的设计。原项目被归档令人惋惜；Venera Netmatic 的维护初衷，正是希望在个人仍有实际使用需求的情况下，让这份优秀的开源作品能够继续运行、适配新的环境，并逐步补充我所需要的功能。

本项目能够继续存在，首先应归功于 Venera 原作者和历届贡献者所完成的大量基础工作。

- [Venera](https://github.com/venera-app/venera) 的原作者与所有贡献者；
- 在 Venera 归档前后继续研究、维护、记录或分享相关实现与文档的社区衍生项目及其贡献者；
- [EhTagTranslation](https://github.com/EhTagTranslation/Database)，本项目使用了其漫画标签中文翻译数据；
- 所有为本修改版提供代码、测试与反馈的贡献者。
