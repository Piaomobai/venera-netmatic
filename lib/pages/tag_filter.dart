import 'package:flutter/material.dart';
import 'package:sliver_tools/sliver_tools.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/pages/multi_tag_search_page.dart';
import 'package:venera_netmatic/utils/filtered_pager.dart';
import 'package:venera_netmatic/utils/multi_tag_search.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'package:venera_netmatic/utils/translations.dart';

/// 当前列表（标签搜索或分类）按页读取的函数。
typedef PageLoader = Future<Res<List<Comic>>> Function(int page);

/// tag 页、分类页共用的“追加标签筛选”状态：保存筛选词，在条件变化时重建分页器，
/// 并缓存已抓取的来源页，修改筛选词时直接重新筛选，不再重复请求。
class TagFilterState {
  /// 已追加的筛选词，排除词带 `-` 前缀。
  final List<String> filters = [];

  FilteredPager? _pager;

  String? _pagerKey;

  LocalTagFilter? filter;

  String? _cacheKey;

  // Replaced rather than cleared when the list changes, so a late answer for
  // the previous list cannot end up in the new one.
  Map<int, Res<List<Comic>>> _rawCache = {};

  Map<int, String?> _cursors = {1: null};

  MultiTagSourceAdapter? _adapter;

  String? _adapterKey;

  bool get active => filters.isNotEmpty;

