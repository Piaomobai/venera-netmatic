# AI 接入 Headless

**简体中文** | [English](headless_ai.en.md)

本文说明如何让 AI 助手（Claude、ChatGPT、本地模型等）通过 Headless 查询漫画源、书库和下载队列，包括 MCP 接入、等待与重试、请求节流，以及可选的输出规则。命令本身的用法见 [Headless CLI](headless_doc.md)，部署见 [Docker 与 Headless 服务](docker_headless.md)。

## 基本行为

- 网关默认原样返回 worker 的结果。
- [输出规则](#输出规则可选默认全部关闭)默认关闭，启用后只影响该客户端收到的数据。
- AI、脚本和定时任务共用同一个 worker 和命令队列，不需要为 AI 另开进程。

## 接入方式

```mermaid
flowchart LR
    C1[支持 MCP 的客户端] -->|stdio| M[mcp_server.py]
    C2[支持远程 MCP 的客户端] -->|POST /mcp| API
    C3[脚本 / 函数调用] -->|POST /v1/commands| API[HTTP 网关 api_server.py]
    M --> API
    API -->|Unix socket 或本机 TCP| W[worker service serve]
```

| 方式 | 适用场景 |
|---|---|
| MCP（stdio） | Claude Desktop、Claude Code、Cursor 等在本机启动 MCP 服务的客户端 |
| MCP（Streamable HTTP，`/mcp`） | 支持远程 MCP 地址的客户端 |
| HTTP API（`/v1/commands`） | 自写脚本、函数调用（function calling）、其他自动化工具 |

三种方式都经过同一个网关，因此 token、只读限制和输出规则对它们同样生效。

### 第一步：启动 worker 和网关

Linux / macOS 使用 Unix socket：

```bash
# Linux：发布包 bundle/ 目录
mkdir -p -m 700 "$XDG_RUNTIME_DIR/venera"   # 或 ~/.venera-ipc 等只有自己可写的目录
./venera_netmatic --headless --json service serve --socket "$XDG_RUNTIME_DIR/venera/worker.sock"

# 另一个终端，在 bundle/headless/ 目录
python3 ./api_server.py --socket "$XDG_RUNTIME_DIR/venera/worker.sock" \
  --token-file /private/api-token --host 127.0.0.1 --port 8080
```

socket 不经过 API token，能连上它的本机用户就能直接向 worker 下命令，因此：

- socket 所在目录不存在时，worker 以 `0700` 权限创建；socket 文件权限为 `0600`，只有启动 worker 的用户（及 root）可以连接。
- 目录已存在但同组或其他用户可写（例如别人先建好的 `/tmp/venera`）时，worker 拒绝启动并返回 `invalid_arguments`，以免被替换 socket、截获登录信息。`/tmp` 本身这类带粘滞位的系统临时目录允许使用，但仍建议用私有目录。
- 网关必须以同一用户运行（Docker 中两个容器都是 UID 10001）。

macOS 版运行在 App 沙盒中，不能在 `/tmp` 下创建 socket（报 `Operation not permitted`）。请把 socket 放在 App 的容器目录内，路径总长不超过 104 个字符：

```bash
SOCK="$HOME/Library/Containers/com.piaomobai.veneranetmatic/Data/tmp/w.sock"
"/Applications/Venera Netmatic.app/Contents/MacOS/Venera Netmatic" \
  --headless --json service serve --socket "$SOCK"

# 另一个终端，在解压目录的 headless/ 中
python3 ./api_server.py --socket "$SOCK" \
  --token-file /private/api-token --host 127.0.0.1 --port 8080
```

Windows 没有可用的 Unix socket，worker 改为监听本机 TCP，并用 IPC 密钥文件保护：

```powershell
# 解压目录
.\venera-netmatic.exe --headless --json service serve `
  --socket tcp://127.0.0.1:8765 --ipc-token-file C:\private\ipc-token

# 另一个终端，在 headless\ 目录
python .\api_server.py --socket tcp://127.0.0.1:8765 `
  --ipc-token-file C:\private\ipc-token `
  --token-file C:\private\api-token --host 127.0.0.1 --port 8080
```

- TCP 只接受回环地址（`127.0.0.1`、`[::1]`、`localhost`），不能监听局域网。
- IPC 密钥文件不存在时，worker 自动生成随机密钥（Linux/macOS 权限 `0600`），已存在则沿用。不传 `--ipc-token-file` 时默认为数据目录下的 `ipc-token`，实际路径见 worker 启动时输出的 `ipcTokenFile` 字段。网关必须读取同一个文件，没有正确密钥的连接会被拒绝。
- Linux/macOS 也可以使用 TCP，例如两个进程不方便共享 socket 文件时。
- API token 文件用 `python3 tool/headless_setup.py` 生成，或自行写入至少 32 个字符、不含空白的随机字符串。

Docker 部署时 worker 和网关已由 Compose 启动，见 [Docker 与 Headless 服务](docker_headless.md)。

### 第二步（MCP stdio）：在客户端中登记

`mcp_server.py` 位于发布包的 `headless/` 目录（源码在 `docker/`），只使用 Python 标准库，需要 Python 3.9 或更高版本。在客户端的 MCP 配置中加入：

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

Windows 将 `python3` 换成 `python`，路径改用 `C:\\...` 写法。加 `--read-only` 时只公开只读工具，经 `venera_command`、`venera_downloads` 提交写入命令或用 `venera_request` 取消写入请求也会返回 `read_only`（详见下文“只读 token”）。网关地址是本机回环地址时不走系统代理。也可以用环境变量 `VENERA_API_URL`、`VENERA_API_TOKEN_FILE` 代替参数。

### 第二步（MCP HTTP）：使用 `/mcp`

支持 Streamable HTTP 的客户端填写地址 `http://127.0.0.1:8080/mcp`，并加请求头 `Authorization: Bearer <token>`。网关以 JSON 响应（不使用 SSE），通知类消息返回 202，`GET /mcp` 返回 405。支持的协议版本为 `2025-11-25`、`2025-06-18`、`2025-03-26`、`2024-11-05`。客户端在 `2025-11-25` 的 `initialize` 中声明网址式 elicitation 时，响应带有 `Mcp-Session-Id`，之后的请求带回它即可使用该功能。

远程访问请在前面加 TLS 反向代理，不要把网关直接暴露到公网。

### 可用工具

| 工具 | 对应命令 | 说明 |
|---|---|---|
| `venera_sources` | `sources list` / `sources available` | 已安装的漫画源、搜索选项和登录状态；`available: true` 时列出漫画源列表中可安装的源 |
| `venera_source_manage` | `sources install/update/remove` | 从漫画源列表安装、更新或删除漫画源（写入） |
| `venera_explore` | `explore list/get` | 漫画源探索页；不传 `title` 时列出页面 |
| `venera_search` | `search` | 单源搜索；支持 `filter` 扫描 |
| `venera_multi_search` | `multi-search` | 多标签模糊搜索；`searchId` 翻页，`resume` 续跑 |
| `venera_ranking` | `ranking options/get` | 不传 `option` 时列出排行周期 |
| `venera_categories` | `categories list` | 分类与标签目录 |
| `venera_category_comics` | `categories get` | 分类漫画；支持 `filter` 扫描 |
| `venera_tag_search` | `tags search` | 按详情标签的源规则查询；支持 `filter` 扫描 |
| `venera_comic` | `comic get/chapters` | 漫画详情；`chapters: true` 返回章节目录 |
| `venera_comic_pages` | `comic pages` | 一个章节的页数与图片列表 |
| `venera_comic_image` | `comic image` | 以 MCP 图片内容返回一页漫画，支持看图的模型可直接查看；`maxWidth` 缩小图片 |
| `venera_library` | `library/favorites/history list` | 本地书库、收藏、阅读历史 |
| `venera_updates` | `updates status` | 追更总览 |
| `venera_favorite` | `favorites add/remove/move` | 加入、移除、移动本地收藏（写入） |
| `venera_favorite_folder` | `favorites create-folder/delete-folder/rename-folder` | 收藏夹管理（写入） |
| `venera_download` | `downloads add --enqueue-only` | 加入下载队列（写入） |
| `venera_downloads` | `downloads list/status/start/stop/resume` | 下载队列与托管下载会话；`list`、`status` 可带 `offset`、`limit` 翻页（只读 token 只能用这两个动作） |
| `venera_network_favorites` | `network-favorites folders/list` | 漫画源网站上的收藏夹和收藏（见[账号互动](headless_account.md)） |
| `venera_network_favorite` | `network-favorites add/remove/create-folder/delete-folder` | 修改网络收藏（写入） |
| `venera_comments` | `comments list` | 漫画或章节评论 |
| `venera_comment` | `comments send/like/unlike/vote` | 发表、点赞评论和投票（写入） |
| `venera_comic_reaction` | `comic like/unlike/rate` | 点赞与评分（写入） |
| `venera_source_login` | 登录网页 | 生成一次性网页让用户输入漫画源密码，并查询结果（见[在网页上输入密码](headless_auth.md#在网页上输入密码ai-请求登录)） |
| `venera_request` | 请求查询 / 取消 | 查询或取消之前未完成的请求 |
| `venera_command` | 任意命令 | 以 `args` 数组提交 CLI 命令，适合未单独封装的功能；需要密码或密钥的命令另传 `secrets`（只读 token 只能提交查询类命令） |

每个工具最多等待约 25 秒。到期仍未完成时返回 `state: running` 和 `requestId`，之后用 `venera_request` 继续查询，不需要重新提交。结果中的错误按下文“错误与重试”的格式返回，`isError` 为 true。

### 登录与需要密码的命令

漫画源登录优先使用 `venera_source_login`：用户在[网页上输入密码](headless_auth.md#在网页上输入密码ai-请求登录)，密码不经过 AI。下面的 `secrets` 用于调用方已经持有凭据的情况，以及其他需要密码的命令。

需要密码或密钥的命令，把它们放进与 `args` 并列的 `secrets` 对象，不要写进 `args`。`help <命令>` 返回的 `secrets` 字段说明各命令接受的内容。

| 命令 | `secrets` |
|---|---|
| `sources login <sourceKey>` | `{"username":"…","password":"…"}` 或 `{"cookies":["…"]}`（顺序见 `sources list` 的 `cookieFields`） |
| `libraries add <opds\|komga\|kavita> <名称> <地址>` | `{"apiKey":"…"}` 和/或 `{"username":"…","password":"…"}`；无需认证的目录不传 |
| `notify set` | `{"webhook":"https://…"}`；只改事件或暂停时不传 |

MCP 调用 `venera_command`：

```json
{"args": ["sources", "login", "picacg"], "secrets": {"username": "账号", "password": "密码"}}
```

HTTP API 的 `POST /v1/commands` 使用同样的正文。`secrets` 只在内存中转给 worker，不写入请求日志，也不出现在结果里；worker 中途重启时该请求标为 `interrupted`，需带 `secrets` 重新提交。带 `secrets` 的请求不能同时带 `Idempotency-Key`。经 AI 客户端传入的密码会留在它的对话记录中；不希望如此时，使用 `venera_source_login`、[`/v1/source-auth`](headless_auth.md#常驻服务api) 或 CLI。

## 等待结果

`POST /v1/commands` 默认立即返回 202 和请求 ID，再由客户端轮询。AI 客户端可以加 `?wait=秒数`（0–60）让网关代为等待：

```bash
curl -s -H "Authorization: Bearer $(cat /private/api-token)" \
  -H 'Content-Type: application/json' \
  -d '{"args":["search","picacg","全彩"]}' \
  'http://127.0.0.1:8080/v1/commands?wait=25'
```

- 请求在等待时间内结束：返回 200，正文与 `GET /v1/requests/<id>` 相同，包含 `result` 和 `exitCode`。
- 仍在排队或执行：返回 202 和当前状态，用 `GET /v1/requests/<id>?wait=25` 继续等待。

## 安全重试：Idempotency-Key

网络中断时，客户端可能不知道请求是否已被接收。提交时带上 `Idempotency-Key` 请求头（1–128 个可见 ASCII 字符，例如 UUID），重新提交同一个键时返回已有的请求，不会重复执行：

```bash
curl -s -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -H 'Idempotency-Key: 3f2c6b1e-download-001' \
  -d '{"args":["downloads","add","picacg","comic-id","--enqueue-only"]}' \
  'http://127.0.0.1:8080/v1/commands?wait=10'
```

并发提交的 `downloads run` 如果合并成同一请求，所有已受理的键都会指向原请求。重启后用任一键重试仍可取得该记录。同一个键用于不同命令时返回 409 `idempotency_conflict`。键随请求记录保存，记录保留期间有效（见下文“结果保留”）。已经结束的请求（包括失败和取消的）也原样返回，不会再执行一次；确认要重新执行时换一个新键。`headless_client.py --request-file` 会自动生成并保存键，重新运行同一请求文件即可安全续接。

## 错误与重试

失败结果在 `result` 中包含：

```json
{"status":"error","code":"rate_limited","message":"...","retryable":true,"retryAfterMs":30000}
```

| 字段 | 说明 |
|---|---|
| `code` | 稳定的错误码 |
| `retryable` | 等待后原样重试是否可能成功 |
| `retryAfterMs` | 建议等待的毫秒数（漫画源限流、繁忙等情况） |

可以重试的错误码：`network_error`、`timeout`、`queue_timeout`、`queue_full`、`rate_limited`、`auth_rate_limited`、`interrupted`、`stopping`、`busy`、`worker_unavailable`、`nas_locked`（另一台设备正在写入 NAS，`retryAfterMs` 为 60000），以及消息显示为超时、连接错误、HTTP 429/5xx 的 `source_error`。资源不存在（404/410）、参数错误、需要登录或 Cloudflare 验证时 `retryable` 为 false，应先修正参数或请用户处理。连不上漫画源时，`network_error` 的 `message` 写明主机和原因，例如 `The source could not be reached (api.example.com: DNS lookup failed).`

`retryable` 为 false 时，常见错误码的处理方法：

| 错误码 | 处理 |
|---|---|
| `invalid_arguments` | 修正参数 |
| `not_found` | 核对漫画、任务或连接的 ID |
| `authentication_required`、`authentication_failed` | 先登录漫画源，或核对账号密码 |
| `interaction_required` | 需要人工操作，例如网页登录或人机验证 |
| `not_configured` | 先在应用中配置对应功能，例如 WebDAV |
| `service_required` | 命令只能通过常驻 worker 执行 |
| `data_unavailable` | 数据库被占用或存储已满，处理后重新运行，见[数据损坏与恢复](data_recovery.md) |
| `persistence_failed` | 数据目录写不进去（例如存储已满），处理后重新提交 |
| `confirmation_required` | 确认后加 `--yes` 重新提交 |
| `outcome_unknown` | 网络收藏、评论、点赞或评分的请求已发出但结果不明；先读取当前状态再决定是否重发，见[账号互动](headless_account.md#错误与重试) |
| `unsupported`、`conflict` | 见[账号互动](headless_account.md#错误与重试) |
| `result_too_large` | 用 `--limit` 减少单次返回的数量 |
| `nas_unlock_required`、`nas_partial` | 见 [NAS 命令说明](headless_doc.md) |

HTTP 状态码与 `Retry-After` 响应头：

| 状态 | 场景 |
|---|---|
| 400 | 参数错误；启用“拦截查询”时为 `blocked_term` |
| 401 | token 错误 |
| 403 | 只读 token 提交写入命令（`read_only`） |
| 409 | `idempotency_conflict` |
| 429 | 队列已满（`queue_full`），附 `Retry-After: 5` |
| 503 | 保存请求时写不进数据目录（`persistence_failed`）；worker 不可用（`Retry-After: 5`）；worker 正在停止（`stopping`，`Retry-After: 5`）或 IPC 连接已满（`busy`，`Retry-After: 2`）；网关同时处理的连接超过 32 个时为 `overloaded`（`Retry-After: 1`） |

命令已被 worker 受理、但网关在等待结果时与 worker 断开，仍返回 202 和请求 `id`，此时请用 `GET /v1/requests/<id>`（MCP 为 `venera_request`）查询，不要重新提交。

## 漫画源请求节流

所有漫画源读取（搜索、排行、分类、详情、扫描）在 worker 内按漫画源排队：

- 同一漫画源的请求逐个发送，间隔不少于“请求间隔”设置（默认 0.3 秒，在“设置 → 发现 → 多标签搜索与标签筛选”中调整，Headless 读取同一设置）；不同漫画源互不影响。
- 请求在排队或冷却期间被取消就不会启动。底层请求超时且仍未结束时，该源暂时返回忙碌，等原请求结束再重试；原请求 3 分钟内仍未结束时也会自动解除忙碌。其他源可继续运行。
- 收到 HTTP 429 或“请求过多”提示时，该漫画源进入冷却：5 秒起，连续限流时加倍，最长 2 分钟；来源给出 `Retry-After` 时按其等待。冷却期间的请求自动等待，超过单次读取期限则返回 `rate_limited`，附 `retryAfterMs`。
- 连接错误和 5xx 退避重试 2 次；超时不重试（原请求可能仍在进行，重试会重复请求），直接返回可重试的错误；404、参数错误、登录失效和 Cloudflare 验证不重试。
- `GET /v1/status` 的 `data.sources` 列出各漫画源的排队数、请求数、错误数、限流次数、最近的错误和剩余冷却时间，便于判断是否需要放慢。

图形界面的批量扫描（多标签搜索、标签页和分类页筛选）使用同一套节流与冷却，各平台一致。

## 并发、合并与结果保留

- 最多同时执行 4 个查询，其中多标签搜索和筛选扫描这类“重”查询最多占 2 个，避免几个长扫描占满所有位置。可在 worker 的环境变量中用 `VENERA_QUERY_SLOTS`、`VENERA_HEAVY_QUERY_SLOTS`（1–16）调整。
- 通过 API 提交、参数相同的只读查询（搜索、排行、分类、标签、详情、章节）仍在排队或执行时，直接返回同一个请求，不再重复请求漫画源；带 `Idempotency-Key` 的请求不参与合并，总是建立自己的记录，以便用同一个键重试时找回。`--timeout`、`--queue-timeout` 不影响是否相同。共用同一个请求的客户端拿到同一个 ID，其中一方取消后，其他方也会看到 `cancelled`，重新提交即可（正在停止的请求不再参与合并）；需要各自独立时带上各自的 `Idempotency-Key`。只读 token 只能取消由它单独提交的只读请求：别人的请求和多个 token 共用的请求返回 `403 read_only`（网关重启后不再记得归属，之前的请求同样拒绝）；`mcp_server.py --read-only` 只能取消本进程提交的请求。读写 token 不受此限制。已完成的查询默认不复用，再次提交总是取得最新数据；希望短时间内的重复查询直接用上次结果时，在 worker 环境变量中设置 `VENERA_RESULT_CACHE_SECONDS`（0–600 秒，默认 0）。
- 通过 API 提交的请求结果保留 15 分钟（最多 1000 条），另外各保留最近 100 条 API 和内部终态记录。查询结果只保存在内存中，不写入请求日志；worker 重启后这类记录标为 `resultExpired: true`，保留原退出码，需要时重新查询。
- 作业记录保留所有排队或执行中的作业及最近 200 条已结束的作业。

## 长扫描：时间预算与续跑

多标签搜索和带 `--filter` 的扫描可能需要读取很多页。它们默认最长执行 6 分钟，并有自己的时间预算 `--scan-budget`（秒，默认 240，1–3600）：预算用完时停止并返回已经找到的结果，而不是整体超时失败。

- `multi-search` 返回 `searchId` 和 `complete`。预算用完时 `complete` 为 false、`stopReason` 为 `budget`，用 `--resume <searchId>` 继续；已完成时 `--resume` 让每个查询再多读 `--pages` 页（合计最多 50 页）。`--search-id <searchId> --offset N` 直接翻阅已有结果，不再请求漫画源。搜索保存在 worker 内存中 30 分钟，最多 20 个；过期后返回 `search_expired`。
- `search`、`categories get`、`tags search` 加 `--filter` 并传入 `--scan-pages N`（1–100）、`--limit N` 或 `--start auto|input` 时进入扫描模式，连续读取来源页直到凑够数量、读完页数、来源到底或预算用完，页码源续查同时传 `filter.nextPage` 和 `filter.nextOffset` 给 `page` 和 `offset`。游标源只需把 `filter.nextCursor` 原样传给 `cursor`。完整命中数不会超过 `limit`，详见[连续扫描示例](multi_tag_search.md#连续扫描多页)。

详细字段见 [多标签模糊搜索](multi_tag_search.md#headless-用法)。

## 查看命令说明

`help <命令>` 返回单个命令的参数和选项说明（类型、取值范围、用途），适合让 AI 自行查阅：

```bash
./venera_netmatic --headless --json help multi-search
./venera_netmatic --headless --json help categories get
```

通过 API 提交 `{"args":["help","search"]}` 效果相同。不带参数的 `help` 列出全部命令及简要说明。传入不支持的选项时，错误信息会列出该命令可用的选项。

## 输出规则（可选，默认全部关闭）

需要对某个 AI 客户端隐藏部分内容时，可以只对它启用输出规则。它们只作用于经过网关的结果，App、直接运行的 CLI 和数据库仍使用原始数据。

| 键（配置文件） | 环境变量（默认客户端） | 作用 |
|---|---|---|
| `hideTags` | `VENERA_AI_HIDE_TAGS` | 总开关：为 true 且名单不为空时，下列基于名单的规则才生效 |
| `hiddenTags` | `VENERA_AI_HIDDEN_TAGS` | 完整标签名单，JSON 字符串数组，支持 `分组:标签` |
| `hiddenTagFragments` | `VENERA_AI_HIDDEN_TAG_FRAGMENTS` | 标签词段名单，标签包含词段即匹配 |
| `filterAllFields` | `VENERA_AI_FILTER_ALL_FIELDS` | 不只移除 `tags` 中的匹配项，标题、简介、分类目录、筛选词等文本中的匹配词也替换为 `[hidden]`；ID、封面和 URL 不变 |
| `excludeMatchingComics` | `VENERA_AI_EXCLUDE_MATCHING` | 整本移除标签或标题匹配的漫画，列表另返回 `hiddenCount`；`comic get` 只返回 `{comicId, sourceKey, hidden: true}` |
| `blockMatchingQueries` | `VENERA_AI_BLOCK_QUERIES` | 拒绝查询词或 `--filter` 中含名单词的请求，返回 400 `blocked_term` |
| `comicFields` | `VENERA_AI_COMIC_FIELDS` | 字段白名单，例如 `["title","tags"]`；漫画只保留这些字段及 `id`、`sourceKey` 等标识。不依赖名单 |
| `readOnly` | `VENERA_AI_READ_ONLY` | 只读 token，见下文。不依赖名单 |

匹配忽略大小写、全半角差异和首尾空格；简繁体需要分别列出。开关接受 `true/false/1/0`。

### 只读 token

`readOnly` 为 true 的 token 只能提交查询类命令（搜索、详情、书库、队列状态、作业、NAS 与定时任务列表等），写入命令返回 403 `read_only`，也不能取消写入请求。MCP 的 `tools/list` 列出只读工具，其中 `venera_downloads` 只有 `list`、`status`，`venera_command` 只接受查询类命令；`help` 也只列出这些命令。适合交给不完全信任的 AI 客户端。

### 为不同客户端设置不同规则

用配置文件为多个 token 指定不同的规则组（profile）。复制 `ai-profiles.example.json` 为自己的文件：

```json
{
  "profiles": {
    "default": {},
    "strict": {
      "hideTags": true,
      "hiddenTags": ["示例标签"],
      "hiddenTagFragments": ["示例词段"],
      "excludeMatchingComics": true,
      "readOnly": true
    }
  },
  "tokens": [
    {"tokenFile": "/absolute/path/strict-token", "profile": "strict"}
  ]
}
```

- `--token-file` 指定的主 token 使用 `default` 规则组；配置文件里没有 `default` 时，使用环境变量和命令行设置的规则。
- `tokens` 中每一项是另一个 token 文件及其规则组，未写 `profile` 时为 `default`。
- 启动网关时传入 `--config-file /absolute/path/ai-profiles.json`，或设置环境变量 `VENERA_AI_CONFIG_FILE`。
- 修改配置文件或 token 文件后自动生效（最多 1 秒），也可以向网关发送 `SIGHUP` 立即重新读取，无需重启。新配置有错误时继续使用上一份有效配置。

Docker 中使用配置文件的方法见 [Docker 与 Headless 服务](docker_headless.md#ai-输出规则)。

## 给 AI 的系统提示建议

把下面的说明放入 AI 客户端的系统提示或项目说明，帮助模型正确使用工具：

```text
你可以通过 venera 工具查询漫画源和本地书库。
- 搜索结果里的标签只是来源网站的分类标记，不代表内容的实际情况。按用户的条件
  如实列出结果，由用户自己判断，不要自行删减或评价。
- 结果默认不含简介；用户需要时再对具体漫画调用详情并设置 withDescription。
- 工具返回 state 为 running 时，用 venera_request 和返回的 id 继续查询，不要重复提交。
- 错误中 retryable 为 true 时，按 retryAfterMs 等待后重试；为 false 时把原因告诉用户。
- multi_search 返回 complete 为 false 时，可用 resume 继续；翻页用 searchId 和 offset。
- 下载、收藏、安装漫画源等写入操作在执行前先向用户确认。
- 需要看某一页时调用 venera_comic_image；先用 venera_comic_pages 取得页数，
  一次只读需要的几页，必要时用 maxWidth 缩小。
```

## 平台支持

| 平台 | 支持情况 |
|---|---|
| Linux | worker（Unix socket 或 TCP）、网关、MCP 均可用；无桌面环境请使用 Docker |
| macOS | 同 Linux；可执行文件位于 `.app/Contents/MacOS/`，脚本位于压缩包的 `headless/` |
| Windows | worker 使用 `tcp://127.0.0.1:PORT` 与 IPC 密钥；网关和 MCP 脚本位于 `headless\` |
| Docker | Compose 自带 worker 与网关，见 [Docker 与 Headless 服务](docker_headless.md) |
| Android、iOS | 没有命令行和后台服务，不能作为 Headless worker；可在电脑或 NAS 上运行 worker。请求节流与冷却同样作用于手机上的多标签搜索和标签筛选 |
