import 'package:flutter/material.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/pages/multi_tag_search_page.dart';
import 'package:venera_netmatic/utils/filtered_pager.dart';
import 'package:venera_netmatic/utils/multi_tag_search.dart';
import 'package:venera_netmatic/utils/translations.dart';

/// tag 页、分类页共用的“追加标签筛选”状态：保存筛选词，并在条件变化时重建分页器。
class TagFilterState {
  /// 已追加的筛选词，排除词带 `-` 前缀。
  final List<String> filters = [];

  FilteredPager? _pager;

  String? _pagerKey;

  LocalTagFilter? filter;

  bool get active => filters.isNotEmpty;

  /// 取得与 [key]（搜索词、排序等条件）对应的分页器；条件或筛选词变化时重新建立。
  FilteredPager pagerFor(
    String key, {
    required FilteredFetch Function(LocalTagFilter filter) fetch,
  }) {
    var fullKey = '$key\u0000${filters.join('\u0000')}';
    if (_pager != null && _pagerKey == fullKey) return _pager!;
    _pager?.dispose();
    var expander = MultiTagSearchSettings.expander();
    filter = LocalTagFilter(expander.expandAll(filters), expander.normalize);
    _pagerKey = fullKey;
    return _pager = FilteredPager(fetch: fetch(filter!));
  }

  bool highlight(Comic comic, String tag) => filter?.highlight(tag) ?? false;

  void dispose() {
    _pager?.dispose();
    _pager = null;
  }
}

/// 读取游标分页（loadNext）来源的抓取函数：按顺序记住每页的游标。
FilteredFetch filteredFetchFromCursor(
  Future<Res<List<Comic>>> Function(String? cursor) load,
  LocalTagFilter filter,
) {
  var cursors = <int, String?>{1: null};
  return (page) async {
    if (!cursors.containsKey(page)) {
      return Res(filter.apply(const [], hasMore: false));
    }
    var res = await load(cursors[page]);
    if (res.error) return Res(null, errorMessage: res.errorMessage);
    var next = res.subData;
    var hasMore = res.data.isNotEmpty && next is String && next.isNotEmpty;
    if (hasMore) cursors[page + 1] = next;
    return Res(filter.apply(res.data, hasMore: hasMore));
  };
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
              maxLines: 2,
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
                    style: ts.s12.copyWith(color: context.colorScheme.error),
                  ),
                ),
              ],
            ).paddingTop(6),
          const SizedBox(height: 12),
          if (filters.isEmpty)
            Text(
              "No filter tags".tl,
              style: ts.s14.copyWith(color: context.colorScheme.outline),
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
              style: ts.s12.copyWith(color: context.colorScheme.outline),
            ),
            const SizedBox(height: 4),
            for (var g in expander.expandAll(filters))
              MultiTagGroupPreview(group: g),
          ],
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

/// 可移除的筛选词标签，样式与选项标签一致；排除词以删除线显示。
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

/// 结果列表顶部的筛选条：显示当前筛选词与扫描进度。
class TagFilterBar extends StatelessWidget {
  const TagFilterBar({
    super.key,
    required this.filters,
    required this.pager,
    required this.onRemove,
    required this.onEdit,
  });

  final List<String> filters;

  final FilteredPager pager;

  final void Function(String tag) onRemove;

  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Icon(
              Icons.filter_alt,
              size: 18,
              color: context.colorScheme.primary,
            ),
            for (var f in filters)
              TagFilterChip(text: f, onDeleted: () => onRemove(f)),
            OptionChip(text: "+ ${"Add".tl}", isSelected: false, onTap: onEdit),
          ],
        ),
        const SizedBox(height: 6),
        FilterProgressText(pager: pager),
      ],
    ).paddingHorizontal(16).paddingVertical(4);
  }
}

/// 筛选进度：已扫描的来源页数与符合数量；到底后显示总数或停止原因。
class FilterProgressText extends StatelessWidget {
  const FilterProgressText({super.key, required this.pager});

  final FilteredPager pager;

  static String describe(FilteredPager pager) {
    var params = {'pages': pager.scannedPages, 'n': pager.matched};
    String text;
    if (pager.noTagInfo) {
      text = "This source's list has no tag info, so it cannot be filtered".tl;
    } else if (pager.loading) {
      text = "Filtering... scanned @pages pages, @n matched".tlParams(params);
    } else if (pager.stoppedEarly) {
      text = "Stopped after @pages pages without new matches, @n matched"
          .tlParams(params);
    } else if (pager.exhausted) {
      text = "Scanned all @pages pages, @n matched".tlParams(params);
    } else {
      text = "Scanned @pages pages, @n matched so far".tlParams(params);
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
      builder: (context, _) => Row(
        children: [
          if (pager.loading)
            const SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 2),
            ).paddingRight(6),
          Expanded(
            child: Text(
              describe(pager),
              style: ts.s12.copyWith(color: context.colorScheme.outline),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// 筛选后没有任何结果时的提示，并提供改用多标签模糊搜索的入口。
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
        if (!pager.exhausted || pager.matched > 0) {
          return const SizedBox.shrink();
        }
        return Column(
          children: [
            Icon(
              Icons.search_off,
              size: 48,
              color: context.colorScheme.outline,
            ),
            const SizedBox(height: 8),
            Text(
              "No comics match all tags".tl,
              style: ts.s16,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              FilterProgressText.describe(pager),
              style: ts.s12.copyWith(color: context.colorScheme.outline),
              textAlign: TextAlign.center,
            ),
            if (fallback != null) ...[
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: fallback,
                icon: const Icon(Icons.manage_search),
                label: Text("Use Multi-tag Fuzzy Search".tl),
              ),
            ],
          ],
        ).paddingAll(24);
      },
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
    if (body.contains(' ')) body = '"$body"';
    return excluded ? '-$body' : body;
  }

  var text = [...baseTerms, ...filters].map(quote).join(' ');
  return () => context.to(
    () => MultiTagSearchResultPage(text: text, sources: [sourceKey]),
  );
}