  /// 取得与当前列表条件 [key]（搜索词、排序等）对应的分页器；
  /// 条件、筛选词或筛选设置变化时重新建立。
  /// [loadPage] 与 [loadNext] 二选一，分别对应按页码和按游标分页的列表。
  /// [baseIsCategory]：当前列表是分类，分类名不一定是标签，见 [baseLooksLikeTag]。
  /// [searchOptions] 与 [keywordSuffix]：改从追加的标签搜索时沿用的搜索选项和
  /// 附加条件（例如 `language:chinese`）。
  FilteredPager pagerFor({
    required String key,
    required String sourceKey,
    required List<String> baseTerms,
    PageLoader? loadPage,
    Future<Res<List<Comic>>> Function(String? cursor)? loadNext,
    bool baseIsCategory = false,
    List<String>? searchOptions,
    String keywordSuffix = '',
  }) {
    var strategy = MultiTagSearchSettings.filterStartStrategy;
    var scanPages = MultiTagSearchSettings.scanPages;
    var fullKey = [
      key,
      ...filters,
      strategy.name,
      scanPages,
      MultiTagSearchSettings.fuzzy,
      MultiTagSearchSettings.customSynonyms,
    ].join('\u0000');
    if (_pager != null && _pagerKey == fullKey) return _pager!;
    _pager?.dispose();
    if (_cacheKey != key) {
      _cacheKey = key;
      _rawCache = {};
      _cursors = {1: null};
    }
    final rawCache = _rawCache;
    final cursors = _cursors;
    var adapterKey = [
      sourceKey,
      ...?searchOptions,
      keywordSuffix,
    ].join('\u0000');
    if (_adapterKey != adapterKey) {
      _adapterKey = adapterKey;
      var source = ComicSource.find(sourceKey);
      _adapter = source?.searchPageData == null
          ? null
          : MultiTagSourceAdapter.fromComicSource(
              source!,
              searchOptions: searchOptions,
              keywordSuffix: keywordSuffix,
              // Stop also interrupts the estimate of how common each tag is,
              // and nothing more is sent once the page is closed.
              isCancelled: () =>
                  _pager == null || _pager!.cancelled || _pager!.stopRequested,
            );
    }
    MultiTagSearchSettings.applyThrottle();
    var expander = MultiTagSearchSettings.expander();
    var filterGroups = expander.expandAll(filters);
    filter = LocalTagFilter(filterGroups, expander.normalize);
    var baseGroups = expander.expandAll(baseTerms.map(plainTagTerm));
    var counter = PartialMatchCounter(
      baseGroups: baseGroups,
      filterGroups: filterGroups,
      normalize: expander.normalize,
    );
    _pagerKey = fullKey;

    Future<Res<List<Comic>>> raw(int page) async {
      if (loadPage != null) return loadPage(page);
      if (!cursors.containsKey(page)) return const Res([]);
      var res = await loadNext!(cursors[page]);
      if (res.success) {
        var next = res.subData;
        if (res.data.isNotEmpty && next is String && next.isNotEmpty) {
          cursors[page + 1] = next;
        }
        // 游标分页的列表没有总页数，下一页为空时视为到底。
        return Res(res.data);
      }
      return Res(null, errorMessage: res.errorMessage);
    }

    late FilteredPager pager;

    MultiTagSourceFetcher? fetcher;

    // 已抓取的来源页缓存在状态中，修改筛选词时直接复用。
    Future<Res<List<Comic>>> cached(int page) async {
      var hit = rawCache[page];
      if (hit != null) return hit;
      var res = await SourceRequestThrottle.instance.run(
        sourceKey,
        () => raw(page),
        isCancelled: () => pager.cancelled,
      );
      if (res.success) rawCache[page] = res;
      return res;
    }

    var currentFetch = counter.wrap(
      filteredFetchFromPages(cached, filter!),
      baseFromList: true,
    );
    FilteredFetch? plan;

    /// 返回 null 表示估算被停止，下次读取时重新决定起点。
    Future<FilteredFetch?> makePlan() async {
      var adapter = _adapter;
      var positive = filterGroups.where((g) => !g.excluded).toList();
      if (strategy == MultiTagStartStrategy.current ||
          adapter == null ||
          positive.isEmpty) {
        return currentFetch;
      }
      if (baseIsCategory && baseGroups.isNotEmpty) {
        var first = await cached(1);
        if (!first.success ||
            !baseLooksLikeTag(first.data, baseGroups, expander.normalize)) {
          return currentFetch;
        }
      }
      MultiTagTermGroup start;
      if (strategy == MultiTagStartStrategy.input) {
        start = positive.first;
      } else {
        // 自动：比较当前列表与各筛选词的结果量，从最少见的开始。
        var first = await cached(1);
        int? baseSize;
        if (first.success) {
          var max = first.subData;
          baseSize = first.data.isEmpty
              ? 0
              : (max is int && max > 0 ? max : null);
        }
        var sizes = await estimateGroupSizes(
          adapter,
          positive,
          options: MultiTagSearchOptions(
            maxQueriesPerTerm: MultiTagSearchSettings.maxQueries,
          ),
          isCancelled: () => pager.cancelled || pager.stopRequested,
        );
        if (pager.cancelled || pager.stopRequested) return null;
        if (sizes == null) return currentFetch;
        var best = pickRarest([baseSize, ...sizes]);
        if (best == null || best == 0) return currentFetch;
        start = positive[best - 1];
      }
      // 当前的标签或分类改为在本地校验。
      var searcher = fetcher = MultiTagSourceFetcher(
        adapter: adapter,
        groups: [
          start,
          ...baseGroups,
          ...filterGroups.where((g) => !identical(g, start)),
        ],
        normalize: expander.normalize,
        maxQueries: MultiTagSearchSettings.maxQueries,
        strategy: MultiTagStartStrategy.input,
      );
      pager.startTerm = start.input;
      return counter.wrap(searcher.call, baseFromList: false);
    }

    pager = FilteredPager(
      scanLimit: scanPages,
      termCount: counter.total,
      fetch: (page) async {
        var current = plan ??= await makePlan();
        if (current == null) return const Res(null, errorMessage: 'Cancelled');
        return current(page);
      },
    )..onCancel = () => fetcher?.cancel();
    return _pager = pager;
  }

  bool highlight(Comic comic, String tag) => filter?.highlight(tag) ?? false;

  void dispose() {
    _pager?.dispose();
    _pager = null;
  }
}

/// 去掉标签语法中的引号、命名空间和结尾的 `$`，只保留标签本身用于本地比对。
String plainTagTerm(String term) {
  var t = term.trim();
  if (t.endsWith(r'$')) t = t.substring(0, t.length - 1);
  var i = t.indexOf(':');
  if (i > 0 && i < t.length - 1) t = t.substring(i + 1);
  if (t.length >= 2 &&
      (t.startsWith('"') && t.endsWith('"') ||
          t.startsWith("'") && t.endsWith("'"))) {
    t = t.substring(1, t.length - 1);
  }
  // `female:"big breasts$"` 的 `$` 在引号里面。
  if (t.endsWith(r'$')) t = t.substring(0, t.length - 1);
  return t.trim();
}

