import 'package:flutter/material.dart';
import 'package:sliver_tools/sliver_tools.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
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

/// 同义词对话框：上半部分展示当前输入的扩展结果（随输入变化），
/// 下半部分是全局的自定义同义词表（保存后对之后所有多标签搜索生效）。
Future<void> showMultiTagSynonymsDialog(BuildContext context, String text) {
  var controller = TextEditingController(
    text: MultiTagSearchSettings.customSynonyms,
  );
  return showDialog(
    context: context,
    builder: (context) {
      return StatefulBuilder(
        builder: (context, setState) {
          var expander = MultiTagQueryExpander.forApp(
            enableFuzzy: MultiTagSearchSettings.fuzzy,
            customSynonyms: controller.text,
          );
          var groups = expander.expandAll(splitMultiTagInput(text));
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
                Text(
                  "Custom synonyms (applies to every search)".tl,
                  style: ts.s16.copyWith(fontWeight: FontWeight.w600),
                ).paddingBottom(4),
                Text(
                  "Saved list, not tied to the current tags. One group per line; words in a group are treated as the same tag. Built-in groups such as 连裤袜 = 连裤丝袜 = pantyhose are always included."
                      .tl,
                  style: ts.s12.copyWith(color: context.colorScheme.outline),
                ).paddingBottom(8),
                TextField(
                  controller: controller,
                  minLines: 4,
                  maxLines: 8,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    hintText: "全彩, 彩漫, 彩页\n女仆, 女佣, maid",
                    hintStyle: TextStyle(color: context.colorScheme.outline),
                  ),
                ),
              ],
            ).paddingHorizontal(16),
            actions: [
              FilledButton(
                onPressed: () {
                  MultiTagSearchSettings.customSynonyms = controller.text;
                  context.pop();
                },
                child: Text("Save".tl),
              ),
            ],
          );
        },
      );
    },
  ).then((_) => controller.dispose());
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

