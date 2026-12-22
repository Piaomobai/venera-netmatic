import 'package:flutter/material.dart';
import 'package:shimmer_animation/shimmer_animation.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/pages/settings/settings_page.dart';
import 'package:venera_netmatic/pages/tag_filter.dart';
import 'package:venera_netmatic/utils/filtered_pager.dart';
import 'package:venera_netmatic/utils/multi_tag_search.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'package:venera_netmatic/utils/translations.dart';

/// 多标签模糊搜索的设置读写，搜索页、结果页与设置对话框共用。
abstract class MultiTagSearchSettings {
  static bool get fuzzy => appdata.settings['multiTagSearchFuzzy'] != false;

  static set fuzzy(bool value) => _set('multiTagSearchFuzzy', value);

  static int get maxQueries =>
      ((appdata.settings['multiTagSearchMaxQueries'] as num?) ?? 4)
          .toInt()
          .clamp(1, 8);

  static set maxQueries(int value) => _set('multiTagSearchMaxQueries', value);

  static String get customSynonyms =>
      (appdata.settings['multiTagSearchSynonyms'] as String?) ?? '';

  static set customSynonyms(String value) =>
      _set('multiTagSearchSynonyms', value);

  /// 自定义同义词组；以“每行一组、逗号分隔”的文本保存，与 Headless 共用。
  static List<List<String>> get customGroups =>
      parseCustomSynonyms(customSynonyms);

  static set customGroups(List<List<String>> groups) =>
      customSynonyms = groups.map((g) => g.join(', ')).join('\n');

  static void _set(String key, Object value) {
    appdata.settings[key] = value;
    appdata.saveData();
  }

  /// 用户在搜索设置中启用、且支持搜索的漫画源。
  static List<String> availableSources() {
    var all = ComicSource.all()
        .where((e) => e.searchPageData != null)
        .map((e) => e.key)
        .toSet();
    var settings = (appdata.settings['searchSources'] as List?) ?? const [];
    return [
      for (var key in settings)
        if (key is String && all.contains(key)) key,
    ];
  }

  /// 多标签搜索从哪个标签开始在线搜索（自动 / 按输入顺序）。
  static MultiTagStartStrategy get startStrategy =>
      MultiTagStartStrategy.parse(appdata.settings['multiTagStartStrategy']) ==
          MultiTagStartStrategy.input
      ? MultiTagStartStrategy.input
      : MultiTagStartStrategy.auto;

  static set startStrategy(MultiTagStartStrategy value) =>
      _set('multiTagStartStrategy', value.name);

  /// 标签页、分类页追加筛选时从哪里开始（目前页面 / 自动 / 按输入顺序）。
  static MultiTagStartStrategy get filterStartStrategy =>
      MultiTagStartStrategy.parse(appdata.settings['tagFilterStartStrategy']);

  static set filterStartStrategy(MultiTagStartStrategy value) =>
      _set('tagFilterStartStrategy', value.name);

  static const previewPageOptions = [3, 5, 10];

  /// 多源搜索结果页中，每个漫画源的预览最多扫描的来源页数。
  static int get previewPages {
    var v = (appdata.settings['multiTagPreviewPages'] as num?)?.toInt() ?? 3;
    return v.clamp(1, 20);
  }

  static set previewPages(int value) => _set('multiTagPreviewPages', value);

  static const scanPageOptions = [20, 50, 100];

  /// 每次最多扫描的来源页数。
  static int get scanPages {
    var v = (appdata.settings['tagFilterScanPages'] as num?)?.toInt() ?? 20;
    return v.clamp(1, 500);
  }

  static set scanPages(int value) => _set('tagFilterScanPages', value);

  static bool get showPartial =>
      appdata.settings['tagFilterShowPartial'] != false;

  static set showPartial(bool value) => _set('tagFilterShowPartial', value);

  static const requestIntervalOptions = [0, 300, 800, 1500];

  /// 批量扫描时同一漫画源的请求间隔（毫秒）。
  static int get requestInterval {
    var v = (appdata.settings['sourceRequestInterval'] as num?)?.toInt() ?? 300;
    return v.clamp(0, 10000);
  }

  static set requestInterval(int value) {
    _set('sourceRequestInterval', value);
    applyThrottle();
  }

  /// 把请求间隔设置应用到批量扫描的请求节流器。
  static void applyThrottle() {
    SourceRequestThrottle.instance.interval = Duration(
      milliseconds: requestInterval,
    );
  }

