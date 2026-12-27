# Connecting AI to Headless

[简体中文](headless_ai.md) | **English**

This page explains how to let an AI assistant (Claude, ChatGPT, a local model, and so on) query comic sources, the library, and the download queue through Headless. It covers MCP access, waiting and retrying, request throttling, and optional output rules. For the commands themselves, see [Headless CLI](headless_doc.en.md); for deployment, see [Docker and the headless service](docker_headless.en.md).

## Basic behavior

- By default the gateway returns the worker's results as they are.
- [Output rules](#output-rules-optional-all-off-by-default) are off by default. When enabled, they affect only the data returned to that client.
- AI, scripts, and scheduled tasks share the same worker and command queue. There is no need to run another process for AI.

## Ways to connect

```mermaid
flowchart LR
    C1[Client with MCP support] -->|stdio| M[mcp_server.py]
    C2[Client with remote MCP support] -->|POST /mcp| API
    C3[Script / function calling] -->|POST /v1/commands| API[HTTP gateway api_server.py]
    M --> API
    API -->|Unix socket or local TCP| W[worker service serve]
```

| Method | Use it for |
|---|---|
| MCP (stdio) | Clients that start an MCP server locally, such as Claude Desktop, Claude Code, and Cursor |
| MCP (Streamable HTTP, `/mcp`) | Clients that support a remote MCP address |
| HTTP API (`/v1/commands`) | Your own scripts, function calling, and other automation tools |

All three go through the same gateway, so tokens, read-only restrictions, and output rules apply equally to each.

### Step 1: Start the worker and gateway

Linux and macOS use a Unix socket:

```bash
# Linux: bundle/ directory of the release package
mkdir -p -m 700 "$XDG_RUNTIME_DIR/venera"   # Or ~/.venera-ipc, or another directory only you can write to
./venera_netmatic --headless --json service serve --socket "$XDG_RUNTIME_DIR/venera/worker.sock"

# In another terminal, in the bundle/headless/ directory
python3 ./api_server.py --socket "$XDG_RUNTIME_DIR/venera/worker.sock" \
  --token-file /private/api-token --host 127.0.0.1 --port 8080
```

The socket is not protected by the API token. Any local user who can connect to it can send commands straight to the worker, so:

- If the socket's directory does not exist, the worker creates it with mode `0700`. The socket file has mode `0600`, so only the user who started the worker (and root) can connect.
- If the directory exists but is writable by the group or other users (for example, a `/tmp/venera` that someone else created first), the worker refuses to start and returns `invalid_arguments`, so that nobody can replace the socket and capture login information. A system temporary directory with the sticky bit, such as `/tmp` itself, is allowed, but a private directory is still recommended.
- The gateway must run as the same user (in Docker, both containers use UID 10001).

The macOS version runs in the App Sandbox and cannot create a socket under `/tmp` (it fails with `Operation not permitted`). Put the socket inside the app's container directory, and keep the whole path within 104 characters:

```bash
SOCK="$HOME/Library/Containers/com.piaomobai.veneranetmatic/Data/tmp/w.sock"
"/Applications/Venera Netmatic.app/Contents/MacOS/Venera Netmatic" \
  --headless --json service serve --socket "$SOCK"

# In another terminal, in headless/ of the extracted directory
python3 ./api_server.py --socket "$SOCK" \
  --token-file /private/api-token --host 127.0.0.1 --port 8080
```

Windows has no usable Unix socket, so the worker listens on local TCP instead, protected by an IPC key file:

```powershell
# Extracted directory
.\venera-netmatic.exe --headless --json service serve `
  --socket tcp://127.0.0.1:8765 --ipc-token-file C:\private\ipc-token

# In another terminal, in the headless\ directory
python .\api_server.py --socket tcp://127.0.0.1:8765 `
  --ipc-token-file C:\private\ipc-token `
  --token-file C:\private\api-token --host 127.0.0.1 --port 8080
```

- TCP accepts only loopback addresses (`127.0.0.1`, `[::1]`, `localhost`) and cannot listen on the LAN.
- If the IPC key file does not exist, the worker generates a random key (mode `0600` on Linux/macOS); an existing file is reused. Without `--ipc-token-file`, the default is `ipc-token` in the data directory; the actual path is in the `ipcTokenFile` field printed when the worker starts. The gateway must read the same file, and connections without the correct key are rejected.
- Linux and macOS can also use TCP, for example when the two processes cannot easily share a socket file.
- Generate the API token file with `python3 tool/headless_setup.py`, or write a random string of at least 32 characters without whitespace yourself.

In a Docker deployment, Compose already starts the worker and gateway; see [Docker and the headless service](docker_headless.en.md).

### Step 2 (MCP stdio): Register it in the client

`mcp_server.py` is in the `headless/` directory of the release package (`docker/` in the source tree). It uses only the Python standard library and needs Python 3.9 or later. Add this to the client's MCP configuration:

```json
{
  "mcpServers": {
    "venera": {
      "command": "python3",
      "args": ["/absolute/path/headless/mcp_server.py",
               "--url", "http://127.0.0.1:8080",
               "--token-file", "/private/api-token"]
    }
  }
}
```

On Windows, replace `python3` with `python` and write paths as `C:\\...`. With `--read-only`, only read-only tools are exposed, and submitting a write command through `venera_command` or `venera_downloads`, or canceling a write request with `venera_request` also returns `read_only` (see "Read-only tokens" below). The system proxy is not used when the gateway address is a loopback address. You can also use the environment variables `VENERA_API_URL` and `VENERA_API_TOKEN_FILE` instead of the arguments.

### Step 2 (MCP HTTP): Use `/mcp`

In clients that support Streamable HTTP, enter the address `http://127.0.0.1:8080/mcp` and add the header `Authorization: Bearer <token>`. The gateway responds with JSON (it does not use SSE), returns 202 for notification messages, and returns 405 for `GET /mcp`. Supported protocol versions are `2025-11-25`, `2025-06-18`, `2025-03-26`, and `2024-11-05`. When a client declares URL mode elicitation in a `2025-11-25` `initialize`, the response carries an `Mcp-Session-Id`; requests that send it back get that feature.

For remote access, put a TLS reverse proxy in front. Do not expose the gateway directly to the internet.

### Available tools

| Tool | Command | Notes |
|---|---|---|
| `venera_sources` | `sources list` / `sources available` | Installed comic sources, search options, and login state; `available: true` lists the sources that can be installed from the source list |
| `venera_source_manage` | `sources install/update/remove` | Installs, updates, or removes a source from the source list (write) |
| `venera_explore` | `explore list/get` | Explore pages of a source; lists the pages when `title` is omitted |
| `venera_search` | `search` | Single-source search; supports `filter` scanning |
| `venera_multi_search` | `multi-search` | Multi-tag fuzzy search; `searchId` pages through results and `resume` continues a search |
| `venera_ranking` | `ranking options/get` | Lists the ranking periods when `option` is omitted |
| `venera_categories` | `categories list` | Category and tag catalog |
| `venera_category_comics` | `categories get` | Comics in a category; supports `filter` scanning |
| `venera_tag_search` | `tags search` | Queries by the source's rule for detail tags; supports `filter` scanning |
| `venera_comic` | `comic get/chapters` | Comic details; `chapters: true` returns the chapter list |
| `venera_comic_pages` | `comic pages` | Number of pages and the image list of a chapter |
| `venera_comic_image` | `comic image` | Returns one comic page as MCP image content, so models with vision can look at it; `maxWidth` makes it smaller |
| `venera_library` | `library/favorites/history list` | Local library, favorites, and reading history |
| `venera_updates` | `updates status` | Follow-update overview |
| `venera_favorite` | `favorites add/remove/move` | Adds, removes, or moves a local favorite (write) |
| `venera_favorite_folder` | `favorites create-folder/delete-folder/rename-folder` | Manages favorite folders (write) |
| `venera_download` | `downloads add --enqueue-only` | Adds to the download queue (write) |
| `venera_downloads` | `downloads list/status/start/stop/resume` | Download queue and managed download session. `list` and `status` accept `offset` and `limit` for paging (the only two actions a read-only token has) |
| `venera_network_favorites` | `network-favorites folders/list` | Favorite folders and favorites on a source website (see [account features](headless_account.en.md)) |
| `venera_network_favorite` | `network-favorites add/remove/create-folder/delete-folder` | Change network favorites (write) |
| `venera_comments` | `comments list` | Comments of a comic or chapter |
| `venera_comment` | `comments send/like/unlike/vote` | Post, like and vote on comments (write) |
| `venera_comic_reaction` | `comic like/unlike/rate` | Like and rate a comic (write) |
| `venera_source_login` | Login page | Creates a one-time web page where the user types a source password, and reports the result (see [Typing the password on a web page](headless_auth.en.md#typing-the-password-on-a-web-page-when-an-ai-asks-to-log-in)) |
| `venera_request` | Query / cancel a request | Queries or cancels an earlier unfinished request |
| `venera_command` | Any command | Submits a CLI command as an `args` array, for features without a dedicated tool. Commands that need a password or key also take `secrets` (a read-only token may only submit query commands) |

For details of the management tools, see [Headless management commands](headless_manage.en.md).

Each tool waits up to about 25 seconds. If it has not finished by then, it returns `state: running` and a `requestId`. Continue with `venera_request`; there is no need to submit again. Errors in results use the format in "Errors and retries" below, with `isError` set to true.

### Logging in and other commands that need a password

For comic source login, prefer `venera_source_login`: the user [types the password on a web page](headless_auth.en.md#typing-the-password-on-a-web-page-when-an-ai-asks-to-log-in) and it never passes through the AI. The `secrets` object below is for callers that already hold the credentials, and for the other commands that need a password.

A command that needs a password or key takes it in a `secrets` object next to `args`, never inside `args`. The `secrets` field of `help <command>` says what each one accepts.

| Command | `secrets` |
|---|---|
| `sources login <sourceKey>` | `{"username":"…","password":"…"}` or `{"cookies":["…"]}` (order given by `cookieFields` in `sources list`) |
| `libraries add <opds\|komga\|kavita> <name> <address>` | `{"apiKey":"…"}` and/or `{"username":"…","password":"…"}`; omit it for a catalog without authentication |
| `notify set` | `{"webhook":"https://…"}`; omit it when only changing events or pausing |

Calling `venera_command` over MCP:

```json
{"args": ["sources", "login", "picacg"], "secrets": {"username": "account", "password": "password"}}
```

`POST /v1/commands` in the HTTP API takes the same body. `secrets` is passed to the worker in memory only, is never written to the request log, and is not part of any result. If the worker restarts before finishing, the request is marked `interrupted` and has to be resubmitted with its `secrets`. A request with `secrets` cannot also carry an `Idempotency-Key`. A password given to an AI client stays in that client's conversation history; to avoid this, use `venera_source_login`, [`/v1/source-auth`](headless_auth.en.md#resident-service-and-api), or the CLI.

## Waiting for results

By default `POST /v1/commands` returns 202 and a request ID immediately, and the client polls. AI clients can add `?wait=seconds` (0–60) to have the gateway wait for them:

```bash
curl -s -H "Authorization: Bearer $(cat /private/api-token)" \
  -H 'Content-Type: application/json' \
  -d '{"args":["search","picacg","全彩"]}' \
  'http://127.0.0.1:8080/v1/commands?wait=25'
```

- If the request finishes within the wait time, the response is 200 with the same body as `GET /v1/requests/<id>`, including `result` and `exitCode`.
- If it is still queued or running, the response is 202 with the current state. Continue waiting with `GET /v1/requests/<id>?wait=25`.

## Safe retries: Idempotency-Key

When the network drops, a client may not know whether its request was accepted. Send an `Idempotency-Key` header with the submission (1–128 visible ASCII characters, such as a UUID). Submitting the same key again returns the existing request and does not run it twice:

```bash
curl -s -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -H 'Idempotency-Key: 3f2c6b1e-download-001' \
  -d '{"args":["downloads","add","picacg","comic-id","--enqueue-only"]}' \
  'http://127.0.0.1:8080/v1/commands?wait=10'
```

If concurrent submissions of `downloads run` are merged into one request, every accepted key points to the original request, and retrying with any of them still finds the record after a restart. Using the same key for a different command returns 409 `idempotency_conflict`. Keys are stored with the request record and stay valid as long as the record is kept (see "result retention" below). A request that has already ended, including one that failed or was canceled, is returned as it is and not run again; use a new key when you are sure you want to run it again. `headless_client.py --request-file` generates and stores a key automatically, so running it again with the same request file continues safely.

## Errors and retries

A failed result contains the following in `result`:

```json
{"status":"error","code":"rate_limited","message":"...","retryable":true,"retryAfterMs":30000}
```

| Field | Meaning |
|---|---|
| `code` | A stable error code |
| `retryable` | Whether retrying unchanged after waiting may succeed |
| `retryAfterMs` | Suggested wait in milliseconds (for source rate limits, busy states, and similar) |

Retryable error codes are `network_error`, `timeout`, `queue_timeout`, `queue_full`, `rate_limited`, `auth_rate_limited`, `interrupted`, `stopping`, `busy`, `worker_unavailable`, `nas_locked` (another device is writing to the NAS; `retryAfterMs` is 60000), and `source_error` whose message indicates a timeout, connection error, or HTTP 429/5xx. For missing resources (404/410), invalid arguments, required login, or Cloudflare verification, `retryable` is false; correct the arguments or ask the user to act first. When a comic source cannot be reached, the `message` of `network_error` names the host and the reason, such as `The source could not be reached (api.example.com: DNS lookup failed).`

When `retryable` is false, handle the common error codes as follows:

| Code | What to do |
|---|---|
| `invalid_arguments` | Correct the arguments |
| `not_found` | Check the ID of the comic, task, or connection |
| `authentication_required`, `authentication_failed` | Log in to the comic source first, or check the account and password |
| `interaction_required` | A person must act, for example log in on a web page or pass a captcha |
| `not_configured` | Configure the feature in the app first, for example WebDAV |
| `service_required` | The command only works through a resident worker |
| `data_unavailable` | A database is locked or storage is full. Resolve it and run again; see [Damaged data and recovery](data_recovery.en.md) |
| `persistence_failed` | The data folder cannot be written, for example because storage is full. Resolve it and submit again |
| `confirmation_required` | Confirm, then submit again with `--yes` |
| `outcome_unknown` | A network favorite, comment, like or rating was sent but its result is unknown; read the current state before sending it again, see [account features](headless_account.en.md#errors-and-retries) |
| `unsupported`, `conflict` | See [account features](headless_account.en.md#errors-and-retries) |
| `result_too_large` | Return fewer items at a time with `--limit` |
| `nas_unlock_required`, `nas_partial` | See [the NAS commands](headless_doc.en.md) |

HTTP status codes and the `Retry-After` header:

| Status | When |
|---|---|
| 400 | Invalid arguments; `blocked_term` when "block queries" is enabled |
| 401 | Wrong token |
| 403 | A write command submitted with a read-only token (`read_only`) |
| 409 | `idempotency_conflict` |
| 429 | The queue is full (`queue_full`), with `Retry-After: 5` |
| 503 | The request could not be saved to the data folder (`persistence_failed`); the worker is unavailable (`Retry-After: 5`); the worker is stopping (`stopping`, `Retry-After: 5`) or its IPC connections are full (`busy`, `Retry-After: 2`); `overloaded` when the gateway is handling more than 32 connections (`Retry-After: 1`) |

If the worker has accepted a command but the gateway loses its connection to the worker while waiting for the result, the response is still 202 with the request `id`. In that case, query it with `GET /v1/requests/<id>` (`venera_request` in MCP) instead of submitting again.

## Comic source request throttling

All comic source reads (searches, rankings, categories, details, scans) are queued per source inside the worker:

- Requests to one comic source are sent one at a time, with at least the "Request interval" setting between them (0.3 seconds by default; change it under "Settings → Explore → Multi-tag search and tag filter"; Headless reads the same setting). Different sources do not affect each other.
- A request canceled while queued or cooling down never starts. When an underlying request times out and has still not ended, that source temporarily reports busy, and you can retry once the original request ends. If it has not ended after 3 minutes, the busy state is cleared automatically. Other sources keep running.
- After HTTP 429 or a "too many requests" message, the source enters a cooldown that starts at 5 seconds, doubles with consecutive rate limits, and is capped at 2 minutes. If the source sends `Retry-After`, that value is used. Requests during the cooldown wait automatically, and return `rate_limited` with `retryAfterMs` if they would exceed the limit for a single read.
- Connection errors and 5xx are retried twice with backoff. Timeouts are not retried (the original request may still be in progress, and a retry would duplicate it) and return a retryable error directly. 404, invalid arguments, expired logins, and Cloudflare verification are not retried.
- `data.sources` in `GET /v1/status` lists the queue length, request count, error count, rate-limit count, latest error, and remaining cooldown of each source, which helps you judge whether to slow down.

Bulk scans in the graphical interface (multi-tag search, and filtering on tag and category pages) use the same throttling and cooldown on every platform.

## Concurrency, merging, and result retention

- At most 4 queries run at the same time. "Heavy" queries such as multi-tag searches and filter scans take at most 2 of those slots, so a few long scans cannot occupy all of them. Adjust this with `VENERA_QUERY_SLOTS` and `VENERA_HEAVY_QUERY_SLOTS` (1–16) in the worker's environment.
- When a read-only query (search, ranking, category, tag, detail, or chapter) with the same arguments is submitted through the API while an identical one is still queued or running, the same request is returned and the comic source is not requested again. Requests with an `Idempotency-Key` are not merged and always get their own record, so that retrying with the same key finds it. `--timeout` and `--queue-timeout` do not affect whether queries count as identical. Clients sharing a request get the same ID, and if one of them cancels it, the others also see `cancelled` and can simply submit again (a request that is stopping no longer takes part in merging). To stay independent, give each its own `Idempotency-Key`. A read-only token can cancel only read-only requests that it alone submitted; other clients' requests and requests shared by several tokens return `403 read_only` (after a gateway restart ownership is no longer known, so earlier requests are refused too). `mcp_server.py --read-only` can cancel only requests submitted by that process. Read-write tokens are not restricted this way. Finished queries are not reused by default, and submitting again always fetches the latest data. If you want repeated queries within a short time to use the last result, set `VENERA_RESULT_CACHE_SECONDS` (0–600 seconds, default 0) in the worker's environment.
- Results of requests submitted through the API are kept for 15 minutes (up to 1000). In addition, the most recent 100 finished records are kept for API and for internal requests. Query results are stored in memory only and not written to the request log. After a worker restart these records are marked `resultExpired: true` and keep their original exit code; query again if needed.
- Job records keep all queued or running jobs and the most recent 200 finished jobs.

## Long scans: time budget and resuming

Multi-tag searches and scans with `--filter` may need to read many pages. By default they run for at most 6 minutes and have their own time budget, `--scan-budget` (seconds, default 240, 1–3600). When the budget is used up, they stop and return what they have found instead of failing with an overall timeout.

- `multi-search` returns `searchId` and `complete`. When the budget is used up, `complete` is false and `stopReason` is `budget`; continue with `--resume <searchId>`. If the search is already complete, `--resume` makes each query read another `--pages` pages (up to 50 in total). `--search-id <searchId> --offset N` pages through existing results without contacting the comic sources again. Searches are kept in the worker's memory for 30 minutes, up to 20 of them; after that they return `search_expired`.
- `search`, `categories get`, and `tags search` with `--filter` enter scan mode when you pass `--scan-pages N` (1–100), `--limit N`, or `--start auto|input`. They read source pages continuously until there are enough results, the page count is reached, the source ends, or the budget is used up. To continue on a page-numbered source, pass both `filter.nextPage` and `filter.nextOffset` as `page` and `offset`. On a cursor-based source, pass `filter.nextCursor` unchanged as `cursor`. The number of full matches never exceeds `limit`. See the [scanning examples](multi_tag_search.en.md#scanning-multiple-pages).

For the detailed fields, see [Multi-tag fuzzy search](multi_tag_search.en.md#headless-usage).

## Looking up command help

`help <command>` returns the arguments and options of one command (type, range, and purpose), which suits an AI looking things up by itself:

```bash
./venera_netmatic --headless --json help multi-search
./venera_netmatic --headless --json help categories get
```

Submitting `{"args":["help","search"]}` through the API does the same. `help` without arguments lists all commands with a short description. If you pass an unsupported option, the error message lists the options that the command accepts.

## Output rules (optional, all off by default)

To hide some content from a particular AI client, you can enable output rules for that client only. They apply only to results that pass through the gateway. The app, the CLI when run directly, and the database still use the original data.

| Key (configuration file) | Environment variable (default client) | Effect |
|---|---|---|
| `hideTags` | `VENERA_AI_HIDE_TAGS` | Main switch. The list-based rules below take effect only when this is true and a list is not empty |
| `hiddenTags` | `VENERA_AI_HIDDEN_TAGS` | List of full tags, a JSON array of strings; supports `group:tag` |
| `hiddenTagFragments` | `VENERA_AI_HIDDEN_TAG_FRAGMENTS` | List of tag fragments; a tag containing a fragment matches |
| `filterAllFields` | `VENERA_AI_FILTER_ALL_FIELDS` | Besides removing matches from `tags`, also replaces matching words in titles, descriptions, category catalogs, filter terms, and other text with `[hidden]`. IDs, covers, and URLs are unchanged |
| `excludeMatchingComics` | `VENERA_AI_EXCLUDE_MATCHING` | Removes comics whose tags or title match. Lists also return `hiddenCount`, and `comic get` returns only `{comicId, sourceKey, hidden: true}` |
| `blockMatchingQueries` | `VENERA_AI_BLOCK_QUERIES` | Rejects requests whose query or `--filter` contains a listed word, returning 400 `blocked_term` |
| `comicFields` | `VENERA_AI_COMIC_FIELDS` | Field allowlist, such as `["title","tags"]`. Comics keep only these fields and identifiers such as `id` and `sourceKey`. Does not depend on the lists |
| `readOnly` | `VENERA_AI_READ_ONLY` | Read-only token; see below. Does not depend on the lists |

Matching ignores case, full-width/half-width differences, and leading and trailing spaces. List Simplified and Traditional Chinese forms separately. Switches accept `true/false/1/0`.

### Read-only tokens

A token with `readOnly` set to true can submit only query commands (search, details, library, queue status, jobs, NAS and scheduled task lists, and so on). Write commands return 403 `read_only`, and the token cannot cancel write requests either. MCP `tools/list` lists the read-only tools, with `venera_downloads` limited to `list` and `status` and `venera_command` limited to query commands; `help` lists only those commands too. This suits AI clients you do not fully trust.

### Different rules for different clients

Use a configuration file to assign different rule profiles to several tokens. Copy `ai-profiles.example.json` to a file of your own:

```json
{
  "profiles": {
    "default": {},
    "strict": {
      "hideTags": true,
      "hiddenTags": ["example tag"],
      "hiddenTagFragments": ["example fragment"],
      "excludeMatchingComics": true,
      "readOnly": true
    }
  },
  "tokens": [
    {"tokenFile": "/absolute/path/strict-token", "profile": "strict"}
  ]
}
```

- The main token given by `--token-file` uses the `default` profile. If the configuration file has no `default`, the rules set by environment variables and command-line arguments are used.
- Each entry in `tokens` is another token file and its profile. Without `profile`, `default` is used.
- Pass `--config-file /absolute/path/ai-profiles.json` when starting the gateway, or set the environment variable `VENERA_AI_CONFIG_FILE`.
- Changes to the configuration file or token files take effect automatically (within 1 second). You can also send `SIGHUP` to the gateway to reread them at once. No restart is needed. If the new configuration has an error, the last valid one stays in use.

For using a configuration file in Docker, see [Docker and the headless service](docker_headless.en.md#ai-output-rules).

## Suggested system prompt for the AI

Put the following in the AI client's system prompt or project instructions to help the model use the tools correctly:

```text
You can query comic sources and the local library through the venera tools.
- Tags in search results are only the source website's classification labels and do not
  represent what the content actually is. List results faithfully according to the
  user's criteria and let the user judge. Do not omit or comment on them yourself.
- Results omit descriptions by default. When the user needs one, request the details of
  that specific comic with withDescription set.
- When a tool returns state running, continue with venera_request and the returned id.
  Do not submit the request again.
- When an error has retryable true, wait for retryAfterMs and retry. When it is false,
  tell the user the reason.
- When multi_search returns complete false, you can continue with resume. Use searchId
  and offset to page through results.
- Confirm with the user before write operations such as downloads, favorites, or installing
  comic sources.
- To look at a page, call venera_comic_image. Get the page count with venera_comic_pages
  first, read only the pages you need, and use maxWidth to make them smaller if necessary.
```

## Platform support

| Platform | Support |
|---|---|
| Linux | Worker (Unix socket or TCP), gateway, and MCP are all available. Without a desktop environment, use Docker |
| macOS | Same as Linux. The executable is in `.app/Contents/MacOS/`, and the scripts are in `headless/` of the archive |
| Windows | The worker uses `tcp://127.0.0.1:PORT` with an IPC key. The gateway and MCP scripts are in `headless\` |
| Docker | Compose includes the worker and gateway; see [Docker and the headless service](docker_headless.en.md) |
| Android, iOS | There is no command line or background service, so they cannot act as a headless worker. Run the worker on a computer or NAS. Request throttling and cooldown also apply to multi-tag search and tag filtering on phones |
