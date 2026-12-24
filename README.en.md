# Venera Netmatic

[简体中文](README.md) | **English**

> **An unofficial modified derivative of Venera / 非官方修改版**

[![License: GPL v3](https://img.shields.io/badge/License-GPL%20v3-blue.svg)](LICENSE)
[![Flutter](https://img.shields.io/badge/Flutter-multiplatform-02569B?logo=flutter)](https://flutter.dev/)

Venera Netmatic is a modified version of the open-source comic reader [Venera](https://github.com/venera-app/venera). It reads local comics and accesses online content through JavaScript comic sources.

This project is not an official Venera release and is not affiliated with, endorsed by, or supported by the original maintainers. Please report problems with this version in this repository, and do not ask the original maintainers for support.

This version currently keeps the application icon that the upstream repository ships with its source code. The icon continues to be distributed with this project under GPL-3.0. This project claims no trademark rights over the name "Venera" or the original icon, and does not use them to imply official status.

## Origin and modification notice

- Upstream project: [venera-app/venera](https://github.com/venera-app/venera)
- Upstream status: the original repository was archived on 5 April 2026, and its README explicitly welcomes further forks.
- Maintainer of this version: [Piaomobai](https://github.com/Piaomobai)
- Modified: 2026 to present. The Git history of this repository is authoritative for specific changes.
- Repository relationship: this repository was first created from an already modified working directory, so its Git history does not include the full upstream commit history. "Modified version" describes where the code comes from; it does not claim to be an official upstream release.

## Why this project exists

The original Venera already offers an excellent local reading experience, but it did not cover the additional network storage connections I actually need. Downloading the same content separately on Android, iOS, macOS, Windows, and other platforms means repeating the same work and wasting a lot of storage on duplicates.

This project therefore adds NAS connections, a remote media library, uploading, and synchronization, and then scheduled tasks, so that downloading, scanning, uploading, and organizing comics can run on a schedule. The goal is to maintain, as far as possible, a single central copy of your comics that devices on different systems share through a NAS, reducing repeated downloads and wasted space.

Compared with upstream, the main changes in this repository are:

- NAS connections, a remote media library, and synchronization;
- a scheduled task system with run history;
- ranking monitoring, incremental downloads, and download planning;
- compatibility work for Android, iOS, macOS, Windows, and Linux;
- interface, stability, and startup-order fixes based on real use.

## Features

See the [changelog](CHANGELOG.en.md) for changes in each version.

For Linux deployment without a desktop and AI access over HTTP, see [Docker and the headless service](doc/docker_headless.en.md). For scripting commands, see [Headless CLI](doc/headless_doc.en.md). For AI assistants connecting over MCP or HTTP, see [Connecting AI to Headless](doc/headless_ai.en.md).

- Read local comics;
- Create and load comic sources written in JavaScript;
- Read online comics and manage favorites;
- Multi-tag fuzzy search: search for several tags at once, automatically expanding Simplified/Traditional Chinese forms, synonyms, and Chinese-English tag translations, and merging results across comic sources. With several sources, each source gets a preview row that opens its full paginated results. Pages opened by tapping a tag or category while reading can also be narrowed with "Filter by tags" (for example, open "全彩" (full color) and then filter by "连裤丝袜" (pantyhose)), and conflicts with the current tag or category are handled automatically. It can start from the rarest tag, show results as they are found, continue scanning after a pause, and list partial matches, and it applies rate limiting and backoff to bulk requests. Available in the GUI on every platform and in Headless (the `multi-search` command and `--filter` for `search`/`tags search`/`categories get`). See [Multi-tag fuzzy search](doc/multi_tag_search.en.md);
- Download comics;
- View comments, tags, and other information where the comic source supports it;
- Log in, comment, and rate where the comic source supports it;
- Connect to a NAS, manage the remote media library, and run synchronization tasks;
- Interoperate with common reader protocols: a built-in OPDS server (with OPDS-PSE page streaming and on-the-fly CBZ packaging) lets KOReader, Panels, Chunky, and others read your local and NAS libraries directly, with no conversion of existing downloads. You can also add Komga, Kavita, or any OPDS catalog as a remote library and browse, search (including aggregated and multi-tag search), read, and download from it like a comic source. Available in the GUI on every platform and in Headless/Docker. See [OPDS server and remote libraries](doc/opds_and_remote_library.en.md);
- Create scheduled scans, ranking monitors, and incremental download tasks;
- Connect AI to Headless: MCP (stdio and HTTP), waiting for results, safe retries, per-source throttling and rate-limit cooldown, resumable long scans, and optional output rules and read-only tokens that are off by default. Runs on Linux, macOS, Windows, and Docker. See [Connecting AI to Headless](doc/headless_ai.en.md).

## Getting started with multiple devices

1. **Sync comics to a NAS.** Add a connection in Settings, test it, and upload one book first. On another device, open the NAS library, refresh, and download the book, then check the chapters and the first and last pages. Local books imported independently on two devices may share the same numeric ID; the app tells them apart by each book's UUID.
2. **Sync favorites and reading progress.** Enter a dedicated WebDAV directory under "Settings → App → Data Sync". "Save" only records the connection; "Upload" or "Download" performs the operation once. For the first migration, turn off automatic sync, upload from your main device, then download on another device and compare.
3. **Set up ranking monitoring.** Create a scheduled task and choose the comic source, ranking, and per-run limit. Start with automatic favoriting only, run it twice, and check the results. If you turn on automatic downloads later, those books can still be processed. If something fails, the task's run history shows the number of detail failures and action failures.

Before upgrading, keep a separate copy of your comic files and app data, and pause scheduled writes from old clients. `_venera/app-data.venera` in the NAS library may still contain plaintext comic source accounts and sessions, so restrict access to that directory. For write locks, old backups, missing pages, or sync conflicts, see [Multi-device sync and recovery](doc/webdav_sync.en.md).

## Building from source

Install [Flutter](https://docs.flutter.dev/get-started/install) and [Rust](https://rustup.rs/), and prepare the toolchain for your target platform. CI uses Flutter 3.47.3, and [rust-toolchain.toml](rust-toolchain.toml) pins Rust to 1.85.1. Android builds also need JDK 17 and NDK `28.2.13676358`.

```bash
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --no-pub
```

For other platforms, use the corresponding Flutter build command, such as `flutter build macos`, `flutter build ios`, `flutter build windows`, or `flutter build linux`. Linux test machines need the SQLite shared library; on Ubuntu, install `libsqlite3-dev`.

Windows builds also need Visual Studio with the C++ workload and [NuGet](https://www.nuget.org/downloads), with Developer Mode turned on in the system settings (Flutter needs to create symbolic links).

If there is no room for Xcode on your machine, you can [build the iOS and macOS versions on a cloud Mac](doc/cloud_mac_build.en.md).

### Application IDs and upgrading

- The application ID on Android, iOS, macOS, and Linux is `com.piaomobai.veneranetmatic`. The Dart/Linux package name is `venera_netmatic`, and the user-facing name remains **Venera Netmatic**.
- Android Debug builds use the separate ID `com.piaomobai.veneranetmatic.debug`, so they can be installed alongside a Release build signed with the release key.
- This project uses different application IDs and a different Windows installer GUID from upstream Venera, so the two can coexist, and installing this one does not remove or overwrite an upstream installation.

## Comic sources and documentation

Every document has a Simplified Chinese and an English version; use the link at the top of each page to switch. Chinese files are named `name.md` and English files `name.en.md`. Update both when you change a document.

The existing documents in this repository on comic source development, importing comics, Headless mode, and so on are mostly inherited from the original Venera project and related community derivatives, and have been extended and revised as this project evolved. Credit for the original ideas, interface design, and early documentation belongs to the respective authors and contributors. See the files and Git history of this repository for specific changes.

These documents may not yet cover every behavior of this version. If you find a documentation error or compatibility problem while using comic sources, developing against the interfaces, or using other features, or would like to add an explanation, please open an [issue](https://github.com/Piaomobai/venera-netmatic/issues) in this project. There is no need to contact the archived upstream project.

- [Comic source development](doc/comic_source.en.md)
- [Comic source JavaScript API](doc/js_api.en.md)
- [Multi-device sync and recovery](doc/webdav_sync.en.md)
- [Scheduled tasks](doc/scheduled_tasks.en.md)
- [Headless mode](doc/headless_doc.en.md)
- [OPDS server and remote libraries](doc/opds_and_remote_library.en.md)
- [Headless comic source login](doc/headless_auth.en.md)
- [Connecting AI to Headless](doc/headless_ai.en.md)
- [Download queue](doc/downloads.en.md)
- [Local library, download location, and NAS pages](doc/library_ui.en.md)
- [Building the iOS and macOS versions on a cloud Mac](doc/cloud_mac_build.en.md)
- [Building the Windows, Linux, and Android versions on a cloud machine](doc/cloud_build.en.md)
- [Importing comics and restoring local downloads](doc/import_comic.en.md) (including [how to clean up chapter duplicates from older scans](doc/import_comic.en.md#cleaning-up-chapter-duplicates-from-older-scans))
- [2.7.2 fix acceptance checklist](doc/review_2.7.2.en.md) (historical record)

Builds and releases for every platform depend on static analysis, Flutter regression tests, and the Python gateway and client tests passing on the same commit. To save Actions minutes, pushes and pull requests do not trigger any workflow automatically. Run `Analyze` and `Headless Docker` manually from the Actions page when needed; the release workflow runs `Analyze` first on its own. When you run the [multi-platform release workflow](.github/workflows/test-release.yml) manually, choose the commit to build and enter a `v<major>.<minor>.<patch>` tag that matches `pubspec.yaml`. `CHANGELOG.md` must contain an entry for that version. An existing tag must point to the commit being built. If a Release with the same name already exists, the workflow fails and stops without modifying or overwriting the existing Release or its assets. Use a new version and tag to publish new code.

## AI-assisted development notice

This project uses AI-assisted **vibe coding** for feature development, code changes, troubleshooting, and documentation. AI is one of the development tools. It does not change the project's open-source license, its attribution, or the maintainer's responsibility for committed changes. The maintainer tests and reviews as thoroughly as possible, but cannot guarantee that every implementation is free of errors or risk.

**If you object to software developed with AI assistance, please do not use this project or its build artifacts.**

## License and copyright

Upstream Venera and this modified version are both distributed under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE) for the full terms.

- Copyright in the original code belongs to the original Venera author and contributors;
- Copyright in later modifications belongs to the respective modifiers and contributors;
- This modified version as a whole continues to be provided under GPL-3.0, without any express or implied warranty;
- If you distribute APKs, installers, or other binaries to others, you must also provide the corresponding source code in a manner permitted by GPL-3.0 and keep the license, copyright, and modification notices;
- When you redistribute or further modify this project, derivative works must still comply with GPL-3.0.

This section explains the project's origin and license obligations. It is not legal advice. In case of doubt, the [GPL-3.0 text](LICENSE) prevails.

## Acknowledgements

I have used Venera heavily for a long time, and I greatly admire the original work's cross-platform reading, extensible comic sources, and clean experience. It is a pity that the original project was archived. I maintain Venera Netmatic because I still have a practical need for it: to keep this excellent open-source work running, adapt it to new environments, and gradually add the features I need.

This project exists above all thanks to the large amount of foundational work done by the original Venera author and all its contributors. This modified version does not claim upstream's achievements as its own, and does not intend to replace or impersonate the original project.

- The original author of [Venera](https://github.com/venera-app/venera) and all contributors;
- The community derivative projects and contributors who continued to research, maintain, document, or share related implementations and documentation before and after Venera was archived;
- [EhTagTranslation](https://github.com/EhTagTranslation/Database), whose Chinese translations of comic tags are used in this project;
- Everyone who has contributed code, testing, and feedback to this modified version.
