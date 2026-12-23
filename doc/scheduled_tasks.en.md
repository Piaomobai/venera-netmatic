# Scheduled tasks, ranking monitoring, and silent incremental downloads

[简体中文](scheduled_tasks.md) | **English**

Scheduled tasks automatically scan the ranking lists of comic sources, download new chapters of comics you already have, or sync the local library to a NAS. They are supported on Android, iOS, macOS, Windows, Linux, and [Headless](headless_doc.en.md#scheduled-tasks).

## Where to find it

| Feature | Entry point |
| --- | --- |
| Task list | The "Scheduled Tasks" card on the home page |
| New task | "+" at the top right of the task list |
| Run now, edit, run history, delete | The menu on the right of a task |
| Stop the running task | The stop button at the top right of the task list |
| File management | The "Storage" card on the home page, for disk usage and deleting comics or chapters |

Since 2.8.6 the navigation rail no longer shows the scheduled tasks icon. Use the home page card instead.

## Task types

### Ranking monitor

Scans the ranking lists of comic sources, finds newly listed comics, and can add them to favorites or download them.

1. Create a task of type "Ranking monitor", and choose the sources, ranking options, pages, and schedule. With no source selected, every source with a ranking list is scanned. With no ranking option selected, only the first option of each source is scanned.
2. Set "Maximum new comics per run" to 2 or 3 at first. There is no chapter limit per comic, and automatic download fetches the whole comic, so the first run on a ranking list can download a lot.
3. Turn on "Add new comics to favourites", enter a folder, and run the task twice to check the result. Comics beyond the limit are processed in later runs.
4. Turn on "Download new comics automatically" only when you need it. "Queued" does not mean "downloaded"; check the download page for the actual state.

| Setting | Default | Description |
| --- | --- | --- |
| Pages per ranking option | 1 | 1 to 20 |
| Maximum new comics per run | 50 | At least 1 |
| Delay between requests (ms) | 300 | Wait between two requests |
| Forget ids after (days, 0 = never) | 90 | A comic off the list for this many days is forgotten, and processed again if it returns |
| Add new comics to favourites | Off | The folder is created if it does not exist |
| Download new comics automatically | Off | Only missing chapters are fetched. You can choose the download destination |

With both actions off, the task only counts newly listed comics and does not remember them.

Processed comics are remembered, so they are not favorited or downloaded twice. To collect a comic again after deleting it, edit the task and tap "Forget" under "Remembered comics". Favorite records are kept per source and folder. "Forget" only affects the selected sources.

### Incremental download

Checks comics you already have for new chapters, and downloads only the chapters missing locally.

| Setting | Default | Description |
| --- | --- | --- |
| Which comics to check | Local favorites folder | One local favorites folder, or "Whole local library" |
| Maximum comics per run | 20 | The remaining comics are checked in the next run |
| Maximum chapters per comic (0 = no limit) | 0 | Limit on chapters queued per comic in one run |
| Delay between requests (ms) | 300 | Wait between two requests |
| Download destination | Local storage | A NAS connection can be selected instead |

### NAS sync

Syncs the whole local library to one configured NAS connection and uploads only the files that changed. To set up a connection, see [NAS and multi-device sync](webdav_sync.en.md).

## Schedules

Choose "Interval", "Daily", "Weekly", "Monthly", or "Cron". The editor shows the next run time for the current settings.

- **Run when the app starts**: run once each time the app opens. Useful when the interval is long and the app is not open often.
- **Maximum attempts**: 1 to 5. 1 means no retry after a failure. The first retry is after 1 minute, and each later wait doubles, up to 1 hour.

## Run rules

- Tasks run only while the app is open. A task missed while the app was closed runs once, a few seconds after the app opens again. For unattended runs, use [Headless](#unattended-runs).
- If the app is killed during a run, the next start marks that run as cancelled. The task runs again on schedule and does not resume the interrupted run.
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

## Run history

Choose "Run history" in the task menu to see the result of each run and the recent log. Common numbers:

| Label | JSON field | Meaning |
| --- | --- | --- |
| New comics | `newComics` | Comics found in this run that have not been processed |
| Processed | `processed` | Comics whose actions are complete |
| Queued for download | `queuedForDownload` | Comics saved to the download queue |
| Detail failures | `detailFailures` | Comics whose details could not be read |
| (JSON only) | `actionFailures` | Comics that could not be favorited or queued |
| Left for the next run | `leftForNextRun`, `remaining` | Comics not finished in this run |

Failed comics can be retried. The next run first handles comics that have not been tried yet.

## Backup and restore

App data backups include scheduled tasks: Settings → App → Export App Data, WebDAV upload (`webdav up`), and the `app-data.venera` included in NAS sync all contain `scheduler.db`. Restoring brings back only the tasks themselves (name, type, schedule, configuration, enabled state, and last result), not the run history.

- Manual import in Settings: replaces all tasks on this device with those in the backup and clears this device's run history. A running task is canceled first. The next run times of enabled tasks are recalculated from the time of the restore.
- WebDAV download and automatic sync (`webdav down`): tasks are restored only if this device has none, so that devices sharing one backup do not overwrite each other's tasks.
- Backups exported by old versions contain no scheduled tasks, and importing them leaves this device's tasks unchanged.

## Unattended runs

Scheduled tasks run only while the app is open. To run them all day on a server, or to trigger them from the system's own scheduler, use Headless:

```bash
./venera_netmatic --headless --json scheduler rundue   # run all due tasks, then exit
./venera_netmatic --headless --json scheduler serve    # stay running and keep checking
```

On Windows the program is named `venera-netmatic.exe`. The Docker deployment already checks for due tasks, so nothing else needs to be started. For the commands that create and edit tasks and query history, see [Headless scheduled tasks](headless_doc.en.md#scheduled-tasks).

## Library folder layout

Downloaded comics are stored in folders by source and author:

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

- **Source folder**: the display name of the source. If the source has been removed, its key is used, or `Source <number>` if that is unknown too.
- **Author folder**: the author tag, then the subtitle, then the uploader. `Unknown Author` if there is none.
- **Comic folder**: the comic title, with a number added if the folder already exists.

Comics downloaded by older versions stay where they are and keep working. They are not moved to the new layout. On the "Local" page you can turn on "Group by source", and search by source or author name.

The download queue is stored in `downloading_tasks.json` and image progress in `progress-<plan ID>.json`, saved every 16 pages or when more than 5 seconds have passed. After the app is killed, a few unrecorded pages may have to be downloaded again.

## Development notes

The code is in `lib/foundation/scheduler/`, and the interface in `lib/pages/scheduler/`:

```text
cron.dart                   parses and evaluates cron expressions, pure Dart
schedule.dart               schedules, pure Dart
task.dart                   task definitions, run records, task type registry
store.dart                  SQLite storage (scheduler.db)
engine.dart                 periodic check, due tasks, retries, run history
source_failure_guard.dart   stops requests to a source after rate limits or repeated failures
tasks/ranking_monitor.dart         ranking monitor
tasks/incremental_download.dart    incremental download
tasks/comic_download_planner.dart  finds missing chapters and queues them
tasks/nas_sync.dart                NAS sync
```

- To add a task type, extend `SchedulableRunner`, implement `defaultConfig`, `validateConfig` and `run`, and register it in `tasks/builtin.dart`. Call `context.throwIfCancelled()` regularly in `run`, otherwise the task cannot be stopped.
- The engine makes its first check 3 seconds after it starts, then checks every 20 seconds.
- To tell whether a source supports rankings, check that `categoryComicsData?.rankingData` is not null and provides `load` or `loadWithNext`. `enableRankingPage` alone is not enough.
- Related tests: `cron_test.dart` (compared with an independent minute-by-minute implementation), `schedule_test.dart`, `scheduler_engine_test.dart`, `scheduler_fixes_test.dart`, `scheduler_runners_test.dart`, `ranking_monitor_test.dart`, `durable_ranking_test.dart`, `download_planner_test.dart`, `local_layout_test.dart` and `ui_widgets_test.dart`.
- `scheduler_engine_test.dart` needs the native sqlite3 library. On Windows, add the folder that contains `sqlite3.dll` (such as Python's `DLLs` folder) to `PATH`. If it is not found, the tests print `SKIPPED`.
