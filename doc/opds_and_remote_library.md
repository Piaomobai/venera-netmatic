# OPDS 服务与远程书库（Komga / Kavita / OPDS）

**简体中文** | [English](opds_and_remote_library.en.md)

Venera 与常见的漫画阅读器、书库服务器互通，分两个方向：

| 方向 | 功能 | 适用场景 |
|---|---|---|
| Venera → 其他阅读器 | **OPDS 服务**：把本地书库和 NAS 书库发布成 OPDS 目录 | 在 KOReader（墨水屏）、Panels、Chunky、Librera、Moon+ Reader、Kybook 等阅读器里看 Venera 下载的漫画 |
| 其他书库 → Venera | **远程书库**：把 OPDS 目录、Komga、Kavita 服务器添加为漫画源 | 在 Venera 里浏览、搜索、阅读、收藏、下载 NAS 上 Komga/Kavita 管理的漫画 |

两项功能在 Android、iOS、macOS、Windows、Linux GUI 以及 Headless CLI / HTTP API / Docker 中都可使用（平台差异见各节）。

## 已下载内容的兼容性

- **不需要转换**：OPDS 服务直接读取现有的下载目录结构（每话一个文件夹、每页一个图片文件），任何旧版本下载的漫画、导入的本地漫画、从 NAS 同步回来的漫画都能直接提供给阅读器。
- **CBZ 即时打包**：阅读器选择下载时，服务端在传输过程中把该话的图片打包成 CBZ（ZIP 存储模式，不重新压缩、不占额外磁盘），并附带 `ComicInfo.xml`（标题、系列、话数、作者、标签、页数；漫画没有副标题作者时，取 `作者:`/`Author:`/`Artist:` 等标签作为作者），Komga/Kavita/Panels/Chunky 都能识别。每个文件的本地头都写明 CRC 和大小（不使用数据描述符），所以只按顺序读取 ZIP 的阅读器（例如基于 Java `ZipInputStream` 的 Android 应用）也能打开。为此服务端会先读一遍图片计算 CRC 再发送，大章节开始下载前会稍有停顿。原文件保持不变。
- **逐页串流**：支持 OPDS-PSE（Page Streaming Extension），KOReader、Chunky 等可以不下载整话，按页读取。
- **远程书库下载的漫画就是普通本地漫画**：从 Komga/Kavita/OPDS 下载的漫画保存为常规本地书库格式，可离线阅读、上传到 NAS、再通过 OPDS 服务提供给其他阅读器。
- 删除远程书库只会删除连接和对应漫画源，**已下载的漫画会保留**。重新添加同一个服务器（地址和账号相同）时，漫画源 key 保持不变，历史记录、收藏和已下载漫画会自动重新关联。

## 一、OPDS 服务（把 Venera 书库提供给其他阅读器）

### 目录结构

```
/opds                        根目录（导航）
├─ 本地书库（最近 / A-Z）     /opds/local?sort=recent|name
│  ├─ 无章节漫画 → 直接是一本书（CBZ 下载 + PSE 串流）
│  └─ 有章节漫画 → /opds/local/<id>，每个已下载章节是一本书
├─ NAS 书库（每个 NAS 连接一项）/opds/nas-<连接ID>
│  └─ 每部漫画 → /opds/nas-<连接ID>/<id>，每章一本书
└─ 搜索（OpenSearch）        /opds/search?q=关键词（本地 + NAS 书库）
```

- 本地书库按标题、标签、作者及目录名搜索，与应用内本地搜索一致。
- NAS 书库读取 NAS 同步写入的 `_venera/library-index.json`，索引缓存 5 分钟；只列出已同步的章节。逐页阅读时复用同一个 NAS 连接，2 分钟无请求后断开。
- 每页 50 部漫画、每个章节列表 20 章，通过 `next`/`previous` 链接翻页。
- 服务只读：不接受上传、删除或修改，只响应 GET/HEAD。
- 同一客户端 10 分钟内 10 次用户名或密码错误后，该客户端暂停 5 分钟（返回 429）；未带凭据的首次请求不计入。经反向代理访问时，客户端按代理转发的地址区分（`X-Forwarded-For` 最后一项，或 `X-Real-IP`、`Forwarded`），某个读者输错不会连累同一代理后的其他读者；请让代理设置这些请求头（nginx 示例：`proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;`）。转发地址可以伪造，因此每个直接连接的地址（例如代理本身）另有共用上限：10 分钟内累计 50 次错误后整体暂停 5 分钟。
- 服务器内部错误只返回“Internal server error”，详细原因写入日志；某本漫画的文件夹缺失时，该条目显示为 0 页，不影响整个目录。

### 在 GUI 中启用（Android / iOS / macOS / Windows / Linux）

