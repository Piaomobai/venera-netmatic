# Venera Netmatic

[简体中文](README.md) | **English**

> **An unofficial modified derivative of Venera / 非官方修改版**

[![License: GPL v3](https://img.shields.io/badge/License-GPL%20v3-blue.svg)](LICENSE)
[![Flutter](https://img.shields.io/badge/Flutter-multiplatform-02569B?logo=flutter)](https://flutter.dev/)

Venera Netmatic is a modified version of the open-source comic reader [Venera](https://github.com/venera-app/venera). It reads local comics and accesses online content through JavaScript comic sources.

This project is not an official Venera release and is not affiliated with the original maintainers. Please report problems in this repository's [Issues](https://github.com/Piaomobai/venera-netmatic/issues).

The application icon is the upstream one, distributed with this project under GPL-3.0.

## Origin and modification notice

- Upstream project: [venera-app/venera](https://github.com/venera-app/venera)
- Upstream status: the original repository was archived on 5 April 2026, and its README explicitly welcomes further forks.
- Maintainer of this version: [Piaomobai](https://github.com/Piaomobai)
- Modified: 2026 to present. The Git history of this repository is authoritative for specific changes.
- Repository relationship: this repository was first created from an already modified working directory, so its Git history does not include the full upstream commit history.

## Why this project exists

The original Venera already offers an excellent local reading experience, but it did not cover the NAS and other network storage connections I need. Downloading the same content separately on Android, iOS, macOS, Windows, and other devices means repeating the same work and wasting a lot of storage on duplicates.

This project therefore adds NAS connections, a remote media library, uploading, and synchronization, and then scheduled tasks, so that downloading, scanning, uploading, and organizing comics can run on a schedule. The goal is to maintain, as far as possible, a single central copy of your comics that devices on different systems share through a NAS, reducing repeated downloads and wasted space.

Compared with upstream, the main changes in this repository are:

- NAS connections, a remote media library, and synchronization;
- a scheduled task system with run history;
- ranking monitoring, incremental downloads, and download planning;
- compatibility work for Android, iOS, macOS, Windows, and Linux;
- multi-tag fuzzy search;
- an OPDS server and remote libraries;
- Headless CLI, HTTP API, Docker, and AI access;
- interface, stability, and startup fixes.

## Features

See the [changelog](CHANGELOG.en.md) for changes in each version.

- Read local comics;
- Install or write comic sources in JavaScript; a set of sources is built in and can be added directly, see [Built-in comic sources](doc/comic_source_collection.en.md) and [origins and rights](comic_sources/README.en.md);
- Read online comics and manage favorites;
- Download comics;
- Log in, view tags and comments, comment, and rate where the comic source supports it;
- Multi-tag fuzzy search: find comics by several tags at once across comic sources. See [Multi-tag fuzzy search](doc/multi_tag_search.en.md);
- Connect to a NAS, manage the NAS library, and synchronize;
- OPDS: let other readers open your local and NAS libraries, or add Komga, Kavita, or an OPDS catalog as a remote library. See [OPDS server and remote libraries](doc/opds_and_remote_library.en.md);
- Scheduled scans, ranking monitoring, and incremental downloads; task results and new chapters can be sent to ntfy, Telegram, Bark, or a webhook. See [Result notifications](doc/task_notify.en.md);
- Headless CLI, HTTP API, and Docker for machines without a desktop. See [Headless CLI](doc/headless_doc.en.md) and [Docker and the headless service](doc/docker_headless.en.md);
- AI assistants can connect over MCP or HTTP. See [Connecting AI to Headless](doc/headless_ai.en.md). They can also manage favorites and comic sources and look at comic pages; see [Headless management commands](doc/headless_manage.en.md).
- Scripts and AI can manage network favorites, read and post comments, like and rate. See [Headless account features](doc/headless_account.en.md).
- Scripts and AI can view and change NAS, WebDAV, and app settings; see [Headless settings commands](doc/headless_settings.en.md).
- Scripts and AI can also delete, import and export local comics and pause and reorder downloads. See [Headless local library and downloads](doc/headless_library.en.md).

## Download and install

Download from [Releases](https://github.com/Piaomobai/venera-netmatic/releases). File names start with `venera-netmatic-v<version>`; pick the suffix for your platform:

| Platform | File suffix | How to install |
|---|---|---|
| Android | `-arm64-v8a-release.apk` (most phones), `-armeabi-v7a-release.apk` (older 32-bit devices), `-x86_64-release.apk` (x86 devices and emulators), `-release.apk` (universal, larger) | Install directly |
| iOS 15 or later | `-ios-unsigned.ipa` | Unsigned; sign it yourself before installing |
| macOS 12 or later | `-macos-arm64-unsigned.zip` | Unzip and open. The app is not notarized, so you may need to allow it under "System Settings → Privacy & Security" on first launch |
| Windows x64 | `-windows-x64.zip` | Unzip and run `venera-netmatic.exe` |
| Linux x64 | `-linux-x64.tar.gz` | Extract and run `bundle/venera_netmatic`. Requires GTK 3 and WebKitGTK 4.1 |

The application ID on Android, iOS, macOS, and Linux is `com.piaomobai.veneranetmatic`. This project uses different application IDs and a different Windows installer GUID from upstream Venera, so the two can coexist without overwriting each other.

## Getting started with multiple devices

1. **Sync comics to a NAS.** Add a connection in Settings, test it, and upload one book first. On another device, open the NAS library, refresh, and download the book, then check the chapters and the first and last pages.
2. **Sync favorites and reading progress.** Enter a dedicated WebDAV directory under "Settings → App → Data Sync". "Save" only records the connection; "Upload" or "Download" performs the operation once. For the first migration, turn off automatic sync, upload from your main device, then download on another device and compare.
3. **Set up ranking monitoring.** Create a scheduled task and choose the comic source, ranking, and per-run limit. Start with automatic favoriting only, run it twice, and check the results. If you turn on automatic downloads later, those books are still processed. Failures are shown in the task's run history.

Before upgrading, back up your comic files and app data. If a device still runs 2.7.1 or earlier, stop its scheduled writes first. `_venera/app-data.venera` in the NAS library may contain plaintext comic source accounts and sessions, so restrict access to that directory. For write locks, old backups, missing pages, or sync conflicts, see [Multi-device sync and recovery](doc/webdav_sync.en.md).

## Building from source

Install [Flutter](https://docs.flutter.dev/get-started/install) and [Rust](https://rustup.rs/), and prepare the toolchain for your target platform. CI uses Flutter 3.47.3, and [rust-toolchain.toml](rust-toolchain.toml) pins Rust to 1.85.1. Android builds also need JDK 17 and NDK `28.2.13676358`.

```bash
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --no-pub
```

For other platforms, use the corresponding Flutter build command, such as `flutter build macos`, `flutter build ios`, `flutter build windows`, or `flutter build linux`. Running the tests on Linux needs the SQLite shared library; on Ubuntu, install `libsqlite3-dev`.

Windows builds also need Visual Studio with the C++ workload and [NuGet](https://www.nuget.org/downloads), with Developer Mode turned on in the system settings (Flutter needs to create symbolic links).

Android release builds produce unsigned APKs. Sign them with your own key (for example with `apksigner`) before installing.

## Documentation

Every document has a Simplified Chinese and an English version; use the link at the top of each page to switch. The documents on comic source development, importing comics, Headless mode, and so on are mostly inherited from the original Venera project and community derivatives. If you find an error or want something added, please open an [issue](https://github.com/Piaomobai/venera-netmatic/issues).

- [Comic source development](doc/comic_source.en.md)
- [Built-in comic sources](doc/comic_source_collection.en.md) ([origins and rights](comic_sources/README.en.md))
- [Comic source JavaScript API](doc/js_api.en.md)
- [Multi-device sync and recovery](doc/webdav_sync.en.md)
- [Scheduled tasks](doc/scheduled_tasks.en.md)
- [Headless mode](doc/headless_doc.en.md)
- [OPDS server and remote libraries](doc/opds_and_remote_library.en.md)
- [Headless comic source login](doc/headless_auth.en.md)
- [Connecting AI to Headless](doc/headless_ai.en.md)
- [Headless management commands](doc/headless_manage.en.md)
- [Headless settings commands: NAS, WebDAV, and app settings](doc/headless_settings.en.md)
- [Result notifications](doc/task_notify.en.md)
- [Headless network favorites, comments, likes and ratings](doc/headless_account.en.md)
- [Headless local library, download queue, history and image favorites](doc/headless_library.en.md)
- [Download queue](doc/downloads.en.md)
- [Local library, download location, and NAS pages](doc/library_ui.en.md)
- [Startup and troubleshooting](doc/startup.en.md)
- [Damaged data and recovery](doc/data_recovery.en.md)
- [Importing comics and restoring local downloads](doc/import_comic.en.md) (including [how to clean up chapter duplicates from older scans](doc/import_comic.en.md#cleaning-up-chapter-duplicates-from-older-scans))

## AI-assisted development notice

AI assistance is used in developing this project and writing its documentation.

## License and copyright

Upstream Venera and this modified version are both distributed under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE) for the full terms.

- Copyright in the original code belongs to the original Venera author and contributors;
- Copyright in later modifications belongs to the respective modifiers and contributors;
- This modified version as a whole continues to be provided under GPL-3.0, without any express or implied warranty;
- If you distribute APKs, installers, or other binaries to others, you must also provide the corresponding source code in a manner permitted by GPL-3.0 and keep the license, copyright, and modification notices;
- When you redistribute or further modify this project, derivative works must still comply with GPL-3.0.

## Acknowledgements

I have used Venera heavily for a long time, and I greatly admire the original work's cross-platform reading, extensible comic sources, and clean experience. It is a pity that the original project was archived. I maintain Venera Netmatic because I still have a practical need for it: to keep this excellent open-source work running, adapt it to new environments, and gradually add the features I need.

This project exists above all thanks to the large amount of foundational work done by the original Venera author and all its contributors.

- The original author of [Venera](https://github.com/venera-app/venera) and all contributors;
- The community derivative projects and contributors who continued to research, maintain, document, or share related implementations and documentation before and after Venera was archived;
- [EhTagTranslation](https://github.com/EhTagTranslation/Database), whose Chinese translations of comic tags are used in this project;
- Everyone who has contributed code, testing, and feedback to this modified version.
