# Headless comic source login

[简体中文](headless_auth.md) | **English**

Account operations are performed by the Flutter worker that holds the data directory lock. AI clients and the API gateway do not read or write account files directly. The commands and endpoints below are implemented. Password and Cookie login depend on what the source provides, and WebView or captcha interaction returns `interaction_required`.

## Preparing and choosing a source

Put trusted comic source `.js` files in `<data-dir>/comic_source/`. When using the resident service, start or restart the worker after adding a script. Using picacg for the first time requires only the script; you do not need to log in through the GUI beforehand. Installing a script means executing it. The API does not accept script uploads, read arbitrary credential files, or run arbitrary JavaScript.

The standalone CLI examples below run from the `bundle/` directory of the Linux release package. For program paths on macOS and Windows, see [Headless CLI](headless_doc.en.md). If a worker already occupies the data directory, use the [resident service and API](#resident-service-and-api) for account operations.

```bash
./venera_netmatic --headless --json --data-dir /private/profile sources list
./venera_netmatic --headless --json --data-dir /private/profile sources status picacg
```

`sourceKey` in each search, detail, or download command selects the comic source; there is no shared "current source". The `account` object in `sources list` gives the login methods, the order of Cookie fields, whether remote verification is supported, and the local session state. It does not return user names, passwords, Cookies, or tokens.

## First login

The password credential format is `{"username":"account","password":"password"}`. The Cookie format is `{"cookies":["value1","value2"]}`, in the order given by `cookieFields`. Passwords are not accepted as command-line arguments.

Use a private JSON file with mode `0600` or `0400`:

```bash
./venera_netmatic --headless --json --data-dir /private/profile \
  sources login picacg --credentials-file /private/picacg-login.json
```

You can also pass JSON on standard input with `--credentials-stdin`; it is submitted at EOF. The following example reads the password without echoing it, so it does not end up in shell history or process arguments:

```python
import getpass, json, subprocess

credentials = {"username": input("Account: "), "password": getpass.getpass("Password: ")}
subprocess.run([
    "/absolute/path/to/venera_netmatic", "--headless", "--json",
    "--data-dir", "/private/profile", "sources", "login", "picacg",
    "--credentials-stdin",
], input=json.dumps(credentials), text=True, check=True)
```

On macOS the executable is at `Contents/MacOS/Venera Netmatic` in the app bundle. For sandboxed builds, the configuration and credential file must be somewhere the app container can access.

After a picacg login, the new token is verified automatically through an authenticated endpoint. Other sources that provide `account.validateSession()` are also verified automatically. Sources that do not provide it return `unverified`, which means the login function succeeded but there has been no independent remote verification.

## Failure, logout, switching accounts, and retrying

```bash
# Query the local state without a remote login
./venera_netmatic --headless --json --data-dir /private/profile sources status picacg
# Verify the current session only, without automatic renewal
./venera_netmatic --headless --json --data-dir /private/profile sources verify picacg
# Authenticate again with the saved account and password
./venera_netmatic --headless --json --data-dir /private/profile sources reauth picacg
# Logging out can be repeated
./venera_netmatic --headless --json --data-dir /private/profile sources logout picacg
# Switch accounts: clear the old identity first, then try the new account
./venera_netmatic --headless --json --data-dir /private/profile \
  sources login picacg --replace --credentials-file /private/other-account.json
```

Always use the same `--data-dir` for one deployment. If an account already exists, logging in without `--replace` returns `already_logged_in` and keeps the old session. With `--replace`, a login after logout, or an ordinary retry after a failure, once a new login request has started, a failure leaves the source logged out and does not restore the old account. Invalid credential format or permissions, an unsupported login method, or cancellation while waiting to run does not clear the original account.

Logging out deletes the source's account, token, other private session data, and Cookies recorded as belonging to it, clears the network cache, and keeps the source's settings. Comic files, the local library, favorites, reading history, NAS configuration, and the task database are not affected. Cookie ownership is recorded and persisted when a source uses the network and Cookie APIs. Cookies in an old GUI configuration that this worker has never used still rely on the source's own logout hook for cleanup.

| State / error code | What the caller should do |
|---|---|
| `logged_out` | Submit new credentials |
| `unverified` | There is a local account; call verify if `canVerify` is true |
| `authenticated` | The most recent login, verification, or renewal succeeded. The state includes the last verification time and does not guarantee that future requests will work |
| `expired` / `authentication_required` | Use reauth. If there is no reusable password, submit a login again, or log out and switch accounts |
| `authentication_failed` | Do not retry automatically in a loop. Check the credentials, then log in again or switch accounts |
| `credentials_required` | Submit credentials through a private input. A Cookie session cannot be renewed with password reauth |
| `invalid_credentials` / `insecure_credentials` | Fix the JSON, field order, size, or file permissions |
| `already_logged_in` | Log out explicitly, or use login --replace |
| `network_error` / `auth_rate_limited` | Check the connection or wait, then retry explicitly. Do not keep trying passwords in the background |
| `auth_invalid_response` | Check the source's API address, the proxy, and script compatibility |
| `interaction_required` | Complete the manual interaction in the GUI, then import the session |
| `source_cleanup_failed` | Local credentials have been cleared, but the script's logout hook failed. Restart the worker and try again |
| `cleanup_required` | This worker has blocked further use of a source whose cleanup failed. Fix the problem and restart |
| `timeout` / `cancelled` / `queue_timeout` | Query the state, then decide whether to retry. A queue timeout means the login never ran |
| `interrupted` | The worker restarted. Query the state and submit again; account operations are never replayed automatically |
| `persistence_failed` | Stop the worker, fix the storage or permissions, check the account file, and then start again |

Login and logout go through the exclusive write queue, so an account is never switched in the middle of a download transfer. A login waits in the queue for at most 30 seconds by default; service requests can override this with `--queue-timeout`. Execution is limited to 60 seconds by default and supports `--timeout`. Cancellation and timeouts are cooperative: an account script or network request that has started finishes first, then the staged token is cleaned up, and finally the queue slot is released. Source network requests keep a 15-second transfer limit. Third-party JS that never ends cannot be killed safely and requires restarting the worker.

The underlying JS Promise of a search that timed out may also still be running. A new account operation waits for these calls to end, so that automatic renewal of the old account cannot overwrite the new one afterwards.

## picacg renewal compatibility

Headless provides an in-source transport adapter for picacg. When the API returns 401, concurrent logins are merged into one and the request is retried once with the new token. If another request has already replaced the token, the latest token is used directly. Searches, details, chapters, and other calls therefore share one renewal flow, which avoids the problem of older detail scripts still throwing the old 401 after a successful login. If logging in again is rejected, the state becomes `expired` and waits for an explicit action, so that frequent queries do not keep trying a wrong password. The adapter applies only to the API address configured by that source and does not modify the source script on disk.

## Resident service and API

When the worker is running, use the API instead of starting another CLI that competes for the data directory.

```http
POST /v1/source-auth
Authorization: Bearer <API key>
Content-Type: application/json

{"sourceKey":"picacg","action":"login","credentials":{"username":"account","password":"password"},"replace":false,"timeout":60,"queueTimeout":30}
```

It returns HTTP 202 and a request ID. Wait for the result with `GET /v1/requests/<id>`, or cancel with `POST /v1/requests/<id>/cancel`. `action` can be `status`, `login`, `logout`, `verify`, or `reauth`. Only login may carry credentials/replace. Other actions need only sourceKey/action and optional time limits.

Status, logout, verify, and reauth commands can be submitted through the ordinary `/v1/commands`. Login must use the dedicated endpoint, and a command request cannot read a credential file on the worker's machine. The API gateway forwards credentials in memory only, and the worker's request log records only the command, source, and time limits. Queued credentials are released on cancellation, expiry, completion, or shutdown. After a restart, unfinished account operations are marked `interrupted` and must be submitted again explicitly.

To support automatic re-login by sources, account passwords and tokens are still stored in the worker's source data files, and Cookies in SQLite in the configuration directory, all in plaintext with mode `0600`. The source directory has mode `0700`, and writes atomically replace the file through a temporary file. The entire configuration directory and its backups should be accessible only to the deployment account, and must not be put into Git, images, or ordinary task logs, or given to an AI. Give the API key only to trusted clients, and use TLS for remote connections.

## Verification

```bash
python3 tool/headless_auth_smoke.py --executable /absolute/path/to/venera_netmatic --profile-root /private/test-root
docker run --rm venera-headless-worker:local --auth-self-test
```

These automated scripts use an isolated configuration, a fake account, and a loopback mock API. They cover the first login, failure and retry when switching accounts, verification, merged renewals, logout, cancellation, timeouts, worker crashes, and output redaction. `--picacg-script /path/to/picacg.js` runs the verification with a real source script against the mock API; it does not read the script's `.data`. The scripts do not connect to a real server. Testing against a real server needs a separate isolated configuration.

CLI/API integration testing has been completed on macOS with an isolated configuration and a real picacg account and service. Login, search pagination and sorting, daily/weekly/monthly rankings, the category catalog and category pagination, search/category targets of detail tags, the chapter list, automatic re-login after a forced token expiry, logout, logging in again, and explicit reauth all passed. After logout, search, ranking, and category requests returned `authentication_required`, and the local state stayed `logged_out` after a restart. The test configuration has been cleared. This result does not mean that other sources, captchas, or account risk-control branches have been tested for real.