1. 打开 **设置 → 网络 → OPDS 服务**。
2. 设置端口（默认 8081）、用户名和密码（**必须设置密码**才能启用）。
3. 打开“启用 OPDS 服务”。页面会列出可在同一局域网中使用的目录地址，例如 `http://192.168.1.20:8081/opds`。
4. 可关闭“包含 NAS 书库”，只发布本地书库。

说明：

- GUI 服务监听所有网卡，供同一局域网的设备连接，使用 HTTP Basic 认证。请勿把端口直接暴露到公网；需要外网访问时请放在带 HTTPS 的反向代理之后。
- Android / iOS 上服务只保证在 Venera 位于前台时运行；切到后台后系统可能暂停或关闭它，回到前台时会自动重新启动。iOS 首次启用时可能弹出“本地网络”权限请求，需要允许。
- macOS App 已有网络服务权限（`com.apple.security.network.server`）。
- Windows 首次启用时防火墙可能询问是否允许“专用网络”访问，需要允许。
- 设置只保存在本机（不随 WebDAV 配置同步）。

### 在 Headless / Docker 中启用

worker 增加两个选项（或对应环境变量）：

| 选项 | 环境变量 | 说明 |
|---|---|---|
| `--opds-listen PORT` 或 `HOST:PORT` | `VENERA_OPDS_LISTEN` | 监听地址，仅写端口时监听所有网卡 |
| `--opds-credentials-file PATH` | `VENERA_OPDS_CREDENTIALS_FILE` | JSON `{"username":"…","password":"…"}`，用于 Basic 认证 |
| — | `VENERA_OPDS_INCLUDE_NAS=false` | 不发布 NAS 书库 |

监听非回环地址时必须提供凭据文件，否则 worker 拒绝启动。只监听 `127.0.0.1` 时可以不设密码（例如由反向代理统一认证）。

裸机运行：

```bash
printf '{"username":"venera","password":"换成你的密码"}' > /private/opds.json
chmod 600 /private/opds.json
./venera_netmatic --headless --json --data-dir /absolute/profile \
  service serve --socket /short/path/worker.sock \
  --opds-listen 0.0.0.0:8081 --opds-credentials-file /private/opds.json
```

启动输出的 `ready` 事件会包含 `"opds": "0.0.0.0:8081"`。OPDS 服务与 worker 同进程、只读访问数据，不经过命令队列，也不影响 HTTP API 的鉴权和只读 token。Windows 同样可用（PowerShell 中路径写法不同）。

Docker（可选叠加文件，默认不开启）：

```bash
python3 tool/headless_setup.py --opds     # 生成 .secrets/opds-credentials.json，不显示内容
cat .secrets/opds-credentials.json        # 查看用户名和密码，填入阅读器
docker compose -f compose.yaml -f compose.opds.yaml up -d --wait
```

- 默认只发布到宿主机 `127.0.0.1:8081`。让局域网设备访问时，在 `.env` 中设置 `VENERA_OPDS_BIND=0.0.0.0`（或宿主机的局域网 IP）；`VENERA_OPDS_PORT` 可改宿主机端口；`VENERA_OPDS_SECRET_FILE` 可指定其他凭据文件。
- 凭据通过 Compose secret 挂载到 `/run/secrets/opds_credentials`，不进入镜像或日志。
- 外网访问请使用带 HTTPS 的反向代理（Basic 认证在 HTTP 下是明文）。

### 阅读器设置示例

| 阅读器 | 添加方式 |
|---|---|
| KOReader | 文件管理器 → 放大镜图标 → OPDS 目录 → `+`，填目录地址 `http://IP:8081/opds`、用户名、密码。长按书籍可选择“流式阅读”（PSE）或下载 CBZ |
| Panels（iOS/iPadOS） | Library → Connect Service → OPDS，填写地址和账号 |
| Chunky（iPad） | Add Server → OPDS，填写地址和账号；支持逐页串流 |
| Librera / Moon+ Reader（Android） | 网络书库 / OPDS 目录 → 添加，填写地址和账号 |

阅读器显示的封面来自漫画的 `cover` 文件；没有封面时使用第一页。

## 二、远程书库（在 Venera 中使用 Komga / Kavita / OPDS）

### 添加

GUI：**设置 → 网络 → 远程书库**，或 **漫画源** 页面的“远程书库”按钮 → 添加远程书库。

| 类型 | 地址示例 | 认证 |
|---|---|---|
| Komga | `http://192.168.1.10:25600` | API 密钥（Komga 1.13+：账户设置 → API Keys，推荐），或用户名 + 密码 |
| Kavita | `http://192.168.1.10:5000` | Auth Key / API Key（用户设置 → Auth Keys；旧版在“API Key / OPDS”处） |
| OPDS | 目录地址，如 Komga `http://IP:25600/opds/v1.2/catalog`、Calibre-Web `http://IP:8083/opds`、Venera 的 `http://IP:8081/opds` | 可选用户名 + 密码（Basic 认证） |