/// 搜索栏、标题栏上的“筛选标签”按钮；有筛选词时显示为实心图标。
class TagFilterButton extends StatelessWidget {
  const TagFilterButton({
    super.key,
    required this.active,
    required this.onPressed,
  });

  final bool active;

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: "Filter by tags".tl,
      child: IconButton(
        icon: Icon(active ? Icons.filter_alt : Icons.filter_alt_outlined),
        color: active ? context.colorScheme.primary : null,
        onPressed: onPressed,
      ),
    );
  }
}

/// 打开筛选标签对话框，返回新的筛选词列表；取消时返回 null。
/// [baseTerms] 为当前 tag 或分类名，用于检查冲突。
Future<List<String>?> showTagFilterDialog(
  BuildContext context, {
  required List<String> baseTerms,
  required List<String> filters,
}) {
  return showDialog<List<String>>(
    context: context,
    useRootNavigator: true,
    builder: (context) =>
        _TagFilterDialog(baseTerms: baseTerms, filters: filters),
  );
}

String tagFilterIssueText(TagFilterCheck check) {
  var params = {'tag': check.term, 'other': check.other ?? ''};
  return switch (check.issue) {
    null => '',
    TagFilterIssue.duplicate => "@tag is already in the filter".tlParams(
      params,
    ),
    TagFilterIssue.sameAsBase => "@tag is the current tag or category".tlParams(
      params,
    ),
    TagFilterIssue.excludesBase =>
      "@tag would exclude the current tag or category @other".tlParams(params),
    TagFilterIssue.contradicts => "@tag contradicts @other".tlParams(params),
  };
}

class _TagFilterDialog extends StatefulWidget {
  const _TagFilterDialog({required this.baseTerms, required this.filters});

  final List<String> baseTerms;

  final List<String> filters;

  @override
  State<_TagFilterDialog> createState() => _TagFilterDialogState();
}

class _TagFilterDialogState extends State<_TagFilterDialog> {
  late final List<String> filters = List.of(widget.filters);

  final TextEditingController input = TextEditingController();

  final MultiTagQueryExpander expander = MultiTagSearchSettings.expander();

  List<String> messages = [];

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void add() {
    var terms = splitMultiTagInput(input.text);
    if (terms.isEmpty) return;
    var checks = checkTagFilterTerms(
      baseTerms: widget.baseTerms,
      existing: filters,
      input: terms,
      expander: expander,
    );
    setState(() {
      messages = [
        for (var c in checks)
          if (!c.ok) tagFilterIssueText(c),
      ];
      filters.addAll(checks.where((c) => c.ok).map((c) => c.term));
      input.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    var strategy = MultiTagSearchSettings.filterStartStrategy;
    return ContentDialog(
      title: "Filter by tags".tl,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.baseTerms.isNotEmpty)
            Text(
              "${"Current".tl}: ${widget.baseTerms.join(' + ')}",
              style: ts.s12.copyWith(color: context.colorScheme.outline),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ).paddingBottom(8),
          TextField(
            controller: input,
            autofocus: true,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: "Add tags".tl,
              helperText:
                  "Separate tags with spaces. Prefix with - to exclude.".tl,
              helperMaxLines: 2,
              suffixIcon: IconButton(
                icon: const Icon(Icons.add),
                tooltip: "Add".tl,
                onPressed: add,
              ),
            ),
            onSubmitted: (_) => add(),
          ),
          const SizedBox(height: 8),
          // 固定高度的区域：加入标签、显示提示或调整设置时，下方按钮的位置不变。
          SizedBox(
            height: 260,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var m in messages)
                    Row(
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 16,
                          color: context.colorScheme.error,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            m,
                            style: ts.s12.copyWith(
                              color: context.colorScheme.error,
                            ),
                          ),
                        ),
                      ],
                    ).paddingBottom(6),
                  if (filters.isEmpty)
                    Text(
                      "No filter tags".tl,
                      style: ts.s14.copyWith(
                        color: context.colorScheme.outline,
                      ),
                    )
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (var f in filters)
                          TagFilterChip(
                            text: f,
                            onDeleted: () => setState(() => filters.remove(f)),
                          ),
                      ],
                    ),
                  if (filters.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      "Matches".tl,
                      style: ts.s12.copyWith(
                        color: context.colorScheme.outline,
                      ),
                    ),
                    const SizedBox(height: 4),
                    for (var g in expander.expandAll(filters))
                      MultiTagGroupPreview(group: g),
                  ],
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text("Start from".tl),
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
                          isSelected: strategy == v,
                          onTap: () => setState(
                            () =>
                                MultiTagSearchSettings.filterStartStrategy = v,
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
                ],
              ),
            ),
          ),
        ],
      ).paddingHorizontal(16).fixWidth(double.infinity),
      actions: [
        if (widget.filters.isNotEmpty)
          TextButton(
            onPressed: () => context.pop(const <String>[]),
            child: Text("Clear".tl),
          ),
        FilledButton(
          onPressed: () {
            if (input.text.trim().isNotEmpty) add();
            context.pop(filters);
          },
          child: Text("Confirm".tl),
        ),
      ],
    );
  }
}

