# 2.7.2 fix acceptance checklist

[简体中文](review_2.7.2.md) | **English**

This checklist records the changes made when upgrading from 2.7.1+21 (`3b016c9`) to 2.7.2+22. Of 20 items, 19 were fixed and R07 kept its original design. This is a record from the 2.7.2 release; for later changes see the [changelog](../CHANGELOG.en.md). The behaviors below can be checked repeatedly. For upgrade steps and troubleshooting, see [Multi-device sync and recovery](webdav_sync.en.md).

## NAS library

Use the [NAS consistency test](../test/nas_consistency_test.dart) and the [headless end-to-end test](../tool/headless_smoke_test.py). Each test device uses its own configuration directory.

| ID | Acceptance criteria |
|---|---|
| R01 | Local books A and B have the same numeric ID. After B is downloaded, A's database record and images are unchanged. Downloading B again reuses the identifier assigned the first time. |
| R04 | When two devices upload different chapters of the same book, chapters from both are kept, even if the upload order is swapped. Moving groups does not duplicate chapters. |
| R05 | While the first device holds the write lock, the second stops writing and its error message shows the device holding the lock. After the lock is released, the second device can reread the index and commit. A lock left by an interruption is taken over automatically by the next writer 10 minutes after the heartbeat stops, or can be removed at once with "Unlock NAS library" in the app or Headless `nas unlock --yes`. The original writer whose lock was taken over stops uploading and does not write the manifest or index. |
| R06 | After the target changes, the connection is deleted, or the remote revision changes, old markers become invalid. The details page still allows downloading again. |
| R07 (kept) | The NAS app data backup keeps comic source state and may contain plaintext accounts, keys, or sessions. Restrict permissions on the shared directory. Turning off WebDAV automatic sync does not turn off NAS tasks. |
| R12 | Installation stops if only the cover exists, a page listed in the manifest is missing, or a digest is incomplete. An old library without a manifest cannot be marked as verified. If a new library loses its manifest, writing stops. |
| R16 | File ownership uses the longest full directory prefix, and queries are made per directory. The manifest is committed once after the transfer, and a failed commit does not advance the library index or sync markers. This check counts operations; it does not measure real NAS throughput. |

## App data and reading history

Use the [data sync test](../test/data_sync_test.dart). WebDAV tests run against a temporary local server, and restore tests use disposable files and databases.

| ID | Acceptance criteria |
|---|---|
| R02 | With automatic sync off, nothing is transferred automatically. An automatic upload already in the queue checks the switch again before writing. Saving a connection alone does not start a sync, and manual operations still work. |
| R03 | The first upload goes from 0 to 1, and an existing version goes from 7 to 8. The file name and the version inside the package agree. Repeating a download reports no change, and a failed upload does not advance the local version. |
| R13 | When a late restore step fails or the process is interrupted (both simulated), the databases, settings, and comic sources from before the restore roll back together. Corrupt settings can fall back to the previous copy, and automatic sync stays off after falling back. |
| R15 | After recording page 2 and then page 8 and exporting immediately, the backup contains page 8. Leaving the reader waits for progress to be committed. |

## Scheduled tasks, downloads, and cache

Use the [ranking and persistence test](../test/durable_ranking_test.dart). For setup steps, see [Scheduled tasks](scheduled_tasks.en.md).

| ID | Acceptance criteria |
|---|---|
| R08 | When writing the queue file fails (simulated), the task is not shown, not started, and not recorded as downloaded. It can be retried once writing works again. |
| R14 | Entries at the end of a ranking are still processed when the top entries keep failing or the app restarts. If only favoriting was enabled and downloading is enabled later, books already favorited can still be downloaded. |
| R17 | After an existing SQLite cache database is upgraded, lookups by directory and file name and cleanup by expiry time both use matching indexes. |
| R18 | Progress updates during a thousand-page download do not rewrite the whole download plan. If page 8 is missing after a restart, the download resumes from the gap. |

## Headless and releases

| ID | Acceptance criteria |
|---|---|
| R09 | The [queue test](../test/headless_service_queue_test.dart) verifies that both idempotency keys of a merged execution find the original request after a restart. |
| R10 | The [throttle test](../test/request_throttle_test.dart) verifies that a request canceled while queued never starts. Requests to the same source do not overlap until a timed-out callback ends, and other sources can still run. |
| R11 | The [scan test](../test/headless_multi_search_test.dart) verifies that results do not exceed the limit. After being cut off midway, a scan continues with a page number plus offset, or with a cursor. The last page no longer returns a usable next position. |
| R19 | Check the continuation parameters against the [CLI documentation](headless_doc.en.md) and the [MCP guide](headless_ai.en.md). Single-book and full-library uploads share the transfer logic, and the several filter entry points share the scan decision logic. |
| R20 | The [release workflow](../.github/workflows/test-release.yml) depends on the [check workflow](../.github/workflows/analyze.yml) for the same commit. The checks include static analysis and the Flutter and Python tests, and an uninitialized-state exception in the logs also fails them. Actual publishing must be verified separately on GitHub. |

## Retesting locally

Run these in the repository root. Linux needs the SQLite shared library.

```sh
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub -r expanded -j 4
python3 -B tool/headless_gateway_test.py
python3 -B tool/headless_client_test.py
python3 -B tool/headless_gateway_ai_test.py
```

On macOS, use the following commands to test the packaged app. The script creates a separate test configuration in the sandbox's temporary directory.

```sh
flutter build macos --release --no-pub
python3 -B tool/headless_smoke_test.py \
  --executable "$PWD/build/macos/Build/Products/Release/Venera Netmatic.app/Contents/MacOS/Venera Netmatic" \
  --profile-root "$HOME/Library/Containers/com.piaomobai.veneranetmatic/Data/tmp"
```

For the CLI, service, login, and Compose tests in Linux containers, see [Docker verification](docker_headless.en.md#verification). Before connecting to a real storage device, it is a good idea to recheck R05 and R12 on a separate test share, especially exclusive creation of same-named directories and rename behavior.
