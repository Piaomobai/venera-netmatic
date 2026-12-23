# Docker and the headless service

[简体中文](docker_headless.md) | **English**

This setup still uses the Flutter Linux desktop engine. The container starts an Xvfb virtual display, Mesa software rendering, and a session D-Bus. The host needs only Docker Engine and Compose v2, not a desktop. It is not yet a pure Dart service, nor a runtime free of graphics dependencies.

The bundled key generator, verification scripts, and client example use Python 3. The Python runtime that the production service needs is already in the image.

## Process and data boundaries

```mermaid
flowchart LR
    AI[AI / script client] -->|Bearer HTTP or MCP| API[API gateway container / Python]
    API -->|Unix socket| W[worker container / Flutter]
    T[Schedule check] --> W
    W --> Q[Unified command queue]
    Q --> D[(Exclusive /data)]
    Q --> N[Comic sources / NAS / WebDAV]
```

- The API gateway and the worker run in separate containers and separate processes. The gateway mounts only the IPC volume and the API key file. It does not mount `/data` and does not run Flutter commands directly.
- The worker holds the data directory lock and manages SQLite, the download queue, source accounts, NAS connections, and the scheduling engine in one place. Scheduled tasks and write commands from AI go through the same queue, so no second scheduler process competes for the directory.
- At most 4 queries run concurrently. Slow NAS queries take at most 1 slot, and multi-tag searches and filter scans at most 2 (adjustable with the worker environment variables `VENERA_QUERY_SLOTS` and `VENERA_HEAVY_QUERY_SLOTS`, which can go in `.env`). Identical read-only queries share one request while it is still running. `VENERA_RESULT_CACHE_SECONDS` (default 0) lets repeated queries within a short time reuse the last result. Interactive queries such as searches can overtake queued writes, foreground writes take precedence over NAS and automatic scheduling, and a write that has waited 30 seconds is promoted to avoid starvation. Importing configuration and updating sources remain exclusive barriers. Image downloads still use the existing download concurrency setting. For the full rules, see [the CLI service entry point](headless_doc.en.md#unified-service-entry-point).
- The worker and the gateway both run as UID/GID `10001:10001`. The default named volumes are initialized with permissions preset in the image, so they do not depend on the host UID.

## Starting

Run in the repository root:

```bash
python3 tool/headless_setup.py
docker compose build
docker compose up -d --wait
docker compose ps
```

The first build downloads Flutter 3.47.3, Ubuntu dependencies, and native plugins, so it needs network access. The worker uses Ubuntu 24.04, and the multi-stage image keeps the SDK and build tools only in the build layers. Building is supported for the host platforms `linux/amd64` and `linux/arm64`; verify plugins and your target NAS separately on each architecture.

The key generator only creates or keeps `.secrets/api-token`. It does not print the value and does not overwrite an existing key. The parent directory has mode `0700` and the file `0444`, so that Compose's file-based secret mount is readable by the non-root user. This directory and all common signing keys are excluded from Git and the Docker build context. Do not make the `.secrets` directory a public share.

By default the API listens only on the host's `127.0.0.1:8080`. Set `VENERA_API_PORT` to change the host port, or `VENERA_API_TOKEN_FILE` to point to another key file. For remote access you must configure TLS and access control in front of it yourself. A client holding the token can run downloads, queue removal, and sync commands within the permissions of the configured accounts, so give it only to callers you trust.

The worker uses the container's default UTC time zone. Daily, weekly, and cron schedules are computed in the worker's local time zone. For Beijing time, add `environment: {TZ: Asia/Shanghai}` to the worker in Compose; the runtime image includes the time zone database.

## Configure comic sources and NAS

An empty data volume can answer status queries, but it has no comic sources, accounts, or NAS connections. After you put trusted source scripts in the configuration directory and restart the worker, you can log in, log out, switch accounts, and verify through the dedicated `/v1/source-auth` endpoint; see [Headless login](headless_auth.en.md). The API does not accept installing arbitrary source scripts or reading credential files on the host. NAS configuration can still be imported from an existing GUI configuration.

1. Configure comic sources, logins, and NAS in the GUI, then close the GUI and back up its data directory.
2. For a new container deployment, place a copy of the required configuration in the worker's `/data` before the first real run. After `docker compose create worker`, copy it with `docker compose cp /absolute/profile/. worker:/data/`, then fix the named volume's permissions with `docker compose run --rm --no-deps --user 0 --entrypoint chown worker -R 10001:10001 /data`.
3. Check `local_path`, the download queue, and local media paths in the copy. Absolute macOS or Windows paths do not work on Linux. The container should use `/data/local`; an external comic directory must be mounted separately and configured with its path inside the container. Do not hand an unmigrated queue to scheduled tasks.
4. After starting, check the configuration with `sources list`, `nas list`, and `nas test`. SMB, SFTP, FTP, and WebDAV need the NAS to be reachable from the container network. `localhost` inside a container refers to that container.

You can also download comics already on a NAS into the container's empty local library with `nas library` and `nas download`. When migrating existing local media, verify a small sample and the path mapping first. Automatic migration of data directories between systems is not implemented.

If you replace the named data volume with a bind mount, the directory and comic files must be readable and writable by UID 10001. The API should still mount only the IPC volume and must not share the app data directory. Stop the worker before backing up, to avoid copying a database that is being written. `docker compose down` keeps named volumes; `down --volumes` deletes the data.

## Optional: OPDS server and remote libraries

The worker can also serve a read-only OPDS catalog, so that readers such as KOReader, Panels, and Chunky can read the container's local library and configured NAS libraries (streaming page by page, or downloading CBZ files packaged on the fly, with no conversion of downloaded comics). It is off by default and enabled with an overlay file:

```bash
python3 tool/headless_setup.py --opds
docker compose -f compose.yaml -f compose.opds.yaml up -d --wait
```

By default it is published only on the host's `127.0.0.1:8081`. For LAN access, set `VENERA_OPDS_BIND=0.0.0.0` in `.env`; for internet access, put it behind an HTTPS reverse proxy. You can also add Komga, Kavita, or an OPDS catalog as a comic source with `libraries add`. See [OPDS server and remote libraries](opds_and_remote_library.en.md).

## HTTP interface

Everything except `/healthz` requires `Authorization: Bearer <token>`. Only JSON is accepted and browser CORS is not enabled; requests carrying `Origin` are rejected.

| Method and path | Purpose |
|---|---|
| `GET /healthz` | Connectivity of the gateway and worker. Returns 200 or 503 and no account data |
| `POST /v1/source-auth` | Asynchronous source account operations. Credentials are forwarded in memory only and never enter the request log |
| `GET /v1/status` | Worker PID, queue counts by priority, the running request, the query list, scheduling progress, queue limits, and the request throttling state of each comic source in `sources` |
| `POST /v1/commands` | `{"args":["search","source-key","keyword","--page","1"]}`. On success returns 202 and a request ID. With `?wait=seconds` (0–60) it waits for completion, and returns 200 with the full result if the command finishes. An `Idempotency-Key` header makes retries safe |
| `GET /v1/requests` | Summaries of current requests and retained finished records, without command arguments |
| `GET /v1/requests/<id>` | State, priority, queue and execution deadlines, `stopRequested`, progress, full result, and `exitCode`. Also supports `?wait=` |
| `POST /v1/requests/<id>/cancel` | Body `{}`. Cooperatively cancels a queued or running request |
| `POST /mcp` | MCP (Streamable HTTP, JSON responses). For the tool list and usage, see [Connecting AI to Headless](headless_ai.en.md) |

HTTP 202 only means the request was durably accepted. Poll its state until it is `completed`, `failed`, `cancelled`, or `interrupted`. Only `completed` with `exitCode: 0` means the command succeeded. Success of `downloads add --enqueue-only` only means the download queue was saved; check the inner `result.status` to see whether a download still has to be run.

Responses are wrapped as `{"ok":true,"data":...}`. `result` in a command's final result follows the CLI protocol. Authentication failure returns 401; invalid arguments 400; a write command submitted with a read-only token 403; an unknown request 404; an `Idempotency-Key` reused for a different command 409; a full queue for that priority 429; and 503 when the worker is unavailable or the gateway is handling more than 32 connections at once. 429 and 503 include a `Retry-After` header. When a command fails, `result` contains `retryable` and possibly `retryAfterMs`; see [Errors and retries](headless_ai.en.md#errors-and-retries). At most 192 background requests can be queued, 224 non-interactive requests in total, and 256 requests overall, which reserves 32 places for interactive queries. A request body is limited to 256 KiB, and a command to 64 strings totaling 65536 characters. A final result is limited to 1 MiB, so use pagination for queries.

`priority` in a request summary is `interactive`, `normal`, or `background`, and is set by the service according to the command type. `queueDeadlineAt` is the queue deadline and `timeoutMs` the execution budget. Once execution starts, `startedAt` and `executionDeadlineAt` are provided. RPCs for status, request queries, and cancellation do not go through the work queue.

### AI output rules

By default the gateway returns results unchanged. If a particular AI model refuses to continue a conversation because of tag text, you can turn on tag filtering and set lists in the Compose project's `.env`:

```dotenv
VENERA_AI_HIDE_TAGS=true
VENERA_AI_HIDDEN_TAGS='["example tag", "another tag"]'
VENERA_AI_HIDDEN_TAG_FRAGMENTS='["example fragment"]'
```

The switch is off by default and both lists are empty by default. Even with lists set, you must turn it on explicitly. To turn it off, change `VENERA_AI_HIDE_TAGS` to `false`; you can keep the lists for later. The switch accepts `true/false/1/0`. It is a startup setting of the gateway and cannot be changed by an HTTP request.

The same `.env` can enable the following rules, all off by default. For their meaning, see [Output rules](headless_ai.en.md#output-rules-optional-all-off-by-default):

```dotenv
VENERA_AI_FILTER_ALL_FIELDS=false   # Replace matching words in titles, descriptions, and other text with [hidden]
VENERA_AI_EXCLUDE_MATCHING=false    # Remove matching comics entirely
VENERA_AI_BLOCK_QUERIES=false       # Reject queries containing listed words
VENERA_AI_COMIC_FIELDS='["title","tags"]'  # Field allowlist; leave empty for no restriction
VENERA_AI_READ_ONLY=false           # Read-only token
```

To give different AI clients different tokens and rules, prepare a profile file (based on `docker/ai-profiles.example.json`) and mount it into the gateway container together with the extra token files, for example in `compose.override.yaml`:

```yaml
services:
  api:
    volumes:
      - ./ai-profiles.json:/run/venera-ai/profiles.json:ro
      - ./.secrets/strict-token:/run/venera-ai/strict-token:ro
```

Set `VENERA_AI_CONFIG_FILE=/run/venera-ai/profiles.json` in `.env`, and use the path inside the container, `/run/venera-ai/strict-token`, for `tokenFile` in the profile file. Extra token files must be readable by UID 10001. Later changes to the profile file or token files need no restart; the gateway rereads them within 1 second. Deleting a token file invalidates that token immediately. Note that a bind mount of a single file is bound to its inode. After an edit that writes a new file and renames it, as vim and `sed -i` do, the container still sees the old file. If you need live updates, mount the whole directory (such as `./.secrets/ai:/run/venera-ai:ro`), or restart the gateway container after editing.

The first time, run `docker compose up -d --no-deps --build api` to update a deployed API. After later changes to the switch or lists, run `docker compose up -d --no-deps api` so that Compose applies the new configuration. For running the Python gateway standalone, see the [CLI documentation](headless_doc.en.md).

When enabled, the HTTP gateway removes matching entries from the `tags` field of search, ranking, comic detail, and library results, and keeps the comics, order, and pagination. Matching ignores case, full-width/half-width differences, and leading and trailing spaces. The full-tag list supports tag text and the `group:tag` form, and works with the grouped lists in details and the flat lists in the library. The fragment list is searched within tag text, and a hit hides the whole tag. List Simplified and Traditional Chinese forms separately. The configuration applies to every client of this gateway and filters only the structured comic tag field. Tag catalogs, query conditions, and titles are still returned as they are. Search results and comic details omit descriptions by default; add `--with-description` to a request when you need them, as described in [Search and detail results omit descriptions by default](headless_doc.en.md#search-and-detail-results-omit-descriptions-by-default). The database, the CLI when run directly, and the app use the original data.

You can override the queue and execution budgets separately, for example `{"args":["search","source-key","keyword","--queue-timeout","10","--timeout","30"]}`. Default queue limits are 30 seconds for interactive queries, 10 minutes for ordinary writes, and 1 hour for NAS and automatic scheduling. Default execution limits are 60 seconds for ordinary queries, 2 minutes for NAS queries and tests, 1 hour for scheduling, 6 hours for NAS transfers, and 5 minutes for WebDAV and source updates. Downloads have no overall deadline by default; use `--timeout` to set one. `service serve` itself still has no default lifetime.

The example client reads the key from a file and does not put it in command arguments or logs:

```python
import json, pathlib, time, urllib.request

token = pathlib.Path('.secrets/api-token').read_text().strip()
base = 'http://127.0.0.1:8080'

def call(path, body=None):
    request = urllib.request.Request(base + path,
        data=None if body is None else json.dumps(body).encode(),
        headers={'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json'})
    with urllib.request.urlopen(request, timeout=10) as response:
        return json.load(response)['data']

request_id = call('/v1/commands', {'args': ['library', 'list', '--limit', '20']})['id']
while True:
    result = call('/v1/requests/' + request_id)
    if result['state'] not in ('queued', 'running'):
        print(json.dumps(result, ensure_ascii=False))
        break
    time.sleep(0.5)
```

Query, download, NAS, and scheduling commands are the same as in the [CLI documentation](headless_doc.en.md). `help` returns the structure of available commands. The service rejects `--data-dir`, `--cache-dir`, and nested `scheduler serve` / `service serve`, so that a request cannot change the runtime directory or start a second service.

Once a scheduled task has been created, the worker checks for due tasks every second, with no separate cron or `scheduler serve`. An external scheduler can also submit `scheduler rundue` to this API. API requests are not an interactive command line and do not go through a shell.

## Persistence, cancellation, and restarts

`/data` contains the databases, source configuration, download queue, jobs, and `service_requests.json`. That log stores unfinished queued requests, API request records from the last 15 minutes (up to 1000), and the most recent 100 finished records each for API and internal requests, with mode `0600`. Query results are kept in memory only and are not written to the log. The gateway cannot see the file. Restarting the API does not stop downloads or scheduling.

On a normal exit the worker stops accepting requests, cooperatively cancels running tasks, waits for file writes to finish, and keeps queued requests. After starting, it restores requests that have not expired. Expired requests end with `queue_timeout` / 124. Queue deadlines are persistent and downtime counts toward them. For old logs, deadlines are filled in from the original creation time and the default budget. Generic requests that were running last time are marked `interrupted`. Scheduled tasks follow their own schedule, run-on-start, and retry rules.

| Download state before the restart | Behavior after the restart |
|---|---|
| Ordinary queue, including tasks saved with `--enqueue-only` | Submit `downloads run` to continue |
| Managed session started with `downloads start` and processing the queue | The intent to continue and the retry times are restored automatically |
| Managed session paused with `downloads stop` | Stays paused; submit `downloads resume` to continue |

Use `downloads list` for the queue, `downloads status` for the managed session, `jobs get` for jobs, and `scheduler history` for scheduling records. For the states and retry rules of managed sessions, see [Worker-managed batch downloads](headless_doc.en.md#worker-managed-batch-downloads).

When a request is canceled or reaches its execution deadline, `stopRequested` is set immediately, and queries and ranking source reads also check for cancellation while waiting asynchronously. Pagination, details, throttling, and NAS hashing chunks have cancellation checkpoints. An upload file or manifest commit, file installation, or rollback that has already started must finish safely first, and the execution slot is held until cleanup completes, so that two writes cannot overlap after a timeout. A source script running synchronously still cannot be preempted by a Dart timer.

Automatic scheduling processes one task per round. Due NAS tasks may be postponed, and return to their original due order once they are 5 minutes overdue. Compose gives the worker a 120-second stop grace period. The internal supervisor keeps Xvfb and D-Bus until the worker ends, and kills it only if it has not exited after 90 seconds. If your network is very slow, increase both `VENERA_STOP_TIMEOUT` and `stop_grace_period`.

```bash
docker compose logs --tail 100 worker api
docker compose restart api       # Does not affect the worker
docker compose stop             # Waits for a safe stop
```

## Verification

```bash
docker compose build
docker run --rm venera-headless-worker:local --self-test
docker run --rm venera-headless-worker:local --service-self-test
docker run --rm venera-headless-worker:local --auth-self-test
python3 tool/headless_compose_smoke.py
```

The first two tests use a separate configuration and local HTTP/WebDAV fixtures, and cover searching, real image downloads, NAS uploads and downloads, scheduling, recovery from cancellation, and the multi-process service. auth-self-test verifies login, switching accounts, logout, renewal, rollback on cancellation, restarts, and credential redaction. The Compose test creates a separate project, a temporary key, and test volumes, and checks permissions, mount isolation, health checks, and persistence across container restarts. When it finishes it deletes only the test volumes it created, and it uses no production data.

The GitHub Actions workflow `Headless Docker` builds the amd64 images and runs the four checks above. It does not push images or publish a version. To save Actions minutes it does not run automatically on pushes or pull requests; run it manually from the Actions page (Run workflow) when needed. Before a real release you still need to verify actual source logins and the NAS protocols you use on the target NAS architecture, Docker version, network, and storage permissions. Fixtures are no substitute for these environment checks.

Local verification on 2026-11-03 used Colima's ARM64 Linux virtual machine (a real Linux kernel) and Docker. 328 Flutter tests, 14 groups of container account/query flows, 9 groups of container CLI checks, 15 groups of service checks, and 8 groups of Compose checks all passed. On macOS, a real picacg account and service completed 32 CLI checks and 13 API checks, including login, search, daily/weekly/monthly rankings, categories, tag queries, recovery from an expired token, access denied after logout, and logging in again. There were also 14 groups of simulated flows on macOS and 13 probes for windows and focus. The test account configuration has been cleaned up, and the report contains no account passwords or tokens. The account/query checks on Linux used a mock API. This run did not execute the amd64 workflow and did not test a remote service with a real NAS account.

Container testing found and fixed two problems: a clean build was missing the Linux plugin registration file, and Release optimization caused a lock handle that is written but never read to be reclaimed early. The lock is now released explicitly on the final exit path, which keeps the handle alive while the process runs. For the relevant lifetime behavior, see the [Dart documentation](https://api.dart.dev/dart-ffi/Finalizable-class.html).

The locally exported ARM64 image package `Venera-headless-linux-arm64-images.tar.gz` contains both the worker and API images, so after importing it you can skip building:

```bash
docker load -i Venera-headless-linux-arm64-images.tar.gz
python3 tool/headless_setup.py
docker compose up -d --no-build --wait
```

The image package is for ARM64 only. On amd64 devices, build from the Dockerfile on that platform and then run the verification above.
