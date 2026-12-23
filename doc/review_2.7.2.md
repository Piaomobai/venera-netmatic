# 2.7.2 修复验收清单

**简体中文** | [English](review_2.7.2.en.md)

本清单记录从 2.7.1+21（`3b016c9`）升级到 2.7.2+22 的改动。20 项中修复 19 项，R07 保留原设计。这是 2.7.2 发布时的记录，之后版本的改动见[更新日志](../CHANGELOG.md)。下面列出可重复核对的行为。升级步骤与异常处理见[多设备同步与故障恢复](webdav_sync.md)。

## NAS 书库

使用 [NAS 一致性测试](../test/nas_consistency_test.dart) 和 [Headless 端到端测试](../tool/headless_smoke_test.py)。测试设备使用各自独立的配置目录。

| 编号 | 验收条件 |
|---|---|
| R01 | A、B 两本本地书的数字编号相同。下载 B 后 A 的数据库记录和图片不变，再下载 B 复用第一次分配的标识。 |
| R04 | 两端分别上传同书的不同章节，调换上传顺序也保留两边的章节。分组移动后章节不重复。 |
| R05 | 第一端持有写锁时，第二端停止写入，错误信息显示持锁设备。释放锁后第二端可重新读取索引并提交。中断残留的锁在心跳停止 10 分钟后由下一个写入端自动接管，也可用应用内「解除 NAS 书库锁定」或 Headless `nas unlock --yes` 立即移除。锁被接管的原写入端停止上传，不写入清单和索引。 |
| R06 | 更换目标、删除连接或远端修订变化后，旧标记失效。详情页仍可重新下载。 |
| R07 保留 | NAS 应用数据备份保留漫画源状态，可能包含明文账号、密钥或会话。请限制共享目录权限。关闭 WebDAV 自动同步不会关闭 NAS 任务。 |
| R12 | 只有封面、清单列出的页面缺失或摘要不完整时停止安装。旧库无清单时不能标为校验通过，新库丢失清单后停止写入。 |
| R16 | 文件归属使用最长完整目录前缀，按目录查询。传输结束后统一提交清单，提交失败不推进书库索引或同步标记。这项检查统计操作次数，未测量真实 NAS 吞吐量。 |

## 应用数据与阅读记录

使用[数据同步测试](../test/data_sync_test.dart)。WebDAV 测试在本机临时服务上执行，恢复测试使用可丢弃的文件和数据库。

| 编号 | 验收条件 |
|---|---|
| R02 | 关闭自动同步后不会自动传输。已排队的自动上传在写入前再次检查开关。只保存连接不发起同步，手动操作仍可用。 |
| R03 | 首次上传从 0 到 1，已有版本从 7 到 8。文件与包内版本一致。重复下载报告未变化，上传失败不推进本地版本。 |
| R13 | 模拟恢复后期失败及进程中断，恢复前的数据库、设置和漫画源能一起回滚。损坏的设置可回退到副本，回退时保持自动同步关闭。 |
| R15 | 连续记录第 2 页和第 8 页后立即导出，备份中应为第 8 页。退出阅读器时等待进度提交。 |

## 定时任务、下载与缓存

使用[排行与持久化测试](../test/durable_ranking_test.dart)。设置步骤见[定时任务](scheduled_tasks.md)。

| 编号 | 验收条件 |
|---|---|
| R08 | 模拟队列文件写入失败，任务不显示、不启动、不会被记为已下载，恢复可写后可重试。 |
| R14 | 榜首连续失败或应用重启后仍能处理榜尾。只开启收藏后再开启下载，仍可下载已收藏的书。 |
| R17 | 已有 SQLite 缓存库升级后，按目录和文件名查询、按过期时间清理均能使用匹配索引。 |
| R18 | 千页下载的进度更新不改写整份下载计划。重启时若第 8 页缺失，从缺口恢复。 |

## Headless 与发布

| 编号 | 验收条件 |
|---|---|
| R09 | [队列测试](../test/headless_service_queue_test.dart)验证合并执行的两个幂等键在重启后都能找回原请求。 |
| R10 | [节流测试](../test/request_throttle_test.dart)验证排队时取消不再启动。超时的回调未结束前，同源请求不会重叠，其他源仍可执行。 |
| R11 | [扫描测试](../test/headless_multi_search_test.dart)验证结果不超过上限。中途截断后使用页码与偏移或游标续查，末页不再返回可用的下一位置。 |
| R19 | 对照[命令行文档](headless_doc.md)与 [MCP 接入说明](headless_ai.md)检查续查参数。单书与整库上传共用传输逻辑，多个筛选入口共用扫描判断。 |
| R20 | [发布工作流](../.github/workflows/test-release.yml)依赖同一提交的[检查工作流](../.github/workflows/analyze.yml)。检查包含静态分析、Flutter 和 Python 测试，日志中出现未初始化异常也会失败。实际发布需在 GitHub 上单独验证。 |

## 本地复测

在仓库根目录执行。Linux 需提供 SQLite 动态库。

```sh
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub -r expanded -j 4
python3 -B tool/headless_gateway_test.py
python3 -B tool/headless_client_test.py
python3 -B tool/headless_gateway_ai_test.py
```

macOS 可用下面的命令测试打包后的程序。脚本在沙盒临时目录内创建独立的测试配置。

```sh
flutter build macos --release --no-pub
python3 -B tool/headless_smoke_test.py \
  --executable "$PWD/build/macos/Build/Products/Release/Venera Netmatic.app/Contents/MacOS/Venera Netmatic" \
  --profile-root "$HOME/Library/Containers/com.piaomobai.veneranetmatic/Data/tmp"
```

Linux 容器的命令行、服务、登录和 Compose 测试见 [Docker 验证](docker_headless.md#验证)。连接实际存储设备前，建议用独立的测试共享目录复查 R05 和 R12，特别是同名目录的独占创建和改名行为。