/// 可移除的筛选词标签，样式与选项标签一致；排除词以红色并带禁止图标显示。
class TagFilterChip extends StatelessWidget {
  const TagFilterChip({super.key, required this.text, this.onDeleted});

  final String text;

  final VoidCallback? onDeleted;

  @override
  Widget build(BuildContext context) {
    var excluded = text.startsWith('-') && text.length > 1;
    var label = excluded ? text.substring(1) : text;
    return Container(
      decoration: BoxDecoration(
        color: excluded
            ? context.colorScheme.errorContainer
            : context.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      padding: EdgeInsets.only(left: 12, right: onDeleted == null ? 12 : 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (excluded) const Icon(Icons.block, size: 14).paddingRight(4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 200),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ).paddingVertical(6),
          ),
          if (onDeleted != null)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: onDeleted,
              child: Tooltip(
                message: "Remove".tl,
                child: const Icon(Icons.close, size: 16).paddingAll(6),
              ),
            ),
        ],
      ),
    );
  }
}

/// 结果列表顶部的筛选条：显示当前筛选词，可逐个移除或继续追加。
class TagFilterBar extends StatelessWidget {
  const TagFilterBar({
    super.key,
    required this.filters,
    required this.onRemove,
    required this.onEdit,
  });

  final List<String> filters;

  final void Function(String tag) onRemove;

  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Icon(Icons.filter_alt, size: 18, color: context.colorScheme.primary),
        for (var f in filters)
          TagFilterChip(text: f, onDeleted: () => onRemove(f)),
        OptionChip(text: "+ ${"Add".tl}", isSelected: false, onTap: onEdit),
      ],
    ).paddingHorizontal(16).paddingTop(4);
  }
}

/// 暂停、部分符合等提示使用的黄色。
Color filterWarningColor(BuildContext context) =>
    context.brightness == Brightness.dark
    ? Colors.amber.shade300
    : Colors.amber.shade900;

/// 筛选进度：已扫描的来源页数与符合数量，扫描中可停止，暂停时可继续。
class FilterProgressText extends StatelessWidget {
  const FilterProgressText({super.key, required this.pager, this.onResume});

  final FilteredPager pager;

  /// 继续扫描后额外执行的操作（例如重新读取预览）。
  final VoidCallback? onResume;

  static String describe(FilteredPager pager) {
    var params = {'pages': pager.scannedPages, 'n': pager.matched};
    String text;
    if (pager.noTagInfo) {
      text = "This source's list has no tag info, so it cannot be filtered".tl;
    } else if (pager.loading) {
      text = "Filtering... scanned @pages pages, @n matched".tlParams(params);
    } else if (pager.pauseReason == FilterPauseReason.scanLimit) {
      text = "Paused after scanning @pages pages, @n matched".tlParams(params);
    } else if (pager.pauseReason == FilterPauseReason.user) {
      text = "Stopped after @pages pages, @n matched".tlParams(params);
    } else if (pager.pauseReason == FilterPauseReason.error) {
      text =
          "The source is not responding. Paused after @pages pages, @n matched"
              .tlParams(params);
    } else if (pager.exhausted) {
      text = "Scanned all @pages pages, @n matched".tlParams(params);
    } else {
      text = "Scanned @pages pages, @n matched so far".tlParams(params);
    }
    if (pager.startTerm != null) {
      text =
          "${"Searching from @tag".tlParams({'tag': pager.startTerm!})} · $text";
    }
    if (pager.unverified > 0 && !pager.noTagInfo) {
      text +=
          " · ${"@n skipped without tags".tlParams({'n': pager.unverified})}";
    }
    return text;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: pager,
      builder: (context, _) {
        var warn = pager.paused;
        return Row(
          children: [
            if (pager.loading)
              const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 2),
              ).paddingRight(6)
            else if (warn)
              Icon(
                Icons.pause_circle_outline,
                size: 16,
                color: filterWarningColor(context),
              ).paddingRight(4),
            Expanded(
              child: Text(
                describe(pager),
                style: ts.s12.copyWith(
                  color: warn
                      ? filterWarningColor(context)
                      : context.colorScheme.outline,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (pager.loading)
              TextButton(onPressed: pager.stop, child: Text("Stop".tl))
            else if (pager.paused)
              TextButton(
                onPressed: () {
                  pager.resume();
                  onResume?.call();
                },
                child: Text("Continue scanning".tl),
              ),
          ],
        );
      },
    );
  }
}