点“测试连接”会验证地址和凭据，并显示服务器上的书库（Komga/Kavita 的 library，OPDS 根目录的各分区）。“保存”后会立即出现一个新的漫画源，名称即连接名称。

### 能做什么

添加后，远程书库就是一个普通漫画源，已有功能全部可用：

- **发现页**：按最近更新列出系列（OPDS 为根目录条目）。
- **分类页**：每个 Komga/Kavita 书库（或 OPDS 根目录分区）是一个分类，可按最近更新、最近添加、标题排序。
- **搜索**：单源搜索、**聚合搜索**、**多标签模糊搜索**以及标签页/分类页的“筛选标签”都包含远程书库（可在搜索设置中像其他源一样启用或停用）。Komga 使用全文搜索，Kavita 使用服务器搜索（单页结果），OPDS 使用目录声明的 OpenSearch。
- **详情与阅读**：Komga 系列 → 每本书一章；Kavita 系列 → 按卷、章、特典顺序展开为章节；OPDS 系列（导航条目）→ 其中的书为章节，子目录显示在“相关推荐”中。标签显示作者、类型、标签、出版商、语言、所属书库。
- **历史、收藏、追更**：与其他源相同。
- **下载**：下载到本地书库（常规格式），之后可离线阅读、上传 NAS，也可通过 OPDS 服务再提供给其他阅读器。

### 读取方式

| 类型 | 页面读取 |
|---|---|
| Komga | `/api/v1/books/{id}/pages/{n}`，Komga 负责解压 CBZ/CBR/PDF |
| Kavita | `/api/Reader/image`（含 PDF 页面提取） |
| OPDS（有 PSE） | 按 PSE 链接逐页读取 |
| OPDS（无 PSE） | 下载该书的 CBZ/ZIP/7Z 到缓存，解压后读取；缓存只保留最近 4 本。EPUB、PDF、CBR 不支持：只提供这些格式的书不会下载，打开时直接提示；下载链接类型不明确时按服务器返回的 `Content-Type` 判断，不支持就在下载正文前停止 |

已在本机实测的版本：**Komga 1.30.3**、**Kavita 0.9.1.4**（连接测试、书库分类、中文搜索、详情、阅读、下载；GUI 与 Headless）。

Kavita 的章节名：一个卷只有一个文件时显示为“卷名 · 书名”（如 `Volume 1 · 第一话`，书名来自 `ComicInfo.xml` 的 `<Title>`），一个卷有多个章节时显示为“卷名 · 章节名”。

Komga 使用 1.19 起的 `POST /api/v1/series/list`、`/api/v1/books/list` 接口，旧版本自动回退到已弃用的 GET 接口。Kavita 先用 Auth Key 换取 JWT（`/api/Plugin/authenticate`，兼容 0.7/0.8），同时发送 `x-api-key`（0.9+）。

### 注意事项

- 阅读进度只保存在 Venera 中，不回写到 Komga/Kavita 的“已读”状态。
- 连接配置（地址、用户名、密码、API 密钥）只保存在本机设置中，按项目约定以明文保存，便于 Headless 给 AI 使用；不随 WebDAV 配置同步。
- 漫画源 key 由“类型 + 地址 + 用户名”计算（如 `komga_1a2b3c4d5e`），与连接名称无关。修改地址或用户名会变成新的漫画源，旧源的历史记录仍保留但无法再打开远程详情。
- 连接名称同时作为发现页标题，不能与其他远程书库或已安装漫画源的发现页标题重名。
- OPDS 目录的“下一页”链接指回已经读过的页面时（有些服务器在最后一页指回自身或第一页），视为列表结束，不会无限重复。
- 没有封面的书（OPDS 条目没有图片链接）下载到本地书库时，以第一页作为封面。
- 远程书库的 OPDS 书籍 ID 自带书籍链接（Kavita 的 OPDS 链接中含 API Key），会出现在阅读历史数据中；如需避免，请使用 Kavita 类型而非 OPDS 类型连接 Kavita：Kavita 类型保存的封面和页面地址不含 API Key，只在请求图片时临时附加；连接错误信息中的地址也只保留主机名。
- 使用 `http://` 时凭据以明文传输，只建议在可信局域网中使用。
- 服务器返回空内容或网页（例如登录页、反向代理错误页）而不是图片时，按失败处理，不写入缓存和下载目录。
- OPDS 系列目录的第一页之后某一页加载失败时，重试一次，仍失败则显示已读到的书，并在简介中说明列表不完整；刷新可重试。
- 图片和整书下载连续 2 分钟收不到数据即报错；下载中断时删除未完成的缓存。
- OPDS 目录经 https 反向代理访问、但目录里的链接写成同一主机的 `http://` 时（代理没有转发 `X-Forwarded-Proto`），自动改用 https，凭据仍会发送。

