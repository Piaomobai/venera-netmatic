# Headless 设置命令

**简体中文** | [English](headless_settings.en.md)

用 Headless 查看和修改 NAS 连接、WebDAV 同步、App 设置和漫画源设置。这些命令在 Linux、macOS、Windows 的单次 CLI（`--headless`）、常驻 worker（`service serve`）、HTTP 网关、MCP 以及 Docker 中用法一致，写入的是 App 使用的同一份数据。Android、iOS 在 App 界面中设置。

命令格式、输出结构和退出码见 [Headless CLI](headless_doc.md)。下面的示例省略可执行文件前缀。

## 命令一览

| 命令 | 读/写 | 说明 |
|---|---|---|
| `nas list` | 读 | 全部 NAS 连接 |
| `nas get <connectionId>` | 读 | 一个 NAS 连接 |
| `nas add <type> <name> <host>` | 写 | 添加 NAS，type 为 `webdav`、`ftp`、`ftps` 或 `smb` |
| `nas update <connectionId>` | 写 | 修改连接，没有给出的项目保持原值 |
| `nas default <connectionId>` | 写 | 设为默认 NAS |
| `nas remove <connectionId> --yes` | 写 | 删除连接和保存的密码，NAS 上的文件保留 |
| `webdav get` | 读 | WebDAV 同步设置 |
| `webdav set [url]` | 写 | 设置 WebDAV 同步 |
| `webdav test` | 写 | 连接已设置的 WebDAV，返回备份数量 |
| `webdav clear --yes` | 写 | 删除 WebDAV 设置，服务器上的备份保留 |
| `settings list` | 读 | 可修改的设置及当前值；`--query` 按名称或说明过滤 |
| `settings get <key>` | 读 | 一项设置 |
| `settings set <key> <value>` | 写 | 修改一项设置 |
| `settings reset <key>` | 写 | 恢复默认值 |

`help <命令>` 返回每个命令的参数和选项。

## 账号和密码

用户名和密码只能写入。查询结果用 `hasUsername`、`hasPassword` 表示是否已保存。

- 单次 CLI：用 `--credentials-file`（权限 `0600` 或 `0400` 的 JSON 文件）或 `--credentials-stdin`。
- HTTP API：和 `args` 并列放一个 `secrets` 对象。
- MCP：使用 `venera_command` 的 `secrets` 参数。

JSON 内容为 `{"username":"...","password":"..."}`，可以只给其中一项。`secrets` 不写入请求记录；带 `secrets` 的请求不能同时使用 `Idempotency-Key`。

```bash
# 单次 CLI
printf '{"username":"me","password":"secret"}' |
  ./venera_netmatic --headless --json nas add smb 家里 192.168.1.2 --share comics --credentials-stdin

# HTTP API
curl -sS -X POST 'http://127.0.0.1:8080/v1/commands?wait=30' \
  -H "Authorization: Bearer $(cat /private/api-token)" \
  -d '{"args":["nas","add","smb","家里","192.168.1.2","--share","comics"],
       "secrets":{"username":"me","password":"secret"}}'
```

## NAS

| 选项 | 说明 |
|---|---|
| `--port N` | 端口；`0` 表示协议默认端口 |
| `--path DIR` | 书库在 NAS 上的目录，默认 `Venera` |
| `--share NAME` | SMB 共享名（SMB 必填） |
| `--domain NAME` | SMB 域 |
| `--smb-encryption true\|false` | SMB 加密，默认开启 |
| `--default` | 设为默认 NAS |
| `--test` | 连接成功才保存 |

`nas update` 还接受 `--name`、`--protocol`、`--host`。WebDAV 的 `host` 写完整地址，例如 `https://dav.example.com:5006/dav`。第一个添加的连接自动成为默认连接。

修改协议、地址或端口时，需要重新提供密码，保存的密码只发给原来的服务器。

```bash
nas add webdav 外出 https://dav.example.com/dav --test --credentials-file /private/nas.json
nas update nas-id --path 漫画
nas default nas-id
nas remove nas-id --yes
```

