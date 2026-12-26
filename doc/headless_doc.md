# Venera Headless CLI

**简体中文** | [English](headless_doc.en.md)

Headless 在桌面应用内运行，用于脚本、定时任务和 AI 工具适配。漫画源支持密码/Cookie 登录、验证、退出和换号重试，见 [Headless 登录流程](headless_auth.md)。已有 GUI 账号和 NAS 连接也可以复用。

Linux 示例从发布包的 `bundle/` 目录运行，程序文件名为 `venera_netmatic`。也可以在任意目录用该文件的绝对路径运行。

```bash
./venera_netmatic --headless --json help
```

macOS 需要直接调用应用内的可执行文件，例如：

```bash
"Venera Netmatic.app/Contents/MacOS/Venera Netmatic" --headless --json help
```

macOS 上运行 headless 不会弹出窗口、抢占前台或出现 Dock 图标。

Windows 的可执行文件为 `venera-netmatic.exe`。在 PowerShell 中从解压目录运行 `.\venera-netmatic.exe --headless --json help`。下文的独立 CLI 示例可用对应平台的可执行文件路径替换。常驻 worker 在 Linux/macOS 使用 Unix socket，在 Windows 使用本机 TCP，见 [统一服务入口](#统一服务入口)。

让 AI 助手通过 MCP 或 HTTP 使用 Headless，见 [AI 接入 Headless](headless_ai.md)。收藏与收藏夹、阅读历史、从列表安装漫画源、探索页、章节图片和追更总览等管理命令见 [Headless 管理命令](headless_manage.md)；定时任务结果推送见 [任务结果推送](task_notify.md)。

## 输出、状态和退出码

建议自动化始终传入 `--json`。stdout 每行一个 JSON 对象，进度使用 `status: running`，最后一行是最终结果：

```json
{"protocolVersion":1,"status":"success","message":"Completed.","data":{}}
```

失败结果包含稳定的 `code` 字段，以及 `retryable`（等待后原样重试是否可能成功）；漫画源限流等情况另有建议等待时间 `retryAfterMs`。漫画源返回 HTTP 429 时错误码为 `rate_limited`。完整列表见 [错误与重试](headless_ai.md#错误与重试)。`queued` 表示仅保存了下载队列，`skipped` 表示请求无需执行。仅入队不表示文件已经下载。

| 退出码 | 含义 |
|---|---|
| 0 | 成功、无需执行，或明确要求的仅入队操作已持久化 |
| 1 | 业务、网络、初始化或存储失败；批处理有失败项也返回 1 |
| 2 | 参数错误 |
| 3 | 数据目录已被其他进程占用，或数据库暂时打不开（`data_unavailable`） |
| 124 | 超时 |
| 130 | 收到取消信号 |

未传入 `--json` 时，输出带 `[CLI PRINT] ` 前缀。`updatesubscribe` 的最终数据包含计数和 `comics` 字段。

## 全局选项

- `--json`：严格 JSON 行输出；日志与结果分离。
- `--data-dir PATH`：使用独立配置、Cookie、数据库、队列和任务日志目录。未指定时使用 GUI 的默认目录。
- `--cache-dir PATH`：指定缓存目录。使用独立 data-dir 时，默认缓存位于其中的 `cache` 子目录。
- `--timeout SECONDS`：1–86400 秒，覆盖命令执行期限。普通查询默认 60 秒；`multi-search` 及 `--filter` 扫描模式 6 分钟；NAS 查询/测试 2 分钟；调度执行 1 小时；NAS 传输 6 小时；配置同步和源更新 5 分钟。下载命令默认没有整批执行期限，仍可显式设置 `--timeout`；默认每本连续 5 分钟无进展时暂停该次尝试。常驻 `service serve` / `scheduler serve` 没有默认进程寿命限制。写入和传输超时后等待当前安全提交或回滚，因此不是强制终止时间。
- `--queue-timeout SECONDS`：1–86400 秒，仅用于向常驻服务提交的命令，限制执行前的排队时间。单次 CLI 传入此选项会返回参数错误。
- `--ignore-disheadless-log`：兼容旧参数；headless 默认不输出常规应用日志。
- `--`：后续内容按位置参数读取，可用于以 `--` 开头的搜索词。

参数支持 `--name value` 和 `--name=value`。JSON 参数应按当前 shell 正确引用；示例使用 Bash/zsh 的单引号。

### 同一数据目录仅允许一个进程

新版 GUI 和 CLI 在打开数据库之前共同获取操作系统文件锁。GUI 已打开或有其他 headless 命令运行时，再访问该目录返回 `app_busy`，不会修改其运行记录。锁文件不删除，进程退出后锁自动释放。

独立 CLI 不会向正在运行的 GUI 转发请求。请先关闭 GUI，或使用独立的 data-dir。一个长任务运行时，从该进程的 stdout 读取进度；其他 CLI 进程无法同时查询该目录。需要在下载和调度执行期间接受 AI 查询时，使用下文的 `service serve` 和独立 API 网关。

macOS 沙盒构建仍受文件访问范围限制。任意外部 data-dir 不会自动获得系统授权；测试目录应放在应用容器内，或使用默认目录。Linux 容器使用 Xvfb、Mesa 和独立会话总线提供 Flutter/GTK 环境，无需宿主机桌面或显示器；部署步骤见 [Docker 与服务入口](docker_headless.md)。

### 统一服务入口

先从 Linux 发布包的 `bundle/` 目录启动 worker。

```bash
./venera_netmatic --headless --json --data-dir /absolute/profile \
  service serve --socket /short/path/worker.sock
```

在另一个终端从 `bundle/headless/` 目录启动网关。从源码运行时，从 `docker/` 目录执行同一条命令。macOS 版受 App 沙盒限制，socket 须放在 `~/Library/Containers/com.piaomobai.veneranetmatic/Data/` 下（例如其中的 `tmp/w.sock`），放在 `/tmp` 会报 `Operation not permitted`，见 [AI 接入 Headless](headless_ai.md#第一步启动-worker-和网关)。

```bash
python3 ./api_server.py --socket /short/path/worker.sock \
  --token-file /private/api-token --host 127.0.0.1 --port 8080
```

Windows 没有可供网关连接的 Unix socket，worker 改为监听本机 TCP，并以 IPC 密钥文件验证连接：

```powershell
.\venera-netmatic.exe --headless --json service serve `
  --socket tcp://127.0.0.1:8765 --ipc-token-file C:\private\ipc-token
python .\headless\api_server.py --socket tcp://127.0.0.1:8765 `
  --ipc-token-file C:\private\ipc-token --token-file C:\private\api-token
```

TCP 只接受 `127.0.0.1`、`[::1]` 或 `localhost`。密钥文件不存在时 worker 自动生成；不传 `--ipc-token-file` 时默认为数据目录下的 `ipc-token`，启动输出的 `ipcTokenFile` 字段给出实际路径。Linux/macOS 也可使用 TCP 方式。

API 网关与 Flutter worker 分进程；API 只转发请求，不打开数据目录。worker 独占数据目录和数据库，持续检查到期任务。请不要为同一个目录再启动 `scheduler serve` 或额外 CLI。

Linux Release 在 `bundle/headless/` 中附带 `api_server.py`、`ipc_client.py`、`headless_client.py`、`ai_filter.py`、`mcp_tools.py`、`mcp_server.py`、`ai-tags.env.example`、`ai-profiles.example.json` 和本说明；macOS 与 Windows 压缩包的 `headless/` 目录内容相同。裸机运行网关需要 Python 3.9 或更高版本。MCP 接入、`?wait` 长轮询、`Idempotency-Key` 和只读 token 见 [AI 接入 Headless](headless_ai.md)。worker 还需要 Flutter Linux 的显示环境，无桌面宿主机可使用 [Docker 部署](docker_headless.md)。

网关提供可选的标签显示过滤，默认关闭。进入 `bundle/headless/`，复制 `ai-tags.env.example` 为自己的 `ai-tags.env`，设置 `VENERA_AI_HIDE_TAGS=true`，并填写 `VENERA_AI_HIDDEN_TAGS`（完整标签）和 `VENERA_AI_HIDDEN_TAG_FRAGMENTS`（标签中的词段）。文件中的两个名单均使用 JSON 字符串数组。然后加载配置并使用已有 worker 的 socket 和 token 启动网关：

```bash
set -a
. ./ai-tags.env
set +a
python3 ./api_server.py --socket /short/path/worker.sock \
  --token-file /private/api-token --host 127.0.0.1 --port 8080
```

也可以直接传入 `--hide-tags --hidden-tags '["示例标签"]' --hidden-tag-fragments '["示例词段"]'`。显式的 `--hide-tags` 或 `--no-hide-tags` 优先于 `VENERA_AI_HIDE_TAGS` 环境变量。环境变量和命令行参数在启动时读取，修改后需重启网关；改用 `--config-file` 规则组文件时，修改后自动生效。更多可选规则（整本排除、全字段替换、拦截查询、字段白名单、只读 token、按 token 区分规则组）见 [输出规则](headless_ai.md#输出规则可选默认全部关闭)，全部默认关闭。systemd 部署可在已有网关服务中用 `EnvironmentFile=/absolute/path/ai-tags.env` 加载配置，然后重启该服务。`.env` 只由 Compose 自动加载，独立运行 Python 时请使用上述方式加载环境变量。

过滤仅调整 HTTP 返回的作品 `tags` 字段，作品仍可通过书名、排行和详情查询返回。过滤范围与匹配规则见 [Docker 与服务入口](docker_headless.md)。普通 CLI 的 `--headless` 输出使用原始标签，接入 AI 时请连接此网关。

搜索、详情和列表等交互查询可越过等待中的写请求，包括排队的 NAS 同步；普通传输和排行榜扫描执行期间仍可处理这些查询。最多并发 4 个查询，其中慢速 NAS 查询/连接测试最多占 1 个位置，多标签搜索和 `--filter` 扫描最多占 2 个位置；可用 worker 环境变量 `VENERA_QUERY_SLOTS`、`VENERA_HEAVY_QUERY_SLOTS`（1–16）调整。通过 API 提交的相同只读查询仍在排队或执行时共用同一个请求，不重复请求漫画源；已完成的结果默认不复用，可用 `VENERA_RESULT_CACHE_SECONDS`（0–600，默认 0）开启短时复用。后台请求最多排队 192 条，所有非交互请求合计最多 224 条，为交互查询保留 32 个排队名额，总上限 256 条。

写入仍一次执行一个；前台写请求优先于 NAS 传输和自动调度，等待超过 30 秒的写请求恢复按到达时间排序。NAS 后台工作在交互查询活跃时先延后最多 2 秒，随后可与查询并行。WebDAV 导入、源更新等需要独占数据的操作保持安全屏障：前台独占写请求等待 1 秒或连续放行 8 个交互查询后，暂停接收新查询，待已有查询结束再执行；后台独占操作使用 30 秒等待阈值。已开始的独占操作期间，查询等待或按自己的排队期限退出。图片下载仍使用已有下载并发设置。

默认排队期限：交互查询 30 秒，普通写请求 10 分钟，NAS 请求及自动调度 1 小时。超过期限的请求保存为 `failed`，错误码 `queue_timeout`、退出码 124，且不会执行。期限写入请求日志，重启和停机时间也计入；旧版日志按原创建时间和默认期限计算，过期工作不会在升级后突然执行。`--timeout` 仅计算开始执行后的时间，与排队期限独立。

自动调度每次只执行一项到期任务，结束后交回写入执行位。NAS 定时同步可让扫描、下载规划先执行；NAS 任务逾期 5 分钟后恢复按到期时间排序。排行榜逐页、逐漫画详情读取、等待初始化和节流等待均检查取消；单次源读取默认上限 60 秒。NAS 文件枚举、哈希分块和传输文件边界也检查取消，已开始的文件安装或上传提交会先安全结束。

HTTP 命令异步返回 request ID，使用该 ID 查询结果或取消。已接受的排队请求、15 分钟内的 API 结果（最多 1000 条）以及 API 和内部各自最近 100 条终态记录保存在 worker 数据目录；查询结果只保存在内存，worker 重启后这些记录标为 `resultExpired`。网关重启不影响任务。worker 重启后恢复排队请求；异常退出时正在执行的请求标为 `interrupted`，结果的错误码同为 `interrupted`，不会自动重做可能有副作用的命令（正常停止 worker 时，正在执行的请求按 `cancelled` 记录）。请求日志、作业日志 `headless_jobs.json` 或下载会话 `download_session.json` 无法解析时改名为 `*.corrupt-时间戳` 保留，worker 以空记录继续启动。下载会话另行持久化续跑意图，按下文规则恢复下载。已保存的下载队列可以通过 `downloads run` 继续；定时任务仍按自身的恢复和重试规则运行。`--enqueue-only` 只保存下载队列，需要另行提交 `downloads run`。

接口、鉴权、错误码和部署示例见 [Docker 与服务入口](docker_headless.md)。

## 查询命令

| 命令 | 功能及选项 |
|---|---|
| `help` / `--help` | 输出命令及参数清单，不打开数据目录；`help <命令>`（如 `help categories get`）返回该命令的参数、选项类型和说明 |
| `sources list` | 已安装源、搜索筛选项、支持的能力、登录状态和脚本加载错误 |
| `sources status <sourceKey>` | 登录能力及本地会话状态，不返回凭据 |
| `sources login <sourceKey>` | `--credentials-file PATH` 或 `--credentials-stdin`；`--replace` 显式换号 |
| `sources logout <sourceKey>` | 清理源会话，保留设置，支持重复退出 |
| `sources verify <sourceKey>` | 远端校验当前会话，不自动重登 |
| `sources reauth <sourceKey>` | 使用已保存密码重新认证 |
| `search <sourceKey> <query>` | 单源搜索；`--page N` 或 `--cursor VALUE`；`--options '["value"]'`；`--filter '["标签"]'` 在本页结果中追加标签筛选，加 `--scan-pages/--limit/--start/--scan-budget` 时连续扫描多页；`--with-description` 返回简介 |
| `multi-search <tag> [tag...]` | 多标签模糊搜索：本地扩展繁简、同义词和标签对照后跨源搜索并校验所有标签；`--sources/--max-queries/--pages/--no-fuzzy/--synonyms/--start auto\|input/--partial/--request-interval MS/--offset/--limit/--with-description/--scan-budget`；`--search-id ID` 翻阅已有结果，`--resume ID` 续跑，详见 [多标签模糊搜索](multi_tag_search.md#headless-用法) |
| `ranking options <sourceKey>` | 源支持的排行周期及分页方式 |
| `ranking get <sourceKey> <option>` | 读取排行；`--page N` 或 `--cursor VALUE`；`--with-description` 返回简介 |
| `categories list <sourceKey>` | 完整分类/标签目录及查询目标，支持 `--query/--offset/--limit`；随机展示分组也返回完整目录 |
| `categories options <sourceKey> <category>` | 分类筛选值及默认值，可传 `--param`；等待源动态选项加载 |
| `categories get <sourceKey> <category>` | 分类漫画；`--param VALUE --options '["value"]' --page N`；`--filter '["标签"]'` 在本页结果中追加标签筛选，可连续扫描多页，见 [筛选单页结果](multi_tag_search.md#筛选单页结果--filter)；`--with-description` 返回简介 |
| `tags resolve <sourceKey> <namespace> <tag>` | 将详情标签解析为源定义的搜索/分类目标；不启动 GUI |
| `tags search <sourceKey> <namespace> <tag>` | 按 App 点击标签的源规则直接查询漫画；支持 `--page/--cursor/--options`，以及 `--filter '["标签"]'` 追加标签筛选（可连续扫描多页）；`--with-description` 返回简介 |
| `comic get <sourceKey> <comicId>` | 漫画详情；默认不含简介，`--with-description` 返回简介 |
| `comic chapters <sourceKey> <comicId>` | 章节目录 |
| `comic pages <sourceKey> <comicId>` | 章节图片列表，`--chapter ID`；已下载章节读本地文件，见 [章节图片](headless_manage.md#章节图片让-ai-看图) |
| `comic image <sourceKey> <comicId>` | 读取一页图片（base64），`--chapter ID --page N --max-width PX` |
| `explore list <sourceKey>` / `explore get <sourceKey> <title>` | 漫画源探索页，见 [探索页](headless_manage.md#探索页) |
| `sources available` | 漫画源列表中可安装的源及更新状态，见 [从漫画源列表安装或更新](headless_manage.md#从漫画源列表安装或更新) |
| `library list` | 本地书库 |
| `favorites list` | 收藏夹列表；传入 `--folder NAME` 查询夹内漫画 |
| `favorites find <sourceKey> <comicId>` | 这本漫画所在的收藏夹 |
| `history list` | 阅读历史和进度 |
| `updates status` | 追更总览：新章节、从未检查、待检查、漫画源缺失，见 [追更总览](headless_manage.md#追更总览) |
| `nas list` | NAS 连接的 ID、名称、协议、地址及默认标记，不返回用户名和密码；添加和修改见[设置命令](headless_settings.md) |
| `nas library <connectionId>` | NAS 书库索引 |
| `nas lock <connectionId>` | NAS 写锁状态与持锁设备 |
| `libraries list` | 远程书库（OPDS、Komga、Kavita）的 ID、类型、地址和 `sourceKey`，不返回密码和 API 密钥 |
| `libraries test <id\|sourceKey>` | 测试远程书库连接，返回其中的书库/分区 |
| `downloads list` | 已保存下载队列、进度及关联 jobId；返回 `total`、`offset`、`limit`、`nextOffset`，用 `--offset N --limit 1..1000`（默认 1000）翻页 |
| `data status` | 损坏或打不开的数据文件，以及同步是否暂停，见[数据损坏与恢复](data_recovery.md#headlesshttp-apimcp-和-docker)；`data dismiss <文件名>`（写入命令）收起损坏记录 |
| `jobs list` | CLI 作业记录 |
| `jobs get <jobId>` | 指定作业状态和结果 |

`library list`、`favorites list --folder`、`history list` 和 `nas library` 支持 `--query TEXT --offset N --limit N`。limit 默认 50，最大 1000；结果包含 `total`、`items` 和 `nextOffset`。这些搜索基于标题和已有标签，不提供 OCR 或图像语义搜索。

```bash
./venera_netmatic --headless --json sources list
./venera_netmatic --headless --json search mysource '漫画名称' --page 1
./venera_netmatic --headless --json multi-search 全彩 连裤袜 -ntr --sources '["picacg"]'
./venera_netmatic --headless --json ranking options picacg
./venera_netmatic --headless --json ranking get picacg H24
./venera_netmatic --headless --json categories list picacg
./venera_netmatic --headless --json categories get picacg '全彩' --options '["ld"]' --page 2
./venera_netmatic --headless --json tags resolve picacg Tags '标签'
./venera_netmatic --headless --json tags search picacg Tags '冒险' --page 1
./venera_netmatic --headless --json comic get mysource comic-id
./venera_netmatic --headless --json library list --query '作者或标题' --limit 20
./venera_netmatic --headless --json favorites list --folder '追更'
./venera_netmatic --headless --json nas library nas-id --query '标题'
```

连续筛选扫描严格限制返回数量。页码源按 `filter.nextPage` 和 `filter.nextOffset` 同时传入 `--page`、`--offset`，游标源原样传入 `filter.nextCursor` 给 `--cursor`。见[续查示例](multi_tag_search.md#连续扫描多页)。

不同源分别使用页码或游标。搜索结果返回 `pagination`，以及相应的 `maxPage` 或 `nextCursor`。通过 `sources list` 获取筛选项，`--options` 中的值按源定义的顺序提供。

排行选项必须来自 `ranking options`；picacg 的 `H24`、`D7`、`D30` 分别为日、周、月榜。分类选项来自 `categories options`，动态选项在查询前等待加载，隐藏规则与分类名称一起应用。排行、分类和标签目标查询均属于交互优先级，可以越过排队中的 NAS 工作。

`tags resolve` 返回目标，不自动打开页面。`target.action` 为 `search` 时，将 `target.query` 传给 search；为 `category` 时，将 `target.category`、`target.param` 传给 categories get。picacg 的普通 Tags 标签走搜索，Categories 标签走分类，Author 标签走作者分类（param 为 a）。不支持的 GUI 目标返回 `unsupported`，不执行任意脚本或 URL。

`tags search` 在一次命令中完成上述解析和查询，复用 App 的 `comic.onClickTag` 规则，直接返回搜索或分类的漫画列表及分页信息。分组名使用源定义的原名，例如 `Tags`、`Categories`、`Author`。源目标附带的排序选项会自动使用，传入 `--options` 可显式覆盖。搜索目标支持源提供的页码或游标分页，分类目标仅支持 `--page`。源没有标签跳转规则或目标不受支持时返回 `unsupported`。查询范围由源定义。

AI 可通过 `POST /v1/commands` 提交 `{"args":["tags","search","picacg","Tags","冒险","--page","1"]}`，再按 request ID 读取结果。它与普通搜索使用相同的交互队列、执行超时和取消控制。网关的标签显示过滤继续应用于返回作品的 `tags` 字段。

源初始化钩子会在实际调用前等待。需要网页登录或对话框交互的源无法保证全自动；请在 GUI 中完成交互后重试。CLI 不提供任意 JavaScript 或 shell 执行入口。

### 搜索和详情结果默认不含简介

`search`、`multi-search`、`ranking get`、`categories get` 和 `tags search` 返回的漫画列表（包括 `items`、`--filter` 的 `filter.partial` 和 `multi-search --partial` 的 `partial`），以及 `comic get` 返回的漫画详情，默认不含 `description` 字段，以减少输出体积和 AI 读取的 token。列表中每本漫画保留 `title`、`subTitle`、`id`、`sourceKey`、`cover`、`tags`、`maxPage`、`language` 和 `favoriteId`；详情的其他字段（标签、章节、上传者、点赞数等）不变。

搜索和详情都不返回评论内容。详情只有评论数 `commentsCount`，没有评论文本，Headless 也不提供读取评论的命令。

需要简介时，在上述命令后加 `--with-description`：

```bash
./venera_netmatic --headless --json search mysource '漫画名称' --with-description
./venera_netmatic --headless --json multi-search 全彩 连裤袜 --with-description
./venera_netmatic --headless --json comic get mysource comic-id --with-description
```

HTTP 网关写法相同，例如 `{"args":["search","picacg","关键词","--with-description"]}`。本地书库、收藏和历史列表不受影响。标签筛选仍按原规则进行：漫画没有标签时会比对简介，只是简介不出现在输出中。

### Picacg 榜单显示观看数

Picacg 的榜单接口对多数漫画返回 0 赞，其余数字也可能过时，准确的点赞数只在详情接口中。为避免逐本请求详情而触发访问频率限制，日榜、周榜、月榜改用榜单自带的观看数，即该榜单统计周期内的观看次数，也是排名依据。

- App 的榜单卡片显示“4315 次观看”，一万以上缩写为“1.7 万次观看”。
- `ranking get picacg H24 --with-description`（以及 `D7`、`D30`）的 `description` 返回未缩写的数字，例如 `4315 views`。
- 榜单没有给出观看数时，`description` 为空字符串，App 不显示数字。
- 需要准确的点赞数时，用 `comic get picacg <comicId>` 读取详情。

Picacg 的搜索、分类、最新和随机列表仍返回点赞数，其他漫画源不受影响。

## 下载队列

```bash
# 默认等待整个已保存队列完成，包括指定的后续 NAS 上传
./venera_netmatic --headless --json downloads add mysource comic-id
./venera_netmatic --headless --json downloads add mysource comic-id --chapters '["chapter-id"]' --nas nas-id

# 只保存队列，然后退出
./venera_netmatic --headless --json downloads add mysource comic-id --enqueue-only

# 恢复并执行已有队列
./venera_netmatic --headless --json downloads run

# 移除停止状态的队列项，保留已下载文件
./venera_netmatic --headless --json downloads remove mysource comic-id
```

下载使用现有增量规划器，跳过本地已有章节，保留图片并发下载设置；队列中的漫画依次执行。未指定章节时补齐缺失章节。指定的章节必须存在，且数组不能为空。

默认下载命令会等待**本轮启动时队列的尝试**完成。失败项会保留，成功完成一轮只表示该轮处理成功；持续批量下载请使用下文的托管会话。已有队列项的章节范围或 NAS 目标不会被静默替换；需要修改时先移除该队列项再提交。

漫画源未安装的队列项在 `downloads list` 中以 `source_unavailable` 状态列出，可用 `downloads remove` 移除，重新安装该漫画源后回到队列。图形界面的队列行为见[下载队列](downloads.md)。

队列以顺序写入、临时文件替换的方式保存。只有本地漫画注册、文件写入、可选 NAS 上传以及队列持久化完成后，CLI 才报告下载完成。失败项保留在队列中，使用 `downloads run` 重试。队列损坏时保留原文件并报错，避免覆盖尚未恢复的任务。

`--enqueue-only` 返回 `jobId` 和 `queued`，需要后续执行 `downloads run`；它本身不启动后台服务。作业日志保存在 data-dir 下的 `headless_jobs.json`。重启后，原 `running` 状态按 `interrupted` 显示。完成及取消记录保留最近 200 条，未完成记录保留。

## Worker 托管批量下载

持续下载使用现有的 `service serve` worker 和 HTTP 网关，裸机 Linux Release 也适用。新增命令只通过 worker 执行，独立启动普通 CLI 会返回 `service_required`。

| 命令 | 行为 |
|---|---|
| `downloads start` | 持久化启动意图并立即返回会话 ID；重复启动返回同一会话 |
| `downloads status` | 查询状态、进度、剩余数量、失败项和重试时间；`items` 同样支持 `--offset`、`--limit`（默认 1000），`nextOffset` 非空时还有下一页 |
| `downloads stop` | 安全暂停，保存用户暂停意图 |
| `downloads resume` | 显式恢复，并为剩余失败项重置重试预算 |

先通过 `downloads add <源> <ID> --enqueue-only` 提交漫画，并确认请求完成，再提交 `downloads start`。会话执行期间仍可追加 `--enqueue-only` 请求，这些请求最多占用一个查询位置，为搜索保留其他位置。普通下载添加请求在会话运行或暂停期间也只入队。

会话每次安排一本漫画，完成后交回执行位，再处理后续漫画。下载会话没有默认整批期限，客户端断开不会停止下载。启动会话时已有的普通下载执行请求会被安全暂停，由会话继续处理队列。NAS、调度和需要独占的导入操作仍通过原队列协调。

启动和恢复支持 `--max-attempts N`（1–20，默认 3）、`--retry-delay SECONDS`（1–3600，默认 60）、`--idle-timeout SECONDS`（1–3600，默认 300）和 `--max-runtime SECONDS`（0–86400，默认 0 不限总时长）。设置在后续会话中保留；运行或暂停中的会话需要先 stop 再 resume 才应用新设置。

会话总时限使用 `--max-runtime`；全局 `--timeout` 只约束本次启动或控制请求，不充当后台会话的总时限。`waiting_enqueue` 表示还有已接收的添加请求尚未提交漫画，会话会等待这些请求完成后再判断队列是否清空。

网络类失败按单本漫画退避重试，等待间隔逐次翻倍，最长一小时；期间可继续下载其他漫画。重试耗尽或资源明确不可访问时保留失败项，最后进入 `completed_with_errors`。认证失败和磁盘问题暂停会话，处理原因后显式 resume。普通 `downloads list` 和作业日志提供不含账号、请求头及签名 URL 的错误分类。

会话状态保存在 data-dir 的 `download_session.json`。正常工作时意外退出或 worker 重启，会恢复续跑意图和重试时间，已完成的漫画跳过。用户 stop 后，重启保持暂停，start 也不会覆盖该暂停，使用 resume 才会继续。状态包含 `stopReason`、`lastError`、`lastProgressAt`、`activeTask` 和 `nextRetryAt`。

### AI 请求等待与重连

Linux Release 的 `bundle/headless/headless_client.py` 可提交一次并等待同一请求；从源码运行时位于 `docker/`。示例使用已有网关和 token 文件：

```bash
python3 ./headless_client.py --token-file /private/api-token \
  --request-file /private/start-request.json downloads start
python3 ./headless_client.py --token-file /private/api-token downloads status
python3 ./headless_client.py --token-file /private/api-token downloads stop
python3 ./headless_client.py --token-file /private/api-token downloads resume
```

客户端默认等待请求进入终态。可用 `--wait-seconds 180` 限制本地轮询时间；到期返回 `terminal:false`、`requestId` 和退出码 75，不取消或重提。重新运行同一 `--request-file`，或传 `--request-id ID`，会继续查询原请求。请求文件不能复用于不同命令；每个新操作使用新文件，或省略请求文件。提交遇到网络错误不会自动重发 POST，避免接受状态不明时重复执行。网关明确拒绝请求（401 token 错误、403 只读、400 参数错误、404 请求已过期、409 键冲突）时，客户端输出 `terminal:true`、`code` 和 `httpStatus`，退出码为 2，重试不会成功；408、429、502、503、504 和网络错误仍按暂时失败处理（退出码 75）。

旧的 `downloads run` 调用继续可用；服务端对同时排队或运行的重复 run 返回同一 request ID，包括其实际执行及排队期限。新传入的期限不会覆盖已有请求，检查返回值中的 `timeoutMs` 和 `queueDeadlineAt`。

没有整批执行期限时，`timeoutMs` 为 `null`，也没有 `executionDeadlineAt`；显式传入 `--timeout` 时仍返回实际期限。旧请求保留提交时已经持久化的执行预算，更新 worker 后如需切换为托管会话，提交 `downloads start` 完成安全接续。

## NAS 与 WebDAV 同步

首次部署和故障处理见[多设备同步与故障恢复](webdav_sync.md)。用 `nas library` 当前返回的 `sourceKey` 和 `id` 下载，本地导入书重号时不要猜数字编号。下载后检查 `data.result.verified`。旧库未校验的副本不会获得完整同步标记。WebDAV 的 `data.result.synchronized` 为 `false` 表示未应用新版本。

```bash
./venera_netmatic --headless --json nas test nas-id
./venera_netmatic --headless --json nas lock nas-id
./venera_netmatic --headless --json nas unlock nas-id --yes
./venera_netmatic --headless --json nas upload nas-id
./venera_netmatic --headless --json nas download nas-id mysource comic-id
./venera_netmatic --headless --json webdav up
./venera_netmatic --headless --json webdav down
```

- `nas upload` 将本地书库增量上传到现有 NAS 连接，复用 SHA-256 清单和已有文件替换逻辑，不删除其他设备的漫画。
- `nas download` 按连接、源和漫画 ID 下载指定漫画，校验可用的清单内容，成功后加入本地书库。
- `nas lock` 返回 `locked` 和 `holder`（锁编号 `lockId`、持锁设备 `device`、平台 `platform`、开始时间 `startedAt`、最近心跳 `heartbeatAt`），以及 `stale`（心跳超过 10 分钟未更新，下次写入会自动接管）和 `autoExpires`（旧版或缺少信息的锁为 `false`，只能手动解除），只读。
- `nas upload` 遇到其他设备持有写锁时，返回 `nas_locked`（`retryable: true`，`retryAfterMs` 为 60000，等对方写完或锁过期后原样重试即可）；锁来自 2.7.2 及更早版本、不会自动过期时返回 `nas_unlock_required`（`retryable: false`，按下一条确认后解除）。
- `nas upload` 跳过了有问题的漫画（其余已同步）时返回 `nas_partial`（`retryable: false`），`message` 列出书名和原因。见[全库同步中的个别失败](webdav_sync.md#全库同步中的个别失败)。
- `nas unlock` 移除中断设备残留的写锁，必须加 `--yes`，否则返回 `confirmation_required`。执行前先停掉所有写入该 NAS 的设备和定时任务。本进程正在进行的 NAS 写入结束后才会执行。详见[多设备同步与故障恢复](webdav_sync.md#写入冲突或断线)。
- `webdav up/down` 同步应用配置备份，和 NAS 漫画文件传输是两套操作。未配置或业务层返回错误时返回非零退出码。
- 应用数据备份（设置中的导出、`webdav up` 和 NAS 同步附带的 `app-data.venera`）包含定时任务（`scheduler.db`）。手动导入会用备份中的任务替换现有任务；`webdav down` 和自动同步只在本机还没有任何任务时恢复，避免多台设备互相覆盖。

这些命令会等待操作结束，返回持久化 jobId。协议类型取决于已配置 NAS 连接。

当前未实现自动双向冲突合并或远端删除传播。多个设备同时写入同一个 NAS 时由写锁协调：后写入的一方返回 `nas_locked`，稍后重试即可，见[写入冲突或断线](webdav_sync.md#写入冲突或断线)。

## 远程书库与 OPDS 服务

```bash
echo '{"apiKey":"xxxx"}' | ./venera_netmatic --headless --json \
  libraries add komga 家里Komga http://192.168.1.10:25600 --credentials-stdin
./venera_netmatic --headless --json libraries refresh komga_1a2b3c4d5e
./venera_netmatic --headless --json libraries remove komga_1a2b3c4d5e
```

- `libraries add <opds|komga|kavita> <名称> <地址>`：凭据 JSON（`apiKey`、`username`、`password`）用 `--credentials-file`（权限 0600/0400）或 `--credentials-stdin` 传入，先测试连接再保存，返回的 `sourceKey` 可用于 `search`、`categories get`、`comic get`、`multi-search`、`downloads add` 等所有漫画源命令。通过常驻服务、HTTP API 或 MCP 添加时，改为随请求传入 [`secrets`](headless_ai.md#登录与需要密码的命令)。
- `libraries refresh` 重新读取书库列表（分类），`libraries remove` 删除连接并保留已下载漫画。
- `service serve --opds-listen 0.0.0.0:8081 --opds-credentials-file /private/opds.json`（或环境变量 `VENERA_OPDS_LISTEN`、`VENERA_OPDS_CREDENTIALS_FILE`）在 worker 内启动只读 OPDS 目录，供 KOReader、Panels、Chunky 等阅读器读取本地书库和 NAS 书库；监听非回环地址时必须提供凭据。

完整说明见 [OPDS 服务与远程书库](opds_and_remote_library.md)。

## 定时任务

```bash
./venera_netmatic --headless --json scheduler types
./venera_netmatic --headless --json scheduler list
./venera_netmatic --headless --json scheduler create nasSync \
  --name '每天备份漫画' \
  --schedule '{"type":"daily","hour":3,"minute":0}' \
  --config '{"nasConnectionId":"nas-id"}'

./venera_netmatic --headless --json scheduler create incrementalDownload \
  --schedule '{"type":"interval","intervalSeconds":3600}' \
  --config '{"scope":"library","maxComicsPerRun":20}'

./venera_netmatic --headless --json scheduler update task-id --name '新名称' \
  --config '{"maxComicsPerRun":50}'
./venera_netmatic --headless --json scheduler disable task-id
./venera_netmatic --headless --json scheduler enable task-id
./venera_netmatic --headless --json scheduler history task-id --limit 20
./venera_netmatic --headless --json scheduler run task-id
./venera_netmatic --headless --json scheduler rundue --max-tasks 100
./venera_netmatic --headless --json scheduler delete task-id
```

`types` 返回现有 runner 类型及默认配置，包括 `rankingMonitor`、`incrementalDownload`、`nasSync`。create 合并默认配置并校验；update 将给定配置合并到原配置。create 还支持 `--disabled` 和 `--run-on-start`。排程无效时错误信息会说明原因（例如间隔至少 5 分钟）；增量下载指定的收藏夹不存在时直接拒绝并列出现有收藏夹。`run` / `rundue` 返回的每个任务另含 `lastMessage`，说明本次执行结果，例如跳过的原因。

schedule 使用现有计划结构：

```json
{"type":"interval","intervalSeconds":3600}
{"type":"daily","hour":3,"minute":0}
{"type":"cron","cronExpression":"0 3 * * *"}
```

使用设备本地时区。`rundue` 对调用时已到期的任务取快照，按计划时间和顺序执行一次，每次默认最多 100 项；失败重试和本次执行中新到期的任务留给下次。结果包含执行数量、失败数量及 `remainingDue`。

CLI 查询任务时不恢复或改写 running 状态，也不把 run-on-start 任务提前到期。执行命令取得数据目录锁后，可以恢复上次中断记录。

`run`、`rundue` 中的增量下载和榜单任务会等待其下载队列完成，包含可选 NAS 上传，再记录最终运行结果；下载失败会使任务失败，并保留可重试队列。

### 常驻执行与系统调度

```bash
./venera_netmatic --headless --json scheduler serve
```

serve 启动后发送 `state: ready` 进度事件，持续检查到期任务，退出前一直持有数据目录锁。它不会作为系统服务自动安装，也不会自动在后台脱离终端。可由系统服务管理器启动，或让系统定时调用 `scheduler rundue`。

收到 SIGINT/SIGTERM 时协作取消；下载暂停并保存，NAS 在当前文件操作安全结束后停止。进度输出与最终结果可能有时间间隔。用 `jobs get` 检查原作业、用 `scheduler history` 检查调度结果；它们分别记录传输作业和定时运行。

## 管理命令

收藏、历史、漫画源安装和追更标记等写入命令：

| 命令 | 功能 |
|---|---|
| `favorites add/remove/move <sourceKey> <comicId>` | 加入、移除、移动本地收藏，`--folder`、`--to`、`--create-folder` |
| `favorites create-folder/delete-folder/rename-folder` | 收藏夹管理 |
| `history remove <sourceKey> <comicId>` | 删除一条阅读历史 |
| `sources install/update/remove <sourceKey>` | 从漫画源列表安装、更新或删除漫画源 |
| `updates mark-read [<sourceKey> <comicId>]` | 清除追更“有更新”标记 |
| `notify get/set/test/clear` | 定时任务结果推送（Webhook），见 [任务结果推送](task_notify.md) |

详细用法见 [Headless 管理命令](headless_manage.md)。

删除、导入、导出本地漫画，查看占用，暂停和排序下载，清空历史，图片收藏，以及只同步一本漫画到 NAS，见 [Headless 本地书库与下载](headless_library.md)。

## 更新命令

```bash
./venera_netmatic --headless --json updatescript all
./venera_netmatic --headless --json updatesubscribe --folder '追更'
./venera_netmatic --headless --json updatesubscribe --update-comic-by-id-type comic-id mysource
```

批量更新有失败项时返回非零退出码；订阅返回检查数量、更新数量、错误数量、检查失败的作品列表 `failures` 和更新漫画列表。发现新章节时，若已设置[任务结果推送](task_notify.md)，会发送 `updatesFound` 通知。
