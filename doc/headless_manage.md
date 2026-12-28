# Headless 管理命令

**简体中文** | [English](headless_manage.en.md)

本文说明 Headless 中与 App 功能对应的管理命令：收藏与收藏夹、阅读历史、从漫画源列表安装或更新漫画源、探索页、章节图片（让 AI 看图）以及追更总览。任务结果推送（Webhook）见 [任务结果推送](task_notify.md)。

这些命令在 Linux、macOS、Windows 的单次 CLI（`--headless`）、常驻 worker（`service serve`）、HTTP 网关、MCP 工具以及 Docker 中用法一致。它们读写的是与 GUI 相同的数据：收藏写入同一个收藏数据库，漫画源安装沿用 App 漫画源页面的逻辑，图片读取沿用阅读器的加载流程（包括源脚本提供的请求头与图片解扰），已下载的章节直接读本地文件。Android、iOS 没有 Headless，对应功能在 App 界面中操作。

命令格式、输出结构、退出码等通用规则见 [Headless CLI](headless_doc.md)。下面的示例省略可执行文件前缀，例如 Linux 上完整写法为 `./venera_netmatic --headless --json favorites add picacg 123 --folder 追更`。

## 命令一览

| 命令 | 读/写 | 说明 |
|---|---|---|
| `favorites add <sourceKey> <comicId>` | 写 | 加入本地收藏夹；`--folder NAME`（省略时使用 App 设置的“快速收藏”收藏夹），`--create-folder` 在收藏夹不存在时创建 |
| `favorites remove <sourceKey> <comicId>` | 写 | 从 `--folder` 移除；不传 `--folder` 时从所有收藏夹移除 |
| `favorites move <sourceKey> <comicId>` | 写 | 从 `--folder` 移到 `--to` |
| `favorites find <sourceKey> <comicId>` | 读 | 这本漫画在哪些收藏夹中 |
| `favorites create-folder <name>` | 写 | 新建收藏夹 |
| `favorites delete-folder <name>` | 写 | 删除收藏夹及其中的收藏记录（不删除已下载文件）；需要 `--yes`，否则返回 `confirmation_required` |
| `favorites rename-folder <name> <newName>` | 写 | 重命名收藏夹 |
| `history remove <sourceKey> <comicId>` | 写 | 删除一条阅读历史 |
| `sources available` | 读 | 读取设置中的漫画源列表，标出已安装、已安装版本和可更新；`--builtin` 改为列出 App 内置漫画源；支持 `--query/--offset/--limit` |
| `sources install <sourceKey>` | 写 | 从漫画源列表按 key 安装；`--builtin` 安装内置漫画源；单次 CLI 另可用 `--url URL` 安装指定脚本 |
| `sources update <sourceKey>` | 写 | 更新一个已安装的漫画源（全部更新仍用 `updatescript all`） |
| `sources remove <sourceKey>` | 写 | 删除漫画源脚本；收藏、历史和已下载文件保留 |
| `explore list <sourceKey>` | 读 | 漫画源的探索（首页）页面及分页方式 |
| `explore get <sourceKey> <title>` | 读 | 读取一个探索页；`--page N` 或 `--cursor VALUE`；`--with-description` 返回简介 |
| `comic pages <sourceKey> <comicId>` | 读 | 一个章节的图片列表；`--chapter ID`，省略时为第一章 |
| `comic image <sourceKey> <comicId>` | 读 | 读取一页图片并以 base64 返回；`--chapter ID --page N --max-width PX`；单次 CLI 可用 `--output FILE` 写入文件 |
| `updates status` | 读 | 追更总览：有新章节、从未检查、到期待检查、漫画源缺失；`--folder/--only-new/--query/--offset/--limit` |
| `updates mark-read [<sourceKey> <comicId>]` | 写 | 清除一本或整个追更收藏夹的“有更新”标记；`--folder` |

`sourceKey` 为 `local` 时表示本地导入的漫画（与 `library list` 中的 `sourceKey` 相同），`comic get`、`comic chapters`、`comic pages` 和 `comic image` 直接读本地书库。参数说明也可以用 `help <命令>` 查看，例如 `help favorites add`。

`comic image` 返回漫画源提供的原格式。格式是 JPEG、PNG、GIF 或 WebP 时，MCP 返回图片内容；其他格式（例如 AVIF）MCP 返回文字说明，可以用命令行的 `--output FILE` 保存。

## 收藏与收藏夹