## WebDAV 同步

```bash
webdav set https://dav.example.com/venera --credentials-file /private/webdav.json --test
webdav set --auto-sync true --disable-sync-fields 'proxy, language'
webdav up
webdav get
webdav clear --yes
```

- `--auto-sync` 控制同一数据目录的 App 界面是否自动同步；Headless 只在执行 `webdav up`、`webdav down` 时传输。更换地址或用户名后自动同步为关闭，需要时用 `--auto-sync true` 打开。
- `--disable-sync-fields` 是逗号分隔的设置名，同步时保留本机的值。
- 更换地址时需要重新提供密码。

首次在多台设备上使用时的上传、下载顺序见[多设备同步与故障恢复](webdav_sync.md)。

## App 设置

`settings set` 的值：开关用 `true`/`false`，数字直接写，列表和对象用 JSON。

```bash
settings list --query proxy
settings set proxy socks5h://127.0.0.1:1080
settings set downloadThreads 8
settings set searchSources '["picacg","nhentai"]'
settings set dnsOverrides '{"example.com":"1.2.3.4"}'
settings set enableDnsOverrides true
settings reset downloadThreads
```

结果中的 `scope` 为 `headless` 时，Headless 自己使用这项设置；为 `app` 时，只影响同一数据目录的 App 界面。

| 设置 | scope | 值 |
|---|---|---|
| `proxy` | headless | `system`、`direct` 或 `host:port`，可带 `http://`、`socks5h://` 等前缀 |
| `sni`、`ignoreBadCertificate`、`enableDnsOverrides` | headless | 开关 |
| `dnsOverrides` | headless | 域名到 IP 的对象 |
| `downloadThreads` | headless | 1–16 |
| `cacheSize` | headless | 图片缓存上限（MB） |
| `sourceRequestInterval` | headless | 批量请求同一漫画源的间隔，0–10000 毫秒 |
| `comicSourceListUrl` | headless | 漫画源列表地址 |
| `searchSources` | headless | 多源搜索使用的漫画源，空列表表示全部 |
| `multiTagSearchFuzzy`、`multiTagSearchSynonyms`、`multiTagSearchMaxQueries`、`multiTagSearchPages`、`multiTagStartStrategy` | headless | 多标签搜索 |
| `language` | headless | `system`、`zh-CN`、`zh-TW`、`en-US` |
| `followUpdatesFolder` | headless | 追更收藏夹，空字符串关闭 |
| `newFavoriteAddTo` | headless | `start`、`end` |
| `moveFavoriteAfterRead`、`autoAddLanguageFilter`、`blockedWords`、`blockedCommentWords`、`checkUpdateOnStart` | app | 见 `settings get` |
| `multiTagPreviewPages`、`tagFilterStartStrategy`、`tagFilterScanPages`、`tagFilterShowPartial` | app | 标签筛选 |

阅读器和界面显示的设置在 App 中调整。任务结果推送用 `notify` 命令，远程书库用 `libraries` 命令。

Linux（含 Docker）上 `system` 等同直连，不读取系统代理设置或 `HTTPS_PROXY` 等环境变量；需要代理时请用 `settings set proxy host:port`。

需要账号的代理：地址里不写账号，用 `secrets`（单次 CLI 用 `--credentials-stdin`）提供 `username` 和 `password`。查询结果隐藏账号，并以 `hasCredentials` 标出。NAS、WebDAV 和漫画源列表的地址同样不能带账号或 `?` 参数。

```bash
printf '{"username":"me","password":"secret"}' |
  ./venera_netmatic --headless --json settings set proxy socks5h://10.0.0.1:1080 --credentials-stdin
```

## 漫画源设置

加上 `--source <sourceKey>` 读写某个漫画源自己的设置，例如线路、画质或域名：

```bash
settings list --source picacg
settings set imageQuality original --source picacg
settings reset imageQuality --source picacg
```

可用的名称和取值由漫画源决定，以 `settings list --source` 返回的内容为准；下拉项的可选值在 `choices` 中。漫画源设置页上的按钮类项目在 App 中操作。
