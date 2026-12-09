/// 本地筛选后的固定页大小分页。
///
/// 来源只知道自己有几页，不知道筛选后还剩多少本，因此采用“边看边抓”：
/// 读取第 N 页时，从来源按顺序抓取，直到筛选结果足够填满第 N 页或来源到底。
/// 来源到底前总页数未知（[ComicList] 显示为 “?”），到底后返回确定的总页数。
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
}

typedef FilteredFetch =
    Future<Res<FilteredFetchResult>> Function(int sourcePage);

class FilteredPager extends ChangeNotifier {
  FilteredPager({
    required this.fetch,
    this.pageSize = 20,
    this.maxEmptyStreak = 20,
  });

  final FilteredFetch fetch;

  final int pageSize;

  /// 连续这么多个来源页都没有符合的结果时停止抓取，视为到底，避免无限请求。
  final int maxEmptyStreak;

  final List<Comic> _buffer = [];

  final Set<String> _seen = {};

  int _nextSourcePage = 1;

  int _emptyStreak = 0;

  bool exhausted = false;

  /// 是否因为连续空页而提前停止。
  bool stoppedEarly = false;

  bool cancelled = false;

  /// 来源列表不含标签信息，无法在本地筛选，已停止抓取。
  bool noTagInfo = false;

  /// 取消时额外执行的操作，例如中止正在进行的请求。
  void Function()? onCancel;

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    onCancel?.call();
  }

  /// 正在从来源抓取。
  bool loading = false;

  /// 最近一次抓取失败的错误信息。
  String? lastError;

  int scannedPages = 0;

  int rawTotal = 0;

  int unverified = 0;

  /// 当前已筛选出的数量。
  int get matched => _buffer.length;

  /// 来源到底后才确定的总页数。
  int? get totalPages =>
      exhausted ? math.max(1, (_buffer.length / pageSize).ceil()) : null;

  Future<void> _lock = Future.value();

  /// 读取筛选后的第 [page] 页（从 1 开始）。并发调用按顺序执行。
  Future<Res<List<Comic>>> loadPage(int page) {
    var completer = Completer<Res<List<Comic>>>();
    _lock = _lock.then((_) async {
      try {
        completer.complete(await _load(page));
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    return completer.future;
  }

  Future<Res<List<Comic>>> _load(int page) async {
    if (page < 1) page = 1;
    var need = page * pageSize;
    while (_buffer.length < need && !exhausted && !cancelled) {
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
        // 已有部分结果时也返回错误，保留进度，重试时从同一来源页继续。
        lastError = res.errorMessage ?? 'Unknown error';
        _notify();
        return Res(null, errorMessage: lastError);
      }
      var data = res.data;
      _nextSourcePage++;
      scannedPages++;
      rawTotal += data.rawCount;
      unverified += data.unverified;
      var added = 0;
      for (var comic in data.items) {
        if (_seen.add('${comic.sourceKey}\u0000${comic.id}')) {
          _buffer.add(comic);
          added++;
        }
      }
      _emptyStreak = added == 0 ? _emptyStreak + 1 : 0;
      if (!data.hasMore || data.rawCount == 0) {
        exhausted = true;
      } else if (scannedPages == 1 &&
          data.rawCount > 0 &&
          data.untagged >= data.rawCount &&
          added == 0) {
        // 第一页全部没有标签信息，说明该来源的列表不提供标签，继续抓取没有意义。
        exhausted = true;
        stoppedEarly = true;
        noTagInfo = true;
      } else if (_emptyStreak >= maxEmptyStreak) {
        exhausted = true;
        stoppedEarly = true;
      }
      _notify();
    }
    loading = false;
    if (cancelled && !exhausted && _buffer.length < need) {
      return const Res(null, errorMessage: 'Cancelled');
    }
    var start = math.min((page - 1) * pageSize, _buffer.length);
    var end = math.min(start + pageSize, _buffer.length);
    return Res(_buffer.sublist(start, end), subData: totalPages);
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

  /// 返回 true 保留，false 移除，null 表示信息不足无法判断。
  bool? test(Comic comic) {
    for (var g in groups.where((g) => g.excluded)) {
      if (comicMatchesGroup(comic, g, normalize) == true) return false;
    }
    for (var g in groups.where((g) => !g.excluded)) {
      var r = comicMatchesGroup(comic, g, normalize);
      if (r != true) return r;
    }
    return true;
  }

  /// 对来源的一页结果做筛选。
  FilteredFetchResult apply(List<Comic> comics, {required bool hasMore}) {
    var items = <Comic>[];
    var unverified = 0;
    var untagged = 0;
    for (var c in comics) {
      if (c.tags == null || c.tags!.isEmpty) untagged++;
      var r = test(c);
      if (r == true) {
        items.add(c);
      } else if (r == null) {
        unverified++;
      }
    }
    return FilteredFetchResult(
      items: items,
      rawCount: comics.length,
      hasMore: hasMore,
      unverified: unverified,
      untagged: untagged,
    );
  }

  bool highlight(String tag) {
    var n = normalize(tag);
    for (var g in groups) {
      if (g.excluded) continue;
      if (g.matchKeys.any((k) => k.isNotEmpty && n.contains(k))) return true;
    }
    return false;
  }
}

/// 把来源的“按页读取”函数包装成筛选分页器的抓取函数。
/// [maxPage] 来自 `Res.subData`（若为整数）；游标分页的源请在 [load] 中自行处理。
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
  for (var v in group.variants) {
    if (v.kind == MultiTagVariantKind.fuzzy) continue;
    add(v.text);
    if (v.tagRef != null) add(v.tagRef!.tag);
  }
  return keys;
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
        (t, tagFilterCoreKeys(expander.expand(t), expander.normalize)),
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
    for (var (text, baseKeys) in base) {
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