  static MultiTagQueryExpander expander() => MultiTagQueryExpander.forApp(
    enableFuzzy: fuzzy,
    customSynonyms: customSynonyms,
  );
}

/// 搜索页及结果页设置对话框中的多标签搜索选项，样式与漫画源搜索选项一致。
class MultiTagSearchOptionsView extends StatefulWidget {
  const MultiTagSearchOptionsView({
    super.key,
    required this.text,
    this.onChanged,
  });

  /// 当前输入框中的文字，用于预览扩展结果。
  final String text;

  final VoidCallback? onChanged;

  @override
  State<MultiTagSearchOptionsView> createState() =>
      _MultiTagSearchOptionsViewState();
}

class _MultiTagSearchOptionsViewState extends State<MultiTagSearchOptionsView> {
  void changed() {
    setState(() {});
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(contentPadding: EdgeInsets.zero, title: Text("Matching".tl)),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OptionChip(
              text: "Synonyms only".tl,
              isSelected: !MultiTagSearchSettings.fuzzy,
              onTap: () {
                MultiTagSearchSettings.fuzzy = false;
                changed();
              },
            ),
            OptionChip(
              text: "Fuzzy matching".tl,
              isSelected: MultiTagSearchSettings.fuzzy,
              onTap: () {
                MultiTagSearchSettings.fuzzy = true;
                changed();
              },
            ),
          ],
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text("Queries per tag".tl),
          subtitle: Text(
            "More queries find more results but may be rate limited".tl,
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var i in const [1, 2, 4, 6, 8])
              OptionChip(
                text: '$i',
                isSelected: MultiTagSearchSettings.maxQueries == i,
                onTap: () {
                  MultiTagSearchSettings.maxQueries = i;
                  changed();
                },
              ),
          ],
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text("Start from".tl),
          subtitle: Text(
            "Auto searches the rarest tag online first and filters the rest locally"
                .tl,
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var v in const [
              MultiTagStartStrategy.auto,
              MultiTagStartStrategy.input,
            ])
              OptionChip(
                text: startStrategyLabel(v),
                isSelected: MultiTagSearchSettings.startStrategy == v,
                onTap: () {
                  MultiTagSearchSettings.startStrategy = v;
                  changed();
                },
              ),
          ],
        ),
        ScanOptionsView(onChanged: changed),
        PreviewPagesOptionsView(onChanged: changed),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text("Synonyms".tl),
          subtitle: Text(
            "View how the current tags are expanded and edit your synonym list"
                .tl,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            await showMultiTagSynonymsDialog(context, widget.text);
            changed();
          },
        ),
      ],
    );
  }
}

String startStrategyLabel(MultiTagStartStrategy v) => switch (v) {
  MultiTagStartStrategy.current => "Current page".tl,
  MultiTagStartStrategy.auto => "Auto (rarest tag)".tl,
  MultiTagStartStrategy.input => "Input order".tl,
};

/// 批量扫描的保护选项：每次扫描页数与请求间隔，多标签搜索与标签筛选共用。
class ScanOptionsView extends StatefulWidget {
  const ScanOptionsView({super.key, this.onChanged});

  final VoidCallback? onChanged;

  @override
  State<ScanOptionsView> createState() => _ScanOptionsViewState();
}

class _ScanOptionsViewState extends State<ScanOptionsView> {
  void changed() {
    setState(() {});
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text("Pages per scan".tl),
          subtitle: Text(
            "Scanning pauses after this many source pages; tap Continue to scan more"
                .tl,
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var i in MultiTagSearchSettings.scanPageOptions)
              OptionChip(
                text: '$i',
                isSelected: MultiTagSearchSettings.scanPages == i,
                onTap: () {
                  MultiTagSearchSettings.scanPages = i;
                  changed();
                },
              ),
          ],
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text("Request interval".tl),
          subtitle: Text(
            "Wait between requests to the same source to avoid errors or bans"
                .tl,
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var ms in MultiTagSearchSettings.requestIntervalOptions)
              OptionChip(
                text: ms == 0 ? "None".tl : '${ms / 1000}s',
                isSelected: MultiTagSearchSettings.requestInterval == ms,
                onTap: () {
                  MultiTagSearchSettings.requestInterval = ms;
                  changed();
                },
              ),
          ],
        ),
      ],
    );
  }
}

/// 多源结果页中每个漫画源预览扫描多少页。每个选项写明最多发多少请求。
class PreviewPagesOptionsView extends StatefulWidget {
  const PreviewPagesOptionsView({super.key, this.onChanged});

  final VoidCallback? onChanged;