/// 多标签模糊搜索结果页，样式与单源搜索结果页一致：
/// 顶部搜索栏、设置按钮、分页及漫画卡片列表，并高亮命中的标签。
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

  final Map<String, MultiTagSourceAdapter> _adapters = {};

  /// 结果页第 N 页对应的源页码起点；某页全部被过滤时会自动读取下一页。
  final Map<int, int> _sourcePageStart = {};

  final Set<String> _seen = {};

  MultiTagSearchRunner? currentRunner;

  bool firstPageEmpty = false;

  int skippedUnverified = 0;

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
    currentRunner?.cancel();
    super.dispose();
  }

  void reset() {
    currentRunner?.cancel();
    currentRunner = null;
    expander = MultiTagSearchSettings.expander();
    groups = expander.expandAll(splitMultiTagInput(text));
    _adapters.clear();
    _sourcePageStart
      ..clear()
      ..[1] = 1;
    _seen.clear();
    firstPageEmpty = false;
    skippedUnverified = 0;
    generation++;
  }

  bool _updateScheduled = false;

  /// 进度回调可能在构建期间同步触发，合并到下一个微任务再刷新。
  void _scheduleUpdate(int gen) {
    if (_updateScheduled) return;
    _updateScheduled = true;
    Future.microtask(() {
      _updateScheduled = false;
      if (mounted && gen == generation) setState(() {});
    });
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

  MultiTagSourceAdapter adapter(String key) {
    return _adapters.putIfAbsent(
      key,
      () => MultiTagSourceAdapter.fromComicSource(ComicSource.find(key)!),
    );
  }

  Future<Res<List<Comic>>> loadPage(int page) async {
    var gen = generation;
    if (groups.where((g) => !g.excluded).isEmpty) {
      return Res(null, errorMessage: "Please enter at least one tag".tl);
    }
    var keys = sources.where((k) => ComicSource.find(k) != null).toList();
    if (keys.isEmpty) {
      return Res(null, errorMessage: "No Search Sources".tl);
    }
    var known = _sourcePageStart.keys.where((k) => k <= page).toList()..sort();
    var base = known.isEmpty ? 1 : known.last;
    var sourcePage = (_sourcePageStart[base] ?? 1) + (page - base);
    // 某一页的结果全部被本地过滤掉时，继续读取后续页，最多 3 次。
    for (var attempt = 0; attempt < 3; attempt++) {
      var runner = MultiTagSearchRunner(
        sources: keys.map(adapter).toList(),
        groups: groups,
        normalize: expander.normalize,
        options: MultiTagSearchOptions(
          maxQueriesPerTerm: MultiTagSearchSettings.maxQueries,
          pagesPerQuery: 1,
          startPage: sourcePage,
        ),
      );
      currentRunner = runner;
      await runner.run(onUpdate: () => _scheduleUpdate(gen));
      if (gen != generation) return const Res([]);
      var statuses = runner.statuses.values;
      var fresh = runner.results
          .where((r) => _seen.add('${r.sourceKey}\u0000${r.comic.id}'))
          .toList();
      skippedUnverified += statuses.fold(0, (a, s) => a + s.unverifiedSkipped);
      if (fresh.isNotEmpty) {
        _sourcePageStart[page + 1] = sourcePage + 1;
        return Res(fresh.map(decorate).toList());
      }
      var errors = statuses.expand((s) => s.errors).toList();
      if (statuses.every((s) => s.state == MultiTagSourceState.error)) {
        return Res(null, errorMessage: errors.first);
      }
      var hasMore = statuses.any((s) => s.rawResults > 0);
      if (!hasMore) break;
      sourcePage++;
    }
    if (page == 1) {
      firstPageEmpty = true;
      _scheduleUpdate(gen);
    }
    return const Res([]);
  }

  /// 把命中的标签排到最前面，确保卡片上能看到。
  Comic decorate(MultiTagSearchResult r) {
    var comic = r.comic;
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

  @override
  Widget build(BuildContext context) {
    return ComicList(
      key: ValueKey('multi-tag-$generation'),
      errorLeading: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppSearchBar(controller: controller, action: buildAction()),
          buildStatus(),
        ],
      ),
      leadingSliver: MultiSliver(
        children: [
          SliverSearchBar(controller: controller, action: buildAction()),
          SliverToBoxAdapter(child: buildStatus()),
        ],
      ),
      trailingSliver: firstPageEmpty
          ? SliverToBoxAdapter(child: buildEmpty())
          : null,
      loadPage: loadPage,
      badgeBuilder: (c) => ComicSource.find(c.sourceKey)?.name,
      highlightTag: highlight,
    );
  }

  Widget buildStatus() {
    var runner = currentRunner;
    var groupsText = groups
        .map((g) => g.excluded ? '-${g.input}' : g.input)
        .join(' + ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "${"Multi-tag Fuzzy Search".tl} · $groupsText",
          style: ts.s12.copyWith(color: context.colorScheme.outline),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        if (runner != null) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var s in runner.statuses.values) buildSourceStatus(s),
            ],
          ),
        ],
      ],
    ).paddingHorizontal(16).paddingVertical(4);
  }

  Widget buildSourceStatus(MultiTagSourceStatus s) {
    var (icon, color) = switch (s.state) {
      MultiTagSourceState.waiting => (
        Icons.schedule,
        context.colorScheme.outline,
      ),
      MultiTagSourceState.loading => (Icons.sync, context.colorScheme.primary),
      MultiTagSourceState.done => (
        Icons.check_circle_outline,
        context.colorScheme.primary,
      ),
      MultiTagSourceState.error => (
        Icons.error_outline,
        context.colorScheme.error,
      ),
    };
    var error = s.errors.firstOrNull;
    if (error != null && error.startsWith("CloudflareException")) {
      error = "Cloudflare verification required".tl;
    }
    var label = s.state == MultiTagSourceState.loading
        ? "${s.source.name} ${s.finishedRequests}/${s.totalRequests}"
        : "${s.source.name} ${s.matchedResults}";
    return Tooltip(
      message: error ?? '',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          border: Border.all(color: context.colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
            Text(label, style: ts.s12),
          ],
        ),
      ),
    );
  }

  Widget buildEmpty() {
    return Column(
      children: [
        Icon(Icons.search_off, size: 48, color: context.colorScheme.outline),
        const SizedBox(height: 8),
        Text(
          "No comics match all tags".tl,
          style: ts.s16,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 4),
        Text(
          skippedUnverified > 0
              ? "@n results were skipped because the source list does not include tags"
                    .tlParams({'n': skippedUnverified})
              : "Try fewer tags, enable fuzzy matching or add synonyms".tl,
          style: ts.s12.copyWith(color: context.colorScheme.outline),
          textAlign: TextAlign.center,
        ),
      ],
    ).paddingAll(24);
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