## 三、Headless 命令

```bash
# 列出远程书库（不返回密码和 API 密钥）
./venera_netmatic --headless --json libraries list

# 添加：凭据 JSON 从文件（权限须为 0600/0400）或 stdin 读取
echo '{"apiKey":"xxxxxxxx"}' | ./venera_netmatic --headless --json \
  libraries add komga 家里Komga http://192.168.1.10:25600 --credentials-stdin
echo '{"apiKey":"xxxxxxxx"}' | ./venera_netmatic --headless --json \
  libraries add kavita Kavita http://192.168.1.10:5000 --credentials-stdin
./venera_netmatic --headless --json \
  libraries add opds Calibre http://192.168.1.10:8083/opds    # 无需认证的目录

# 测试、刷新书库列表、删除（参数为 id 或 sourceKey）
./venera_netmatic --headless --json libraries test komga_1a2b3c4d5e
./venera_netmatic --headless --json libraries refresh komga_1a2b3c4d5e
./venera_netmatic --headless --json libraries remove komga_1a2b3c4d5e
```

凭据 JSON 可包含 `apiKey`、`username`、`password`。添加时先测试连接，成功后才保存，并返回 `sourceKey`。之后所有漫画源命令都可以使用这个 key：

```bash
./venera_netmatic --headless --json search komga_1a2b3c4d5e 海贼王
./venera_netmatic --headless --json categories list komga_1a2b3c4d5e
./venera_netmatic --headless --json categories get komga_1a2b3c4d5e 漫画 --param <libraryId>
./venera_netmatic --headless --json comic get komga_1a2b3c4d5e <seriesId>
./venera_netmatic --headless --json multi-search 全彩 校园 --sources '["komga_1a2b3c4d5e"]'
./venera_netmatic --headless --json downloads add komga_1a2b3c4d5e <seriesId> --chapters '["<bookId>"]'
```

通过 HTTP API / MCP：`libraries list` 是只读命令（只读 token 可用）；`libraries test`（会用保存的凭据访问服务器）和 `libraries add/refresh/remove` 需要可写 token。服务模式不接受 `--credentials-file`/`--credentials-stdin`（与漫画源登录相同的安全限制），因此需要认证的服务器请用下列方式之一添加：

1. 在 GUI 中添加后，把配置随数据目录导入 worker（见 [Docker 与 Headless 服务](docker_headless.md#配置漫画源和-nas)）；
2. 暂停 worker 后用一次性 CLI 添加，例如 Docker：

```bash
docker compose stop worker
docker compose run --rm -T --no-deps worker \
  libraries add komga 家里Komga http://komga:25600 --credentials-stdin < komga.json
docker compose start worker
```

容器中的 `localhost` 指向容器本身，请使用 Komga/Kavita 的局域网地址或同一 Compose 网络中的服务名。

## 四、常见问题

- **阅读器提示 401**：检查用户名、密码；GUI 中修改后需点“应用”。
- **阅读器看不到 NAS 书库**：确认已执行过 NAS 同步（生成了 `_venera/library-index.json`），并开启“包含 NAS 书库”。
- **远程书库测试失败 “The server did not return JSON”**：地址填成了网页路径或 OPDS 路径。Komga/Kavita 类型只填服务器根地址。
- **远程书库测试失败“服务器拒绝了凭据（HTTP 401）”**：Komga 检查用户名/密码或 API 密钥；Kavita 填的是 Auth Key（用户设置 → Auth Keys），不是登录密码。
- **Kavita 里看不到作者、标签，系列名是文件夹名**：Kavita 书库默认可能未开启“启用元数据（ComicInfo）”，在 Kavita 的书库设置中开启后重新扫描。Venera OPDS 服务导出的 CBZ 会在 `ComicInfo.xml` 写入作者（`<Writer>`）、系列、话数和标签。
- **Kavita 封面或图片 401**：确认 Auth Key 未过期（`/api/Plugin/authkey-expires`）。
- **OPDS 远程书库打开某本书提示“服务器只提供 Venera 无法阅读的格式”**：该书只有 EPUB/PDF/CBR，Venera 不支持这些格式；请改用 Komga/Kavita 类型连接，由服务器提取页面。Headless 下载这类书返回 `unsupported_format`（不可重试）。
- **经反向代理访问 OPDS 服务时，一个人输错密码导致所有人都被暂停**：代理没有转发客户端地址。请在代理中设置 `X-Forwarded-For`（或 `X-Real-IP`），见上文“同一客户端 10 次错误”的说明。
