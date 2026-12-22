/// 本地筛选后的固定页大小分页。
///
/// 来源只知道自己有几页，不知道筛选后还剩多少本，因此采用“边看边抓”：
/// 读取第 N 页时，从来源按顺序抓取，直到筛选结果足够填满第 N 页或来源到底。
/// 来源到底前总页数未知（[ComicList] 显示为 “?”），到底后返回确定的总页数。
///
/// 为避免一次请求过多，每次读取最多扫描 [FilteredPager.scanLimit] 个来源页，
/// 仍不够时暂停（[FilteredPager.paused]），由用户选择“继续扫描”。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/utils/multi_tag_search.dart';

class FilteredFetchResult {
  const FilteredFetchResult({
    required this.items,
    required this.rawCount,
    required this.hasMore,
    this.unverified = 0,
    this.untagged = 0,
    this.partial = const [],
  });

  /// 筛选后保留的漫画。
  final List<Comic> items;

  /// 来源这一页返回的原始数量。
  final int rawCount;

  /// 来源是否还有下一页。
  final bool hasMore;

  /// 因缺少标签信息无法校验而略过的数量。
  final int unverified;

  /// 没有任何标签信息的漫画数量。
  final int untagged;

  /// 未全部符合、但命中部分正向标签的漫画及命中数。
  final List<(Comic, int)> partial;
}

typedef FilteredFetch =
    Future<Res<FilteredFetchResult>> Function(int sourcePage);

/// 暂停扫描的原因。
enum FilterPauseReason {
  /// 达到单次扫描页数上限。
  scanLimit,

  /// 用户手动停止。
  user,

  /// 漫画源连续出错（已重试），稍后再继续。
  error,
}

class FilteredPager extends ChangeNotifier {
  FilteredPager({
    required this.fetch,
    this.pageSize = 20,
    this.scanLimit = 20,
    this.maxPartial = 200,
    this.termCount = 0,
  });

  /// 正向标签数量，用于显示“部分符合 n/总数”。
  final int termCount;

  /// 实际在线搜索的起点标签；为 null 表示沿用当前列表。
  String? startTerm;

  final FilteredFetch fetch;

  final int pageSize;

  /// 每次读取最多扫描的来源页数，超过后暂停。
  final int scanLimit;

  /// 最多保留的“部分符合”结果数量。
  final int maxPartial;

  final List<Comic> _buffer = [];

  final Set<String> _seen = {};

  final Map<String, (Comic, int)> _partial = {};

  int _nextSourcePage = 1;

  bool exhausted = false;

  /// 暂停中：不再自动抓取，需调用 [resume]。
  FilterPauseReason? pauseReason;

  bool get paused => pauseReason != null;

  /// The user pressed Stop; the scan pauses at the next opportunity.
  bool get stopRequested => _stopRequested;

  bool _stopRequested = false;

  bool cancelled = false;

  /// 来源列表不含标签信息，无法在本地筛选，已停止抓取。
  bool noTagInfo = false;

  /// 取消时额外执行的操作，例如中止正在进行的请求。
  void Function()? onCancel;

  int scannedPages = 0;

  int rawTotal = 0;

  int unverified = 0;

  /// 正在从来源抓取。
  bool loading = false;

  /// 正在读取的页（从 1 开始）。
  int? loadingPage;

  /// 最近一次请求读取的页。
  int lastRequestedPage = 1;

  /// 每次 [resume] 递增，界面据此重建列表。
  int resumeCount = 0;

  /// 最近一次抓取失败的错误信息。
  String? lastError;

  /// 当前已筛选出的数量。
  int get matched => _buffer.length;

  /// 来源到底后才确定的总页数。
  int? get totalPages =>
      exhausted ? math.max(1, (_buffer.length / pageSize).ceil()) : null;