```bash
# 查看现有收藏夹
favorites list
# 加入收藏夹；收藏夹不存在时一并创建
favorites add picacg 5f1a2b --folder 追更 --create-folder
# 查看这本漫画在哪些收藏夹中
favorites find picacg 5f1a2b
# 移动、移除
favorites move picacg 5f1a2b --folder 追更 --to 已读完
favorites remove picacg 5f1a2b --folder 已读完
favorites remove picacg 5f1a2b            # 从所有收藏夹移除
# 收藏夹管理
favorites create-folder 稍后阅读
favorites rename-folder 稍后阅读 待看
favorites delete-folder 待看 --yes
```

- `favorites add` 会先读取一次漫画详情，用详情中的标题、作者、封面和标签写入收藏，与在 App 详情页点“收藏”相同。加入的是 App 设置中的追更收藏夹时，会同时记录漫画的更新时间，之后 `updatesubscribe` 和 App 的追更检查可以据此判断新章节。
- 已在该收藏夹中时返回 `status: skipped`，不重复写入。结果中的 `folders` 为操作后包含这本漫画的全部收藏夹。
- 收藏夹名称为 1–100 个字符，不能包含英文双引号 `"`，不能使用数据库保留的名称（`folder_order`、`folder_sync`、以 `sqlite_` 开头）。名称不区分英文大小写，已有 `ABC` 时新建 `abc` 返回 `already_exists`。
- 删除或重命名的收藏夹若被设为“快速收藏”或“追更收藏夹”，设置会一起清空或改名。
- 这里管理的是本地收藏。漫画源网站上的账号收藏（网络收藏）见 [Headless 账号互动](headless_account.md)。

## 阅读历史

```bash
history list --query 关键词
history remove picacg 5f1a2b
```

## 从漫画源列表安装或更新

```bash
# 列出可安装的漫画源及更新状态
sources available
sources available --query 哔咔
# 按 key 安装、更新、删除
sources install picacg
sources update picacg
sources remove picacg
# App 内置漫画源，不需要列表地址
sources available --builtin
sources install copy_manga --builtin
# 仅单次 CLI：安装指定地址的脚本
sources install --url https://example.com/my_source.js
```

- 漫画源列表地址取自 App 设置中的“漫画源列表”（`comicSourceListUrl`），与 App 漫画源页面的列表相同。`sources available` 的结果包含 `installed`、`installedVersion` 和 `updateAvailable`，并同步到 App 的“可更新”提示。
- 安装后与在 App 中添加漫画源相同，会把该源加入探索、分类、收藏和搜索页面。已安装时返回 `status: skipped`，请改用 `sources update`。
- 更新失败时保留旧版脚本，不会让该源消失。
- 远程书库（Komga、Kavita、OPDS）没有脚本，`sources update/remove` 返回 `unsupported`，请用 `libraries` 命令管理。
- 为避免远程客户端安装任意脚本，`service serve`、HTTP 网关和 MCP 只接受列表或内置漫画源中的 key，`--url` 仅限单次 CLI。
- 内置漫画源的安装与更新规则见[内置漫画源](comic_source_collection.md)。
- 安装、更新、删除会重新加载漫画源，执行时 worker 会暂停接收新的查询，等已有查询结束后再进行（与 `updatescript all` 相同）。

## 探索页

```bash
explore list picacg
explore get picacg 首页
explore get somesource 最新 --page 2
```

- `explore list` 返回每个探索页的 `title`、`type` 和分页方式 `pagination`（`page`、`cursor` 或 `none`）。
- 多分区页面（`singlePageWithMultiPart`）返回 `parts`，每个分区有 `title`、`items`，以及可选的 `viewMore` 目标（格式与 `tags resolve` 的 `target` 相同，可交给 `search` 或 `categories get` 继续查询）。
- 普通列表页返回 `items` 与 `maxPage` 或 `nextCursor`；混合页面返回按页的 `parts`。
- 列表结果与搜索相同，默认不含简介，加 `--with-description` 返回。

## 章节图片：让 AI 看图

```bash
# 章节列表
comic chapters picacg 5f1a2b
# 某章节的图片列表（省略 --chapter 为第一章）
comic pages picacg 5f1a2b --chapter 3
# 读取第 1 页；结果中的 image.base64 即图片内容
comic image picacg 5f1a2b --chapter 3 --page 1
# 缩小到 800 像素宽，减少 AI 读取的数据量
comic image picacg 5f1a2b --chapter 3 --page 1 --max-width 800
# 仅单次 CLI：写入文件而不返回 base64
comic image picacg 5f1a2b --page 1 --output /tmp/page1.png
```