/// 筛选后没有结果时的提示：暂停时提供继续扫描，到底时提供改用多标签模糊搜索。
/// 扫描进度只在列表上方显示一次，这里不再重复。
class FilterEmptyView extends StatelessWidget {
  const FilterEmptyView({super.key, required this.pager, this.fallback});

  final FilteredPager pager;

  /// 改用多标签模糊搜索的操作；为 null 时不显示按钮。
  final VoidCallback? fallback;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: pager,
      builder: (context, _) {
        if (pager.matched > 0 || pager.loading) {
          return const SizedBox.shrink();
        }
        if (!pager.exhausted && !pager.paused) return const SizedBox.shrink();
        var paused = pager.paused;
        return Column(
          children: [
            Icon(
              paused ? Icons.hourglass_empty : Icons.search_off,
              size: 48,
              color: paused
                  ? filterWarningColor(context)
                  : context.colorScheme.outline,
            ),
            const SizedBox(height: 8),
            Text(
              paused ? "No matches yet".tl : "No comics match all tags".tl,
              style: ts.s16,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (paused)
                  FilledButton.icon(
                    onPressed: pager.resume,
                    icon: const Icon(Icons.play_arrow),
                    label: Text("Continue scanning".tl),
                  ),
                if (fallback != null)
                  FilledButton.tonalIcon(
                    onPressed: fallback,
                    icon: const Icon(Icons.manage_search),
                    label: Text("Use Multi-tag Fuzzy Search".tl),
                  ),
              ],
            ),
          ],
        ).paddingAll(24);
      },
    );
  }
}

/// 扫描停止后列出只符合部分标签的漫画，以黄色标记“部分符合 n/总数”。
class FilterPartialSliver extends StatelessWidget {
  const FilterPartialSliver({super.key, required this.pager, this.highlight});

  final FilteredPager pager;

  final bool Function(Comic comic, String tag)? highlight;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: pager,
      builder: (context, _) {
        var show =
            MultiTagSearchSettings.showPartial &&
            !pager.loading &&
            (pager.paused || pager.exhausted) &&
            pager.matched < pager.lastRequestedPage * pager.pageSize;
        var partial = show ? pager.partialResults : const <(Comic, int)>[];
        if (partial.isEmpty) return const SliverToBoxAdapter();
        var counts = {for (var (c, n) in partial) c: n};
        var total = pager.termCount;
        var color = filterWarningColor(context);
        return MultiSliver(
          children: [
            SliverToBoxAdapter(
              child: Container(
                margin: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.amber.toOpacity(0.14),
                  border: Border.all(color: color.toOpacity(0.6)),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.tips_and_updates_outlined, color: color),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        "Partial matches (@n): these comics match only some of the tags"
                            .tlParams({'n': partial.length}),
                        style: ts.s14.copyWith(color: color),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SliverGridComics(
              comics: partial.map((e) => e.$1).toList(),
              badgeBuilder: (c) => total > 0
                  ? "${"Partial match".tl} ${counts[c] ?? 0}/$total"
                  : "Partial match".tl,
              badgeColorBuilder: (_) => Colors.amber.toOpacity(0.45),
              highlightTag: highlight,
            ),
          ],
        );
      },
    );
  }
}

/// 读取中先显示这一页已经找到的漫画，不必等凑满一页。
class FilterLoadingView extends StatelessWidget {
  const FilterLoadingView({super.key, required this.pager, this.highlight});

  final FilteredPager pager;