  /// 部分符合的结果，按命中数从多到少排列。
  List<(Comic, int)> get partialResults {
    var list = _partial.values.toList();
    var order = {for (var (i, k) in _partial.keys.indexed) k: i};
    list.sort((a, b) {
      var c = b.$2.compareTo(a.$2);
      if (c != 0) return c;
      return order[_key(a.$1)]!.compareTo(order[_key(b.$1)]!);
    });
    return list;
  }

  /// 第 [page] 页目前已找到的漫画，读取中也可先显示。
  List<Comic> itemsForPage(int page) {
    var start = math.min((page - 1) * pageSize, _buffer.length);
    var end = math.min(start + pageSize, _buffer.length);
    return _buffer.sublist(start, end);
  }

  static String _key(Comic c) => '${c.sourceKey}\u0000${c.id}';

  /// 停止当前扫描；已找到的结果保留，可再 [resume]。
  void stop() {
    if (loading) {
      _stopRequested = true;
    } else if (!exhausted) {
      pauseReason = FilterPauseReason.user;
    }
    _notify();
  }

  /// 从暂停处继续扫描。
  void resume() {
    if (!paused) return;
    pauseReason = null;
    _stopRequested = false;
    lastError = null;
    resumeCount++;
    _notify();
  }

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    onCancel?.call();
  }

  Future<void> _lock = Future.value();

  /// 读取筛选后的第 [page] 页（从 1 开始）。并发调用按顺序执行。
  ///
  /// [maxScannedPages] 限制累计扫描的来源页数（用于多源预览）。到达后只返回
  /// 已找到的结果，不算暂停：之后不带限制的读取会接着扫描。
  Future<Res<List<Comic>>> loadPage(int page, {int? maxScannedPages}) {
    var completer = Completer<Res<List<Comic>>>();
    _lock = _lock.then((_) async {
      try {
        completer.complete(await _load(page, maxScannedPages));
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    return completer.future;
  }

  Future<Res<List<Comic>>> _load(int page, int? maxScannedPages) async {
    if (page < 1) page = 1;
    lastRequestedPage = page;
    var need = page * pageSize;
    var round = 0;
    loadingPage = page;
    while (_buffer.length < need && !exhausted && !cancelled && !paused) {
      if (_stopRequested) {
        _stopRequested = false;
        pauseReason = FilterPauseReason.user;
        break;
      }
      if (maxScannedPages != null && scannedPages >= maxScannedPages) break;
      if (round >= scanLimit) {
        pauseReason = FilterPauseReason.scanLimit;
        break;
      }
      loading = true;
      lastError = null;
      _notify();
      Res<FilteredFetchResult> res;
      try {
        res = await fetch(_nextSourcePage);
      } catch (e) {
        res = Res(null, errorMessage: e.toString());
      }
      loading = false;
      if (cancelled) break;
      if (res.error) {
        // Stop interrupted this fetch: pause instead of reporting an error.
        // The source page stays unread and is fetched again on resume.
        if (_stopRequested) {
          _stopRequested = false;
          pauseReason = FilterPauseReason.user;
          break;
        }
        lastError = res.errorMessage ?? 'Unknown error';
        if (_buffer.length > (page - 1) * pageSize) {
          // 这一页已有部分结果：先显示，暂停并提示稍后继续。
          pauseReason = FilterPauseReason.error;
          break;
        }
        loadingPage = null;
        _notify();
        return Res(null, errorMessage: lastError);
      }
      round++;
      var data = res.data;
      _nextSourcePage++;
      scannedPages++;
      rawTotal += data.rawCount;
      unverified += data.unverified;
      for (var comic in data.items) {
        var key = _key(comic);
        if (_seen.add(key)) {
          _buffer.add(comic);
          _partial.remove(key);
        }
      }
      for (var (comic, n) in data.partial) {
        var key = _key(comic);
        if (_seen.contains(key) || _partial.length >= maxPartial) continue;
        var old = _partial[key];
        if (old == null || old.$2 < n) _partial[key] = (comic, n);
      }
      if (!data.hasMore || data.rawCount == 0) {
        exhausted = true;
      } else if (scannedPages == 1 &&
          data.rawCount > 0 &&
          data.untagged >= data.rawCount &&
          data.items.isEmpty) {
        // 第一页全部没有标签信息，说明该来源的列表不提供标签，继续抓取没有意义。
        exhausted = true;
        noTagInfo = true;
      }
      _notify();
    }
    loading = false;
    loadingPage = null;
    _notify();
    if (cancelled && !exhausted && _buffer.length < need) {
      return const Res(null, errorMessage: 'Cancelled');
    }
    final items = itemsForPage(page);
    return Res(
      items,
      subData: totalPages ??
          (items.isEmpty && paused ? const MorePagesPending() : null),
    );
  }

  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    super.dispose();
  }
}

/// 按追加的标签在本地筛选漫画：正向标签必须全部命中（同义词任一即可），
/// 命中排除标签的移除；缺少标签信息无法判断时略过并计数。
class LocalTagFilter {
  LocalTagFilter(this.groups, this.normalize);

  final List<MultiTagTermGroup> groups;

  final String Function(String) normalize;

  bool get isEmpty => groups.isEmpty;

  int get positiveCount => groups.where((g) => !g.excluded).length;

  /// 返回 true 保留，false 移除，null 表示信息不足无法判断。
  bool? test(Comic comic) {
    for (var g in groups.where((g) => g.excluded)) {
      if (comicMatchesGroup(comic, g, normalize) == true) return false;
    }
    // A tag that definitely fails rejects the comic even when an earlier
    // tag could not be decided.
    var unknown = false;
    for (var g in groups.where((g) => !g.excluded)) {
      var r = comicMatchesGroup(comic, g, normalize);
      if (r == false) return false;
      if (r == null) unknown = true;
    }
    return unknown ? null : true;
  }

  bool _excluded(Comic comic) => groups.any(
    (g) => g.excluded && comicMatchesGroup(comic, g, normalize) == true,
  );

  /// 对来源的一页结果做筛选；保留的漫画把命中的标签排到最前面。
  FilteredFetchResult apply(List<Comic> comics, {required bool hasMore}) {
    var items = <Comic>[];
    var partial = <(Comic, int)>[];
    var unverified = 0;
    var untagged = 0;
    for (var c in comics) {
      if (c.tags == null || c.tags!.isEmpty) untagged++;
      var r = test(c);
      if (r == true) {
        items.add(reorderMatchedTags(c, groups, normalize));
      } else if (r == null) {
        unverified++;
      } else if (!_excluded(c)) {
        var n = countMatchedGroups(c, groups, normalize);
        if (n > 0) partial.add((reorderMatchedTags(c, groups, normalize), n));
      }
    }
    return FilteredFetchResult(
      items: items,
      rawCount: comics.length,
      hasMore: hasMore,
      unverified: unverified,
      untagged: untagged,
      partial: partial,
    );
  }

  bool highlight(String tag) {
    var n = MatchText(tag, normalize);
    for (var g in groups) {
      if (g.excluded) continue;
      if (n.matches(g)) return true;
    }
    return false;
  }
}

/// 分类名是否像标签：第一页带标签的漫画中至少一半命中该分类。
/// 不是标签的分类（“最新”“排行榜”）无法在本地校验，从追加的标签开始搜索会把
/// 几乎所有结果判为不符合，只能沿用当前列表在本地筛选。
bool baseLooksLikeTag(
  List<Comic> firstPage,
  List<MultiTagTermGroup> baseGroups,
  String Function(String) normalize,
) {
  if (baseGroups.isEmpty) return true;
  final tagged = firstPage
      .where((c) => c.tags != null && c.tags!.isNotEmpty)
      .toList();
  if (tagged.isEmpty) return false;
  final hits = tagged
      .where(
        (c) =>
            baseGroups.every((g) => comicMatchesGroup(c, g, normalize) == true),
      )
      .length;
  return hits * 2 >= tagged.length;
}

/// 把来源的“按页读取”函数包装成筛选分页器的抓取函数。
/// [maxPage] 来自 `Res.subData`（若为整数）；游标分页的源请用 `filteredFetchFromCursor`。
FilteredFetch filteredFetchFromPages(
  Future<Res<List<Comic>>> Function(int page) load,
  LocalTagFilter filter,
) {
  return (page) async {
    var res = await load(page);
    if (res.error) return Res(null, errorMessage: res.errorMessage);
    var max = res.subData is int ? res.subData as int : null;
    var hasMore = res.data.isNotEmpty && (max == null || page < max);
    return Res(filter.apply(res.data, hasMore: hasMore));
  };
}

/// tag 页、分类页、搜索结果页“部分符合 n/总数”的计数规则，GUI 与 Headless 共用。
///
/// 总数为当前 tag / 分类（[baseGroups]）与追加标签（[filterGroups]）的正向标签数
/// 之和，n 为其中命中的数量。例如在“全彩”分类中筛选“连裤丝袜 处女”，只缺“处女”
/// 的漫画记为 2/3。只命中当前 tag / 分类、没有命中任何追加标签的漫画不列入。
///
/// 起点为当前列表时，漫画来自当前 tag / 分类，视为已符合；改从追加标签搜索时
/// 当前 tag / 分类在本地校验，按实际命中计算。两种起点因此得到相同的计数。
class PartialMatchCounter {
  PartialMatchCounter({
    required this.baseGroups,
    required this.filterGroups,
    required this.normalize,
  });

  final List<MultiTagTermGroup> baseGroups;

  final List<MultiTagTermGroup> filterGroups;

  final String Function(String) normalize;

  int get basePositiveCount => baseGroups.where((g) => !g.excluded).length;

  /// “部分符合 n/总数”中的总数。
  int get total =>
      basePositiveCount + filterGroups.where((g) => !g.excluded).length;

  /// 漫画命中的正向标签数；返回 0 表示不列入部分符合。
  /// [baseFromList] 为 true 表示漫画来自当前 tag / 分类的列表。
  int count(Comic comic, {required bool baseFromList}) {
    var n = countMatchedGroups(comic, filterGroups, normalize);
    if (n == 0) return 0;
    return n +
        (baseFromList
            ? basePositiveCount
            : countMatchedGroups(comic, baseGroups, normalize));
  }

  /// 按本规则重新计算 [fetch] 返回的部分符合漫画的命中数。
  FilteredFetch wrap(FilteredFetch fetch, {required bool baseFromList}) {
    return (page) async {
      var res = await fetch(page);
      if (res.error) return res;
      var r = res.data;
      return Res(
        FilteredFetchResult(
          items: r.items,
          rawCount: r.rawCount,
          hasMore: r.hasMore,
          unverified: r.unverified,
          untagged: r.untagged,
          partial: [
            for (var (c, _) in r.partial)
              if (count(c, baseFromList: baseFromList) case var n when n > 0)
                (c, n),
          ],
        ),
        subData: res.subData,
      );
    };
  }
}

/// 追加筛选标签时可能出现的冲突。
enum TagFilterIssue {
  /// 与已有的筛选标签重复。
  duplicate,

  /// 与当前 tag / 分类相同，筛选没有意义。
  sameAsBase,

  /// 排除当前 tag / 分类，结果必然为空。
  excludesBase,

  /// 与已有筛选标签互相矛盾（同时要求包含与排除）。
  contradicts,
}

class TagFilterCheck {
  const TagFilterCheck(this.term, [this.issue, this.other]);

  /// 用户输入的词（排除词带 `-` 前缀）。
  final String term;

  /// 为 null 表示可以加入。
  final TagFilterIssue? issue;

  /// 与之冲突的词。
  final String? other;

  bool get ok => issue == null;
}

/// 一个词“本身”的匹配键：原词、繁简写法、同义词与 EhTag 对照，不含模糊匹配，
/// 并去掉 `female:` 之类的命名空间前缀，用于判断两个词是否指同一个标签。
Set<String> tagFilterCoreKeys(
  MultiTagTermGroup group,
  String Function(String) normalize,
) {
  var keys = <String>{};
  void add(String text) {
    var n = normalize(text);
    if (n.isEmpty) return;
    keys.add(n);
    var i = n.indexOf(':');
    if (i > 0 && i < n.length - 1) keys.add(n.substring(i + 1));
  }

  add(group.input);
  var scoped = parseNamespacedTerm(group.input);
  if (scoped != null) add(scoped.tag);
  for (var v in group.variants) {
    if (v.kind == MultiTagVariantKind.fuzzy) continue;
    add(v.text);
    if (v.tagRef != null) add(v.tagRef!.tag);
  }
  return keys;
}

/// `female:x` 与 `male:x` 是两个不同的标签。
bool _otherNamespace(MultiTagTermGroup a, MultiTagTermGroup b) =>
    a.namespace != null && b.namespace != null && a.namespace != b.namespace;

/// 返回第一对（正向、排除）矛盾的标签组。这样的搜索不会有结果，发请求前就应
/// 拒绝，否则会一页页扫描下去。
(MultiTagTermGroup, MultiTagTermGroup)? findContradiction(
  List<MultiTagTermGroup> groups,
  String Function(String) normalize,
) {
  for (var e in groups.where((g) => g.excluded)) {
    var keys = tagFilterCoreKeys(e, normalize);
    for (var p in groups.where((g) => !g.excluded)) {
      // `-female:x` leaves a plain `x` with other namespaces to be found.
      if (e.namespace != null && e.namespace != p.namespace) continue;
      if (tagFilterCoreKeys(p, normalize).intersection(keys).isNotEmpty) {
        return (p, e);
      }
    }
  }
  return null;
}

/// 检查要追加的筛选词与当前 tag / 分类（[baseTerms]）及已有筛选词（[existing]）的冲突。
/// [input] 中先出现的词会作为后续词的“已有筛选词”参与检查。
List<TagFilterCheck> checkTagFilterTerms({
  required List<String> baseTerms,
  required List<String> existing,
  required List<String> input,
  required MultiTagQueryExpander expander,
}) {
  var base = [
    for (var t in baseTerms)
      if (!t.startsWith('-'))
        (
          t,
          tagFilterCoreKeys(expander.expand(t), expander.normalize),
          expander.expand(t),
        ),
  ];
  var current = [
    for (var t in existing)
      (
        expander.expand(t),
        tagFilterCoreKeys(expander.expand(t), expander.normalize),
        t,
      ),
  ];
  var result = <TagFilterCheck>[];
  for (var term in input) {
    var group = expander.expand(term);
    if (group.input.isEmpty) continue;
    var keys = tagFilterCoreKeys(group, expander.normalize);
    TagFilterCheck? check;
    for (var (text, baseKeys, baseGroup) in base) {
      if (_otherNamespace(baseGroup, group)) continue;
      if (baseKeys.intersection(keys).isEmpty) continue;
      check = TagFilterCheck(
        term,
        group.excluded
            ? TagFilterIssue.excludesBase
            : TagFilterIssue.sameAsBase,
        text,
      );
      break;
    }
    if (check == null) {
      for (var (g, otherKeys, text) in current) {
        if (_otherNamespace(g, group)) continue;
        if (otherKeys.intersection(keys).isEmpty) continue;
        check = TagFilterCheck(
          term,
          g.excluded == group.excluded
              ? TagFilterIssue.duplicate
              : TagFilterIssue.contradicts,
          text,
        );
        break;
      }
    }
    check ??= TagFilterCheck(term);
    if (check.ok) current.add((group, keys, term));
    result.add(check);
  }
  return result;
}
