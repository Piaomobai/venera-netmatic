# Headless settings commands

[简体中文](headless_settings.md) | **English**

View and change NAS connections, WebDAV sync, app settings, and comic source settings through Headless. The commands work the same in the one-shot CLI (`--headless`) on Linux, macOS and Windows, the resident worker (`service serve`), the HTTP gateway, MCP, and Docker, and write the same data the app uses. On Android and iOS, use the app's settings screens.

See [Headless CLI](headless_doc.en.md) for the command format, output, and exit codes. The examples below omit the executable prefix.

## Commands

| Command | Read/write | Description |
|---|---|---|
| `nas list` | read | All NAS connections |
| `nas get <connectionId>` | read | One NAS connection |
| `nas add <type> <name> <host>` | write | Add a NAS; type is `webdav`, `ftp`, `ftps`, or `smb` |
| `nas update <connectionId>` | write | Change a connection; omitted fields stay |
| `nas default <connectionId>` | write | Make it the default NAS |
| `nas remove <connectionId> --yes` | write | Forget the connection and its password; files on the NAS stay |
| `webdav get` | read | WebDAV sync configuration |
| `webdav set [url]` | write | Configure WebDAV sync |
| `webdav test` | write | Connect to the configured server and count its backups |
| `webdav clear --yes` | write | Forget the server; its backups stay |
| `settings list` | read | Changeable settings and their values; `--query` filters by name or description |
| `settings get <key>` | read | One setting |
| `settings set <key> <value>` | write | Change a setting |
| `settings reset <key>` | write | Return to the default |

`help <command>` describes the arguments and options of each command.

## Accounts and passwords

User names and passwords are write-only. Results report `hasUsername` and `hasPassword`.

- One-shot CLI: `--credentials-file` (a JSON file with mode `0600` or `0400`) or `--credentials-stdin`.
- HTTP API: a `secrets` object next to `args`.
- MCP: the `secrets` argument of `venera_command`.

The JSON is `{"username":"...","password":"..."}`, and either field may be left out. `secrets` are not written to the request journal, and a request with `secrets` cannot use an `Idempotency-Key`.

```bash
# One-shot CLI
printf '{"username":"me","password":"secret"}' |
  ./venera_netmatic --headless --json nas add smb Home 192.168.1.2 --share comics --credentials-stdin

# HTTP API
curl -sS -X POST 'http://127.0.0.1:8080/v1/commands?wait=30' \
  -H "Authorization: Bearer $(cat /private/api-token)" \
  -d '{"args":["nas","add","smb","Home","192.168.1.2","--share","comics"],
       "secrets":{"username":"me","password":"secret"}}'
```

## NAS

| Option | Description |
|---|---|
| `--port N` | Port; `0` means the protocol's usual port |
| `--path DIR` | Library folder on the NAS, default `Venera` |
| `--share NAME` | SMB share (required for SMB) |
| `--domain NAME` | SMB domain |
| `--smb-encryption true\|false` | SMB encryption, on by default |
| `--default` | Make this the default NAS |
| `--test` | Save only if the server can be reached |

`nas update` also accepts `--name`, `--protocol`, and `--host`. A WebDAV `host` is a full address such as `https://dav.example.com:5006/dav`. The first connection added becomes the default.

Changing the protocol, address, or port requires the password again, so a saved password is only sent to the original server.

```bash
nas add webdav Away https://dav.example.com/dav --test --credentials-file /private/nas.json
nas update nas-id --path Comics
nas default nas-id
nas remove nas-id --yes
```

## WebDAV sync

```bash
webdav set https://dav.example.com/venera --credentials-file /private/webdav.json --test
webdav set --auto-sync true --disable-sync-fields 'proxy, language'
webdav up
webdav get
webdav clear --yes
```

- `--auto-sync` controls whether the app window sharing this data directory syncs automatically. Headless transfers only on `webdav up` or `webdav down`. Auto sync is off after the address or user name changes; turn it on with `--auto-sync true`.
- `--disable-sync-fields` is a comma-separated list of settings that keep their local values during sync.
- Changing the address requires the password again.

See [Multi-device sync and recovery](webdav_sync.en.md) for the order of uploads and downloads when setting up several devices.

## App settings

For `settings set`, write switches as `true`/`false`, numbers as they are, and lists and objects as JSON.

```bash
settings list --query proxy
settings set proxy socks5h://127.0.0.1:1080
settings set downloadThreads 8
settings set searchSources '["picacg","nhentai"]'
settings set dnsOverrides '{"example.com":"1.2.3.4"}'
settings set enableDnsOverrides true
settings reset downloadThreads
```

A result with `scope` `headless` is used by Headless itself; `app` only affects the app window sharing this data directory.

| Setting | Scope | Value |
|---|---|---|
| `proxy` | headless | `system`, `direct`, or `host:port`, optionally with `http://`, `socks5h://`, and so on |
| `sni`, `ignoreBadCertificate`, `enableDnsOverrides` | headless | switch |
| `dnsOverrides` | headless | object mapping host names to IP addresses |
| `downloadThreads` | headless | 1–16 |
| `cacheSize` | headless | image cache limit (MB) |
| `sourceRequestInterval` | headless | interval between bulk requests to one source, 0–10000 ms |
| `comicSourceListUrl` | headless | comic source list URL |
| `searchSources` | headless | sources used by multi-search; an empty list means all |
| `multiTagSearchFuzzy`, `multiTagSearchSynonyms`, `multiTagSearchMaxQueries`, `multiTagSearchPages`, `multiTagStartStrategy` | headless | multi-tag search |
| `language` | headless | `system`, `zh-CN`, `zh-TW`, `en-US` |
| `followUpdatesFolder` | headless | favorite folder checked for updates; an empty string turns it off |
| `newFavoriteAddTo` | headless | `start`, `end` |
| `moveFavoriteAfterRead`, `autoAddLanguageFilter`, `blockedWords`, `blockedCommentWords`, `checkUpdateOnStart` | app | see `settings get` |
| `multiTagPreviewPages`, `tagFilterStartStrategy`, `tagFilterScanPages`, `tagFilterShowPartial` | app | tag filtering |

Reader and display settings are changed in the app. Task notifications use the `notify` commands, and remote libraries use the `libraries` commands.

On Linux (Docker included) `system` means a direct connection: neither the desktop proxy settings nor environment variables such as `HTTPS_PROXY` are read. To use a proxy, run `settings set proxy host:port`.

For a proxy that needs an account, leave it out of the address and send `username` and `password` as `secrets` (`--credentials-stdin` in the one-shot CLI). Results hide the account and mark it with `hasCredentials`. NAS, WebDAV, and comic source list addresses cannot carry an account or a `?` query either.

```bash
printf '{"username":"me","password":"secret"}' |
  ./venera_netmatic --headless --json settings set proxy socks5h://10.0.0.1:1080 --credentials-stdin
```

## Comic source settings

Add `--source <sourceKey>` to read and write a comic source's own settings, such as its route, image quality, or domain:

```bash
settings list --source picacg
settings set imageQuality original --source picacg
settings reset imageQuality --source picacg
```

Names and values are defined by each source; use what `settings list --source` returns. The values of a drop-down are in `choices`. Buttons on a source's settings page are used in the app.