  final bool Function(Comic comic, String tag)? highlight;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: pager,
      builder: (context, _) {
        var page = pager.loadingPage ?? pager.lastRequestedPage;
        var items = pager.itemsForPage(page);
        if (items.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }
        return SmoothCustomScrollView(
          slivers: [
            SliverGridComics(comics: items, highlightTag: highlight),
            const SliverListLoadingIndicator(),
          ],
        );
      },
    );
  }
}

/// 使用 [FilteredPager] 的漫画列表：读取中先显示已找到的结果，显示扫描进度，
/// 可停止、继续扫描，并在停止后列出部分符合的漫画。
class FilteredComicList extends StatefulWidget {
  const FilteredComicList({
    super.key,
    required this.pager,
    this.leading = const [],
    this.errorTop,
    this.header,
    this.highlight,
    this.fallback,
  });

  final FilteredPager pager;

  /// 列表最上方的 sliver，例如搜索栏。
  final List<Widget> leading;

  /// 读取中或出错时显示在最上方的普通组件（[leading] 的对应版本）。
  final Widget? errorTop;

  /// 结果上方的普通组件，例如排序选项、筛选条；所有状态下都显示。
  final Widget? header;

  final bool Function(Comic comic, String tag)? highlight;

  /// 没有结果时“改用多标签模糊搜索”的操作。
  final VoidCallback? fallback;

  @override
  State<FilteredComicList> createState() => _FilteredComicListState();
}

class _FilteredComicListState extends State<FilteredComicList> {
  late int resumeCount = widget.pager.resumeCount;

  @override
  void initState() {
    super.initState();
    widget.pager.addListener(onChanged);
  }

  @override
  void didUpdateWidget(covariant FilteredComicList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.pager, widget.pager)) {
      oldWidget.pager.removeListener(onChanged);
      widget.pager.addListener(onChanged);
      resumeCount = widget.pager.resumeCount;
    }
  }

  @override
  void dispose() {
    widget.pager.removeListener(onChanged);
    super.dispose();
  }

  /// 继续扫描后重建列表，从暂停时所在的页重新读取（已找到的结果不会重新请求）。
  void onChanged() {
    if (widget.pager.resumeCount != resumeCount && mounted) {
      setState(() => resumeCount = widget.pager.resumeCount);
    }
  }

  @override
  Widget build(BuildContext context) {
    var pager = widget.pager;
    var top = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ?widget.header,
        FilterProgressText(
          pager: pager,
        ).paddingHorizontal(16).paddingVertical(4),
      ],
    );
    return ComicList(
      key: ValueKey('${identityHashCode(pager)}-$resumeCount'),
      initialPage: resumeCount == 0 ? 1 : pager.lastRequestedPage,
      errorLeading: Column(
        mainAxisSize: MainAxisSize.min,
        children: [?widget.errorTop, top],
      ),
      leadingSliver: MultiSliver(
        children: [
          ...widget.leading,
          SliverToBoxAdapter(child: top),
        ],
      ),
      loadingWidget: FilterLoadingView(
        pager: pager,
        highlight: widget.highlight,
      ),
      trailingSliver: MultiSliver(
        children: [
          SliverToBoxAdapter(
            child: FilterEmptyView(pager: pager, fallback: widget.fallback),
          ),
          FilterPartialSliver(pager: pager, highlight: widget.highlight),
        ],
      ),
      loadPage: pager.loadPage,
      highlightTag: widget.highlight,
      emptyMessage: null, // FilterEmptyView
    );
  }
}

/// 改用多标签模糊搜索：把当前 tag 与筛选词合并后在同一个漫画源中搜索。
VoidCallback? multiTagFallback(
  BuildContext context, {
  required String sourceKey,
  required List<String> baseTerms,
  required List<String> filters,
}) {
  if (ComicSource.find(sourceKey)?.searchPageData == null) return null;
  String quote(String t) {
    var excluded = t.startsWith('-');
    var body = excluded ? t.substring(1) : t;
    // `female:"big breasts$"` 本身已是一个整体，再加引号反而会被拆开。
    if (splitMultiTagInput(body).length > 1) body = '"$body"';
    return excluded ? '-$body' : body;
  }

  var text = [...baseTerms, ...filters].map(quote).join(' ');
  return () => context.to(
    () => MultiTagSearchResultPage(text: text, sources: [sourceKey]),
  );
}
