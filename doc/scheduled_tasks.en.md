# Scheduled tasks, ranking monitor, and silent incremental download

[简体中文](scheduled_tasks.md) | **English**

Besides usage instructions, this page contains historical design and verification
notes for `lib/foundation/scheduler/`. The original design targeted Venera 1.6.3
on Windows. The test counts and build logs below describe that development period. For current commands and
deployment instructions, see the [Headless CLI](headless_doc.en.md#scheduled-tasks).

## Using the ranking monitor

1. Open "Scheduled Tasks", add a ranking monitor, and choose the source, ranking, number of pages, and schedule. Start with the per-run limit `maxNewPerRun` set to 2.
2. Turn on automatic favoriting, enter a favorites folder, and run it twice. If the ranking has not changed and has at least three books, the second run continues with the later ones. Favorite records are kept per source and target folder. If you delete a favorite and want it collected again, clear the remembered records.
3. Turn on automatic downloads when you need them. Favorite records do not use up the download quota. A download is recorded as processed only after the task is persisted. For queued items, still check on the download page whether they actually finished.
4. In the run history, `detailFailures` is the number of failures to read details, `actionFailures` the number of failures to favorite or hand over a download, and `leftForNextRun` the number of books whose required actions were not finished in this run. Failures keep a chance to be retried, and untried books go first. The timestamp of a processed item that stays on the ranking is refreshed each time it is seen; it expires only after it has been off the ranking for `forgetAfterDays`. Set that to 0 to turn off expiry.

The download plan is stored in `downloading_tasks.json`. Image download progress is stored separately in `progress-<plan ID>.json`. It is saved after every 16 pages, or when the next page finishes more than 5 seconds after the last checkpoint, and the app also tries to save it at the end of a chapter, on pause, when going to the background, and on a normal shutdown. On recovery, the download continues from the recorded run of consecutive non-empty pages, and goes back if a page is missing. After the process is force-killed, pages not yet recorded may be downloaded again.

## Run rules

- Only one task runs at a time. If you tap "Run now" while another task is running, you are asked to try again later.
- Interval schedules range from 5 minutes to 366 days. A cron schedule waits at least 5 more minutes after a run ends; for example, `* * * * *` actually runs every 5 minutes.
- Day of month and day of week in cron follow Vixie cron: if neither starts with `*` or `?`, the task runs when either matches; otherwise both must match. For example, `0 0 */2 * MON` means Mondays that fall on an odd day of the month.
- During the hour that repeats when daylight saving time ends, cron tasks do not run again.
- If the device clock was set wrong and then corrected, a next run time stuck far in the future is recalculated automatically.
- "Run when the app starts" does not trigger again if the task ran within the last 5 minutes.
- On Android and iOS, no new tasks start while the app is in the background. Due tasks run after it returns to the foreground.
- Stopping a task, or deleting a running one, cancels the current run. Stopping does not count toward consecutive failures, and an incremental download continues from where it stopped next time.
- Retries are counted per scheduled run: after one round of retries is used up, the next scheduled run is still retried if it fails.

### Comic source errors and rate limits

When incremental downloads, ranking monitors, or update checks hit a rate limit (HTTP 429 and similar), requests to that comic source stop immediately for this run. Other errors, such as an expired login, also stop it after 5 in a row. A single comic that does not exist (404) does not count. After a rate limit there is no quick retry; the next scheduled run tries again. The background update check skips that source for 1 hour, and manual checks are not affected.

## Goal

1. A scheduling engine with persistent task definitions and run history.
2. A ranking monitor that periodically scans comic sources' ranking categories
   and detects newly-appeared entries.
3. Incremental silent downloading: only fetch chapters that appeared since the
   last run, into venera's existing local structured storage.
4. A visual task-queue page to create / edit / monitor / stop tasks.
5. A local file-management page for the downloaded library.

## Phases

| Phase | Content | State |
|---|---|---|
| 1 | Cron engine + schedule model + task model + store + engine | analyzed, tested, verified end-to-end through the built binary |
| 2 | Ranking monitor task | paging and configuration unit-tested; a Windows GUI run against picacg verified source discovery, ranking reads and the run summary |
| 3 | Incremental silent download task | delta and configuration unit-tested; historical live testing verified ranking-triggered enqueueing. Completion of a newly queued download and the separate incremental runner still need a documented live check |
| 4 | Visual task queue + file manager + headless CLI + wiring | analyzed, widget-tested, renders in the built app |

All four phases were implemented. The original Windows build succeeded and
the scheduler commands ran in that executable. See [the historical verification
results](#verification-status) for the checks performed.

Files added:

```text
lib/foundation/scheduler/cron.dart                        CronExpression
lib/foundation/scheduler/schedule.dart                    ScheduleSpec
lib/foundation/scheduler/task.dart                        task model + runner registry
lib/foundation/scheduler/store.dart                       SQLite persistence + seen_items
lib/foundation/scheduler/engine.dart                      tick loop + run bookkeeping
lib/foundation/scheduler/tasks/builtin.dart               registerBuiltInTaskRunners()
lib/foundation/scheduler/tasks/comic_download_planner.dart incremental delta + enqueue
lib/foundation/scheduler/tasks/ranking_monitor.dart       rankingMonitor runner
lib/foundation/scheduler/tasks/incremental_download.dart  incrementalDownload runner
lib/pages/scheduler/scheduler_page.dart                   task queue UI
lib/pages/scheduler/task_editor_page.dart                 create / edit UI
lib/pages/scheduler/scheduler_home_card.dart              Home-page entries
lib/pages/storage_manager_page.dart                       file management UI
test/cron_test.dart                                       differential cron test
test/schedule_test.dart                                   schedule + task model tests
test/scheduler_engine_test.dart                           store + engine tests
test/scheduler_runners_test.dart                          runner config tests
```

Files modified:

```text
lib/init.dart              checkUpdates() now calls _startScheduler()
lib/pages/main_page.dart   two new paneActions (scheduler, storage)
lib/pages/home_page.dart   two new Home cards
lib/headless.dart          new `scheduler` command
assets/translation.json    zh_CN and zh_TW entries (536 keys each)
windows/CMakeLists.txt     one add_compile_definitions line (see below)
tool/e2e_scheduler.py      drives the built binary for end-to-end checks
```

## Where the features are reachable

| Feature | Entry point |
|---|---|
| Task queue | Home card, or the clock icon in the nav rail |
| Create / edit a task | "+" in the queue app bar, or "Edit" in a task's menu |
| Run history + recent log | "Run history" in a task's menu |
| File management | Home card, or the storage icon in the nav rail |
| Chapter pruning | Storage page, per comic, "Manage chapters" |
| Unattended run on Windows | `.\venera-netmatic.exe --headless --json scheduler rundue` |

> Since 2.8.6 the navigation rail no longer shows the scheduled tasks icon. Use the
> Home card instead.

The current CLI also supports task creation, editing, run history, and other
operations. See [Headless scheduling commands](headless_doc.en.md#scheduled-tasks) for
the full list and JSON output examples.

The four navigation tabs in `main_page.dart` are deliberately left alone. Adding
a fifth `PaneItemEntry` would also require extending `_pages` in step, since
`pageBuilder: (index) => _pages[index]` indexes both lists in parallel, and it
would shift the values of `appdata.settings['initialPage']` that the settings
page offers. New destinations were added as `paneActions` instead, which needs
no index bookkeeping.

## Backup and restore

App data backups include scheduled tasks: Settings → App → Export App Data, WebDAV upload (`webdav up`), and the `app-data.venera` included in NAS sync all contain `scheduler.db`. Restoring brings back only the tasks themselves (name, type, schedule, configuration, enabled state, and last result), not the run history.

- Manual import in Settings: replaces all tasks on this device with those in the backup and clears this device's run history. A running task is canceled first. The next run times of enabled tasks are recalculated from the time of the restore.
- WebDAV download and automatic sync (`webdav down`): tasks are restored only if this device has none, so that devices sharing one backup do not overwrite each other's tasks.
- Backups exported by old versions contain no scheduled tasks, and importing them leaves this device's tasks unchanged.

## Layering

`cron.dart` and `schedule.dart` are pure Dart with no Flutter and no venera
imports, so they are unit-testable in isolation. Everything above them touches
app state.

```text
cron.dart      CronExpression: parse, matches, next          (no deps)
schedule.dart  ScheduleSpec: interval + friendly presets      (imports cron.dart)
task.dart      task definitions, run records, runner registry (imports schedule.dart)
store.dart     SQLite persistence                            (imports sqlite3, app.dart)
engine.dart    tick loop, due-task dispatch, run bookkeeping  (imports all of the above)
tasks/*.dart   concrete runners (ranking monitor, incremental download)
```

## Verification status

**Historical Windows build and test results**

```text
Flutter 3.47.3 (stable) · Dart 3.13.3 · Rust 1.85.1 (pinned by rust-toolchain.toml)
flutter pub get        OK
flutter analyze        13 issues, 0 of them in scheduler/storage/headless code
flutter test           193 tests, all passing, 0 skipped
flutter build windows --release  OK -> build\windows\x64\runner\Release\venera-netmatic.exe
```

The ZIP used in this verification contained 49 entries and had SHA-256
`6fed2554baa7f0d4d6b83f6629940fba467919cd8e5e2c89e91c6a1b3b99799f`.
Its `data/app.so` was compared with the build output. The hash identifies that
test artifact. Verify the version and hash of each later archive independently,
even when it has the same filename.

### Windows build prerequisites

The build needs four things, three of which were missing on the machine this
was developed on:

1. **Windows Developer Mode.** Flutter registers plugins with directory
   symlinks, which an unprivileged process may only create when Developer Mode
   is on. Without it the build stops immediately with "Building with plugins
   requires symlink support". Enable with
   `start ms-settings:developers`, or:
   ```powershell
   reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock" /t REG_DWORD /f /v AllowDevelopmentWithoutDevLicense /d 1
   ```
   Note that PowerShell's `New-Item -ItemType SymbolicLink` still fails even
   with Developer Mode on, because that cmdlet does not pass the
   `SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE` flag. `mklink /D` succeeds, and
   so does Flutter. Testing Developer Mode with `New-Item` gives a false negative.
2. **NuGet**, required by `flutter_inappwebview_windows` to fetch
   `Microsoft.Windows.CppWinRT`, `Microsoft.Web.WebView2` and friends.
   `winget install --id Microsoft.NuGet`.
3. **Rust**, required because `rhttp` compiles native code through cargokit.
   `winget install --id Rustlang.Rustup`, then the project's pinned 1.85.1
   toolchain installs itself on first use.
4. **Visual Studio with the C++ workload** — VS 18 Build Tools already present.

### One project change made for the build

`windows/CMakeLists.txt` gained a single `add_compile_definitions` line:

```cmake
add_compile_definitions(_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS)
```

`local_auth_windows` includes the deprecated `<experimental/coroutine>` header,
and MSVC 14.5x (Visual Studio 18) promotes that deprecation to a hard error
(STL1011) which aborts the build. This is the mitigation the error message itself
recommends. It must be set before `flutter/generated_plugins.cmake` adds the
plugin subdirectories, because `add_compile_definitions` only affects targets
created afterwards. It is scoped to the Windows build and touches no Dart code.

### End-to-end verification against the built binary

`tool/e2e_scheduler.py` drives the real executable, not a test harness:

```text
venera-netmatic.exe --headless scheduler list     -> {"total":0,...,"tasks":[]}
# insert one due task into the app's own scheduler.db, then:
venera-netmatic.exe --headless scheduler list     -> {"total":1,"enabled":1,...}
venera-netmatic.exe --headless scheduler rundue   -> lastState "skipped", lastRunAt set,
                                            nextRunAt advanced by exactly the
                                            interval, minute-truncated
# task_runs row: state=skipped, duration=0.021s,
#   message="No installed comic source exposes a ranking list"
```

That exercises the SQLite schema (`scheduled_tasks`, `task_runs`, `seen_items`),
task serialization round-trip, due-task dispatch, the runner, rescheduling and
run-history persistence, all through the Windows binary. "skipped" rather than
"failed" is correct: no comic sources are installed, so the ranking monitor has
nothing to scan.

Launching the GUI with no arguments then leaving it for 20 seconds produces no
exceptions on stderr — the app boots, initialises every manager and renders the
Home page including both new cards.

#### Against a live comic source

The ranking monitor has since been verified against a real source. With a Pica
(哔咔) source installed, a `rankingMonitor` task run from the GUI produced:

```text
Running task "E2E ranking scan"
uri: https://picaapi.picacomic.com/comics/leaderboard?tt=H24&ct=VC
statusCode: 200
Task "E2E ranking scan" finished: success
last_summary: {"sourcesScanned":1,"optionsScanned":1,"failedOptions":0,
               "comicsListed":40,"newComics":0,"processed":0,
               "favorited":0,"queuedForDownload":0,"detailFailures":0}
```

So the full path works: source discovery, ranked-list paging (`load`, 1-based),
`Res.subData` handling, the seen-items table, and the summary. The user reports
that incremental downloads triggered from the UI also work.

### When tasks actually run

The engine is driven by an in-process timer, so it only runs while the app is
open. Two mechanisms make that acceptable:

* **Overdue catch-up (always on).** If a task's slot passed while the app was
  closed, it runs on the next check. Verified end to end: a daily 12:00 task was
  caught up when the app was opened at 12:24.
* **`runOnStart` (opt-in, per task).** Marks an enabled task due at startup even
  when its next slot is still in the future. This covers the case catch-up
  cannot: an interval longer than a typical session, where the slot never
  arrives while the app is open.

The first check runs `initialCheckDelay` (3 s) after the engine starts rather
than waiting a full `tickInterval` (20 s), so a startup run happens within a few
seconds. Verified end to end with `tool/probe_run_on_start.py`: with the next
slot 4 hours in the future and only `runOnStart` set, the task ran **5.8 seconds
after launch** and then rescheduled to its normal slot.

Previously this check waited a full tick. That delay, plus a slow first start
(QuickJS parsing the installed comic sources), is what made an overdue task look
like it had not run at all in a 40-second observation window.

**Interrupted runs are closed on startup.** A run killed mid-flight never reaches
`finishRun`, which left two inconsistent records: the task's `lastState` stayed
`running`, and the matching `task_runs` row stayed `running` *forever*. The engine
already repaired the task, but the history row was left showing a run that starts
and never ends — which is exactly what the run-history UI renders. Startup now
calls `SchedulerStore.closeInterruptedRuns()`, which marks those rows `cancelled`
and stamps `finished_at` (via `MAX(started_at, now)`, so it can never precede
`started_at`). It is idempotent, so a second startup is a no-op.

| Test file | Covers |
|---|---|
| `cron_test.dart` | `CronExpression`, including the differential oracle |
| `schedule_test.dart` | `ScheduleSpec`, `TaskDefinition`, `TaskRetryPolicy` |
| `scheduler_runners_test.dart` | runner registration, identity, config validation |
| `download_planner_test.dart` | the incremental chapter delta (feature 3's core) |
| `ranking_monitor_test.dart` | ranking-list paging (feature 2's core) |
| `scheduler_engine_test.dart` | SQLite store, tick loop, retry, interrupted-run recovery |
| `local_layout_test.dart` | on-disk source/author/title layout, and pure source grouping |
| `ui_widgets_test.dart` | the three UI pages, rendered and interacted with |

Two pieces of logic were deliberately refactored to make them testable, because
neither could be reached from a plain test:

* `ComicDownloadPlanner.computeDelta` is now a pure function over primitives.
  Previously the delta was computed inline against `LocalManager`, which needs
  `path_provider` and a real library on disk, so the single most important
  decision in the feature — *which chapters to fetch* — had no test at all.
* `RankingMonitorRunner.scanOption` is now static and loader-injected.
  `RankingData` already took its loaders as constructor arguments, so fakes can
  exercise both paging conventions without a network or a comic source.

At the time of that build, `pubspec.yaml` pinned `environment: flutter: 3.41.4`;
pub treated that bare version as a *minimum*, so Flutter 3.47.3 resolved
without changes.

All 13 analyzer issues recorded above were pre-existing in untouched files at
that commit — 8 `deprecated_member_use` in `utils/io.dart`, `components/image.dart`,
`pages/reader/comic_image.dart` and `pages/favorites/favorite_actions.dart`,
2 `unawaited_return_in_try_block` in `cached_image.dart` and `app_dio.dart`,
1 `unused_import` in `history.dart`, and one pre-existing analyzer error in
`network/file_downloader.dart:187` (`return_without_value`). The scheduler code
added none.

### What the real toolchain caught that no static check could

This is the payoff for finally compiling. Every item below was invisible to the
Node harnesses in `cron-verify/`, which check brackets, translation keys and
parameter *names* but cannot type-check.

| # | Bug | Kind |
|---|---|---|
| 1 | `store.dart` used `ScheduleSpec` without importing `schedule.dart` | **compile error** — Dart imports are not transitive, so importing `task.dart` did not bring it in |
| 2 | `copyWith(nextRunAt: null)` was a no-op, because `copyWith` reads `nextRunAt ?? this.nextRunAt` | **logic bug** — disabling a task never cleared its next run; caught by the engine test |
| 3 | `createTask` never called `runner.validateConfig` | **logic bug** — a task could be persisted with an invalid config and fail on every run |
| 4 | `ScheduleSpec.weekly` range-checked *after* `normalizeWeekday`, so `8` and `14` wrapped to valid days | **logic bug** |
| 5 | `decodeTaskList` threw `FormatException` on malformed JSON instead of returning empty | **logic bug** in a persistence path |
| 6 | two unused imports, two `unnecessary_brace_in_string_interps`, one doc-comment `<id>` read as HTML | lints |
| 7 | `StorageManagerPage` read `LocalManager().path`, a `late` field set by `LocalManager.init()` | **runtime crash** — `LateInitializationError` thrown from `build()` |
| 8 | `StorageManagerPage` read `CacheManager().currentSize`, which derives from `App.cachePath`, another `late` field | **runtime crash** |
| 9 | both Home cards returned a `Column` but were placed in `home_page.dart`'s `slivers:` list | **runtime layout crash** — "A RenderViewport expected a child of type RenderSliver but received RenderFlex" |

Items 7 and 8 were found by the **widget tests**, not by `flutter analyze`, and
not by any static check. `flutter analyze` is perfectly happy with a `late` field
read; only executing `build()` reveals it. Both are now guarded, so the pages
degrade gracefully instead of throwing when an optional subsystem is not ready,
and that guard is what makes the pages testable at all.

Item 9 was missed by *both* `flutter analyze` **and** the widget tests, and was
only caught by launching the built Windows app. The reason is instructive: a
widget that returns a `Column` is a perfectly valid `Widget`, so it type-checks,
and my widget tests rendered `SchedulerPage`, `TaskEditorPage` and
`StorageManagerPage` but never a card inside a `slivers:` list. There is now a
regression test that pumps each card into a real `CustomScrollView(slivers: [...])`
— which is exactly the failing condition — so the gap is closed.

Widget tests also exposed dead code: `task_editor_page.dart` seeded the weekly
schedule with Monday, but the seed only ran when the schedule type was *already*
weekly, which is never true for a new task. Removing it was the correct fix, and
the behaviour it was trying to create — an explicit weekday choice — is now
covered by a test that asserts saving is refused until a day is picked.

Test bugs the toolchain also exposed: coverage-floor assertions calibrated for
sample counts I later reduced, an assumption that *every* runner's default config
is valid (incremental download's deliberately is not, since a favourites folder
cannot be guessed), and an expectation that weekday `7` would be rejected — it is
a valid alias for Sunday.

### Tests need sqlite3.dll

`test/scheduler_engine_test.dart` needs the native sqlite3 library. In the built
app `sqlite3_flutter_libs` places `sqlite3.dll` next to the executable, but
`flutter test` runs on the host VM, where it is not on the search path. The tests
probe for it once and print an explicit `SKIPPED` notice rather than reporting a
false failure. To make them actually run, put a `sqlite3.dll` on `PATH`; Python's
works:

```powershell
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python313\DLLs;$env:Path"
flutter test
```

### Verification still needed

- **UI checks across screen sizes.** The built app started, and a task was edited
  in the real window. Widget tests cover the queue and editor. A systematic
  click-through at different window sizes remains pending.
- **`autoFavorite` has not been exercised.** The ranking monitor's code path that
  adds new comics to a favourites folder is covered only by config validation.
  It needs a run that actually detects a new comic, which is not something a test
  can force against a live source.
- **Download completion.** The ranking-triggered test confirmed a new task was
  persisted in the download queue. A fresh download still needs to be observed
  through completed file writes, and the incremental runner needs its own
  live-source result.

### Supporting static checks

`CronExpression` uses a fast "advance to the next candidate" algorithm, which is
easy to get subtly wrong. Every result is therefore cross-checked against an
independently written brute-force oracle (expand each field by testing every
candidate value; find the next run by scanning minute by minute).

- `test/cron_test.dart` runs that differential comparison as a permanent test.
- Before the Dart toolchain was available the same algorithm was mirrored to
  JavaScript and validated in `cron-verify/` at the workspace root:
  13,079,634 comparisons, 0 failures. That harness also caught a real bug —
  folding day-of-week `7 -> 0` *before* iterating collapsed `*/2` from
  `{0,2,4,6}` to `{0}`. Normalization must be applied per collected value,
  never to the range bounds.
- `cron-verify/check_expectations.js` validates the concrete expected values
  hard-coded in `test/cron_test.dart` against the verified engine, so a
  mis-computed expectation cannot be baked into the test suite.
- `cron-verify/check_dart.js` performs the strongest check possible without the
  SDK: it masks comments and string-literal text (handling nested same-quote
  interpolation, multi-line interpolation and raw triple-quoted strings), then
  verifies bracket balance and nesting. It was validated in both directions —
  it detects injected missing braces, unterminated strings and mismatched
  brackets with correct line numbers, and reports zero problems across all 153
  Dart files in this repository.
- `cron-verify/check_translations.js` validates `assets/translation.json`:
  `JSON.parse` accepts duplicate object keys silently (last wins), so a mistyped
  key would be ignored at runtime with no error. The script scans the file as
  text to detect duplicates, checks that `zh_CN` and `zh_TW` carry identical key
  sets, and reports which `.tl` strings in the UI files have no translation.
  It caught a real duplicate (`Clear Cache` already existed, and a second entry
  was added) and exposed an adjacent-string-literal bug in which `.tl` bound to
  only half of a concatenated helper string.
- `cron-verify/check_api.js` checks every call site in the scheduler files
  against venera's real signatures. It indexes all 548 classes and the top-level
  functions in `lib/`, recording the named parameters of each constructor and
  method, then verifies for each call that every `name:` argument is declared,
  every `required` named parameter is supplied, and the positional argument
  count is in range. It resolves `Appbar`, `Button.filled`, `Button.icon`,
  `Select`, `OptionChip`, `MenuButton`, `showConfirmDialog`, `openComicFolder`
  and the rest of the venera surface used here.

  Getting this tool honest took four rounds of fixing **its own** bugs, each
  found by noticing that pristine venera files were being flagged:
  a constructor *declaration* looks exactly like a call; `static` methods have
  no declared return type, so `Log.error` was invisible; a default value such as
  `Duration d = const Duration(minutes: 5)` sits at the same brace depth as the
  declaration containing it and was indexed as a declaration in its own right;
  and `Future<void> showConfirmDialog(` was skipped because the `>` closing a
  generic return type was mistaken for an operator. Only after those fixes does
  it report clean on the scheduler code, and
  `cron-verify/fixtures/api_calls.dart` exists to prove it still fails on bad
  input — it detects all four injected error kinds while passing the correct
  calls in the same file.
- `cron-verify/test_mask.js` self-tests the shared lexical masking module. It
  caught a wrong assumption about `splitTopLevel` (it operates on masked text,
  where string bodies are already blanked, so it does not need to skip commas
  inside literals).

Run all of them at once:

```powershell
cd cron-verify
powershell -NoProfile -ExecutionPolicy Bypass -File check_all.ps1
```

`check_all.ps1` also runs both **negative** tests, asserting that the structural
checker still reports 3 of 3 deliberately broken fixtures and the API checker
still reports 4 of 4 deliberately wrong calls. A checker that passes on good
input proves nothing on its own.

**The static checkers supplement the compiler, they do not replace it.** They
cannot type-check, resolve a name to a type, check nullability, or see any API
outside venera's own `lib/` — which includes every Flutter widget used by the UI
(`Scaffold`, `Column`, `TextField`, `CheckboxListTile`,
`LinearProgressIndicator`, …). Those were matched by reading the Flutter API's
shape. `cron-verify/` earns its place because it caught the cron day-of-week bug
and pinned the algorithm before Dart was available; `flutter analyze` and
`flutter test` are now the authority.

## Remembered comics

The monitor stores separate actions in `seen_items`. A re-listed title refreshes
the timestamp of an existing record without creating a download record.
`ranking:<sourceKey>` records a completed local copy or a durable queue entry.
`ranking-favorite:<sourceKey>` records the folder and title after successful
collection or a confirmed duplicate. `ranking-attempt:<sourceKey>` tracks
pending attempts per task. The next run tries untouched titles first and
orders retries by oldest attempt. The Forget action clears all three records
for the selected sources.

If both actions are off, titles remain available for future runs. A failed
handoff requests a retry. The run summary counts completed titles separately
from downloads remembered by the monitor.

### Live verification through download enqueueing

Against picacg, whose ranking page is 40 entries:

| `autoDownload` | `maxNewPerRun` | run summary | `seen_items` |
|---|---|---|---|
| off | 3 | `40 new, 40 left for the next run` | **0** |
| on | 3 | `40 new, 3 processed, 1 queued, 2 already complete, 37 left for the next run` | **3** |

One run saved an `ImagesDownloadTask` in `downloading_tasks.json`. The other two
processed comics already had their chapters on disk. Three comics were recorded
as seen, leaving 37 for the next run.

### Resetting it

`SchedulerStore.clearSeen` had existed since the beginning and was never called
from anywhere, so there was no way out of a bad record from the UI. The task
editor now exposes it, under the ranking monitor's options:

```text
Remembered comics
Comics this task already reported. Forget them to download them again.
3  ·  picacg: 3                                      [ Forget ]
```

The count is per selected source and updates in place, so the reset is visible
without reopening the editor.

### Related behaviour

* `forgetAfterDays` (default 90) prunes the record on its own, so a title that
  leaves the ranking and later returns is reported again.
* The ranking monitor has **no per-comic chapter limit**, unlike the incremental
  download runner's `maxChaptersPerComic`. Enabling auto-download fetches each
  newly detected comic in full, so a ranking page of 40 entries is a large first
  download. Three comics per run is a safe starting point.
* The run summary gained `upToDate`, `remembered` and `leftForNextRun`, so the
  state of the record is legible from the run history alone.

## Library folder layout

New downloads are grouped as:

```text
<library root>/
  <comic source name>/
    <author>/
      <comic title>/
        cover.jpg
        <chapter>/
          0.jpg
          1.jpg
```

so the library has a browsable hierarchy instead of one flat pile of folders.

Naming rules:

* **Source folder** — the source's display name, sanitised. Falls back to
  `Source <n>` when the source cannot be resolved, which happens when a comic was
  downloaded from a source the user has since removed. `ComicType.sourceKey`
  asserts that the source is installed, so it must not be used here.
* **Author folder** — `ComicDetails.findAuthor()`, falling back to `subTitle`
  then `uploader`. When there is no author at all the folder is
  `Unknown Author`, a fixed ASCII name so it does not change with the app
  language.
* **Comic folder** — the title, deduplicated against existing sibling folders.

### The change that made this possible

`LocalComic.directory` used to be either a leaf folder name or an absolute path,
and `baseDir` decided which by testing for a separator:

```dart
// before
String get baseDir => (directory.contains('/') || directory.contains('\\'))
    ? directory
    : FilePath.join(LocalManager().path, directory);
```

A nested relative path like `picacg/author/title` therefore read as absolute, and
every file access for such a comic would break. The check is now
`FilePath.isAbsolute`, which fixes the ambiguity. `utils/pdf.dart` and
`LocalComicImageProvider` had copies of the same heuristic and now use
`comic.baseDir`.

`LocalManager.deleteComic` and `batchDeleteComics` used
`FilePath.join(path, c.directory)`, which is wrong for an absolute directory;
they use `baseDir` now.

### Existing comics are untouched

A stored `directory` of just `My Comic` still resolves to
`<library root>/My Comic`, so nothing already downloaded moves or breaks. Old and
new layouts coexist; only new downloads use the hierarchy. Migrating an existing
library into the new shape is not implemented — it would mean moving files on
disk.

`LocalManager.search` now also matches `directory`, so typing a source or author
name finds everything under that folder.

## In-app grouping on the local comics page

The local comics page used to render one flat grid, which made the new on-disk
hierarchy invisible inside the app: the folders were grouped but the UI was not.
It now renders one titled section per source, styled after the Explore page:

```text
[Source A]                                    12
  <grid of that source's comics>
[Source B]                                     3
  <grid>
[Local]                                        5
  <grid>
```

Layout details, so the style stays consistent with Explore:

* Section title — `SizedBox(height: 60)` containing a row with
  `EdgeInsets.fromLTRB(16, 10, 5, 10)`, `fontSize: 20`, `w500`, plus a count
  badge on the right.
* Each group is a `SliverToBoxAdapter` header followed by the page's existing
  grid, so the page still scrolls as one list.

Ordering and naming rules:

* **Group key comes from `comicType`, not from `directory`.** A comic's
  `directory` is a relative path that may or may not carry the hierarchy (old
  comics do not), so parsing it would scatter pre-hierarchy comics into a bogus
  group. `comicType` is exact, and `LocalManager.sourceFolderName` is the same
  function that names the folders on disk, so the UI and the file manager agree.
* **Locally imported comics sort last**; named sources sort alphabetically,
  case-insensitively.
* **Within a group the page's existing sort is preserved** — grouping must not
  silently reorder what the user already chose.
* `LocalComicsPage.groupBySource` is a public static so it can be tested as pure
  logic, independently of sliver laziness.

### A latent crash this surfaced

`ComicTile` reads `comic.sourceKey`, which for `LocalComic` delegated to
`ComicType.sourceKey`, which does `comicSource!`:

```dart
// lib/foundation/comic_type.dart
String get sourceKey => this == local ? "local" : comicSource!.key;
```

`ComicType.comicSource` returns `ComicSource.fromIntKey(value)`, which is `null`
for any key that is not currently installed. So **a comic downloaded from a
source the user later uninstalled crashed the whole local comics page** with
`Null check operator used on a null value`, not just its own tile. The grouping
work made this visible because the widget test seeds exactly that case.

`FavoriteItem` had already solved this and `LocalComic` simply had not:

```dart
// lib/foundation/local.dart — now matches FavoriteItem
String get sourceKey => comicType == ComicType.local
    ? "local"
    : comicType.comicSource?.key ?? "Unknown:${comicType.value}";
```

The tap handler in `local_comics_page.dart` had the same shape of problem: it
re-derived the type with `ComicType.fromKey(c.sourceKey)!` and then null-asserted
the lookup. Re-deriving cannot round-trip for an orphaned comic, so the lookup
now null-checks and reports `Comic not found` instead of crashing.

Both are covered by `test/ui_widgets_test.dart` → *a comic from an uninstalled
source still reports a source key*, which was confirmed to fail with the exact
`Null check operator` error before the fix and pass after it.

## Key integration contracts

These were read out of the source and are load-bearing. Line numbers refer to
the unmodified 1.6.3 tree.

### Init ordering

`Init.ensureInit()` (`lib/utils/init.dart:12-19`) only *awaits* an init someone
else started; if `init()` was never called it awaits a `Completer` that is never
completed, so it **hangs forever**. Always call the real `init()` /
`App.initComponents()`, or `ComicSourceManager().init()` explicitly.
`lib/headless.dart:33` shows the working pattern: `await init();` first.

### Comic sources and ranking

`lib/foundation/comic_source/comic_source.dart` is a library with `part` files
(`category.dart`, `favorites.dart`, `parser.dart`, `models.dart`, `types.dart`),
so `CategoryData`, `RankingData`, `ComicDetails`, `ComicChapters`, `Comic` and
`ComicID` all come from that one import. `CatalogData` does not exist.

```dart
static List<ComicSource> all();            // comic_source.dart:111
static ComicSource? find(String key);      // comic_source.dart:113
```

Ranking is reachable per source as
`source.categoryComicsData?.rankingData`, whose type is
(`comic_source.dart:487-496`):

```dart
class RankingData {
  final Map<String, String> options;                                   // key -> label
  final Future<Res<List<Comic>>> Function(String option, int page)? load;
  final Future<Res<List<Comic>>> Function(String option, String? next)? loadWithNext;
  const RankingData(this.options, this.load, this.loadWithNext);
}
```

`enableRankingPage` lives on `CategoryData` (`category.dart:10`), **not** on
`RankingData`. `parser.dart` sets exactly one of `load` / `loadWithNext`
(`605-660`). The UI gates only on `enableRankingPage` and then null-asserts
(`ranking_page.dart:24-25`), which can throw; detect ranking support robustly:

```dart
source.categoryData != null &&
source.categoryComicsData?.rankingData != null &&
rankingData.options.isNotEmpty &&
(rankingData.load != null || rankingData.loadWithNext != null)
```

`Res<T>` (`lib/foundation/res.dart`): `error` is a **getter** (`errorMessage !=
null`), `data` **throws** when null, use `dataOrNull` or check `error` first.
`subData` is `dynamic` and carries `maxPage` (for `load`) or the next cursor
(for `loadWithNext`).

Comic detail and pages:

```dart
final r = await source.loadComicInfo!(comicId);        // Res<ComicDetails>
final r = await source.loadComicPages!(comicId, ep);   // Res<List<String>>, ep nullable
```

`ComicDetails` (`models.dart:139+`): the id field is **`comicId`**, and `id` is a
getter returning it. Update time is `String? findUpdateTime()` (sync,
`models.dart:301`), returning `"YYYY-M-D"` with no zero padding. `comicType` is
`ComicType(sourceKey.hashCode)`.

`ComicChapters` (`models.dart:334+`): `ids` is the ordered chapter-id list,
`allChapters` maps id -> title, and a chapter id is what is passed as the `ep`
argument and what becomes the on-disk directory name after
`LocalManager.getChapterDirectoryName`. Pass `null` for comics with no chapters.

### Favorites

`LocalFavoritesManager()` is a singleton (`favorites.dart:205-211`); `init()` is
required and is run by `App.initComponents()`. A **folder is a SQLite table
name** (`local_favorite.db`); there is no `Folder` class.

```dart
bool addComic(String folder, FavoriteItem comic, [int? order, String? updateTime]);  // :601
List<FavoriteItemWithUpdateInfo> getComicsWithUpdatesInfo(String folder);            // :1212
void updateUpdateTime(String folder, String id, ComicType type, String updateTime);  // :1149
void updateCheckTime(String folder, String id, ComicType type);                      // :1173
void notifyChanges();                                                                // :1247
void prepareTableForFollowUpdates(String table, [bool clearData = true]);             // :1118
```

`prepareTableForFollowUpdates` adds the `last_update_time` / `has_new_update` /
`last_check_time` columns and **must** be called for any folder used with
`getComicsWithUpdatesInfo`; otherwise the row lookup throws. `addComic` throws
`Exception("Folder does not exists")` when the table is missing.

`updateTime`, `lastCheckTime` and `hasNewUpdate` exist only on
`FavoriteItemWithUpdateInfo` (`favorites.dart:161`), never on `FavoriteItem`.

The app's own periodic checker is `FollowUpdatesService` in
`lib/pages/follow_updates_page.dart:537-591` — a static class whose
`initChecker()` starts an **uncancellable** `Timer.periodic(Duration(minutes:
10))`. Its state is library-private, so the scheduler cannot coordinate with it
via its `_isChecking` guard; the two will coexist unless that timer is disabled.

### Download engine

`ImagesDownloadTask` (`lib/network/download.dart:76-516`):

```dart
ImagesDownloadTask({
  required ComicSource source,
  required String comicId,
  ComicDetails? comic,        // fetched by resume() when null
  List<String>? chapters,     // chapter IDs; null = every chapter
  String? comicTitle,
});
```

`resume()`, `pause()` and `cancel()` return immediately. Await `task.settled`
to let in-flight operations finish. `await LocalManager().addTask(task)`
persists the queue before reporting success. It returns false for a duplicate
and throws on a storage error. With auto-start enabled the queue resumes its
head. Recovery checks the files behind the saved page cursor.

The caller
must filter:

```dart
final type = ComicType(source.key.hashCode);
final local = LocalManager().find(comicId, type);
final missing = comic.chapters!.ids
    .where((id) => !(local?.downloadedChapters.contains(id) ?? false))
    .toList();
if (missing.isNotEmpty) {
  await LocalManager().addTask(ImagesDownloadTask(
    source: source, comicId: comicId, comic: comic, chapters: missing,
  ));
}
```

`LocalManager.add()` merges the previous row's `downloadedChapters` into the new
one (`local.dart:316-336`), so the union is preserved while only the delta is
fetched. `isDownloaded` (`local.dart:455`) is the other reader.

After a successful download `_isRunning` stays `true`, so the same instance can
never be resumed again — a new task must be constructed for further chapters.

### Persistence

`LocalManager._db` is **private** (`local.dart:185`), so the scheduler cannot
reuse that connection. Precedent (`cache_manager.dart:71-90`,
`cookie_jar.dart:14-32`) is to open a separate file, so the scheduler owns
`'${App.dataPath}/scheduler.db'`.

```dart
_db = sqlite3.open('${App.dataPath}/scheduler.db');
_db.execute('CREATE TABLE IF NOT EXISTS ...');
_db.select('SELECT ... WHERE x = ?', [value]);   // ResultSet, ListMixin<Row>
_db.execute('INSERT OR REPLACE INTO t VALUES (?, ?);', [a, b]);
```

`sqlite3.open` is a method on the global `Sqlite3` instance from
`package:sqlite3/sqlite3.dart`. On Windows nothing needs initializing:
`package:sqlite3` loads `sqlite3.dll`, and `sqlite3_flutter_libs` bundles it
next to the executable (`windows/build.iss:73`). Transactions are plain strings
(`'BEGIN TRANSACTION;'` / `'COMMIT;'` / `'ROLLBACK;'`); there is no helper, no
WAL, and nesting is not supported.

`Row` supports both `row[0] as String` (positional) and `row["column"]`
(by name, returns `dynamic` without auto-cast).

Schema migrations follow `history.dart:223-225`: read `PRAGMA table_info(t)` and
`alter table t add column ...` when a column is absent.

### Settings

`appdata.settings['key'] = value` only mutates memory and calls
`notifyListeners()`; **`appdata.saveData()` must be called to persist**, and with
the default `sync: true` it requests an upload only when automatic sync is enabled. For
device-local scheduler state prefer the scheduler's own SQLite file, or
`appdata.implicitData['k'] = v` + `appdata.writeImplicitData()`.

`saveData(false)` skips the WebDAV upload.

### Notifications and logging

- `Log.logs` (`log.dart:23`) is a live in-memory `List<LogItem>` capped at 500,
  but there is **no listener, stream, or ChangeNotifier** — per-task run logs
  must be polled (remember `Log.logs.length`, read the tail) or recorded by the
  engine itself. `Log.isMuted = true` (used by headless mode, `headless.dart:20`)
  suppresses both the buffer and the file, so it must stay false when run logs
  are wanted.
- `App.rootContext.showMessage(message: "...")` is the only context-free toast
  (`context.dart:41`, re-exported by `app.dart:12-13`). It requires the root
  Navigator to be mounted, so it **throws in headless mode / before the first
  frame** and must be guarded. There is no OS notification support at all.

### UI integration

- `components/components.dart` contains **no `export` statements** — it is a
  `part`-based library. A page needs explicit imports of
  `foundation/app.dart` (which exports `context.dart` and `widget_utils.dart`,
  giving `context.to`, `App`, `ts`, `.paddingHorizontal`, `.toSliver`),
  `foundation/appdata.dart`, and `utils/translations.dart`.
- `Future<T?> to<T>(Widget Function() builder)` (`context.dart:17`) — **no named
  parameters**. Use `App.rootContext.to(() => const MyPage())` for a full-screen
  page.
- `Appbar` (`appbar.dart:3-28`) takes only `title` (required `Widget`),
  `leading`, `actions`, `backgroundColor`, `style`. There is **no `bottom`**.
- Tabs: `main_page.dart` `_pages` (47-58) and `paneItems` (68-89) are
  index-aligned and must be extended together.
- A Home-page card is one more `const _X()` entry in the `slivers:` list of
  `home_page.dart:31-43`; `_Local` (332) is the template. "Downloading" is
  opened with `showPopUpWidget(context, const DownloadingPage())`, not a route.
- Settings sub-pages must be `part of 'settings_page.dart';` to reach the
  private helpers (`_SwitchSetting`, `_SliderSetting`, `_CallbackSetting`,
  `_SettingPartTitle`); only `SelectSetting` is public. Registering one touches
  four places: `categories`, `icons`, `_buildSettingsContent`, and
  `_SettingsDetailPage._buildPage`.
- `"text".tl` falls back to the source string when a key is missing, so new
  English strings work with no JSON edit. `assets/translation.json` has only
  `zh_CN` and `zh_TW`; `tlEN` would throw and is never used.
- There is no `RefreshIndicator` anywhere; use `ComicList(refreshHandlerCallback:)`
  plus an `IconButton(Icons.refresh)`.

### File management

- `DirectoryExtension.size` — `Future<int> get size` (`io.dart:87-96`) walks the
  directory and sums file lengths. Windows-safe. There is no free-space helper
  and no `DiskSpace` type.
- `bytesToReadableString(int)` (`io.dart:427-437`).
- `Directory.joinFile(name)` exists; `File.joinFile` does not.
- `detectFileType(List<int>)` returns a `FileType` whose `.ext` **includes** the
  leading dot, and is `"."` when the MIME is unknown.
- `import 'package:venera_netmatic/utils/io.dart'` re-exports `dart:io` and
  `dart:typed_data`, so `File`/`Directory` are plain `dart:io` types.
  `AndroidDirectory`, `AndroidFile` and `SAFTTaskWorker` come from
  `package:flutter_saf` and must not be used on Windows.
- `LocalManager().deleteComic(...)`, `deleteComicChapters(...)` and
  `batchDeleteComics(...)` already handle on-disk deletion, favorites and
  history; reuse them rather than deleting directories directly.

## Risks

These risks were recorded at the time. Later development and verification have
superseded some of them.

- **Only a debug build exists.** `flutter build windows --debug` succeeds, but
  `--release` (which additionally runs AOT compilation) has not been attempted,
  so no shippable artifact has been produced. Everything below in this section
  is about *runtime* behaviour no test currently exercises.
- **The UI starts cleanly but has never been driven interactively.** Launching
  the built app for 20 seconds produces no exceptions, and widget tests exercise
  the pages and their interactions, but nobody has clicked through a real window
  at a real screen size. Layout problems that only appear at particular window
  sizes would not have been caught.
- **Integration coverage.** `test/durable_ranking_test.dart` uses a fake source
  with real SQLite databases. `tool/headless_smoke_test.py` exercises the
  compiled download runner against an isolated loopback server.

- **Uncancellable 10-minute update timer.** `FollowUpdatesService` keeps running
  alongside the scheduler; duplicate update checks are possible.
- **`addTask` resume semantics.** The download queue is serialised and
  `addTask` does not start the new task, so the engine must not assume a
  container task began when it was enqueued.
- **Rate limiting.** Ranking scans hit third-party sites. The engine needs
  per-source concurrency limits and throttle delays, mirroring
  `follow_updates.dart:119-137` (channel of 10, 5 consumers, throttled every 5
  items). The runners currently throttle with a fixed inter-request delay
  (`throttleMs`, default 300 ms) and the engine runs one task at a time.
- **Ranking quotas.** Titles beyond `maxNewPerRun` remain eligible when
  listed again. A title that leaves all scanned pages before the next run
  cannot be rediscovered until it reappears.
- **The ranking monitor does not call `ensureInit()`.** `Init.ensureInit()`
  awaits a `Completer` that is never completed if `init()` was never started
  (`utils/init.dart:12-19`), so calling it from a runner could hang forever.
  Instead the runner reads `ComicSource.all()` and returns a `skipped` outcome
  when it is empty. In the app this is always populated, because
  `LocalManager.init()` finishes with `ComicSourceManager().ensureInit()`
  (`local.dart:297`).
- **"Queued" is not "downloaded".** Both runners report how many tasks they
  added to the download queue. Whether those downloads succeed is the download
  manager's business, visible on the existing Downloading page. Neither runner
  waits for completion, so a scheduled run finishes long before the bytes do.
- **Interrupted runs are terminal, not resumable.** The engine is not a job
  queue: a run that is cancelled or interrupted is recorded as such and
  rescheduled. Task-level idempotency comes from the incremental delta (already
  stored chapters are never re-fetched), not from checkpointing.
- **The engine only runs while the app is open.** It is driven by an
  in-process `Timer.periodic`, so closing venera stops all scheduled work. The
  headless `scheduler rundue` command is the unattended path; wire it to Windows
  Task Scheduler if true 24/7 operation is wanted. A separate always-on service
  would have to reimplement the QuickJS comic-source runtime and the network
  stack, which is why it was not chosen.
- **Measuring the library size is expensive.** `Directory.size` walks the whole
  tree and stats every file, and there is no cached or incremental variant, so
  the Storage page re-measures on every visit. The scan is async and shows
  progress, but on a very large library opening the page still costs a full
  directory walk.
- **The ranking monitor reads the first option only by default.** With an empty
  `options` config it scans `ranking.options.keys.first` per source, because
  some sources expose many options and scanning all of them multiplies the
  request count. Set `options` explicitly to cover more.
- **`pagesPerOption` relies on documented page semantics, not on a type.** For
  `ranking.load` the first page is 1 (`ComicList` uses `int _page = 1`), and
  `Res.subData` is treated as `maxPage` only when it is an `int`. For
  `ranking.loadWithNext` the first cursor is `null` and `subData` is read as the
  next cursor only when it is a non-empty `String`. A source that returns
  something else simply terminates paging early, which is safe but may under-read.
- **The UI has never been rendered.** `scheduler_page.dart`,
  `task_editor_page.dart`, `scheduler_home_card.dart` and
  `storage_manager_page.dart` are the least verified part of this work: layout,
  overflow and runtime widget errors cannot be caught by any tool used here. The
  pure-Dart layers beneath them are the well-tested part.

### A widget-test gotcha worth recording

`find.byKey` and `find.text` skip **offstage** widgets by default, and widgets
scrolled below the fold count as offstage even though they are fully built. The
first widget test run reported "`Found 0 widgets with key [<'task-save'>]`" for a
button that was demonstrably present in the element tree. The fix is either to
raise the test surface — `tester.view.physicalSize = const Size(1400, 3200)` —
or to scroll the target into view. This is worth knowing because the failure
message actively misleads: it looks like a missing widget, not an off-screen one.