  @override
  State<PreviewPagesOptionsView> createState() =>
      _PreviewPagesOptionsViewState();
}

class _PreviewPagesOptionsViewState extends State<PreviewPagesOptionsView> {
  static String describe(int pages) => switch (pages) {
    <= 3 => "Recommended. Least likely to be rate limited".tl,
    <= 5 => "Finds a few more rare combinations, slightly more requests".tl,
    _ => "Fuller previews for rare combinations, more likely to be rate limited"
        .tl,
  };

  /// 两个标签时每个源最多发出的请求数：每个扫描页是组合查询加起点标签的
  /// 各写法；自动起点还要先读另一个标签各写法的第一页来比较结果量。
  static int maxRequests(int pages) {
    final queries = MultiTagSearchSettings.maxQueries;
    final estimate =
        MultiTagSearchSettings.startStrategy == MultiTagStartStrategy.auto
        ? queries
        : 0;
    return pages * (queries + 1) + estimate;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text("Preview pages per source".tl),
          subtitle: Text(
            "For searches across several sources. Request counts are for two tags; Auto start adds up to @q requests per extra tag. Opening a source continues the scan"
                .tlParams({'q': MultiTagSearchSettings.maxQueries}),
          ),
        ),
        for (var pages in MultiTagSearchSettings.previewPageOptions)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: Icon(
              MultiTagSearchSettings.previewPages == pages
                  ? Icons.radio_button_checked
                  : Icons.radio_button_off,
            ),
            title: Text(
              "@p pages, up to @n requests per source".tlParams({
                'p': pages,
                'n': maxRequests(pages),
              }),
            ),
            subtitle: Text(describe(pages)),
            onTap: () {
              setState(() => MultiTagSearchSettings.previewPages = pages);
              widget.onChanged?.call();
            },
          ),
      ],
    );
  }
}

/// “设置 → 发现 → 多标签搜索与标签筛选”：起点、部分符合、扫描页数与请求间隔。
class MultiTagScanSettingsView extends StatefulWidget {
  const MultiTagScanSettingsView({super.key});

  @override
  State<MultiTagScanSettingsView> createState() =>
      _MultiTagScanSettingsViewState();
}

class _MultiTagScanSettingsViewState extends State<MultiTagScanSettingsView> {
  @override
  Widget build(BuildContext context) {
    return PopUpWidgetScaffold(
      title: "Multi-tag search and tag filter".tl,
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text("Multi-tag search starts from".tl),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var v in const [
                MultiTagStartStrategy.auto,
                MultiTagStartStrategy.input,
              ])
                OptionChip(
                  text: startStrategyLabel(v),
                  isSelected: MultiTagSearchSettings.startStrategy == v,
                  onTap: () =>
                      setState(() => MultiTagSearchSettings.startStrategy = v),
                ),
            ],
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text("Tag filter starts from".tl),
            subtitle: Text(
              "Current page keeps the current sort; Auto starts from the rarest tag; Input order starts from the first added tag"
                  .tl,
            ),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var v in MultiTagStartStrategy.values)
                OptionChip(
                  text: startStrategyLabel(v),
                  isSelected: MultiTagSearchSettings.filterStartStrategy == v,
                  onTap: () => setState(
                    () => MultiTagSearchSettings.filterStartStrategy = v,
                  ),
                ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text("Show partial matches".tl),
            subtitle: Text(
              "When scanning stops, also list comics that match only some tags"
                  .tl,
            ),
            value: MultiTagSearchSettings.showPartial,
            onChanged: (v) =>
                setState(() => MultiTagSearchSettings.showPartial = v),
          ),
          const ScanOptionsView(),
          // 起点策略在本页可改，请求数要跟着重算，所以不能用 const。
          // ignore: prefer_const_constructors
          PreviewPagesOptionsView(),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

/// 同义词对话框：只展示当前输入的扩展结果（随输入变化）。
/// 自定义同义词在“设置 → 发现 → 多标签搜索同义词”中以列表方式管理。
Future<void> showMultiTagSynonymsDialog(BuildContext context, String text) {
  return showDialog(
    context: context,
    builder: (context) {
      return StatefulBuilder(
        builder: (context, setState) {
          var groups = MultiTagSearchSettings.expander().expandAll(
            splitMultiTagInput(text),
          );
          var custom = MultiTagSearchSettings.customGroups.length;
          return ContentDialog(
            title: "Synonyms".tl,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Current search".tl,
                  style: ts.s16.copyWith(fontWeight: FontWeight.w600),
                ).paddingBottom(4),
                if (groups.isEmpty)
                  Text(
                    "Enter tags in the search box to preview how they are expanded"
                        .tl,
                    style: ts.s12.copyWith(color: context.colorScheme.outline),
                  )
                else
                  for (var g in groups) MultiTagGroupPreview(group: g),
                const Divider(height: 24),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.edit_note),
                  title: Text("Manage custom synonyms".tl),
                  subtitle: Text(
                    "@n custom groups · Settings > Explore".tlParams({
                      'n': custom,
                    }),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    await context.to(() => const SettingsPage(initialPage: 0));
                    setState(() {});
                  },
                ),
              ],
            ).paddingHorizontal(16),
          );
        },
      );
    },
  );
}

