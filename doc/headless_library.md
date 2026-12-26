# Headless 本地书库、下载队列、历史与图片收藏

**简体中文** | [English](headless_library.en.md)

这些命令让脚本和 AI 管理运行 Venera 的这台设备上已有的内容：已下载和导入的漫画、下载队列、阅读历史和图片收藏。它们通过 CLI、HTTP API（`/v1/commands`）和 MCP 使用，Docker 部署相同。

下面的例子省略了开头的 `venera_netmatic --headless --json`。`<源>` 和 `<漫画ID>` 来自 `library list`、`downloads list` 或搜索结果；本地导入的漫画，源是 `local`。

删除类命令必须带 `--yes`（MCP 工具传 `confirm=true`），否则返回 `confirmation_required`，并说明将删除什么。删除无法撤销。

## 磁盘占用

```bash
# 书库总占用、图片缓存占用，以及按占用从大到小排列的漫画
library size --limit 20
library size --query 关键词

# 一本漫画各章节的占用
library size <源> <漫画ID>
```

结果中的 `libraryBytes`、`cacheBytes` 和 `bytes` 单位是字节，`libraryPath` 是书库所在文件夹。书库很大时需要一些时间。

## 删除已下载的漫画

```bash
# 删除整本漫画和它的文件
library delete <源> <漫画ID> --yes

# 只删部分章节；章节 ID 见 library size <源> <漫画ID>
library delete <源> <漫画ID> --chapters '["1","2"]' --yes

# 从书库移除但保留文件
library delete <源> <漫画ID> --keep-files --yes
```

- 删除整本漫画时，本地收藏和阅读记录中的对应条目也会删除；`--keep-records` 保留它们。
- 漫画还在下载队列中时返回 `download_queued`，先用 `downloads remove` 移除。
- 与另一本漫画共用的文件夹会保留，结果中的 `directoryExists` 为 `true`。

## 导入漫画

路径指的是**运行 Venera 的那台机器**上的路径，通过 HTTP API 或 MCP 调用时也一样。Docker 部署时，先把文件放进 worker 的数据卷，例如：

```bash
docker compose cp ./漫画.cbz worker:/data/漫画.cbz
```

```bash
# 单个压缩包（CBZ、ZIP、7Z、CB7），或一个装着多个压缩包的文件夹
library import /path/漫画.cbz
library import /path/压缩包文件夹

# 一个文件夹是一本漫画（子文件夹是章节）
library import /path/某本漫画 --type folder
# 文件夹里每个子文件夹是一本漫画
library import /path/很多漫画 --type folders

# 导入 EhViewer 的下载目录和它导出的数据库
library import /path/download --ehviewer-db /path/export.db
```

| 选项 | 含义 |
|---|---|
| `--type` | `auto`（默认）、`archive`、`archives`、`folder`、`folders`。只含子文件夹的目录可能是一本分章节的漫画，也可能是很多本漫画，`auto` 不会猜测，需要指定 |
| `--folder <收藏夹>` | 同时加入这个本地收藏夹 |
| `--no-copy` | 不复制文件夹，直接登记原位置。原文件夹移动或删除后漫画就打不开。之后用 `library delete` 会删除这个原文件夹，只想移出书库请加 `--keep-files` |

书库中已有同名漫画时跳过。没有导入任何内容时状态为 `skipped`；部分失败时返回 `partial_failure`，`failed` 列出原因。

如果书库文件夹里有漫画文件、书库列表中却没有（例如手动复制进去的），用 `library restore` 重新登记，编号和来源按[恢复本地下载](data_recovery.md#恢复本地下载)的方式认回；读不出来的漫画同样列在 `failed`，其余照常登记。

## 导出 CBZ、PDF、EPUB

```bash
library export <源> <漫画ID>                         # CBZ
library export <源> <漫画ID> --format pdf
library export <源> <漫画ID> --format epub --output /path/文件夹
```

- 默认保存到数据目录下的 `exports/`，文件名取漫画标题；同名时依次编号为 ` (2)`、` (3)`。结果中的 `path` 是实际保存位置。
- `--output` 可以是文件夹或文件名，只有命令行能用；HTTP API 和 MCP 固定保存到 `exports/`。
- 文件已存在时返回 `already_exists`，`--replace` 覆盖。
- HTTP API 不提供下载导出文件。Docker 部署时用 `docker compose cp worker:<path> .` 取出。

## 下载队列：暂停单本、调整顺序

```bash
downloads pause <源> <漫画ID>
downloads unpause <源> <漫画ID>

# top、bottom、up、down，或从 1 开始的位置
downloads move <源> <漫画ID> top
```

- 暂停单本后，队列跳过它继续下载其他漫画；正在下载这一本时会停下，已下载的页面保留。`unpause` 后从停下的地方继续。
- 移动顺序不会打断正在下载的漫画，它下完后按新顺序取下一本。
- 暂停状态重启后仍然保留。它只对 Headless 生效，图形界面的下载队列不识别它。
- 这三个命令可以在下载进行中执行，不必排队等待。

## 清空阅读历史

```bash
history clear --yes                 # 全部清空
history clear --unfavorited --yes   # 保留收藏夹中漫画的记录
```

删除单条用 `history remove`，见 [Headless 管理命令](headless_manage.md)。

## 图片收藏

图片收藏是阅读时收藏的单页图片（在线漫画）。

```bash
image-favorites list --limit 20

# 页码从 1 开始；有章节的漫画用 --chapter 指定章节 ID（见 comic chapters）
image-favorites add <源> <漫画ID> 3 --chapter <章节ID>

# 删除一页；不带 --page 时删除这本漫画或这一章的全部收藏，需要 --yes
image-favorites remove <源> <漫画ID> --chapter <章节ID> --page 3
image-favorites remove <源> <漫画ID> --yes
```

一章第一次收藏时，第 1 页会同时作为封面记录下来（结果中 `cover` 为 `true`），与图形界面一致。

## 只同步一本漫画到 NAS

```bash
nas upload <连接ID> <源> <漫画ID>
```

不带后两个参数时同步整个书库。连接 ID 来自 `nas list`。其余行为与全库同步相同，见 [Headless 使用说明](headless_doc.md)。

## HTTP API 与 MCP

```bash
curl -s -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"args":["library","export","<源>","<漫画ID>","--format","epub"]}' \
  'http://127.0.0.1:8080/v1/commands?wait=60'
```

MCP 工具：

| 工具 | 动作 |
|---|---|
| `venera_library_manage` | `size`、`delete`、`import`、`restore`、`export`、`clearHistory` |
| `venera_queue_item` | `pause`、`unpause`、`move` |
| `venera_image_favorites` | `list`、`add`、`remove` |

单本 NAS 同步用 `venera_command`，例如 `{"args":["nas","upload","<连接ID>","<源>","<漫画ID>"]}`。只读 token 只能查看占用（`library size`）和图片收藏（`image-favorites list`）。

持有读写 token 的调用者可以让 Venera 读取导入路径指向的文件、删除书库内容。只把它交给你信任的脚本和 AI。