- 章节已下载到本地书库时直接读取本地文件（`local: true`），不访问漫画源；本地导入的漫画用 `sourceKey` `local`。未下载时按阅读器的方式向漫画源请求，包括源脚本提供的请求头和图片解扰，并经过与其他查询相同的按源节流。
- `comic pages` 返回 `totalPages` 和每页的 `page` 序号（网络章节另附源提供的 `imageKey`）。同一章节的图片列表在 worker 内缓存 10 分钟，逐页调用 `comic image` 不会重复请求章节列表。
- `comic image` 返回 `mimeType`、`width`、`height`、`bytes`、`originalBytes`、`resized` 与 `image: {mimeType, base64}`。原图超过约 1.2 MB 时会自动缩小（最宽 1600 像素，必要时继续缩小）并转为 PNG，保证结果能通过 worker 与网关之间的通道；指定 `--max-width` 时按该宽度缩小。宽或高超过 8000 像素的图片（例如条漫长图）也会等比缩小到 8000 像素以内，因为有些 AI 模型不接收更大的图片。仍然过大时返回 `image_too_large`。
- MCP 工具 `venera_comic_image` 会把图片作为 MCP 图片内容返回，支持看图的 AI 客户端可以直接看到这一页；`venera_comic_pages` 返回页数。
- 网关的输出规则（标签隐藏、整本排除等）只作用于文字字段，不会检查或遮挡图片内容；只读 token 也可以读取图片。如果某个客户端不应看到漫画图片，请不要让它使用 `comic image`。
- `--output` 会写入本机文件，因此仅限单次 CLI，`service serve` 和 HTTP 网关会拒绝。

## 追更总览

```bash
# 追更收藏夹概况（默认使用 App 设置的追更收藏夹）
updates status
updates status --only-new
updates status --folder 追更 --query 作者名 --limit 20
# 检查更新（已有命令），结果中 failures 列出检查失败的作品
updatesubscribe
# 读完后清除“有更新”标记
updates mark-read picacg 5f1a2b
updates mark-read                 # 整个收藏夹
```

`updates status` 的 `summary` 包含：

| 字段 | 含义 |
|---|---|
| `total` | 追更收藏夹中的作品数 |
| `withNewUpdates` | 有新章节、尚未标记已读的作品数 |
| `neverChecked` | 从未检查过更新的作品数 |
| `due` | 上次检查已超过 1 天、待再次检查的作品数 |
| `sourceMissing` | 漫画源未安装、无法检查的作品数（可考虑换源） |
| `oldestCheck` / `newestCheck` | 最早与最近一次检查时间（UTC） |

每个作品的 `state` 为 `updated`、`neverChecked`、`due`、`upToDate` 或 `sourceMissing`，列表中有新章节的排在最前。`updatesubscribe` 的结果新增 `failures` 数组，列出本次检查失败作品的 `id`、`sourceKey`、`title` 和 `error`，便于重试或换源。

## HTTP 网关与 MCP

HTTP 用法与其他命令相同，例如：

```bash
curl -s -H "Authorization: Bearer $(cat /private/api-token)" \
  -H 'Content-Type: application/json' \
  -d '{"args":["favorites","add","picacg","5f1a2b","--folder","追更"]}' \
  'http://127.0.0.1:8080/v1/commands?wait=30'
```

对应的 MCP 工具：

| 工具 | 对应命令 |
|---|---|
| `venera_sources`（`available: true`） | `sources available` |
| `venera_source_manage` | `sources install/update/remove`（写入） |
| `venera_explore` | `explore list/get` |
| `venera_comic_pages` | `comic pages` |
| `venera_comic_image` | `comic image`，以图片内容返回 |
| `venera_updates` | `updates status` |
| `venera_favorite` | `favorites add/remove/move`（写入） |
| `venera_favorite_folder` | `favorites create-folder/delete-folder/rename-folder`（写入） |

`favorites find`、`history remove`、`updates mark-read` 等未单独封装的命令可用 `venera_command` 提交。只读 token 只能执行读命令（上表中标为“读”的命令），写入工具不会出现在只读 token 的工具列表中。

## 排队与并发

- 读命令（`sources available`、`explore`、`comic pages/image`、`favorites find`、`updates status`）属于交互查询，可越过排队的写请求，最多与其他查询并发执行。
- 收藏、历史和追更标记等写命令是一次性的短数据库操作，执行时不阻塞查询。
- 漫画源安装、更新和删除需要独占：worker 会等已有查询结束后再执行。
- `comic image`、`sources install/update/available` 默认执行上限 2 分钟，可用 `--timeout` 调整。