/// 自定义同义词管理（设置 → 发现）。每组可单独新增、修改和删除；
/// 下方列出内置同义词供参考。数据保存在 `multiTagSearchSynonyms`，
/// 与 Headless 共用。
class MultiTagSynonymsManager extends StatefulWidget {
  const MultiTagSynonymsManager({super.key});

  @override
  State<MultiTagSynonymsManager> createState() =>
      _MultiTagSynonymsManagerState();
}

class _MultiTagSynonymsManagerState extends State<MultiTagSynonymsManager> {
  bool showBuiltin = false;

  @override
  Widget build(BuildContext context) {
    var groups = MultiTagSearchSettings.customGroups;
    return PopUpWidgetScaffold(
      title: "Multi-tag search synonyms".tl,
      tailing: [
        TextButton.icon(
          icon: const Icon(Icons.add),
          label: Text("Add".tl),
          onPressed: () => edit(null),
        ),
      ],
      body: ListView(
        children: [
          Text(
            "Words in the same group are treated as the same tag in multi-tag search. Built-in groups are always applied."
                .tl,
            style: ts.s12.copyWith(color: context.colorScheme.outline),
          ).paddingHorizontal(16).paddingVertical(8),
          if (groups.isEmpty)
            ListTile(
              title: Text("No custom synonyms yet".tl),
              subtitle: Text("Tap Add to create a group".tl),
            ),
          for (var (i, g) in groups.indexed)
            ListTile(
              title: Text(g.join(' = ')),
              onTap: () => edit(i),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Tooltip(
                    message: "Edit".tl,
                    child: IconButton(
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () => edit(i),
                    ),
                  ),
                  Tooltip(
                    message: "Delete".tl,
                    child: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () {
                        var list = MultiTagSearchSettings.customGroups;
                        list.removeAt(i);
                        MultiTagSearchSettings.customGroups = list;
                        setState(() {});
                      },
                    ),
                  ),
                ],
              ),
            ),
          const Divider(),
          ListTile(
            title: Text("Built-in synonyms".tl),
            subtitle: Text(
              "@n groups, read only".tlParams({
                'n': kBuiltinSearchSynonyms.length,
              }),
            ),
            trailing: Icon(showBuiltin ? Icons.expand_less : Icons.expand_more),
            onTap: () => setState(() => showBuiltin = !showBuiltin),
          ),
          if (showBuiltin)
            for (var g in kBuiltinSearchSynonyms)
              ListTile(
                dense: true,
                title: Text(
                  g.join(' = '),
                  style: TextStyle(color: context.colorScheme.outline),
                ),
              ),
        ],
      ),
    );
  }

  void edit(int? index) {
    var groups = MultiTagSearchSettings.customGroups;
    var controller = TextEditingController(
      text: index == null ? '' : groups[index].join(', '),
    );
    String? error;
    showDialog(
      context: App.rootContext,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return ContentDialog(
              title: index == null ? "Add synonyms".tl : "Edit synonyms".tl,
              content: TextField(
                controller: controller,
                autofocus: true,
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  labelText: "Words, separated by commas".tl,
                  hintText: "全彩, 彩漫, 彩页",
                  errorText: error,
                ),
                onChanged: (_) {
                  if (error != null) setDialogState(() => error = null);
                },
              ).paddingHorizontal(12),
              actions: [
                FilledButton(
                  onPressed: () {
                    var words = parseCustomSynonyms(
                      controller.text,
                    ).firstOrNull;
                    if (words == null) {
                      setDialogState(
                        () => error = "Enter at least two words".tl,
                      );
                      return;
                    }
                    var list = MultiTagSearchSettings.customGroups;
                    if (index == null) {
                      list.add(words);
                    } else {
                      list[index] = words;
                    }
                    MultiTagSearchSettings.customGroups = list;
                    setState(() {});
                    context.pop();
                  },
                  child: Text("Save".tl),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

/// 一个标签及其扩展词的预览。
class MultiTagGroupPreview extends StatelessWidget {
  const MultiTagGroupPreview({super.key, required this.group});

  final MultiTagTermGroup group;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            group.excluded ? "${"Exclude".tl}: ${group.input}" : group.input,
            style: ts.s14.copyWith(fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (var v in group.variants)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: v.kind == MultiTagVariantKind.fuzzy
                        ? context.colorScheme.tertiaryContainer
                        : context.colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    v.tagRef != null ? v.tagRef.toString() : v.text,
                    style: ts.s12,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 单个漫画源的多标签搜索抓取：每次读取各候选查询的同一来源页，
/// 合并、去重并在本地校验后交给 [FilteredPager] 按固定数量分页。
/// 第一次读取前按 [strategy] 决定从哪个标签开始在线搜索。
class MultiTagSourceFetcher {
  MultiTagSourceFetcher({
    required this.adapter,
    required this.groups,
    required this.normalize,
    required this.maxQueries,
    this.strategy = MultiTagStartStrategy.input,
    this.onStart,
  });

  final MultiTagSourceAdapter adapter;

  final List<MultiTagTermGroup> groups;

  final String Function(String) normalize;

  final int maxQueries;

  final MultiTagStartStrategy strategy;

  /// 确定起点标签后调用，参数为起点标签的原词。
  final void Function(String term)? onStart;

  List<MultiTagTermGroup>? _ordered;

  MultiTagSearchRunner? _runner;

  bool _cancelled = false;

  /// 最近一次抓取时该源的状态。
  MultiTagSourceStatus? lastStatus;

  Future<Res<FilteredFetchResult>> call(int sourcePage) async {
    bool interrupted() => _cancelled || (adapter.isCancelled?.call() ?? false);
    if (_ordered == null) {
      var ordered = await orderGroupsForSource(
        adapter,
        groups,
        strategy,
        options: MultiTagSearchOptions(maxQueriesPerTerm: maxQueries),
        isCancelled: interrupted,
      );
      // An interrupted estimate is redone later, not remembered.
      if (interrupted()) return const Res(null, errorMessage: 'Cancelled');
      _ordered = ordered;
      var start = _ordered!.where((g) => !g.excluded).firstOrNull;
      if (start != null) onStart?.call(start.input);
    }
    if (_cancelled) return const Res(null, errorMessage: 'Cancelled');
    var ordered = _ordered!;
    var runner = MultiTagSearchRunner(
      sources: [adapter],
      groups: ordered,
      normalize: normalize,
      options: MultiTagSearchOptions(
        maxQueriesPerTerm: maxQueries,
        pagesPerQuery: 1,
        startPage: sourcePage,
      ),
    );
    _runner = runner;
    await runner.run();
    var status = runner.statuses[adapter.key]!;
    lastStatus = status;
    // Stop cut some queries short: leave the page unread.
    if (status.errors.contains('Cancelled')) {
      return const Res(null, errorMessage: 'Cancelled');
    }
    if (status.state == MultiTagSourceState.error) {
      return Res(null, errorMessage: status.errors.firstOrNull);
    }
    // One query of this page failed in a way worth retrying (timeout,
    // network, 429/5xx) while others returned results. Report the page as
    // failed, so a retry reads it again instead of silently skipping it.
    for (final error in status.errors) {
      if (SourceRequestThrottle.isRetryable(error)) {
        return Res(null, errorMessage: error);
      }
    }
    return Res(
      FilteredFetchResult(
        items: [
          for (var r in runner.results)
            reorderMatchedTags(r.comic, ordered, normalize),
        ],
        rawCount: status.rawResults,
        hasMore: status.rawResults > 0,
        unverified: status.unverifiedSkipped,
        partial: [
          for (var (c, n) in runner.partial.values)
            (reorderMatchedTags(c, ordered, normalize), n),
        ],
      ),
    );
  }

  void cancel() {
    _cancelled = true;
    _runner?.cancel();
  }
}

/// 多标签模糊搜索结果页。
///
/// 只搜索一个漫画源时直接显示分页结果；搜索多个漫画源时与聚合搜索一致，
/// 先按漫画源分行预览，点击某个漫画源再查看该源的完整分页结果。
/// 每个漫画源使用固定每页数量的“边看边抓”分页，来源到底前总页数显示为 “?”。
class MultiTagSearchResultPage extends StatefulWidget {
  const MultiTagSearchResultPage({super.key, required this.text, this.sources});

  final String text;

  /// 参与搜索的漫画源；为 null 时使用搜索设置中的全部漫画源。
  final List<String>? sources;

  @override
  State<MultiTagSearchResultPage> createState() =>
      _MultiTagSearchResultPageState();
}

class _MultiTagSearchResultPageState extends State<MultiTagSearchResultPage> {
  late SearchBarController controller;

  late String text;

  late List<String> sources;

  late MultiTagQueryExpander expander;

  late List<MultiTagTermGroup> groups;

  /// 每次搜索条件变化时递增，用于重建结果列表。
  int generation = 0;

  final Map<String, FilteredPager> pagers = {};

  @override
  void initState() {
    text = widget.text.trim();
    var available = MultiTagSearchSettings.availableSources();
    sources = widget.sources?.where(available.contains).toList() ?? available;
    if (sources.isEmpty) sources = List.of(available);
    controller = SearchBarController(currentText: text, onSearch: search);
    appdata.addSearchHistory(text);
    reset();
    super.initState();
  }

  @override
  void dispose() {
    for (var p in pagers.values) {
      p.dispose();
    }
    super.dispose();
  }

  void reset() {
    for (var p in pagers.values) {
      p.dispose();
    }
    pagers.clear();
    MultiTagSearchSettings.applyThrottle();
    expander = MultiTagSearchSettings.expander();
    groups = expander.expandAll(splitMultiTagInput(text));
    for (var key in sources) {
      var source = ComicSource.find(key);
      if (source?.searchPageData == null) continue;
      late FilteredPager pager;
      var fetcher = MultiTagSourceFetcher(
        adapter: MultiTagSourceAdapter.fromComicSource(
          source!,
          isCancelled: () => pager.cancelled || pager.stopRequested,
        ),
        groups: groups,
        normalize: expander.normalize,
        maxQueries: MultiTagSearchSettings.maxQueries,
        strategy: MultiTagSearchSettings.startStrategy,
        onStart: (term) {
          if (groups.where((g) => !g.excluded).length > 1) {
            pager.startTerm = term;
          }
        },
      );
      pager = FilteredPager(
        fetch: fetcher.call,
        scanLimit: MultiTagSearchSettings.scanPages,
        termCount: groups.where((g) => !g.excluded).length,
      )..onCancel = fetcher.cancel;
      pagers[key] = pager;
    }
    generation++;
  }

  void search(String value) {
    value = value.trim();
    if (value.isEmpty) return;
    appdata.addSearchHistory(value);
    controller.currentText = value;
    setState(() {
      text = value;
      reset();
    });
  }

  bool highlight(Comic comic, String tag) {
    var n = MatchText(tag, expander.normalize);
    for (var g in groups) {
      if (g.excluded) continue;
      if (n.matches(g)) return true;
    }
    return false;
  }

  String? get inputError {
    if (groups.where((g) => !g.excluded).isEmpty) {
      return "Please enter at least one tag".tl;
    }
    if (pagers.isEmpty) return "No Search Sources".tl;
    var conflict = findContradiction(groups, expander.normalize);
    if (conflict != null) {
      return "@tag contradicts @other".tlParams({
        'tag': '-${conflict.$2.input}',
        'other': conflict.$1.input,
      });
    }
    return null;
  }

  String get groupsText =>
      groups.map((g) => g.excluded ? '-${g.input}' : g.input).join(' + ');

  @override
  Widget build(BuildContext context) {
    var error = inputError;
    if (error != null) {
      return Column(
        children: [
          AppSearchBar(controller: controller, action: buildAction()),
          buildTitle(),
          Expanded(
            child: NetworkError(
              withAppbar: false,
              message: error,
              retry: () => setState(reset),
            ),
          ),
        ],
      );
    }
    if (pagers.length == 1) {
      var pager = pagers.values.first;
      return FilteredComicList(
        key: ValueKey('multi-tag-$generation'),
        pager: pager,
        highlight: highlight,
        leading: [
          SliverSearchBar(controller: controller, action: buildAction()),
        ],
        errorTop: AppSearchBar(controller: controller, action: buildAction()),
        header: buildTitle(),
      );
    }
    return SmoothCustomScrollView(
      slivers: [
        SliverSearchBar(controller: controller, action: buildAction()),
        SliverToBoxAdapter(child: buildTitle()),
        SliverList(
          key: ValueKey('multi-tag-$generation'),
          delegate: SliverChildBuilderDelegate((context, index) {
            var key = pagers.keys.elementAt(index);
            var source = ComicSource.find(key)!;
            return _MultiTagSourcePreview(
              key: ValueKey('$generation-$key'),
              name: source.name,
              pager: pagers[key]!,
              previewPages: MultiTagSearchSettings.previewPages,
              onTap: () => context.to(
                () => MultiTagSourceResultPage(
                  text: text,
                  sourceKey: key,
                  sourceName: source.name,
                  pager: pagers[key]!,
                  highlight: highlight,
                ),
              ),
            );
          }, childCount: pagers.length),
        ),
      ],
    );
  }

  Widget buildTitle() {
    return Text(
      "${"Multi-tag Fuzzy Search".tl} · $groupsText",
      style: ts.s12.copyWith(color: context.colorScheme.outline),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ).paddingHorizontal(16).paddingVertical(4);
  }

  Widget buildAction() {
    return Tooltip(
      message: "Settings".tl,
      child: IconButton(
        icon: const Icon(Icons.tune),
        onPressed: () async {
          String signature() => [
            ...sources,
            MultiTagSearchSettings.fuzzy,
            MultiTagSearchSettings.maxQueries,
            MultiTagSearchSettings.customSynonyms,
            MultiTagSearchSettings.startStrategy,
            MultiTagSearchSettings.scanPages,
          ].join('|');
          var before = signature();
          await showDialog(
            context: context,
            useRootNavigator: true,
            builder: (context) => _MultiTagSettingsDialog(
              sources: sources,
              text: controller.text,
            ),
          );
          if (!mounted) return;
          // A higher preview limit continues the scans, so it needs no reset.
          setState(() {
            if (before != signature()) reset();
          });
        },
      ),
    );
  }
}

/// 聚合样式中一个漫画源的预览行：显示筛选后的第一页，点击查看完整结果。
class _MultiTagSourcePreview extends StatefulWidget {
  const _MultiTagSourcePreview({
    super.key,
    required this.name,
    required this.pager,
    required this.previewPages,
    required this.onTap,
  });

  final String name;

  final FilteredPager pager;

  /// 预览最多扫描的来源页数。
  final int previewPages;

  final VoidCallback onTap;

  @override
  State<_MultiTagSourcePreview> createState() => _MultiTagSourcePreviewState();
}

class _MultiTagSourcePreviewState extends State<_MultiTagSourcePreview>
    with AutomaticKeepAliveClientMixin {
  static const _kComicHeight = 162.0;

  static const _kLeftPadding = 16.0;

  double get _comicWidth => _kComicHeight * 0.7;

  List<Comic>? comics;

  String? error;

  bool loading = true;

  late int resumeCount = widget.pager.resumeCount;

  @override
  void initState() {
    super.initState();
    widget.pager.addListener(onPagerChanged);
    load();
  }

  @override
  void dispose() {
    widget.pager.removeListener(onPagerChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(_MultiTagSourcePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.previewPages > oldWidget.previewPages) {
      loading = true;
      load();
    }
  }

  /// 在完整结果页中继续扫描后，预览也重新读取第一页。
  void onPagerChanged() {
    if (widget.pager.resumeCount != resumeCount) {
      resumeCount = widget.pager.resumeCount;
      if (mounted) load();
    } else if (loading && mounted) {
      // 扫描中逐步显示已找到的漫画，不必等整页凑满。
      setState(() {});
    } else if (mounted && error == null) {
      // 完整结果页接着扫描时找到的漫画。
      final found = widget.pager.itemsForPage(1);
      if (found.length != comics?.length) setState(() => comics = found);
    }
  }

  Future<void> load() async {
    if (error != null || !loading) {
      setState(() {
        loading = true;
        error = null;
      });
    }
    var res = await widget.pager.loadPage(
      1,
      maxScannedPages: widget.previewPages,
    );
    if (!mounted) return;
    setState(() {
      loading = false;
      if (res.error) {
        error = res.errorMessage ?? "Unknown error".tl;
        if (error!.startsWith("CloudflareException")) {
          error = "Cloudflare verification required".tl;
        }
      } else {
        comics = res.data;
      }
    });
  }

  Widget _comicList(List<Comic> list) {
    return SizedBox(
      height: _kComicHeight,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (var c in list)
            SimpleComicTile(
              comic: c,
              withTitle: true,
            ).paddingLeft(_kLeftPadding).paddingBottom(2),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    Widget content;
    var found = loading ? widget.pager.itemsForPage(1) : const <Comic>[];
    if (loading && found.isNotEmpty) {
      content = _comicList(found);
    } else if (loading) {
      content = SizedBox(
        height: _kComicHeight,
        child: Shimmer(
          child: LayoutBuilder(
            builder: (context, constraints) {
              var items = (constraints.maxWidth / (_comicWidth + _kLeftPadding))
                  .ceil();
              return Stack(
                children: [
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    child: Row(
                      children: List.generate(
                        items,
                        (_) => Container(
                          height: _kComicHeight,
                          width: _comicWidth,
                          margin: const EdgeInsets.only(left: _kLeftPadding),
                          decoration: BoxDecoration(
                            color: context.colorScheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
    } else if (error != null || comics == null || comics!.isEmpty) {
      content = SizedBox(
        height: _kComicHeight,
        child: Column(
          children: [
            Row(
              children: [
                Icon(error != null ? Icons.error_outline : Icons.search_off),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    error ??
                        (widget.pager.exhausted
                            ? "No comics match all tags".tl
                            : "No matches yet. Tap to keep searching.".tl),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (error != null)
                  TextButton(onPressed: load, child: Text("Retry".tl)),
              ],
            ),
            const Spacer(),
          ],
        ).paddingHorizontal(16),
      );
    } else {
      content = _comicList(comics!);
    }
    return InkWell(
      onTap: widget.onTap,
      child: Column(
        children: [
          ListTile(
            mouseCursor: SystemMouseCursors.click,
            title: Text(widget.name),
            subtitle: FilterProgressText(pager: widget.pager, onResume: load),
            trailing: const Icon(Icons.chevron_right),
          ),
          content,
        ],
      ).paddingBottom(16),
    );
  }

  @override
  bool get wantKeepAlive => true;
}

/// 从聚合样式点进某个漫画源后的完整结果页，与预览共用同一个分页器。
/// 样式与单源搜索结果页一致：顶部搜索栏，修改关键词后只在这个漫画源中重新搜索。
class MultiTagSourceResultPage extends StatefulWidget {
  const MultiTagSourceResultPage({
    super.key,
    required this.text,
    required this.sourceKey,
    required this.sourceName,
    required this.pager,
    required this.highlight,
  });

  final String text;

  final String sourceKey;

  final String sourceName;

  final FilteredPager pager;

  final bool Function(Comic comic, String tag) highlight;

  @override
  State<MultiTagSourceResultPage> createState() =>
      _MultiTagSourceResultPageState();
}

class _MultiTagSourceResultPageState extends State<MultiTagSourceResultPage> {
  late final SearchBarController controller = SearchBarController(
    currentText: widget.text,
    onSearch: (value) {
      value = value.trim();
      if (value.isEmpty) return;
      context.toReplacement(
        () =>
            MultiTagSearchResultPage(text: value, sources: [widget.sourceKey]),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    var title = Text(
      "${"Multi-tag Fuzzy Search".tl} · ${widget.sourceName}",
      style: ts.s12.copyWith(color: context.colorScheme.outline),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ).paddingHorizontal(16).paddingTop(4);
    return Scaffold(
      body: FilteredComicList(
        pager: widget.pager,
        highlight: widget.highlight,
        leading: [SliverSearchBar(controller: controller)],
        errorTop: AppSearchBar(controller: controller),
        header: title,
      ),
    );
  }
}

class _MultiTagSettingsDialog extends StatefulWidget {
  const _MultiTagSettingsDialog({required this.sources, required this.text});

  /// 直接修改该列表以更新结果页的漫画源。
  final List<String> sources;

  final String text;

  @override
  State<_MultiTagSettingsDialog> createState() =>
      _MultiTagSettingsDialogState();
}

class _MultiTagSettingsDialogState extends State<_MultiTagSettingsDialog> {
  @override
  Widget build(BuildContext context) {
    var available = MultiTagSearchSettings.availableSources();
    return ContentDialog(
      title: "Settings".tl,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text("Search in".tl),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var key in available)
                OptionChip(
                  text: ComicSource.find(key)!.name.tl,
                  isSelected: widget.sources.contains(key),
                  onTap: () {
                    setState(() {
                      if (widget.sources.contains(key)) {
                        if (widget.sources.length > 1) {
                          widget.sources.remove(key);
                        }
                      } else {
                        widget.sources.add(key);
                      }
                    });
                  },
                ),
            ],
          ),
          MultiTagSearchOptionsView(text: widget.text),
          const SizedBox(height: 24),
          Center(
            child: FilledButton(
              child: Text("Confirm".tl),
              onPressed: () => context.pop(),
            ),
          ),
        ],
      ).paddingHorizontal(16).fixWidth(double.infinity),
    );
  }
}
