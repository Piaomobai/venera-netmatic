import 'package:flutter/material.dart';
import 'package:shimmer_animation/shimmer_animation.dart';
import 'package:sliver_tools/sliver_tools.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/pages/settings/settings_page.dart';
import 'package:venera_netmatic/pages/tag_filter.dart';
import 'package:venera_netmatic/utils/filtered_pager.dart';
import 'package:venera_netmatic/utils/multi_tag_search.dart';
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
class MultiTagSourceFetcher {
  MultiTagSourceFetcher({
    required this.adapter,
    required this.groups,
    required this.normalize,
    required this.maxQueries,
    this.decorate,
  });

  final MultiTagSourceAdapter adapter;

  final List<MultiTagTermGroup> groups;

  final String Function(String) normalize;

  final int maxQueries;

  final Comic Function(Comic comic)? decorate;

  MultiTagSearchRunner? _runner;

  /// 最近一次抓取时该源的状态。
  MultiTagSourceStatus? lastStatus;

  Future<Res<FilteredFetchResult>> call(int sourcePage) async {
    var runner = MultiTagSearchRunner(
      sources: [adapter],
      groups: groups,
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
    if (status.state == MultiTagSourceState.error) {
      return Res(null, errorMessage: status.errors.firstOrNull);
    }
    return Res(
      FilteredFetchResult(
        items: [
          for (var r in runner.results) decorate?.call(r.comic) ?? r.comic,
        ],
        rawCount: status.rawResults,
        hasMore: status.rawResults > 0,
        unverified: status.unverifiedSkipped,
      ),
    );
  }

  void cancel() => _runner?.cancel();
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
    expander = MultiTagSearchSettings.expander();
    groups = expander.expandAll(splitMultiTagInput(text));
    for (var key in sources) {
      var source = ComicSource.find(key);
      if (source?.searchPageData == null) continue;
      var fetcher = MultiTagSourceFetcher(
        adapter: MultiTagSourceAdapter.fromComicSource(source!),
        groups: groups,
        normalize: expander.normalize,
        maxQueries: MultiTagSearchSettings.maxQueries,
        decorate: decorate,
      );
      pagers[key] = FilteredPager(fetch: fetcher.call, maxEmptyStreak: 5)
        ..onCancel = fetcher.cancel;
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

  /// 把命中的标签排到最前面，确保卡片上能看到。
  Comic decorate(Comic comic) {
    var tags = comic.tags;
    if (tags == null || tags.isEmpty) return comic;
    var matched = matchedTagsOf(comic, groups, expander.normalize);
    if (matched.isEmpty) return comic;
    var ordered = [
      ...tags.where(matched.contains),
      ...tags.where((t) => !matched.contains(t)),
    ];
    return Comic.fromJson({
      ...comic.toJson(),
      'tags': ordered,
      'stars': comic.stars,
    }, comic.sourceKey);
  }

  bool highlight(Comic comic, String tag) {
    var n = expander.normalize(tag);
    for (var g in groups) {
      if (g.excluded) continue;
      if (g.matchKeys.any((k) => k.isNotEmpty && n.contains(k))) return true;
    }
    return false;
  }

  String? get inputError {
    if (groups.where((g) => !g.excluded).isEmpty) {
      return "Please enter at least one tag".tl;
    }
    if (pagers.isEmpty) return "No Search Sources".tl;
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
      return MultiTagSourceResultList(
        key: ValueKey('multi-tag-$generation'),
        pager: pager,
        highlight: highlight,
        leading: [
          SliverSearchBar(controller: controller, action: buildAction()),
          SliverToBoxAdapter(child: buildTitle()),
        ],
        errorLeading: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppSearchBar(controller: controller, action: buildAction()),
            buildTitle(),
          ],
        ),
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
              onTap: () => context.to(
                () => MultiTagSourceResultPage(
                  title: source.name,
                  subtitle: groupsText,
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
          if (before != signature() && mounted) {
            setState(reset);
          }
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
    required this.onTap,
  });

  final String name;

  final FilteredPager pager;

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

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (error != null) {
      setState(() {
        loading = true;
        error = null;
      });
    }
    var res = await widget.pager.loadPage(1);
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

  @override
  Widget build(BuildContext context) {
    super.build(context);
    Widget content;
    if (loading) {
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
                    error ?? "No comics match all tags".tl,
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
      content = SizedBox(
        height: _kComicHeight,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            for (var c in comics!)
              SimpleComicTile(
                comic: c,
                withTitle: true,
              ).paddingLeft(_kLeftPadding).paddingBottom(2),
          ],
        ),
      );
    }
    return InkWell(
      onTap: widget.onTap,
      child: Column(
        children: [
          ListTile(
            mouseCursor: SystemMouseCursors.click,
            title: Text(widget.name),
            subtitle: FilterProgressText(pager: widget.pager),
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

/// 单个漫画源的多标签搜索分页结果，可嵌入结果页或作为独立页面。
class MultiTagSourceResultList extends StatelessWidget {
  const MultiTagSourceResultList({
    super.key,
    required this.pager,
    required this.highlight,
    this.leading = const [],
    this.errorLeading,
  });

  final FilteredPager pager;

  final bool Function(Comic comic, String tag) highlight;

  final List<Widget> leading;

  final Widget? errorLeading;

  @override
  Widget build(BuildContext context) {
    var progress = FilterProgressText(
      pager: pager,
    ).paddingHorizontal(16).paddingVertical(4);
    return ComicList(
      errorLeading: Column(
        mainAxisSize: MainAxisSize.min,
        children: [?errorLeading, progress],
      ),
      leadingSliver: MultiSliver(
        children: [
          ...leading,
          SliverToBoxAdapter(child: progress),
        ],
      ),
      trailingSliver: SliverToBoxAdapter(child: FilterEmptyView(pager: pager)),
      loadPage: pager.loadPage,
      highlightTag: highlight,
    );
  }
}

/// 从聚合样式点进某个漫画源后的完整结果页，与预览共用同一个分页器。
class MultiTagSourceResultPage extends StatelessWidget {
  const MultiTagSourceResultPage({
    super.key,
    required this.title,
    required this.subtitle,
    required this.pager,
    required this.highlight,
  });

  final String title;

  final String subtitle;

  final FilteredPager pager;

  final bool Function(Comic comic, String tag) highlight;

  @override
  Widget build(BuildContext context) {
    var topPadding = context.padding.top + 56.0;
    var header = Text(
      "${"Multi-tag Fuzzy Search".tl} · $subtitle",
      style: ts.s12.copyWith(color: context.colorScheme.outline),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ).paddingHorizontal(16).paddingTop(4);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: Appbar(title: Text(title)),
      body: MultiTagSourceResultList(
        pager: pager,
        highlight: highlight,
        leading: [SliverToBoxAdapter(child: header.paddingTop(topPadding))],
        errorLeading: header.paddingTop(topPadding),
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
