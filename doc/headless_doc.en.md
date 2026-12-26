# Venera Headless CLI

[简体中文](headless_doc.md) | **English**

Headless runs inside the desktop app and is meant for scripts, scheduled tasks, and AI tool integration. Comic sources support password/Cookie login, verification, logout, and switching accounts; see [Headless login](headless_auth.en.md). Existing GUI accounts and NAS connections can also be reused.

The Linux examples run from the `bundle/` directory of the release package, where the program file is named `venera_netmatic`. You can also run it from any directory by its absolute path.

```bash
./venera_netmatic --headless --json help
```

On macOS, call the executable inside the app directly, for example:

```bash
"Venera Netmatic.app/Contents/MacOS/Venera Netmatic" --headless --json help
```

On macOS, running Headless does not open a window, steal the foreground, or show a Dock icon.

On Windows the executable is `venera-netmatic.exe`. In PowerShell, run `.\venera-netmatic.exe --headless --json help` from the extracted directory. In the standalone CLI examples below, substitute the executable path for your platform. The resident worker uses a Unix socket on Linux/macOS and local TCP on Windows; see [Unified service entry point](#unified-service-entry-point).

To let an AI assistant use Headless over MCP or HTTP, see [Connecting AI to Headless](headless_ai.en.md). For favorites, reading history, installing sources from the list, explore pages, page images, and the follow-update overview, see [Headless management commands](headless_manage.en.md); for sending scheduled task results, see [Result notifications](task_notify.en.md).

## Output, states, and exit codes

Automation should always pass `--json`. Each line of stdout is one JSON object. Progress uses `status: running`, and the last line is the final result:

```json
{"protocolVersion":1,"status":"success","message":"Completed.","data":{}}
```

Failed results contain a stable `code` field and `retryable` (whether retrying unchanged after waiting may succeed). For source rate limits and similar cases there is also a suggested wait, `retryAfterMs`. When a comic source returns HTTP 429, the error code is `rate_limited`. For the full list, see [Errors and retries](headless_ai.en.md#errors-and-retries). `queued` means only that the download queue was saved, and `skipped` means the request did not need to run. Being queued does not mean the files have been downloaded.

| Exit code | Meaning |
|---|---|
| 0 | Success, nothing to do, or an explicitly requested enqueue-only operation has been persisted |
| 1 | Business, network, initialization, or storage failure. A batch with failed items also returns 1 |
| 2 | Invalid arguments |
| 3 | The data directory is in use by another process, or a database cannot be opened for now (`data_unavailable`) |
| 124 | Timeout |
| 130 | Received a cancellation signal |

Without `--json`, output lines carry the `[CLI PRINT] ` prefix. The final data of `updatesubscribe` contains counts and a `comics` field.

## Global options

- `--json`: strict JSON-lines output, with logs separated from results.
- `--data-dir PATH`: use a separate directory for configuration, Cookies, databases, the queue, and task logs. Defaults to the GUI's directory.
- `--cache-dir PATH`: the cache directory. With a separate data-dir, the default cache is its `cache` subdirectory.
- `--timeout SECONDS`: 1–86400 seconds, overriding the execution limit of the command. Defaults: 60 seconds for ordinary queries; 6 minutes for `multi-search` and `--filter` scan mode; 2 minutes for NAS queries/tests; 1 hour for scheduling; 6 hours for NAS transfers; 5 minutes for configuration sync and source updates. Download commands have no overall execution limit by default, though you can still set `--timeout`; by default, an attempt at a comic is paused after 5 consecutive minutes without progress. The resident `service serve` / `scheduler serve` have no default lifetime limit. After a write or transfer times out, it waits for the current safe commit or rollback, so this is not a hard kill time.
- `--queue-timeout SECONDS`: 1–86400 seconds, only for commands submitted to the resident service. Limits the queue time before execution. Passing it to a one-off CLI command is an argument error.
- `--ignore-disheadless-log`: accepted for compatibility with old scripts. Headless does not output ordinary app logs by default.
- `--`: everything after it is read as positional arguments, which is useful for search terms starting with `--`.

Options accept both `--name value` and `--name=value`. Quote JSON arguments correctly for your shell; the examples use single quotes for Bash/zsh.

### One process per data directory

The new GUI and CLI both acquire an operating system file lock before opening the databases. If the GUI is open or another headless command is running, accessing that directory returns `app_busy` and does not modify its run records. The lock file is never deleted; the lock is released automatically when the process exits.

A standalone CLI does not forward requests to a running GUI. Close the GUI first, or use a separate data-dir. While a long task runs, read its progress from that process's stdout; other CLI processes cannot query the directory at the same time. If you need to accept AI queries while downloads and scheduled tasks run, use `service serve` and the separate API gateway described below.

Sandboxed macOS builds are still limited in which files they can access. An arbitrary external data-dir does not automatically get system permission. Put test directories inside the app container, or use the default directory. Linux containers use Xvfb, Mesa, and a separate session bus to provide the Flutter/GTK environment, with no desktop or display needed on the host. For deployment steps, see [Docker and the service entry point](docker_headless.en.md).

### Unified service entry point

First start the worker from the `bundle/` directory of the Linux release package.

```bash
./venera_netmatic --headless --json --data-dir /absolute/profile \
  service serve --socket /short/path/worker.sock
```

In another terminal, start the gateway from the `bundle/headless/` directory. When running from source, run the same command from the `docker/` directory. The macOS version is restricted by the App Sandbox: the socket must be under `~/Library/Containers/com.piaomobai.veneranetmatic/Data/` (for example `tmp/w.sock` inside it). Putting it in `/tmp` fails with `Operation not permitted`; see [Connecting AI to Headless](headless_ai.en.md#step-1-start-the-worker-and-gateway).

```bash
python3 ./api_server.py --socket /short/path/worker.sock \
  --token-file /private/api-token --host 127.0.0.1 --port 8080
```

Windows has no Unix socket that the gateway can connect to, so the worker listens on local TCP and authenticates connections with an IPC key file:

```powershell
.\venera-netmatic.exe --headless --json service serve `
  --socket tcp://127.0.0.1:8765 --ipc-token-file C:\private\ipc-token
python .\headless\api_server.py --socket tcp://127.0.0.1:8765 `
  --ipc-token-file C:\private\ipc-token --token-file C:\private\api-token
```

TCP accepts only `127.0.0.1`, `[::1]`, or `localhost`. If the key file does not exist, the worker generates it. Without `--ipc-token-file`, the default is `ipc-token` in the data directory; the `ipcTokenFile` field in the startup output gives the actual path. Linux and macOS can also use TCP.

The API gateway and the Flutter worker are separate processes. The API only forwards requests and does not open the data directory. The worker has exclusive use of the data directory and databases and continuously checks for due tasks. Do not start `scheduler serve` or another CLI for the same directory.

The Linux Release includes `api_server.py`, `ipc_client.py`, `headless_client.py`, `ai_filter.py`, `mcp_tools.py`, `mcp_server.py`, `ai-tags.env.example`, `ai-profiles.example.json`, and this document in `bundle/headless/`. The `headless/` directory in the macOS and Windows archives has the same contents. Running the gateway on bare metal needs Python 3.9 or later. For MCP access, `?wait` long polling, `Idempotency-Key`, and read-only tokens, see [Connecting AI to Headless](headless_ai.en.md). The worker also needs a display environment for Flutter Linux; on a host without a desktop, use the [Docker deployment](docker_headless.en.md).

The gateway offers optional tag filtering, off by default. In `bundle/headless/`, copy `ai-tags.env.example` to your own `ai-tags.env`, set `VENERA_AI_HIDE_TAGS=true`, and fill in `VENERA_AI_HIDDEN_TAGS` (full tags) and `VENERA_AI_HIDDEN_TAG_FRAGMENTS` (fragments within tags). Both lists in the file are JSON arrays of strings. Then load the configuration and start the gateway with the existing worker's socket and token:

```bash
set -a
. ./ai-tags.env
set +a
python3 ./api_server.py --socket /short/path/worker.sock \
  --token-file /private/api-token --host 127.0.0.1 --port 8080
```

You can also pass `--hide-tags --hidden-tags '["example tag"]' --hidden-tag-fragments '["example fragment"]'` directly. An explicit `--hide-tags` or `--no-hide-tags` takes precedence over the `VENERA_AI_HIDE_TAGS` environment variable. Environment variables and command-line arguments are read at startup, so restart the gateway after changing them. With a `--config-file` profile file, changes take effect automatically. For more optional rules (excluding whole comics, replacing in all fields, blocking queries, field allowlists, read-only tokens, and per-token profiles), see [Output rules](headless_ai.en.md#output-rules-optional-all-off-by-default); all are off by default. In a systemd deployment, load the configuration in the existing gateway service with `EnvironmentFile=/absolute/path/ai-tags.env` and restart the service. Only Compose loads `.env` automatically; when running Python standalone, load the environment variables as shown above.

Filtering only adjusts the `tags` field of comics returned over HTTP. The comics can still be returned by title, ranking, and detail queries. For the scope and matching rules, see [Docker and the service entry point](docker_headless.en.md). Ordinary CLI output with `--headless` uses the original tags; to connect an AI, connect it to this gateway.

Interactive queries such as searches, details, and lists can overtake waiting writes, including queued NAS syncs, and are still processed while ordinary transfers and ranking scans run. At most 4 queries run concurrently. Slow NAS queries and connection tests take at most 1 slot, and multi-tag searches and `--filter` scans at most 2; adjust this with the worker environment variables `VENERA_QUERY_SLOTS` and `VENERA_HEAVY_QUERY_SLOTS` (1–16). Identical read-only queries submitted through the API share one request while it is queued or running and do not request the comic source again. Finished results are not reused by default; `VENERA_RESULT_CACHE_SECONDS` (0–600, default 0) enables short-term reuse. At most 192 background requests can be queued, and at most 224 non-interactive requests in total, which reserves 32 places for interactive queries under the overall limit of 256.

Writes still run one at a time. Foreground writes take precedence over NAS transfers and automatic scheduling, and a write that has waited more than 30 seconds returns to arrival order. NAS background work is delayed by up to 2 seconds while interactive queries are active, and can then run in parallel with them. Operations that need exclusive data access, such as WebDAV imports and source updates, keep a safety barrier. After a foreground exclusive write has waited 1 second or 8 interactive queries have been let through in a row, new queries are held back until the existing ones finish, and then it runs. Background exclusive operations use a waiting threshold of 30 seconds. While an exclusive operation is running, queries wait or leave the queue at their own queue deadline. Image downloads still use the existing download concurrency setting.

Default queue deadlines are 30 seconds for interactive queries, 10 minutes for ordinary writes, and 1 hour for NAS requests and automatic scheduling. A request that exceeds its deadline is stored as `failed` with error code `queue_timeout` and exit code 124, and is never executed. Deadlines are written to the request log, and restarts and downtime count toward them. For logs from older versions, the deadline is computed from the original creation time and the default limit, so expired work does not suddenly run after an upgrade. `--timeout` counts only from the start of execution and is independent of the queue deadline.

Automatic scheduling runs only one due task at a time and then gives back the write slot. Scheduled NAS syncs can let scans and download planning go first; a NAS task that is 5 minutes overdue returns to due-time order. Reading rankings page by page, reading details comic by comic, waiting for initialization, and waiting for throttling all check for cancellation. A single source read is limited to 60 seconds by default. NAS file enumeration, hashing chunks, and file boundaries during transfer also check for cancellation; a file installation or upload commit that has started finishes safely first.

HTTP commands return a request ID asynchronously; use it to query the result or cancel. Accepted queued requests, API results from the last 15 minutes (up to 1000), and the most recent 100 finished records each for API and internal requests are stored in the worker's data directory. Query results are kept in memory only, and after a worker restart those records are marked `resultExpired`. Restarting the gateway does not affect tasks. After a worker restart, queued requests are restored. Requests that were running when the worker exited abnormally are marked `interrupted`, the result's error code is also `interrupted`, and commands that may have side effects are not redone automatically (when the worker is stopped normally, running requests are recorded as `cancelled`). If the request log, the job log `headless_jobs.json`, or the download session `download_session.json` cannot be parsed, it is kept under the name `*.corrupt-timestamp`, and the worker continues with empty records. A download session separately persists its intent to continue and resumes downloading under the rules below. A saved download queue can be continued with `downloads run`, and scheduled tasks still follow their own recovery and retry rules. `--enqueue-only` only saves the download queue; submit `downloads run` separately.

For endpoints, authentication, error codes, and deployment examples, see [Docker and the service entry point](docker_headless.en.md).

## Query commands

| Command | Function and options |
|---|---|
| `help` / `--help` | Prints the list of commands and arguments without opening the data directory. `help <command>` (such as `help categories get`) returns that command's arguments, option types, and descriptions |
| `sources list` | Installed sources, search filters, supported capabilities, login state, and script loading errors |
| `sources status <sourceKey>` | Login capabilities and local session state, without credentials |
| `sources login <sourceKey>` | `--credentials-file PATH` or `--credentials-stdin`; `--replace` explicitly switches accounts |
| `sources logout <sourceKey>` | Clears the source's session, keeps its settings, and can be repeated |
| `sources verify <sourceKey>` | Verifies the current session remotely, without logging in again automatically |
| `sources reauth <sourceKey>` | Authenticates again with the saved password |
| `search <sourceKey> <query>` | Single-source search. `--page N` or `--cursor VALUE`; `--options '["value"]'`; `--filter '["tag"]'` additionally filters this page's results by tag, and with `--scan-pages/--limit/--start/--scan-budget` scans several pages in a row; `--with-description` returns descriptions |
| `multi-search <tag> [tag...]` | Multi-tag fuzzy search: expands Simplified/Traditional forms, synonyms, and tag translations locally, searches across sources, and verifies every tag. `--sources/--max-queries/--pages/--no-fuzzy/--synonyms/--start auto\|input/--partial/--request-interval MS/--offset/--limit/--with-description/--scan-budget`; `--search-id ID` pages through existing results, and `--resume ID` continues. See [Multi-tag fuzzy search](multi_tag_search.en.md#headless-usage) |
| `ranking options <sourceKey>` | Ranking periods and pagination method supported by the source |
| `ranking get <sourceKey> <option>` | Reads a ranking. `--page N` or `--cursor VALUE`; `--with-description` returns descriptions |
| `categories list <sourceKey>` | Full category/tag catalog and query targets. Supports `--query/--offset/--limit`. Groups that the app shows in random order also return their full catalog |
| `categories options <sourceKey> <category>` | Category filter values and defaults; accepts `--param`. Waits for the source's dynamic options to load |
| `categories get <sourceKey> <category>` | Comics in a category. `--param VALUE --options '["value"]' --page N`; `--filter '["tag"]'` additionally filters this page's results by tag and can scan several pages in a row, see [Filtering a single page](multi_tag_search.en.md#filtering-a-single-page---filter); `--with-description` returns descriptions |
| `tags resolve <sourceKey> <namespace> <tag>` | Resolves a detail tag into the search/category target defined by the source, without starting the GUI |
| `tags search <sourceKey> <namespace> <tag>` | Queries comics directly by the source's rule for tapping a tag in the app. Supports `--page/--cursor/--options`, and `--filter '["tag"]'` for additional tag filtering (can scan several pages in a row); `--with-description` returns descriptions |
| `comic get <sourceKey> <comicId>` | Comic details. Descriptions are omitted by default; `--with-description` returns them |
| `comic chapters <sourceKey> <comicId>` | Chapter list |
| `comic pages <sourceKey> <comicId>` | Images of a chapter, `--chapter ID`; downloaded chapters are read from local files. See [Page images](headless_manage.en.md#page-images-letting-ai-look-at-a-page) |
| `comic image <sourceKey> <comicId>` | Reads one page image (base64), `--chapter ID --page N --max-width PX` |
| `explore list <sourceKey>` / `explore get <sourceKey> <title>` | Explore pages of a source; see [Explore pages](headless_manage.en.md#explore-pages) |
| `sources available` | Sources in the source list with their update state; see [Installing or updating from the source list](headless_manage.en.md#installing-or-updating-from-the-source-list) |
| `library list` | Local library |
| `favorites list` | List of favorite folders; pass `--folder NAME` for the comics in one folder |
| `favorites find <sourceKey> <comicId>` | The favorite folders that contain this comic |
| `history list` | Reading history and progress |
| `updates status` | Follow-update overview: new chapters, never checked, due, source missing. See [Follow-update overview](headless_manage.en.md#follow-update-overview) |
| `nas list` | ID, name, protocol, address, and default mark of NAS connections, without user names or passwords; see [settings commands](headless_settings.en.md) to add or change them |
| `nas library <connectionId>` | NAS library index |
| `nas lock <connectionId>` | NAS write lock state and the device holding it |
| `libraries list` | IDs, types, addresses, and `sourceKey` of remote libraries (OPDS, Komga, Kavita), without passwords or API keys |
| `libraries test <id\|sourceKey>` | Tests a remote library connection and returns its libraries/sections |
| `downloads list` | Saved download queue, progress, and associated jobId. Returns `total`, `offset`, `limit`, and `nextOffset`; page with `--offset N --limit 1..1000` (default 1000) |
| `data status` | Damaged or unavailable data files, and whether sync is paused; see [Damaged data and recovery](data_recovery.en.md#headless-http-api-mcp-and-docker). `data dismiss <file>` (a write command) clears a damaged record |
| `jobs list` | CLI job records |
| `jobs get <jobId>` | State and result of one job |

`library list`, `favorites list --folder`, `history list`, and `nas library` support `--query TEXT --offset N --limit N`. The limit defaults to 50 and is at most 1000. Results contain `total`, `items`, and `nextOffset`. These searches use titles and existing tags; there is no OCR or semantic image search.

```bash
./venera_netmatic --headless --json sources list
./venera_netmatic --headless --json search mysource 'comic title' --page 1
./venera_netmatic --headless --json multi-search 全彩 连裤袜 -ntr --sources '["picacg"]'
./venera_netmatic --headless --json ranking options picacg
./venera_netmatic --headless --json ranking get picacg H24
./venera_netmatic --headless --json categories list picacg
./venera_netmatic --headless --json categories get picacg '全彩' --options '["ld"]' --page 2
./venera_netmatic --headless --json tags resolve picacg Tags 'tag'
./venera_netmatic --headless --json tags search picacg Tags '冒险' --page 1
./venera_netmatic --headless --json comic get mysource comic-id
./venera_netmatic --headless --json library list --query 'author or title' --limit 20
./venera_netmatic --headless --json favorites list --folder 'Following'
./venera_netmatic --headless --json nas library nas-id --query 'title'
```

Continuous filter scans strictly limit the number of results returned. For page-numbered sources, pass both `filter.nextPage` and `filter.nextOffset` as `--page` and `--offset`; for cursor-based sources, pass `filter.nextCursor` unchanged to `--cursor`. See the [continuation example](multi_tag_search.en.md#scanning-multiple-pages).

Sources use either page numbers or cursors. Search results return `pagination` and the corresponding `maxPage` or `nextCursor`. Get the filters from `sources list`, and give the values in `--options` in the order the source defines them.

Ranking options must come from `ranking options`; for picacg, `H24`, `D7`, and `D30` are the daily, weekly, and monthly rankings. Category options come from `categories options`; dynamic options are loaded before the query, and hiding rules are applied together with the category name. Ranking, category, and tag target queries all have interactive priority and can overtake queued NAS work.

`tags resolve` returns a target and does not open a page. If `target.action` is `search`, pass `target.query` to search. If it is `category`, pass `target.category` and `target.param` to categories get. On picacg, ordinary Tags go to search, Categories go to categories, and Author goes to the author category (param is a). Unsupported GUI targets return `unsupported`; arbitrary scripts and URLs are never executed.

`tags search` performs the resolving and querying above in one command. It reuses the app's `comic.onClickTag` rule and directly returns the comic list and pagination of the search or category. Group names are the original names defined by the source, such as `Tags`, `Categories`, and `Author`. Sorting options attached to the source's target are used automatically, and `--options` overrides them explicitly. Search targets support whichever pagination the source provides, page numbers or cursors; category targets support only `--page`. If the source has no tag rule or the target is not supported, it returns `unsupported`. The source defines the scope of the query.

An AI can submit `{"args":["tags","search","picacg","Tags","冒险","--page","1"]}` through `POST /v1/commands` and then read the result by request ID. It uses the same interactive queue, execution timeout, and cancellation as an ordinary search. The gateway's tag filtering still applies to the `tags` field of the returned comics.

A source's initialization hook is awaited before it is actually called. Sources that need web login or dialog interaction cannot be fully automated; complete the interaction in the GUI and retry. The CLI provides no way to run arbitrary JavaScript or shell commands.

### Search and detail results omit descriptions by default

The comic lists returned by `search`, `multi-search`, `ranking get`, `categories get`, and `tags search` (including `items`, `filter.partial` of `--filter`, and `partial` of `multi-search --partial`), and the comic details returned by `comic get`, omit the `description` field by default. This reduces output size and the tokens an AI has to read. Each comic in a list keeps `title`, `subTitle`, `id`, `sourceKey`, `cover`, `tags`, `maxPage`, `language`, and `favoriteId`. The other detail fields (tags, chapters, uploader, likes, and so on) are unchanged.

Neither searches nor details return comments. Details contain only the number of comments, `commentsCount`, not their text, and Headless has no command for reading comments.

When you need descriptions, add `--with-description` to the commands above:

```bash
./venera_netmatic --headless --json search mysource 'comic title' --with-description
./venera_netmatic --headless --json multi-search 全彩 连裤袜 --with-description
./venera_netmatic --headless --json comic get mysource comic-id --with-description
```

It works the same through the HTTP gateway, for example `{"args":["search","picacg","keyword","--with-description"]}`. The local library, favorites, and history lists are not affected. Tag filtering still follows its original rules: a comic without tags is compared against its description, and the description just does not appear in the output.

### Picacg rankings show view counts

Picacg's ranking endpoint returns 0 likes for most comics, and the other numbers may be out of date. Accurate like counts are available only from the detail endpoint. To avoid hitting the rate limit by requesting details for every comic, the daily, weekly, and monthly rankings show the view count that comes with the ranking instead. That is the number of views within the ranking's period, and it is also what the ranking is based on.

- Ranking cards in the app show, for example, "4315 views". Numbers from ten thousand up are abbreviated, such as "17.2K views".
- `description` in `ranking get picacg H24 --with-description` (and `D7`, `D30`) returns the unabbreviated number, such as `4315 views`.
- If the ranking gives no view count, `description` is an empty string and the app shows no number.
- For an accurate like count, read the details with `comic get picacg <comicId>`.

Picacg's search, category, latest, and random lists still return like counts, and other comic sources are not affected.

## Download queue

```bash
# By default, waits for the whole saved queue to finish, including any NAS upload that follows
./venera_netmatic --headless --json downloads add mysource comic-id
./venera_netmatic --headless --json downloads add mysource comic-id --chapters '["chapter-id"]' --nas nas-id

# Only save the queue, then exit
./venera_netmatic --headless --json downloads add mysource comic-id --enqueue-only

# Resume and run the existing queue
./venera_netmatic --headless --json downloads run

# Remove a stopped queue item and keep downloaded files
./venera_netmatic --headless --json downloads remove mysource comic-id
```

Downloads use the existing incremental planner, skip chapters already stored locally, and keep the concurrent image download setting. Comics in the queue run one after another. If no chapters are specified, missing chapters are filled in. Specified chapters must exist, and the array cannot be empty.

By default a download command waits for the **attempt at the queue as it was when this round started**. Failed items are kept, and completing a round successfully only means that round was processed. For continuous batch downloads, use the managed session described below. The chapter range or NAS target of an existing queue item is never replaced silently; to change it, remove the item first and submit it again.

Queue items whose comic source is not installed are listed by `downloads list` with the status `source_unavailable`. You can remove them with `downloads remove`, and they return to the queue when the source is installed again. For queue behavior in the graphical interface, see [Download queue](downloads.en.md).

The queue is saved with sequential writes and temporary file replacement. The CLI reports a download as complete only after the local comic is registered, the files are written, the optional NAS upload is done, and the queue is persisted. Failed items stay in the queue; retry them with `downloads run`. If the queue is corrupt, the original file is kept and an error is reported, so that tasks that have not been recovered are not overwritten.

`--enqueue-only` returns a `jobId` and `queued`, and needs a later `downloads run`; it does not start a background service itself. The job log is stored in `headless_jobs.json` under the data-dir. After a restart, a former `running` state is shown as `interrupted`. The most recent 200 completed and canceled records are kept, and unfinished records are always kept.

## Worker-managed batch downloads

Continuous downloading uses the existing `service serve` worker and HTTP gateway, and also works with the bare-metal Linux Release. The new commands run only through the worker; starting them with the ordinary standalone CLI returns `service_required`.

| Command | Behavior |
|---|---|
| `downloads start` | Persists the intent to start and immediately returns a session ID. Starting again returns the same session |
| `downloads status` | Returns the state, progress, remaining count, failed items, and retry times. `items` also supports `--offset` and `--limit` (default 1000); there is another page when `nextOffset` is not null |
| `downloads stop` | Pauses safely and saves the user's intent to pause |
| `downloads resume` | Resumes explicitly and resets the retry budget of the remaining failed items |

First submit comics with `downloads add <source> <ID> --enqueue-only` and confirm that the requests completed, then submit `downloads start`. You can keep adding `--enqueue-only` requests while the session runs. They occupy at most one query slot, leaving the others for searches. Ordinary download-add requests also only enqueue while a session is running or paused.

The session schedules one comic at a time and gives back the execution slot after each one before continuing. A download session has no default overall deadline, and disconnecting a client does not stop the download. An ordinary download-run request that exists when the session starts is paused safely, and the session takes over the queue. NAS, scheduling, and exclusive import operations are still coordinated through the original queue.

Start and resume support `--max-attempts N` (1–20, default 3), `--retry-delay SECONDS` (1–3600, default 60), `--idle-timeout SECONDS` (1–3600, default 300), and `--max-runtime SECONDS` (0–86400, default 0 for no total limit). The settings are kept for later sessions. A running or paused session must be stopped and then resumed before new settings apply.

Use `--max-runtime` for the session's total time limit. The global `--timeout` limits only this start or control request and does not act as the total limit of the background session. `waiting_enqueue` means there are accepted add requests that have not yet submitted their comic; the session waits for them before deciding whether the queue is empty.

Network failures are retried per comic with backoff. The wait doubles each time, up to one hour, and other comics can continue in the meantime. When retries are exhausted or a resource is definitely inaccessible, the failed item is kept and the session ends as `completed_with_errors`. Authentication failures and disk problems pause the session; fix the cause and resume explicitly. The ordinary `downloads list` and the job log provide error categories without accounts, request headers, or signed URLs.

The session state is stored in `download_session.json` under the data-dir. After an unexpected exit or worker restart during normal work, the intent to continue and the retry times are restored, and finished comics are skipped. After a user stop, the session stays paused across restarts, and start does not override the pause; only resume continues. The state includes `stopReason`, `lastError`, `lastProgressAt`, `activeTask`, and `nextRetryAt`.

### Waiting and reconnecting for AI requests

`bundle/headless/headless_client.py` in the Linux Release can submit once and wait for the same request; when running from source it is in `docker/`. The examples use an existing gateway and token file:

```bash
python3 ./headless_client.py --token-file /private/api-token \
  --request-file /private/start-request.json downloads start
python3 ./headless_client.py --token-file /private/api-token downloads status
python3 ./headless_client.py --token-file /private/api-token downloads stop
python3 ./headless_client.py --token-file /private/api-token downloads resume
```

By default the client waits until the request reaches a final state. Use `--wait-seconds 180` to limit local polling. When that expires, it returns `terminal:false`, the `requestId`, and exit code 75, without canceling or resubmitting. Running it again with the same `--request-file`, or passing `--request-id ID`, continues querying the original request. A request file cannot be reused for a different command; use a new file for each new operation, or omit it. If the submission hits a network error, the POST is not resent automatically, to avoid running twice when it is unclear whether the request was accepted. When the gateway explicitly rejects a request (401 wrong token, 403 read-only, 400 invalid arguments, 404 expired request, 409 key conflict), the client prints `terminal:true`, `code`, and `httpStatus` with exit code 2; retrying will not succeed. 408, 429, 502, 503, 504, and network errors are still treated as temporary failures (exit code 75).

The old `downloads run` call still works. The server returns the same request ID for duplicate runs that are queued or running at the same time, including its actual execution and queue limits. Newly passed limits do not override an existing request; check `timeoutMs` and `queueDeadlineAt` in the response.

Without an overall execution limit, `timeoutMs` is `null` and there is no `executionDeadlineAt`; with an explicit `--timeout`, the actual limit is still returned. Old requests keep the execution budget persisted when they were submitted. After updating the worker, submit `downloads start` to switch safely to a managed session.

## NAS and WebDAV sync

For first deployment and troubleshooting, see [Multi-device sync and recovery](webdav_sync.en.md). Download using the `sourceKey` and `id` currently returned by `nas library`; do not guess numeric IDs when locally imported books share a number. After downloading, check `data.result.verified`. An unverified copy from an old library does not get a full sync marker. For WebDAV, `data.result.synchronized` being `false` means no new version was applied.

```bash
./venera_netmatic --headless --json nas test nas-id
./venera_netmatic --headless --json nas lock nas-id
./venera_netmatic --headless --json nas unlock nas-id --yes
./venera_netmatic --headless --json nas upload nas-id
./venera_netmatic --headless --json nas download nas-id mysource comic-id
./venera_netmatic --headless --json webdav up
./venera_netmatic --headless --json webdav down
```

- `nas upload` incrementally uploads the local library to an existing NAS connection. It reuses the SHA-256 manifest and the existing file replacement logic, and does not delete other devices' comics.
- `nas download` downloads the specified comic by connection, source, and comic ID, verifies the manifest contents that are available, and adds it to the local library on success.
- `nas lock` returns `locked` and `holder` (lock ID `lockId`, holding device `device`, `platform`, start time `startedAt`, latest heartbeat `heartbeatAt`), plus `stale` (the heartbeat has not been updated for more than 10 minutes, and the next write will take over automatically) and `autoExpires` (`false` for locks from old versions or with missing information, which can only be removed manually). It is read-only.
- When another device holds the write lock, `nas upload` returns `nas_locked` (`retryable: true`, `retryAfterMs` 60000; retry unchanged after the other device finishes or the lock expires). If the lock comes from 2.7.2 or earlier and will not expire automatically, it returns `nas_unlock_required` (`retryable: false`; confirm and unlock as described in the unlock item below).
- When `nas upload` skipped comics with problems (and synced the rest), it returns `nas_partial` (`retryable: false`), and `message` lists the titles and reasons. See [Individual failures during a full library sync](webdav_sync.en.md#individual-failures-during-a-full-library-sync).
- `nas unlock` removes a write lock left by an interrupted device. It requires `--yes`; otherwise it returns `confirmation_required`. Before running it, stop every device and scheduled task that writes to this NAS. It runs only after NAS writes in progress in this process have finished. See [Multi-device sync and recovery](webdav_sync.en.md#write-conflicts-and-dropped-connections).
- `webdav up/down` syncs the app configuration backup, which is separate from transferring NAS comic files. It returns a non-zero exit code if sync is not configured or the operation returns an error.
- App data backups (export in Settings, `webdav up`, and the `app-data.venera` included in NAS sync) contain the scheduled tasks (`scheduler.db`). A manual import replaces the existing tasks with those in the backup. `webdav down` and automatic sync restore tasks only if this device has none, so that several devices do not overwrite each other.

These commands wait for the operation to finish and return a persistent jobId. The protocol depends on the configured NAS connection.

Automatic two-way conflict merging and propagation of remote deletions are not implemented. When several devices write to the same NAS at the same time, a write lock coordinates them: the later one returns `nas_locked` and can retry after a while. See [Write conflicts and dropped connections](webdav_sync.en.md#write-conflicts-and-dropped-connections).

## Remote libraries and OPDS server

```bash
echo '{"apiKey":"xxxx"}' | ./venera_netmatic --headless --json \
  libraries add komga HomeKomga http://192.168.1.10:25600 --credentials-stdin
./venera_netmatic --headless --json libraries refresh komga_1a2b3c4d5e
./venera_netmatic --headless --json libraries remove komga_1a2b3c4d5e
```

- `libraries add <opds|komga|kavita> <name> <address>`: pass the credential JSON (`apiKey`, `username`, `password`) with `--credentials-file` (mode 0600/0400) or `--credentials-stdin`. The connection is tested before it is saved. The returned `sourceKey` works with every comic source command, such as `search`, `categories get`, `comic get`, `multi-search`, and `downloads add`. Over the resident service, the HTTP API, or MCP, send them as [`secrets`](headless_ai.en.md#logging-in-and-other-commands-that-need-a-password) with the request instead.
- `libraries refresh` rereads the library list (categories). `libraries remove` deletes the connection and keeps downloaded comics.
- `service serve --opds-listen 0.0.0.0:8081 --opds-credentials-file /private/opds.json` (or the environment variables `VENERA_OPDS_LISTEN` and `VENERA_OPDS_CREDENTIALS_FILE`) starts a read-only OPDS catalog inside the worker, so that readers such as KOReader, Panels, and Chunky can read the local and NAS libraries. Credentials are required when listening on a non-loopback address.

For the full description, see [OPDS server and remote libraries](opds_and_remote_library.en.md).

## Scheduled tasks

```bash
./venera_netmatic --headless --json scheduler types
./venera_netmatic --headless --json scheduler list
./venera_netmatic --headless --json scheduler create nasSync \
  --name 'Back up comics daily' \
  --schedule '{"type":"daily","hour":3,"minute":0}' \
  --config '{"nasConnectionId":"nas-id"}'

./venera_netmatic --headless --json scheduler create incrementalDownload \
  --schedule '{"type":"interval","intervalSeconds":3600}' \
  --config '{"scope":"library","maxComicsPerRun":20}'

./venera_netmatic --headless --json scheduler update task-id --name 'New name' \
  --config '{"maxComicsPerRun":50}'
./venera_netmatic --headless --json scheduler disable task-id
./venera_netmatic --headless --json scheduler enable task-id
./venera_netmatic --headless --json scheduler history task-id --limit 20
./venera_netmatic --headless --json scheduler run task-id
./venera_netmatic --headless --json scheduler rundue --max-tasks 100
./venera_netmatic --headless --json scheduler delete task-id
```

`types` returns the available runner types and their default configuration, including `rankingMonitor`, `incrementalDownload`, and `nasSync`. create merges in the default configuration and validates it; update merges the given configuration into the existing one. create also supports `--disabled` and `--run-on-start`. If a schedule is invalid, the error message explains why (for example, the interval must be at least 5 minutes). If the favorite folder given for incremental downloads does not exist, the command is rejected and lists the existing folders. Each task returned by `run` / `rundue` also contains `lastMessage`, which describes the result of this run, such as why it was skipped.

schedule uses the existing schedule structure:

```json
{"type":"interval","intervalSeconds":3600}
{"type":"daily","hour":3,"minute":0}
{"type":"cron","cronExpression":"0 3 * * *"}
```

The device's local time zone is used. `rundue` takes a snapshot of the tasks that are due when it is called and runs each once, by scheduled time and order, up to 100 by default. Failed retries and tasks that become due during this run are left for the next call. The result contains the number run, the number failed, and `remainingDue`.

Querying tasks with the CLI does not recover or rewrite running states, and does not make run-on-start tasks due early. A command that executes tasks may recover the records of the last interruption once it holds the data directory lock.

Incremental download and ranking tasks in `run` and `rundue` wait for their download queue to finish, including any optional NAS upload, and then record the final result. A failed download fails the task and keeps a retryable queue.

### Resident execution and system scheduling

```bash
./venera_netmatic --headless --json scheduler serve
```

After starting, serve sends a `state: ready` progress event, continuously checks for due tasks, and holds the data directory lock until it exits. It does not install itself as a system service or detach from the terminal into the background. Start it with a system service manager, or have the system call `scheduler rundue` periodically.

On SIGINT/SIGTERM it cancels cooperatively: downloads pause and are saved, and NAS work stops after the current file operation finishes safely. There may be a gap between progress output and the final result. Use `jobs get` to check the original job and `scheduler history` to check the scheduling result; they record the transfer job and the scheduled run respectively.

## Management commands

Write commands for favorites, history, comic source installation, and update marks:

| Command | What it does |
|---|---|
| `favorites add/remove/move <sourceKey> <comicId>` | Adds to, removes from, or moves between local favorites; `--folder`, `--to`, `--create-folder` |
| `favorites create-folder/delete-folder/rename-folder` | Manages favorite folders |
| `history remove <sourceKey> <comicId>` | Removes one reading history entry |
| `sources install/update/remove <sourceKey>` | Installs, updates, or removes a source from the source list |
| `updates mark-read [<sourceKey> <comicId>]` | Clears the "has updates" mark |
| `notify get/set/test/clear` | Sends scheduled task results to a webhook; see [Result notifications](task_notify.en.md) |

For details, see [Headless management commands](headless_manage.en.md).

To delete, import and export local comics, check disk space, pause and reorder downloads, clear history, manage image favorites or sync one comic to NAS, see [Headless local library and downloads](headless_library.en.md).

## Update commands

```bash
./venera_netmatic --headless --json updatescript all
./venera_netmatic --headless --json updatesubscribe --folder 'Following'
./venera_netmatic --headless --json updatesubscribe --update-comic-by-id-type comic-id mysource
```

A batch update with failed items returns a non-zero exit code. The subscription command returns the number checked, updated, and failed, the comics that could not be checked (`failures`), and the list of updated comics. When it finds new chapters and [result notifications](task_notify.en.md) are set up, it sends an `updatesFound` notification.
