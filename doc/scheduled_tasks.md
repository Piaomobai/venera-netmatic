# 定时任务、排行监控与静默增量下载

**简体中文** | [English](scheduled_tasks.en.md)

本文除使用方法外，还包含 `lib/foundation/scheduler/` 的历史设计与验证记录。最初的设计针对 Windows 上的 Venera 1.6.3，下文的测试数量和构建日志反映的是当时的开发阶段。当前的命令和部署方法见 [Headless CLI](headless_doc.md#定时任务)。

## 排行监控使用方法

1. 打开「定时任务」，新增排行监控，选择来源、榜单、页数和运行周期。建议先把每轮上限 `maxNewPerRun` 设为 2。
2. 开启自动收藏，填写收藏夹，运行两次。在榜单保持不变且至少有三本书时，第二轮会继续处理后面的书。收藏记录按来源和目标收藏夹区分，删除收藏后若要重新收录，可清除记忆。
3. 需要下载时再开启自动下载。收藏记录不占用下载名额。下载任务持久化后才会记为已处理。已排队的条目仍需在下载页面检查实际完成状态。
4. 运行记录中的 `detailFailures` 是详情读取失败数，`actionFailures` 是收藏或下载交接失败数，`leftForNextRun` 为尚未完成本轮所需操作的书数。失败会保留重试机会，未尝试的书先处理。持续在榜的已处理条目每次被观察到都会刷新时间，离榜达到 `forgetAfterDays` 才会过期，设为 0 关闭过期清理。

下载计划保存在 `downloading_tasks.json`。图片下载进度另存为 `progress-<计划 ID>.json`。每完成 16 页或距上次检查点超过 5 秒后完成下一页时保存，章节结束、暂停、进入后台和正常关闭时也会尝试保存。恢复时从已记录的连续非空页面继续，发现缺页会回退。强制结束进程可能需要重下尚未记录的页面。

## 运行规则

- 任务一次只运行一个。手动点「立即运行」时如果已有任务在运行，会提示稍后再试。
- 间隔排程为 5 分钟到 366 天。Cron 排程在一次运行结束后至少再等 5 分钟，例如 `* * * * *` 实际每 5 分钟运行一次。
- Cron 的日期和星期与 Vixie cron 一致：两者都不是以 `*` 或 `?` 开头时，满足任一即运行；否则两者都要满足，例如 `0 0 */2 * MON` 表示日期为单数的周一。
- 夏令时结束时重复的那一个小时内，Cron 任务不会再次运行。
- 设备时钟被调错又改回后，停留在很久以后的下次运行时间会自动重新计算。
- 「应用启动时运行」在任务 5 分钟内刚运行过时不会再次触发。
- Android 和 iOS 上，应用在后台时不会启动新任务，回到前台后再运行到期任务。
- 停止任务或删除正在运行的任务会取消本次运行。停止不计入连续失败次数，增量下载下次从中断处继续。
- 重试次数按每次计划运行计算：一轮重试用完后，下一次计划运行失败仍会重试。

### 漫画源报错与限流

增量下载、排行监控和追更遇到限流（HTTP 429 等）时，本轮立即停止请求该漫画源；其他错误（例如登录过期）连续 5 次后同样停止。单部漫画不存在（404）不计入。限流后不做快速重试，等下一次计划运行。追更的后台检查会在 1 小时内跳过这个漫画源，手动检查不受影响。

## 目标

1. 一个带持久化任务定义和运行记录的调度引擎。
2. 一个定期扫描漫画源排行分类、发现新上榜条目的排行监控。
3. 静默增量下载：只获取上次运行之后新出现的章节，存入 Venera 现有的本地结构化存储。
4. 一个可视化的任务队列页面，用于创建、编辑、监控和停止任务。
5. 一个管理已下载书库文件的本地文件管理页面。

## 阶段

| 阶段 | 内容 | 状态 |
|---|---|---|
| 1 | Cron 引擎 + 排程模型 + 任务模型 + 存储 + 引擎 | 已分析、已测试，并用构建出的程序做过端到端验证 |
| 2 | 排行监控任务 | 分页和配置有单元测试；在 Windows GUI 中对 picacg 实际运行，验证了漫画源发现、排行读取和运行摘要 |
| 3 | 静默增量下载任务 | 增量计算和配置有单元测试；历史实测验证了排行触发的入队。新入队下载的完成情况和独立的增量 runner 仍需要有记录的实测 |
| 4 | 可视化任务队列 + 文件管理 + Headless CLI + 接入 | 已分析、有组件测试，能在构建出的应用中渲染 |

四个阶段均已实现。最初的 Windows 构建成功，调度命令可在该程序中运行。所做的检查见[历史验证结果](#验证状态)。

新增的文件：

```text
lib/foundation/scheduler/cron.dart                        CronExpression
lib/foundation/scheduler/schedule.dart                    ScheduleSpec
lib/foundation/scheduler/task.dart                        task model + runner registry
lib/foundation/scheduler/store.dart                       SQLite persistence + seen_items
lib/foundation/scheduler/engine.dart                      tick loop + run bookkeeping
lib/foundation/scheduler/tasks/builtin.dart               registerBuiltInTaskRunners()
lib/foundation/scheduler/tasks/comic_download_planner.dart incremental delta + enqueue
lib/foundation/scheduler/tasks/ranking_monitor.dart       rankingMonitor runner
lib/foundation/scheduler/tasks/incremental_download.dart  incrementalDownload runner
lib/pages/scheduler/scheduler_page.dart                   task queue UI
lib/pages/scheduler/task_editor_page.dart                 create / edit UI
lib/pages/scheduler/scheduler_home_card.dart              Home-page entries
lib/pages/storage_manager_page.dart                       file management UI
test/cron_test.dart                                       differential cron test
test/schedule_test.dart                                   schedule + task model tests
test/scheduler_engine_test.dart                           store + engine tests
test/scheduler_runners_test.dart                          runner config tests
```

修改的文件：

```text
lib/init.dart              checkUpdates() now calls _startScheduler()
lib/pages/main_page.dart   two new paneActions (scheduler, storage)
lib/pages/home_page.dart   two new Home cards
lib/headless.dart          new `scheduler` command
assets/translation.json    zh_CN and zh_TW entries (536 keys each)
windows/CMakeLists.txt     one add_compile_definitions line (see below)
tool/e2e_scheduler.py      drives the built binary for end-to-end checks
```

## 功能入口

| 功能 | 入口 |
|---|---|
| 任务队列 | 首页卡片，或导航栏中的时钟图标 |
| 创建 / 编辑任务 | 队列标题栏的“+”，或任务菜单中的“编辑” |
| 运行记录 + 最近日志 | 任务菜单中的“运行记录” |
| 文件管理 | 首页卡片，或导航栏中的存储图标 |
| 清理章节 | 存储页面中每本漫画的“管理章节” |
| Windows 上无人值守运行 | `.\venera-netmatic.exe --headless --json scheduler rundue` |

> 2.8.6 起，导航栏不再显示定时任务图标，请使用首页卡片。

当前 CLI 还支持创建、编辑任务和查询运行记录等操作。完整列表和 JSON 输出示例见 [Headless 定时任务命令](headless_doc.md#定时任务)。

`main_page.dart` 中的四个导航标签有意保持不变。增加第五个 `PaneItemEntry` 需要同步扩展 `_pages`，因为 `pageBuilder: (index) => _pages[index]` 按相同索引访问两个列表；这还会使设置页中 `appdata.settings['initialPage']` 的取值移位。因此新的入口加在 `paneActions` 中，不需要维护索引。

## 备份与恢复

应用数据备份包含定时任务：设置 → 应用 → 导出应用数据、WebDAV 上传（`webdav up`）以及 NAS 同步附带的 `app-data.venera` 都会带上 `scheduler.db`。恢复时只恢复任务本身（名称、类型、排程、配置、启用状态和上次结果），不恢复运行记录。

- 设置中手动导入：用备份中的任务替换本机所有任务，并清空本机的运行记录；正在执行的任务会先被取消。恢复后启用的任务从现在起重新计算下次执行时间。
- WebDAV 下载与自动同步（`webdav down`）：只有本机还没有任何任务时才恢复，避免多台设备共用一份备份时互相覆盖各自的任务。
- 旧版本导出的备份不含定时任务，导入后本机任务保持不变。

## 分层

`cron.dart` 和 `schedule.dart` 是纯 Dart 代码，不导入 Flutter 和 Venera 的任何内容，可以单独做单元测试。它们之上的各层都会接触应用状态。

```text
cron.dart      CronExpression: parse, matches, next          (no deps)
schedule.dart  ScheduleSpec: interval + friendly presets      (imports cron.dart)
task.dart      task definitions, run records, runner registry (imports schedule.dart)
store.dart     SQLite persistence                            (imports sqlite3, app.dart)
engine.dart    tick loop, due-task dispatch, run bookkeeping  (imports all of the above)
tasks/*.dart   concrete runners (ranking monitor, incremental download)
```

## 验证状态

**历史 Windows 构建与测试结果**

```text
Flutter 3.47.3 (stable) · Dart 3.13.3 · Rust 1.85.1 (pinned by rust-toolchain.toml)
flutter pub get        OK
flutter analyze        13 issues, 0 of them in scheduler/storage/headless code
flutter test           193 tests, all passing, 0 skipped
flutter build windows --release  OK -> build\windows\x64\runner\Release\venera-netmatic.exe
```

这次验证使用的 ZIP 包含 49 个条目，SHA-256 为 `6fed2554baa7f0d4d6b83f6629940fba467919cd8e5e2c89e91c6a1b3b99799f`。其中的 `data/app.so` 与构建输出做过比对。该哈希只对应那一次的测试产物，之后的每个压缩包即使文件名相同，也要单独核对版本和哈希。

### Windows 构建前提

构建需要四样东西，其中三样在当时的开发机上没有：

1. **Windows 开发者模式。** Flutter 用目录符号链接注册插件，非特权进程只有在开启开发者模式后才能创建符号链接。未开启时构建会立即停止，并提示 "Building with plugins requires symlink support"。可用 `start ms-settings:developers` 打开设置，或执行：
   ```powershell
   reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock" /t REG_DWORD /f /v AllowDevelopmentWithoutDevLicense /d 1
   ```
   注意：即使开启了开发者模式，PowerShell 的 `New-Item -ItemType SymbolicLink` 仍会失败，因为该命令不传递 `SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE` 标志。`mklink /D` 可以成功，Flutter 也可以。用 `New-Item` 检测开发者模式会得到错误的否定结果。
2. **NuGet**，`flutter_inappwebview_windows` 需要它来获取 `Microsoft.Windows.CppWinRT`、`Microsoft.Web.WebView2` 等包。安装命令：`winget install --id Microsoft.NuGet`。
3. **Rust**，因为 `rhttp` 通过 cargokit 编译原生代码。安装命令：`winget install --id Rustlang.Rustup`，首次使用时会自动安装项目固定的 1.85.1 工具链。
4. **带 C++ 工作负载的 Visual Studio**：当时已有 VS 18 Build Tools。

### 为构建所做的一处项目改动

`windows/CMakeLists.txt` 增加了一行 `add_compile_definitions`：

```cmake
add_compile_definitions(_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS)
```

`local_auth_windows` 包含已弃用的 `<experimental/coroutine>` 头文件，而 MSVC 14.5x（Visual Studio 18）把该弃用警告提升为硬错误（STL1011），导致构建中止。这一行正是错误信息本身建议的处理方式。它必须在 `flutter/generated_plugins.cmake` 添加插件子目录之前设置，因为 `add_compile_definitions` 只影响之后创建的目标。它只作用于 Windows 构建，不涉及 Dart 代码。

### 对构建产物的端到端验证

`tool/e2e_scheduler.py` 驱动的是真实可执行文件，不是测试框架：

```text
venera-netmatic.exe --headless scheduler list     -> {"total":0,...,"tasks":[]}
# insert one due task into the app's own scheduler.db, then:
venera-netmatic.exe --headless scheduler list     -> {"total":1,"enabled":1,...}
venera-netmatic.exe --headless scheduler rundue   -> lastState "skipped", lastRunAt set,
                                            nextRunAt advanced by exactly the
                                            interval, minute-truncated
# task_runs row: state=skipped, duration=0.021s,
#   message="No installed comic source exposes a ranking list"
```

这一过程在 Windows 程序中完整走过了 SQLite 表结构（`scheduled_tasks`、`task_runs`、`seen_items`）、任务序列化往返、到期任务分发、runner、重新排程和运行记录持久化。结果是 "skipped" 而不是 "failed"，这是正确的：没有安装漫画源，排行监控没有可扫描的内容。

不带参数启动 GUI 并放置 20 秒，stderr 没有异常：应用启动、初始化每个管理器，并渲染包含两张新卡片的首页。

#### 对真实漫画源

之后又用真实漫画源验证了排行监控。安装 Pica（哔咔）漫画源后，从 GUI 运行 `rankingMonitor` 任务，得到：

```text
Running task "E2E ranking scan"
uri: https://picaapi.picacomic.com/comics/leaderboard?tt=H24&ct=VC
statusCode: 200
Task "E2E ranking scan" finished: success
last_summary: {"sourcesScanned":1,"optionsScanned":1,"failedOptions":0,
               "comicsListed":40,"newComics":0,"processed":0,
               "favorited":0,"queuedForDownload":0,"detailFailures":0}
```

可见完整路径可用：漫画源发现、排行列表分页（`load`，从 1 开始）、`Res.subData` 处理、已见条目表和摘要。用户反馈从界面触发的增量下载也能工作。

### 任务实际何时运行

引擎由进程内定时器驱动，因此只在应用打开时运行。有两个机制弥补这一点：

* **逾期补跑（始终启用）。** 应用关闭期间错过的任务，会在下一次检查时运行。已做端到端验证：每天 12:00 的任务，在 12:24 打开应用时补跑。
* **`runOnStart`（可选，按任务设置）。** 启动时把已启用的任务标为到期，即使它的下次运行时间还没到。它覆盖补跑无法处理的情况：间隔比通常的使用时长更长，应用打开期间永远等不到运行时间。

第一次检查在引擎启动 `initialCheckDelay`（3 秒）后进行，不必等满一个 `tickInterval`（20 秒），所以启动时的运行会在几秒内发生。用 `tool/probe_run_on_start.py` 做过端到端验证：下次运行时间在 4 小时之后、只设置了 `runOnStart` 时，任务在**启动后 5.8 秒**运行，然后重新排到正常时间。

以前这次检查要等满一个周期。这段延迟加上首次启动较慢（QuickJS 解析已安装的漫画源），使逾期任务在 40 秒的观察窗口内看起来完全没有运行。

**启动时会结束被中断的运行。** 运行中途被终止时不会执行到 `finishRun`，会留下两处不一致的记录：任务的 `lastState` 停留在 `running`，对应的 `task_runs` 行也**永远**停留在 `running`。引擎原本已会修复任务，但历史行仍显示为只有开始、没有结束的运行，而运行记录界面显示的正是它。现在启动时调用 `SchedulerStore.closeInterruptedRuns()`，把这些行标为 `cancelled` 并写入 `finished_at`（使用 `MAX(started_at, now)`，所以不会早于 `started_at`）。该操作是幂等的，第二次启动不会再改动。

| 测试文件 | 覆盖内容 |
|---|---|
| `cron_test.dart` | `CronExpression`，包括差分对照 |
| `schedule_test.dart` | `ScheduleSpec`、`TaskDefinition`、`TaskRetryPolicy` |
| `scheduler_runners_test.dart` | runner 注册、标识、配置校验 |
| `download_planner_test.dart` | 章节增量计算（功能 3 的核心） |
| `ranking_monitor_test.dart` | 排行列表分页（功能 2 的核心） |
| `scheduler_engine_test.dart` | SQLite 存储、定时循环、重试、中断运行的恢复 |
| `local_layout_test.dart` | 磁盘上的源/作者/标题布局，以及纯逻辑的按源分组 |
| `ui_widgets_test.dart` | 三个界面页面的渲染和交互 |

有两处逻辑为了便于测试而专门重构，因为普通测试原本都无法触及：

* `ComicDownloadPlanner.computeDelta` 现在是只使用基本类型的纯函数。以前增量是直接对 `LocalManager` 计算的，需要 `path_provider` 和磁盘上真实的书库，因此该功能中最重要的决定，即*获取哪些章节*，完全没有测试。
* `RankingMonitorRunner.scanOption` 现在是静态方法，加载函数由外部注入。`RankingData` 原本就通过构造参数接收加载函数，因此可以用假函数测试两种分页约定，不需要网络或漫画源。

那次构建时，`pubspec.yaml` 固定了 `environment: flutter: 3.41.4`。pub 把这种不带范围的版本视为*最低版本*，所以 Flutter 3.47.3 无需改动即可解析。

上面记录的 13 个分析器问题都是该提交中未改动文件原有的：`utils/io.dart`、`components/image.dart`、`pages/reader/comic_image.dart` 和 `pages/favorites/favorite_actions.dart` 中的 8 个 `deprecated_member_use`，`cached_image.dart` 和 `app_dio.dart` 中的 2 个 `unawaited_return_in_try_block`，`history.dart` 中的 1 个 `unused_import`，以及 `network/file_downloader.dart:187` 原有的 1 个分析器错误（`return_without_value`）。调度代码没有新增问题。

### 真实工具链发现、静态检查无法发现的问题

这是终于能够编译带来的收获。以下每一项在 `cron-verify/` 的 Node 检查脚本中都看不到，这些脚本能检查括号、翻译键和参数*名称*，但不能做类型检查。

| # | 问题 | 类型 |
|---|---|---|
| 1 | `store.dart` 使用了 `ScheduleSpec` 但没有导入 `schedule.dart` | **编译错误**：Dart 的导入不传递，导入 `task.dart` 不会带入它 |
| 2 | `copyWith(nextRunAt: null)` 不起作用，因为 `copyWith` 读取的是 `nextRunAt ?? this.nextRunAt` | **逻辑错误**：停用任务不会清除下次运行时间，由引擎测试发现 |
| 3 | `createTask` 从未调用 `runner.validateConfig` | **逻辑错误**：任务可能带着无效配置保存，每次运行都失败 |
| 4 | `ScheduleSpec.weekly` 在 `normalizeWeekday` *之后*才检查范围，`8` 和 `14` 会折回成有效的日期 | **逻辑错误** |
| 5 | `decodeTaskList` 遇到格式错误的 JSON 抛出 `FormatException`，而不是返回空列表 | 持久化路径中的**逻辑错误** |
| 6 | 两个未使用的导入、两处 `unnecessary_brace_in_string_interps`、一处文档注释中的 `<id>` 被当作 HTML | 代码规范提示 |
| 7 | `StorageManagerPage` 读取了 `LocalManager().path`，这是由 `LocalManager.init()` 设置的 `late` 字段 | **运行时崩溃**：`build()` 抛出 `LateInitializationError` |
| 8 | `StorageManagerPage` 读取了 `CacheManager().currentSize`，它来自另一个 `late` 字段 `App.cachePath` | **运行时崩溃** |
| 9 | 两张首页卡片都返回 `Column`，却放在 `home_page.dart` 的 `slivers:` 列表中 | **运行时布局崩溃**："A RenderViewport expected a child of type RenderSliver but received RenderFlex" |

第 7、8 项由**组件测试**发现，`flutter analyze` 和其他静态检查都没有发现。`flutter analyze` 完全接受读取 `late` 字段，只有执行 `build()` 才会暴露。现在两处都有保护，可选子系统未就绪时页面会正常降级而不是抛出异常，也正因为有这层保护，这些页面才能测试。

第 9 项 `flutter analyze` **和**组件测试都没有发现，只有启动构建出的 Windows 应用才发现。原因值得记住：返回 `Column` 的组件是完全有效的 `Widget`，类型检查会通过；而组件测试渲染了 `SchedulerPage`、`TaskEditorPage` 和 `StorageManagerPage`，却从未在 `slivers:` 列表中渲染过卡片。现在有一个回归测试把每张卡片放进真实的 `CustomScrollView(slivers: [...])`，正是当时失败的条件，这个缺口已经补上。

组件测试还发现了无效代码：`task_editor_page.dart` 为每周排程预设了星期一，但只有排程类型*已经*是每周时才会执行，对新任务永远不成立。正确的修复是删除它。它想实现的行为，即明确选择星期，现在由一个测试覆盖：选择日期之前不允许保存。

工具链也暴露了测试自身的问题：覆盖下限断言按之后被减少的样本数设定；假设*每个* runner 的默认配置都有效（增量下载有意不是，因为收藏夹无法猜测）；以及预期星期 `7` 会被拒绝，而它是星期日的有效别名。

### 测试需要 sqlite3.dll

`test/scheduler_engine_test.dart` 需要原生 sqlite3 库。在构建出的应用中，`sqlite3_flutter_libs` 会把 `sqlite3.dll` 放在可执行文件旁边；但 `flutter test` 运行在宿主 VM 中，它不在搜索路径里。测试会探测一次，找不到时明确输出 `SKIPPED`，不会误报失败。要实际运行这些测试，请把 `sqlite3.dll` 放到 `PATH` 中，Python 自带的即可：

```powershell
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python313\DLLs;$env:Path"
flutter test
```

### 仍需验证

- **不同屏幕尺寸的界面检查。** 构建出的应用可以启动，也在真实窗口中编辑过任务。组件测试覆盖了队列和编辑器。尚未在不同窗口尺寸下系统地逐项点击。
- **`autoFavorite` 尚未实际执行过。** 排行监控把新漫画加入收藏夹的代码路径只有配置校验覆盖，需要一次真正发现新漫画的运行，而测试无法让真实漫画源产生这种情况。
- **下载完成。** 排行触发的测试确认了新任务已持久化到下载队列。仍需观察一次全新下载直到文件写入完成，增量 runner 也需要自己的真实漫画源结果。

### 辅助静态检查

`CronExpression` 使用快速的“跳到下一个候选时间”算法，很容易出现细微错误。因此每个结果都与独立编写的暴力对照实现交叉核对（逐个测试候选值来展开每个字段，逐分钟扫描来查找下次运行时间）。

- `test/cron_test.dart` 把这种差分比较作为永久测试运行。
- 在有 Dart 工具链之前，同一算法曾移植到 JavaScript，在工作区根目录的 `cron-verify/` 中验证：13,079,634 次比较，0 次失败。该脚本还发现了一个真实问题：在遍历*之前*就把星期字段的 `7 -> 0` 折叠，会使 `*/2` 从 `{0,2,4,6}` 变成 `{0}`。规范化必须对收集到的每个值进行，不能对范围边界进行。
- `cron-verify/check_expectations.js` 用已验证的引擎核对 `test/cron_test.dart` 中写死的预期值，避免把算错的预期写进测试。
- `cron-verify/check_dart.js` 在没有 SDK 的情况下做尽可能强的检查：先屏蔽注释和字符串文本（处理嵌套的同类引号插值、多行插值和原始三引号字符串），再验证括号的配对和嵌套。它做过双向验证：能发现人为注入的缺失花括号、未结束的字符串和不匹配的括号，并给出正确行号；对本仓库全部 153 个 Dart 文件报告零问题。
- `cron-verify/check_translations.js` 检查 `assets/translation.json`：`JSON.parse` 会默默接受重复的对象键（以最后一个为准），写错的键在运行时会被忽略而不报错。该脚本把文件当作文本扫描以发现重复键，检查 `zh_CN` 与 `zh_TW` 的键集合是否相同，并报告界面文件中哪些 `.tl` 字符串没有翻译。它发现了一个真实的重复键（`Clear Cache` 原已存在，又添加了一次），并暴露了一个相邻字符串字面量问题：`.tl` 只作用于拼接的提示字符串的一半。
- `cron-verify/check_api.js` 对照 Venera 的真实签名检查调度文件中的每个调用。它索引 `lib/` 中全部 548 个类和顶层函数，记录每个构造函数和方法的命名参数，再逐个调用验证：每个 `name:` 参数都有声明，每个 `required` 命名参数都已提供，位置参数数量在范围内。它能解析 `Appbar`、`Button.filled`、`Button.icon`、`Select`、`OptionChip`、`MenuButton`、`showConfirmDialog`、`openComicFolder` 以及这里用到的其他 Venera 接口。

  让这个工具可信，经过了四轮对**它自身**问题的修复，每一轮都是因为发现未改动的 Venera 文件也被标记：构造函数的*声明*看起来与调用完全一样；`static` 方法没有识别出返回类型，因此看不到 `Log.error`；`Duration d = const Duration(minutes: 5)` 这样的默认值与包含它的声明处于同一花括号深度，被当成了单独的声明；`Future<void> showConfirmDialog(` 被跳过，因为泛型返回类型结尾的 `>` 被误认为运算符。修复之后，它对调度代码才报告没有问题；`cron-verify/fixtures/api_calls.dart` 用来证明它遇到错误输入仍会失败：能发现全部四种注入的错误，同时放行同一文件中的正确调用。
- `cron-verify/test_mask.js` 自测共用的词法屏蔽模块。它发现了对 `splitTopLevel` 的一个错误假设（它处理的是已屏蔽文本，字符串内容已被清空，所以不需要跳过字面量中的逗号）。

一次运行全部检查：

```powershell
cd cron-verify
powershell -NoProfile -ExecutionPolicy Bypass -File check_all.ps1
```

`check_all.ps1` 还会运行两个**反向**测试，断言结构检查器仍能报告 3 个故意损坏的样例中的 3 个，API 检查器仍能报告 4 个故意写错的调用中的 4 个。只能通过正确输入的检查器本身证明不了什么。

**静态检查是编译器的补充，不能取代编译器。** 它们不能做类型检查、不能把名称解析为类型、不能检查可空性，也看不到 Venera 自己 `lib/` 以外的任何 API，包括界面使用的所有 Flutter 组件（`Scaffold`、`Column`、`TextField`、`CheckboxListTile`、`LinearProgressIndicator` 等），这些是对照 Flutter API 的形式核对的。`cron-verify/` 的价值在于：在有 Dart 之前就发现了 cron 星期问题并确定了算法。现在以 `flutter analyze` 和 `flutter test` 的结果为准。

## 已记住的漫画

监控在 `seen_items` 中分别保存不同的操作。再次上榜的漫画会刷新已有记录的时间，不会创建下载记录。`ranking:<sourceKey>` 记录已完成的本地副本或已持久化的队列条目。`ranking-favorite:<sourceKey>` 在收藏成功或确认重复后记录收藏夹和标题。`ranking-attempt:<sourceKey>` 按任务跟踪未完成的尝试。下次运行先处理未尝试过的漫画，重试则按最早尝试的顺序进行。“清空”操作会清除所选漫画源的这三种记录。

两项操作都关闭时，漫画留待以后的运行处理。交接失败会请求重试。运行摘要把已完成的漫画与监控记住的下载分开计数。

### 到下载入队为止的实测

对 picacg（排行页有 40 个条目）：

| `autoDownload` | `maxNewPerRun` | 运行摘要 | `seen_items` |
|---|---|---|---|
| 关 | 3 | `40 new, 40 left for the next run` | **0** |
| 开 | 3 | `40 new, 3 processed, 1 queued, 2 already complete, 37 left for the next run` | **3** |

一次运行在 `downloading_tasks.json` 中保存了一个 `ImagesDownloadTask`，另外两本已处理的漫画章节原已在磁盘上。三本漫画记为已见，剩下 37 本留待下次运行。

### 重置

`SchedulerStore.clearSeen` 从一开始就存在，但从未被调用，因此以前无法从界面清除错误的记录。现在任务编辑页在排行监控的选项下提供该操作：

```text
Remembered comics
Comics this task already reported. Forget them to download them again.
3  ·  picacg: 3                                      [ Forget ]
```

数量按所选漫画源分别显示并就地更新，无需重新打开编辑页就能看到重置结果。

### 相关行为

* `forgetAfterDays`（默认 90）会自动清理记录，离开排行后又回来的漫画会再次报告。
* 与增量下载的 `maxChaptersPerComic` 不同，排行监控**没有每本漫画的章节上限**。开启自动下载后，每本新发现的漫画都会完整下载，因此 40 个条目的排行页首次下载量很大。建议从每次 3 本开始。
* 运行摘要新增 `upToDate`、`remembered` 和 `leftForNextRun`，只看运行记录就能了解记录状态。

## 书库文件夹布局

新下载的漫画按以下方式分组：

```text
<library root>/
  <comic source name>/
    <author>/
      <comic title>/
        cover.jpg
        <chapter>/
          0.jpg
          1.jpg
```

这样书库就有可浏览的层级，不再是一大堆平铺的文件夹。

命名规则：

* **漫画源文件夹**：漫画源的显示名称，经过文件名处理。无法解析漫画源时使用 `Source <n>`，例如下载漫画的源后来被用户移除。`ComicType.sourceKey` 会断言漫画源已安装，所以这里不能使用它。
* **作者文件夹**：`ComicDetails.findAuthor()`，依次回退到 `subTitle` 和 `uploader`。完全没有作者时，文件夹名为 `Unknown Author`，使用固定的 ASCII 名称，不随应用语言变化。
* **漫画文件夹**：标题，与已有的同级文件夹去重。

### 使其成为可能的改动

`LocalComic.directory` 以前要么是最末级文件夹名，要么是绝对路径，`baseDir` 通过检查是否含分隔符来判断：

```dart
// before
String get baseDir => (directory.contains('/') || directory.contains('\\'))
    ? directory
    : FilePath.join(LocalManager().path, directory);
```

因此 `picacg/author/title` 这样的嵌套相对路径会被当成绝对路径，这类漫画的所有文件访问都会出错。现在改用 `FilePath.isAbsolute` 判断，消除了歧义。`utils/pdf.dart` 和 `LocalComicImageProvider` 中有同样的判断逻辑，现在改用 `comic.baseDir`。

`LocalManager.deleteComic` 和 `batchDeleteComics` 使用 `FilePath.join(path, c.directory)`，对绝对目录是错误的，现在使用 `baseDir`。

### 已有漫画不受影响

已保存的 `directory` 如果只是 `My Comic`，仍解析为 `<library root>/My Comic`，因此已下载的内容不会移动或损坏。新旧布局可以并存，只有新下载使用层级结构。尚未实现把已有书库迁移到新布局，因为那需要移动磁盘上的文件。

`LocalManager.search` 现在也匹配 `directory`，输入漫画源或作者名称可以找到该文件夹下的所有内容。

## 应用内本机页的分组

本机页以前显示为一个平铺网格，在应用内看不出磁盘上的新层级：文件夹已经分组，界面却没有。现在每个漫画源显示为一个带标题的分区，样式与发现页一致：

```text
[Source A]                                    12
  <grid of that source's comics>
[Source B]                                     3
  <grid>
[Local]                                        5
  <grid>
```

为与发现页保持一致的布局细节：

* 分区标题：`SizedBox(height: 60)`，内含一行，边距为 `EdgeInsets.fromLTRB(16, 10, 5, 10)`，`fontSize: 20`、`w500`，右侧有数量标记。
* 每组由一个 `SliverToBoxAdapter` 标题和页面原有的网格组成，因此整页仍作为一个列表滚动。

排序和命名规则：

* **分组键来自 `comicType`，不是 `directory`。** 漫画的 `directory` 是相对路径，可能带层级也可能不带（旧漫画没有），解析它会把层级化之前的漫画分散到错误的分组。`comicType` 是准确的，而 `LocalManager.sourceFolderName` 与命名磁盘文件夹的是同一个函数，因此界面与文件管理器一致。
* **本地导入的漫画排在最后**，有名称的漫画源按字母顺序排列，不区分大小写。
* **组内保留页面原有的排序**，分组不能悄悄改变用户已选择的顺序。
* `LocalComicsPage.groupBySource` 是公开的静态方法，可以作为纯逻辑测试，不受 sliver 惰性加载影响。

### 由此暴露的潜在崩溃

`ComicTile` 读取 `comic.sourceKey`，`LocalComic` 把它委托给 `ComicType.sourceKey`，后者使用了 `comicSource!`：

```dart
// lib/foundation/comic_type.dart
String get sourceKey => this == local ? "local" : comicSource!.key;
```

`ComicType.comicSource` 返回 `ComicSource.fromIntKey(value)`，对当前未安装的任何键都是 `null`。因此，**用户下载漫画后又卸载了对应漫画源时，整个本机页会崩溃**，报 `Null check operator used on a null value`，而不只是那一张卡片。组件测试正好准备了这种数据，所以分组改动时暴露了这个问题。

`FavoriteItem` 早已解决了这个问题，只是 `LocalComic` 没有：

```dart
// lib/foundation/local.dart — now matches FavoriteItem
String get sourceKey => comicType == ComicType.local
    ? "local"
    : comicType.comicSource?.key ?? "Unknown:${comicType.value}";
```

`local_comics_page.dart` 的点击处理也有同类问题：它用 `ComicType.fromKey(c.sourceKey)!` 重新推导类型，再对查找结果做非空断言。对漫画源已卸载的漫画，重新推导无法得到原值，因此现在先做空值检查，显示 `Comic not found` 而不是崩溃。

两处都由 `test/ui_widgets_test.dart` 中的 *a comic from an uninstalled source still reports a source key* 覆盖，已确认修复前会以同样的 `Null check operator` 错误失败，修复后通过。

## 关键集成约定

以下内容是从源码中整理出来的，实现依赖于它们。行号对应未修改的 1.6.3 源码。

### 初始化顺序

`Init.ensureInit()`（`lib/utils/init.dart:12-19`）只是*等待*别处已启动的初始化。如果从未调用 `init()`，它等待的 `Completer` 永远不会完成，因此会**一直挂起**。始终调用真正的 `init()` / `App.initComponents()`，或显式调用 `ComicSourceManager().init()`。`lib/headless.dart:33` 是正确的写法：先 `await init();`。

### 漫画源与排行

`lib/foundation/comic_source/comic_source.dart` 是由多个 `part` 文件（`category.dart`、`favorites.dart`、`parser.dart`、`models.dart`、`types.dart`）组成的库，因此 `CategoryData`、`RankingData`、`ComicDetails`、`ComicChapters`、`Comic` 和 `ComicID` 都来自这一个导入。`CatalogData` 不存在。

```dart
static List<ComicSource> all();            // comic_source.dart:111
static ComicSource? find(String key);      // comic_source.dart:113
```

每个漫画源的排行通过 `source.categoryComicsData?.rankingData` 访问，其类型为（`comic_source.dart:487-496`）：

```dart
class RankingData {
  final Map<String, String> options;                                   // key -> label
  final Future<Res<List<Comic>>> Function(String option, int page)? load;
  final Future<Res<List<Comic>>> Function(String option, String? next)? loadWithNext;
  const RankingData(this.options, this.load, this.loadWithNext);
}
```

`enableRankingPage` 在 `CategoryData`（`category.dart:10`）上，**不在** `RankingData` 上。`parser.dart` 只会设置 `load` / `loadWithNext` 中的一个（`605-660`）。界面只检查 `enableRankingPage`，然后做非空断言（`ranking_page.dart:24-25`），可能抛出异常。应这样可靠地判断是否支持排行：

```dart
source.categoryData != null &&
source.categoryComicsData?.rankingData != null &&
rankingData.options.isNotEmpty &&
(rankingData.load != null || rankingData.loadWithNext != null)
```

`Res<T>`（`lib/foundation/res.dart`）：`error` 是 **getter**（`errorMessage != null`），`data` 为空时会**抛出异常**，请使用 `dataOrNull` 或先检查 `error`。`subData` 是 `dynamic`，携带 `maxPage`（用于 `load`）或下一个游标（用于 `loadWithNext`）。

漫画详情与页面：

```dart
final r = await source.loadComicInfo!(comicId);        // Res<ComicDetails>
final r = await source.loadComicPages!(comicId, ep);   // Res<List<String>>, ep nullable
```

`ComicDetails`（`models.dart:139+`）：ID 字段是 **`comicId`**，`id` 是返回它的 getter。更新时间为 `String? findUpdateTime()`（同步，`models.dart:301`），返回不补零的 `"YYYY-M-D"`。`comicType` 为 `ComicType(sourceKey.hashCode)`。

`ComicChapters`（`models.dart:334+`）：`ids` 是有序的章节 ID 列表，`allChapters` 是 ID 到标题的映射。章节 ID 作为 `ep` 参数传入，并经 `LocalManager.getChapterDirectoryName` 处理后成为磁盘目录名。没有章节的漫画传 `null`。

### 收藏

`LocalFavoritesManager()` 是单例（`favorites.dart:205-211`），必须执行 `init()`，由 `App.initComponents()` 调用。**收藏夹就是一个 SQLite 表名**（`local_favorite.db`），没有 `Folder` 类。

```dart
bool addComic(String folder, FavoriteItem comic, [int? order, String? updateTime]);  // :601
List<FavoriteItemWithUpdateInfo> getComicsWithUpdatesInfo(String folder);            // :1212
void updateUpdateTime(String folder, String id, ComicType type, String updateTime);  // :1149
void updateCheckTime(String folder, String id, ComicType type);                      // :1173
void notifyChanges();                                                                // :1247
void prepareTableForFollowUpdates(String table, [bool clearData = true]);             // :1118
```

`prepareTableForFollowUpdates` 会添加 `last_update_time`、`has_new_update`、`last_check_time` 列。凡是使用 `getComicsWithUpdatesInfo` 的收藏夹都**必须**先调用它，否则查询行时会抛出异常。表不存在时，`addComic` 抛出 `Exception("Folder does not exists")`。

`updateTime`、`lastCheckTime` 和 `hasNewUpdate` 只存在于 `FavoriteItemWithUpdateInfo`（`favorites.dart:161`），`FavoriteItem` 上没有。

应用自带的定期检查是 `lib/pages/follow_updates_page.dart:537-591` 中的 `FollowUpdatesService`。它是静态类，`initChecker()` 会启动一个**无法取消**的 `Timer.periodic(Duration(minutes: 10))`。它的状态是库私有的，调度器无法通过其 `_isChecking` 标志协调。除非停用该定时器，否则两者会并存。

### 下载引擎

`ImagesDownloadTask`（`lib/network/download.dart:76-516`）：

```dart
ImagesDownloadTask({
  required ComicSource source,
  required String comicId,
  ComicDetails? comic,        // fetched by resume() when null
  List<String>? chapters,     // chapter IDs; null = every chapter
  String? comicTitle,
});
```

`resume()`、`pause()` 和 `cancel()` 会立即返回，用 `await task.settled` 等待进行中的操作结束。`await LocalManager().addTask(task)` 在报告成功之前先持久化队列；重复任务返回 false，存储错误时抛出异常。启用自动开始时，队列会恢复队首任务。恢复时会检查已保存页面游标之前的文件。

调用方必须自行过滤：

```dart
final type = ComicType(source.key.hashCode);
final local = LocalManager().find(comicId, type);
final missing = comic.chapters!.ids
    .where((id) => !(local?.downloadedChapters.contains(id) ?? false))
    .toList();
if (missing.isNotEmpty) {
  await LocalManager().addTask(ImagesDownloadTask(
    source: source, comicId: comicId, comic: comic, chapters: missing,
  ));
}
```

`LocalManager.add()` 会把原记录的 `downloadedChapters` 合并到新记录（`local.dart:316-336`），因此只获取增量也能保留并集。另一处读取它的是 `isDownloaded`（`local.dart:455`）。

下载成功后 `_isRunning` 保持为 `true`，同一实例不能再次恢复。要下载更多章节，必须构造新任务。

### 持久化

`LocalManager._db` 是**私有**的（`local.dart:185`），调度器不能复用该连接。已有做法（`cache_manager.dart:71-90`、`cookie_jar.dart:14-32`）是打开单独的文件，因此调度器使用自己的 `'${App.dataPath}/scheduler.db'`。

```dart
_db = sqlite3.open('${App.dataPath}/scheduler.db');
_db.execute('CREATE TABLE IF NOT EXISTS ...');
_db.select('SELECT ... WHERE x = ?', [value]);   // ResultSet, ListMixin<Row>
_db.execute('INSERT OR REPLACE INTO t VALUES (?, ?);', [a, b]);
```

`sqlite3.open` 是 `package:sqlite3/sqlite3.dart` 中全局 `Sqlite3` 实例的方法。Windows 上无需初始化：`package:sqlite3` 加载 `sqlite3.dll`，`sqlite3_flutter_libs` 把它打包到可执行文件旁边（`windows/build.iss:73`）。事务使用普通字符串（`'BEGIN TRANSACTION;'` / `'COMMIT;'` / `'ROLLBACK;'`），没有辅助方法，没有 WAL，也不支持嵌套。

`Row` 同时支持 `row[0] as String`（按位置）和 `row["column"]`（按名称，返回 `dynamic`，不自动转换类型）。

表结构迁移沿用 `history.dart:223-225` 的做法：读取 `PRAGMA table_info(t)`，缺少列时执行 `alter table t add column ...`。

### 设置

`appdata.settings['key'] = value` 只修改内存并调用 `notifyListeners()`，**必须调用 `appdata.saveData()` 才会持久化**。默认 `sync: true` 时，只有开启自动同步才会请求上传。仅属于本设备的调度状态，优先使用调度器自己的 SQLite 文件，或 `appdata.implicitData['k'] = v` 加 `appdata.writeImplicitData()`。

`saveData(false)` 会跳过 WebDAV 上传。

### 通知与日志

- `Log.logs`（`log.dart:23`）是内存中的实时 `List<LogItem>`，上限 500 条，但**没有监听器、stream 或 ChangeNotifier**。每个任务的运行日志必须轮询（记住 `Log.logs.length`，再读取尾部），或由引擎自己记录。`Log.isMuted = true`（Headless 模式使用，`headless.dart:20`）会同时停止写入缓冲区和文件，因此需要运行日志时必须保持为 false。
- `App.rootContext.showMessage(message: "...")` 是唯一不需要 context 的提示（`context.dart:41`，由 `app.dart:12-13` 再导出）。它要求根 Navigator 已挂载，因此**在 Headless 模式下或第一帧之前会抛出异常**，必须加保护。完全没有操作系统通知支持。

### 界面集成

- `components/components.dart` **没有任何 `export` 语句**，它是基于 `part` 的库。页面需要显式导入 `foundation/app.dart`（它导出 `context.dart` 和 `widget_utils.dart`，提供 `context.to`、`App`、`ts`、`.paddingHorizontal`、`.toSliver`）、`foundation/appdata.dart` 和 `utils/translations.dart`。
- `Future<T?> to<T>(Widget Function() builder)`（`context.dart:17`）**没有命名参数**。全屏页面使用 `App.rootContext.to(() => const MyPage())`。
- `Appbar`（`appbar.dart:3-28`）只接受 `title`（必填的 `Widget`）、`leading`、`actions`、`backgroundColor`、`style`，**没有 `bottom`**。
- 标签页：`main_page.dart` 的 `_pages`（47-58）和 `paneItems`（68-89）按索引对应，必须同时扩展。
- 首页卡片就是在 `home_page.dart:31-43` 的 `slivers:` 列表中再加一个 `const _X()`，可参考 `_Local`（332）。“下载中”用 `showPopUpWidget(context, const DownloadingPage())` 打开，不是路由。
- 设置子页面必须是 `part of 'settings_page.dart';`，才能使用私有辅助组件（`_SwitchSetting`、`_SliderSetting`、`_CallbackSetting`、`_SettingPartTitle`），只有 `SelectSetting` 是公开的。注册一个子页面要改四处：`categories`、`icons`、`_buildSettingsContent` 和 `_SettingsDetailPage._buildPage`。
- 缺少翻译键时，`"text".tl` 回退为原字符串，因此新增英文字符串不改 JSON 也能工作。`assets/translation.json` 只有 `zh_CN` 和 `zh_TW`；`tlEN` 会抛出异常，从未使用。
- 任何地方都没有 `RefreshIndicator`，请使用 `ComicList(refreshHandlerCallback:)` 加 `IconButton(Icons.refresh)`。

### 文件管理

- `DirectoryExtension.size`：`Future<int> get size`（`io.dart:87-96`）遍历目录并累加文件长度，可在 Windows 上使用。没有查询剩余空间的辅助方法，也没有 `DiskSpace` 类型。
- `bytesToReadableString(int)`（`io.dart:427-437`）。
- 有 `Directory.joinFile(name)`，没有 `File.joinFile`。
- `detectFileType(List<int>)` 返回的 `FileType` 中，`.ext` **包含**开头的点，MIME 未知时为 `"."`。
- `import 'package:venera_netmatic/utils/io.dart'` 会再导出 `dart:io` 和 `dart:typed_data`，因此 `File`/`Directory` 就是普通的 `dart:io` 类型。`AndroidDirectory`、`AndroidFile` 和 `SAFTTaskWorker` 来自 `package:flutter_saf`，不能在 Windows 上使用。
- `LocalManager().deleteComic(...)`、`deleteComicChapters(...)` 和 `batchDeleteComics(...)` 已处理磁盘删除、收藏和历史记录，请复用它们，不要直接删除目录。

## 风险

以下是当时记录的风险，其中部分条目已被后来的开发和验证取代。

- **只有 debug 构建。** `flutter build windows --debug` 成功，但尚未尝试 `--release`（会额外执行 AOT 编译），因此没有可发布的产物。本节以下内容都是目前没有测试覆盖的*运行时*行为。
- **界面能正常启动，但从未交互操作过。** 启动构建出的应用 20 秒没有异常，组件测试也覆盖了页面及其交互，但没有人在真实屏幕尺寸的真实窗口中逐项点击过。只在特定窗口尺寸下出现的布局问题不会被发现。
- **集成覆盖。** `test/durable_ranking_test.dart` 使用假漫画源和真实 SQLite 数据库。`tool/headless_smoke_test.py` 用隔离的回环服务器测试编译后的下载 runner。
- **无法取消的 10 分钟更新定时器。** `FollowUpdatesService` 与调度器同时运行，可能重复检查更新。
- **`addTask` 的恢复语义。** 下载队列是串行的，`addTask` 不会启动新任务，因此引擎不能假设任务入队后就已开始。
- **访问频率限制。** 排行扫描会访问第三方网站。引擎需要按漫画源限制并发并加入节流延迟，参考 `follow_updates.dart:119-137`（容量为 10 的 channel，5 个消费者，每 5 项节流一次）。目前 runner 使用固定的请求间隔（`throttleMs`，默认 300 毫秒），引擎一次只运行一个任务。
- **排行名额。** 超出 `maxNewPerRun` 的漫画再次上榜时仍可处理。如果某本漫画在下次运行前离开了所有扫描页，在重新出现之前无法再次发现。
- **排行监控不调用 `ensureInit()`。** 如果 `init()` 从未启动，`Init.ensureInit()` 等待的 `Completer` 永远不会完成（`utils/init.dart:12-19`），在 runner 中调用可能一直挂起。因此 runner 直接读取 `ComicSource.all()`，为空时返回 `skipped`。在应用中它总有内容，因为 `LocalManager.init()` 最后会执行 `ComicSourceManager().ensureInit()`（`local.dart:297`）。
- **“已入队”不等于“已下载”。** 两个 runner 都报告加入下载队列的任务数。下载是否成功由下载管理器负责，可在现有的下载页面查看。两个 runner 都不等待完成，因此定时运行会远早于文件下载完成而结束。
- **被中断的运行即告结束，不会续跑。** 引擎不是作业队列：被取消或中断的运行按此记录并重新排程。任务级的幂等性来自增量计算（已保存的章节不会再次获取），不是来自检查点。
- **引擎只在应用打开时运行。** 它由进程内的 `Timer.periodic` 驱动，关闭 Venera 会停止所有定时工作。Headless 的 `scheduler rundue` 命令是无人值守的方式，需要全天候运行时可接入 Windows 任务计划程序。单独的常驻服务需要重新实现 QuickJS 漫画源运行环境和网络层，因此没有采用。
- **统计书库大小的开销大。** `Directory.size` 会遍历整个目录树并读取每个文件的信息，没有缓存或增量版本，因此每次打开存储页面都会重新统计。扫描是异步的并显示进度，但书库很大时，打开页面仍要遍历全部目录。
- **排行监控默认只读取第一个选项。** `options` 配置为空时，每个漫画源扫描 `ranking.options.keys.first`，因为有些漫画源选项很多，全部扫描会使请求数成倍增加。需要覆盖更多时，请显式设置 `options`。
- **`pagesPerOption` 依赖文档约定的分页语义，而不是类型。** `ranking.load` 的第一页是 1（`ComicList` 使用 `int _page = 1`），只有 `Res.subData` 是 `int` 时才视为 `maxPage`。`ranking.loadWithNext` 的第一个游标是 `null`，只有 `subData` 是非空 `String` 时才视为下一个游标。漫画源返回其他内容时分页会提前结束，这样是安全的，但可能少读。
- **界面从未渲染过。** `scheduler_page.dart`、`task_editor_page.dart`、`scheduler_home_card.dart` 和 `storage_manager_page.dart` 是这项工作中验证最少的部分：这里使用的工具都无法发现布局、溢出和运行时组件错误。它们之下的纯 Dart 层则测试充分。

### 值得记录的组件测试陷阱

`find.byKey` 和 `find.text` 默认跳过 **offstage** 组件，而滚动到可视区域之外的组件即使已完整构建也算 offstage。第一次运行组件测试时，明明存在于元素树中的按钮却报告 "`Found 0 widgets with key [<'task-save'>]`"。解决方法是增大测试画面，例如 `tester.view.physicalSize = const Size(1400, 3200)`，或把目标滚动到可见位置。值得记录是因为这条失败信息会误导人：看起来像组件缺失，而不是组件在屏幕外。
