/// 多标签模糊线上搜索的核心逻辑（不依赖 Flutter UI，便于单元测试）。
///
/// 流程：
/// 1. [MultiTagQueryExpander] 在本地把每个输入词扩展为一组候选查询词：
///    原词、繁简转换、同义词/近义词、EhTag 中英对照、可选的模糊匹配。
/// 2. [MultiTagSearchRunner] 为每个漫画源生成查询计划：
///    多个标签时先发一次组合查询，再用第一个标签的扩展词逐个查询；
///    所有请求经由全局并发上限调度，同一漫画源内部串行，降低被限流的风险。
/// 3. 返回的列表在本地用 `Comic.tags`、标题、副标题和简介校验其余标签
///    （同义词任一命中即可），并排除以 `-` 开头的标签，最后按来源内 id 去重。
library;

import 'dart:async';
import 'dart:collection';

import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'package:venera_netmatic/utils/opencc.dart';
import 'package:venera_netmatic/utils/tags_translation.dart';

/// 内置同义词/近义词组。每组内的词互相视为等价，统一使用简体书写；
/// 繁体输入会先转为简体再查表。
const List<List<String>> kBuiltinSearchSynonyms = [
  ['连裤袜', '连裤丝袜', '裤袜', '丝袜连裤袜', 'pantyhose'],
  ['厚连裤袜', '厚裤袜', 'tights'],
  ['丝袜', '长筒袜', '过膝袜', 'stockings'],
  ['黑丝', '黑丝袜', '黑色丝袜'],
  ['白丝', '白丝袜', '白色丝袜'],
  ['全彩', '全彩色', '彩色', 'full color'],
  ['黑白', '单色'],
  ['汉化', '中文', '中文翻译', '中国翻译', 'chinese'],
  ['无修正', '无码', '无修', 'uncensored'],
  ['巨乳', '大乳', 'big breasts'],
  ['贫乳', '平胸', '小胸', 'small breasts'],
  ['女仆', '女仆装', 'maid'],
  ['眼镜', '眼镜娘', 'glasses'],
  ['猫耳', '猫娘', 'cat ears'],
  ['兽耳', '兽娘', 'kemonomimi'],
  ['泳装', '泳衣', '死库水', 'swimsuit'],
  ['兔女郎', 'bunny girl'],
  ['护士', 'nurse'],
  ['人妻', '主妇', 'milf'],
  ['后宫', 'harem'],
  ['纯爱', 'vanilla'],
  ['寝取', 'ntr', '寝取られ', 'netorare'],
  ['触手', 'tentacles'],
  ['百合', '女同', 'yuri'],
  ['耽美', 'bl', '男同', 'yaoi'],
  ['性转', '性转换', 'gender bender'],
  ['扶她', 'futanari'],
  ['高跟鞋', 'high heels'],
  ['肌肉', '肌肉娘', 'muscle'],
  ['黑皮', '黑肤', '晒痕', 'dark skin'],
  ['同人', '同人志', 'doujinshi'],
  ['单行本', 'tankoubon'],
  ['短篇', '单篇', 'oneshot'],
  ['长篇', '连载'],
  ['全集', '完结'],
  ['ai作画', 'ai生成', 'ai绘图', 'ai绘画', 'ai插画', 'ai generated', 'ai art'],
];

/// 用于 EhTag 对照查找的命名空间优先级。艺术家、团队、角色等名称量大且
/// 容易误伤，只在精确命中时使用，不参与模糊匹配。
const List<String> _kTagNamespaceOrder = [
  'female',
  'other',
  'mixed',
  'male',
  'language',
  'parody',
  'character',
  'cosplayer',
  'artist',
  'group',
];

const Set<String> _kFuzzyNamespaces = {
  'female',
  'male',
  'mixed',
  'other',
  'language',
};

enum MultiTagVariantKind { original, script, synonym, tag, fuzzy }

/// EhTag 风格的标签引用，例如 `female:pantyhose`。
class MultiTagRef {
  const MultiTagRef(this.namespace, this.tag);

  final String namespace;

  final String tag;

  @override
  bool operator ==(Object other) =>
      other is MultiTagRef && other.namespace == namespace && other.tag == tag;

  @override
  int get hashCode => Object.hash(namespace, tag);

  @override
  String toString() => '$namespace:$tag';
}

/// 单个候选查询词。
class MultiTagVariant {
  const MultiTagVariant(this.text, this.kind, {this.tagRef});

  final String text;

  final MultiTagVariantKind kind;

  /// 当该候选来自 EhTag 对照时，记录命名空间与英文标签，
  /// 支持标签语法的漫画源会用 `onTagSuggestionSelected` 生成专属查询。
  final MultiTagRef? tagRef;
}

/// 一个用户输入词扩展后的结果。
class MultiTagTermGroup {
  MultiTagTermGroup({
    required this.input,
    required this.variants,
    required this.matchKeys,
    this.excluded = false,
    this.namespace,
  });

  /// 用户输入的原词（不含排除前缀 `-`）。
  final String input;

  /// 有序的候选查询词，越靠前越优先发送。
  final List<MultiTagVariant> variants;

  /// 归一化（简体、小写、去空白）后的本地匹配关键词。
  final Set<String> matchKeys;

  /// 以 `-` 开头的输入词只用于本地排除，不发送查询。
  final bool excluded;

  /// 输入词带 `female:` 之类的命名空间时记录下来：本地比对时，带其他命名空间
  /// 的标签不算命中。
  final String? namespace;
}

typedef TextConverter = String Function(String text);

/// 可出现在搜索词里的标签命名空间。
const Set<String> _kTermNamespaces = {..._kTagNamespaceOrder, 'reclass'};

String _unquote(String text) {
  for (var (open, close) in const [
    ('"', '"'),
    ("'", "'"),
    ('“', '”'),
    ('‘', '’'),
  ]) {
    if (text.length >= 2 && text.startsWith(open) && text.endsWith(close)) {
      return text.substring(1, text.length - 1);
    }
  }
  return text;
}

/// 解析标签语法，例如 `female:"big breasts$"` 得到 `female` 与 `big breasts`。
/// 冒号前不是已知命名空间（例如 `Re:Zero`）时返回 null。
({String namespace, String tag})? parseNamespacedTerm(String term) {
  var i = term.indexOf(':');
  if (i <= 0) return null;
  var namespace = term.substring(0, i).toLowerCase();
  if (!_kTermNamespaces.contains(namespace)) return null;
  String dropEnd(String s) =>
      s.endsWith(r'$') ? s.substring(0, s.length - 1) : s;
  var tag = dropEnd(_unquote(dropEnd(term.substring(i + 1).trim()))).trim();
  if (tag.isEmpty) return null;
  return (namespace: namespace, tag: tag);
}

/// 整理一个输入词：识别排除前缀（含中文输入法的全角减号），去掉包住整个词的
/// 引号（含中文引号）；排除词以 `-` 开头返回，内容为空时返回空字符串。
String cleanSearchTerm(String token) {
  var raw = token.trim();
  var dashes = RegExp(r'^[-－−]+').firstMatch(raw);
  if (dashes != null) raw = raw.substring(dashes.end);
  raw = _unquote(raw).trim();
  // `female：“big breasts”` → `female:"big breasts"`，漫画源只认半角写法。
  var scoped = RegExp(r'^([A-Za-z]+)[:：](.+)$').firstMatch(raw);
  if (scoped != null &&
      _kTermNamespaces.contains(scoped[1]!.toLowerCase())) {
    var tag = scoped[2]!.replaceAll(RegExp('[“”]'), '"');
    if (tag.startsWith('‘')) tag = tag.replaceAll(RegExp('[‘’]'), "'");
    raw = '${scoped[1]}:$tag';
  }
  if (raw.isEmpty) return '';
  return dashes == null ? raw : '-$raw';
}

/// 把用户输入拆分为标签列表。支持空格、逗号、顿号、分号和加号分隔；
/// 用引号包住的内容视为一个整体，例如 `"full color"`、`female:"big breasts$"`。
List<String> splitMultiTagInput(String input) {
  var result = <String>[];
  var exp = RegExp(
    r'''[-－−]*(?:(?:[A-Za-z]+[:：])?(?:"[^"]+"|'[^']+'|“[^“”]+”|‘[^‘’]+’)\$?|[^\s,，、;；+＋]+)''',
  );
  for (var m in exp.allMatches(input)) {
    var term = cleanSearchTerm(m.group(0)!);
    if (term.isNotEmpty && !result.contains(term)) result.add(term);
  }
  return result;
}

/// 解析用户自定义同义词文本：每行一组，组内以逗号、顿号、等号或竖线分隔。
List<List<String>> parseCustomSynonyms(String text) {
  var groups = <List<String>>[];
  for (var line in text.split('\n')) {
    line = line.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    var words = line
        .split(RegExp(r'[,，、=|]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (words.length >= 2) groups.add(words);
  }
  return groups;
}

class MultiTagQueryExpander {
  MultiTagQueryExpander({
    required this.toSimplified,
    required this.toTraditional,
    Map<String, Map<String, String>> tagData = const {},
    List<List<String>> synonyms = kBuiltinSearchSynonyms,
    this.enableSynonyms = true,
    this.enableFuzzy = true,
    this.maxFuzzyMatches = 4,
  }) {
    for (var group in synonyms) {
      var normalized = <String>[];
      for (var word in group) {
        var n = normalize(word);
        if (n.isEmpty || normalized.contains(n)) continue;
        _synonymOriginal.putIfAbsent(n, () => word.trim());
        normalized.add(n);
      }
      if (normalized.length < 2) continue;
      for (var word in normalized) {
        _synonyms.putIfAbsent(word, () => []).add(normalized);
      }
    }
    for (var ns in _kTagNamespaceOrder) {
      var map = tagData[ns];
      if (map == null) continue;
      for (var entry in map.entries) {
        var key = entry.key.toLowerCase().trim();
        var value = normalize(entry.value);
        if (key.isEmpty || value.isEmpty) continue;
        var ref = MultiTagRef(ns, key);
        _valueToTags.putIfAbsent(value, () => []).add(ref);
        _keyToTags.putIfAbsent(normalize(key), () => []).add(ref);
        _tagDisplay[ref] = entry.value;
        if (_kFuzzyNamespaces.contains(ns)) {
          _fuzzyIndex.add(MapEntry(value, ref));
        }
      }
    }
  }

  /// 使用应用已加载的 OpenCC 繁简表和 EhTag 对照表创建扩展器。
  /// 需在 `OpenCC.init()` 与 `TagsTranslation.readData()` 之后调用；
  /// GUI 与 Headless 启动流程都会完成这两步。
  factory MultiTagQueryExpander.forApp({
    bool enableFuzzy = true,
    String customSynonyms = '',
  }) {
    return MultiTagQueryExpander(
      toSimplified: OpenCC.traditionalToSimplified,
      toTraditional: OpenCC.simplifiedToTraditional,
      tagData: {
        'female': TagsTranslation.femaleTags,
        'male': TagsTranslation.maleTags,
        'mixed': TagsTranslation.mixedTags,
        'other': TagsTranslation.otherTags,
        'language': TagsTranslation.languageTranslations,
        'parody': TagsTranslation.parodyTags,
        'character': TagsTranslation.characterTranslations,
        'cosplayer': TagsTranslation.cosplayerTags,
        'artist': TagsTranslation.artistTags,
        'group': TagsTranslation.groupTags,
      },
      synonyms: [
        ...parseCustomSynonyms(customSynonyms),
        ...kBuiltinSearchSynonyms,
      ],
      enableFuzzy: enableFuzzy,
    );
  }

  final TextConverter toSimplified;

  final TextConverter toTraditional;

  final bool enableSynonyms;

  final bool enableFuzzy;

  final int maxFuzzyMatches;

  final Map<String, List<List<String>>> _synonyms = {};

  /// 归一化词 → 同义词表中的原始写法（保留空格与大小写）。
  final Map<String, String> _synonymOriginal = {};

  final Map<String, List<MultiTagRef>> _valueToTags = {};

  final Map<String, List<MultiTagRef>> _keyToTags = {};

  final Map<MultiTagRef, String> _tagDisplay = {};

  final List<MapEntry<String, MultiTagRef>> _fuzzyIndex = [];

  /// 本地匹配用的归一化：繁转简、小写、去掉空白和下划线。
  String normalize(String text) {
    return toSimplified(text).toLowerCase().replaceAll(RegExp(r'[\s_]+'), '');
  }

  MultiTagTermGroup expand(String rawTerm) {
    var excluded = rawTerm.startsWith('-') && rawTerm.length > 1;
    var term = (excluded ? rawTerm.substring(1) : rawTerm).trim();

    var variants = <MultiTagVariant>[];
    var seenTexts = <String>{};
    var matchKeys = <String>{};
    var tagRefs = <MultiTagRef>{};

    void addText(String text, MultiTagVariantKind kind) {
      text = text.trim();
      if (text.isEmpty || !seenTexts.add(text)) return;
      variants.add(MultiTagVariant(text, kind));
      var n = normalize(text);
      if (n.isNotEmpty) matchKeys.add(n);
    }

    void addTag(MultiTagRef ref, MultiTagVariantKind kind) {
      if (!tagRefs.add(ref)) return;
      variants.add(MultiTagVariant(ref.tag, kind, tagRef: ref));
      matchKeys.add(normalize(ref.tag));
      var display = _tagDisplay[ref];
      if (display != null) matchKeys.add(normalize(display));
    }

    addText(term, MultiTagVariantKind.original);
    addText(toSimplified(term), MultiTagVariantKind.script);
    addText(toTraditional(term), MultiTagVariantKind.script);

    // `female:pantyhose$` 这样的标签语法：原样发送给漫画源，本地比对与扩展
    // 使用标签名本身，否则带纯文本标签的结果会全部判为不符合。
    var scoped = parseNamespacedTerm(term);
    var normalizedTerm = normalize(scoped?.tag ?? term);
    if (scoped != null) matchKeys.add(normalizedTerm);
    var phrases = <String>[normalizedTerm];

    if (enableSynonyms) {
      for (var group in _synonyms[normalizedTerm] ?? const <List<String>>[]) {
        for (var word in group) {
          if (word == normalizedTerm) continue;
          if (!phrases.contains(word)) phrases.add(word);
        }
      }
      // 同义词按组内顺序加入，并同时提供繁体写法，方便只收录繁体标签的源。
      for (var word in phrases.skip(1)) {
        var original = _originalSynonymText(word);
        if (scoped != null) {
          matchKeys.add(word);
          continue;
        }
        addText(original, MultiTagVariantKind.synonym);
        addText(toTraditional(original), MultiTagVariantKind.synonym);
      }
    }

    for (var phrase in phrases) {
      for (var ref in [
        ...?_valueToTags[phrase],
        ...?_keyToTags[phrase],
      ]) {
        if (scoped != null && ref.namespace != scoped.namespace) continue;
        addTag(ref, MultiTagVariantKind.tag);
      }
    }

    if (enableFuzzy && scoped == null && normalizedTerm.runes.length >= 2) {
      var candidates = <MapEntry<String, MultiTagRef>>[];
      for (var entry in _fuzzyIndex) {
        if (entry.key == normalizedTerm) continue;
        // Only tags that contain the input. The reverse would widen a term
        // to generic tags it contains (黑丝袜 → 丝袜), and `-黑丝袜` would
        // then exclude every stockings comic.
        if (entry.key.contains(normalizedTerm)) {
          candidates.add(entry);
        }
      }
      candidates.sort((a, b) {
        var da = (a.key.length - normalizedTerm.length).abs();
        var db = (b.key.length - normalizedTerm.length).abs();
        return da.compareTo(db);
      });
      var added = 0;
      var seenValues = <String>{};
      for (var entry in candidates) {
        if (added >= maxFuzzyMatches) break;
        if (!seenValues.add(entry.key)) continue;
        if (tagRefs.contains(entry.value)) continue;
        addTag(entry.value, MultiTagVariantKind.fuzzy);
        var display = _tagDisplay[entry.value];
        if (display != null) addText(display, MultiTagVariantKind.fuzzy);
        added++;
      }
    }

    return MultiTagTermGroup(
      input: term,
      variants: variants,
      matchKeys: matchKeys,
      excluded: excluded,
      namespace: scoped?.namespace,
    );
  }

  String _originalSynonymText(String normalized) {
    return _synonymOriginal[normalized] ?? normalized;
  }

  List<MultiTagTermGroup> expandAll(Iterable<String> terms) {
    return terms.map(expand).where((e) => e.input.isNotEmpty).toList();
  }
}

/// 漫画源适配层，把 [ComicSource] 的搜索接口抽象出来，便于测试。
class MultiTagSourceAdapter {
  MultiTagSourceAdapter({
    required this.key,
    required this.name,
    required this.search,
    this.formatTag,
    this.timesRequests = false,
    this.isCancelled,
  });

  /// [searchOptions] and [keywordSuffix] keep the conditions of the list
  /// being filtered (sort, language, `language:chinese`) when the scan
  /// starts from an added tag instead.
  factory MultiTagSourceAdapter.fromComicSource(
    ComicSource source, {
    bool throttled = true,
    Duration? minInterval,
    bool Function()? isCancelled,
    List<String>? searchOptions,
    String keywordSuffix = '',
  }) {
    final data = source.searchPageData!;
    final defaults = (data.searchOptions ?? [])
        .map((e) => e.defaultValue)
        .toList();
    final options =
        searchOptions != null && searchOptions.length == defaults.length
        ? searchOptions
        : defaults;
    final suffix = keywordSuffix.trim();
    String? Function(MultiTagRef ref)? formatTag;
    if (source.onTagSuggestionSelected != null) {
      formatTag = (ref) {
        try {
          return source.onTagSuggestionSelected!(ref.namespace, ref.tag);
        } catch (_) {
          return null;
        }
      };
    } else if (source.enableTagsSuggestions) {
      formatTag = (ref) {
        var t = ref.tag.contains(' ') ? "'${ref.tag}'" : ref.tag;
        return '${ref.namespace}:$t';
      };
    }
    final cursors = <String, Map<int, String?>>{};
    final cache = <String, Res<List<Comic>>>{};
    Future<Res<List<Comic>>> raw(String keyword, int page) async {
      if (suffix.isNotEmpty) keyword = '$keyword $suffix';
      if (data.loadPage != null) {
        return data.loadPage!(keyword, page, options);
      }
      if (data.loadNext != null) {
        // 游标分页的源：记住每个关键词各页的游标，按页依次读取。
        var pages = cursors.putIfAbsent(keyword, () => {1: null});
        if (!pages.containsKey(page)) return const Res<List<Comic>>([]);
        var res = await data.loadNext!(keyword, pages[page], options);
        if (res.success && res.subData is String) {
          pages[page + 1] = res.subData as String;
        }
        return res;
      }
      return const Res<List<Comic>>([]);
    }

    return MultiTagSourceAdapter(
      key: source.key,
      name: source.name,
      formatTag: formatTag,
      timesRequests: throttled,
      isCancelled: isCancelled,
      search: (keyword, page) async {
        var id = '$keyword\u0000$page';
        var cached = cache[id];
        if (cached != null) return cached;
        // 批量扫描时限制请求速度并在失败时退避重试；成功的结果缓存起来，
        // 估算结果量与重新筛选时不重复请求。
        var res = throttled
            ? await SourceRequestThrottle.instance.run(
                source.key,
                () => raw(keyword, page),
                minInterval: minInterval,
                isCancelled: isCancelled,
              )
            : await raw(keyword, page);
        if (res.success) cache[id] = res;
        return res;
      },
    );
  }

  final String key;

  final String name;

  /// 返回 null 表示该源不使用标签语法。
  final String? Function(MultiTagRef ref)? formatTag;

  final Future<Res<List<Comic>>> Function(String keyword, int page) search;

  /// The throttle already limits each request and retries it; an outer
  /// timeout would also cut queueing, 429 cooldowns and retry waits short.
  final bool timesRequests;

  /// 返回 true 时不再发起新请求（用户停止或离开页面）。
  final bool Function()? isCancelled;
}

class MultiTagSearchOptions {
  const MultiTagSearchOptions({
    this.maxQueriesPerTerm = 4,
    this.pagesPerQuery = 1,
    this.startPage = 1,
    this.maxConcurrency = 3,
    this.requestTimeout = const Duration(seconds: 30),
  });

  /// 第一个标签最多发送多少个扩展查询。
  final int maxQueriesPerTerm;

  /// 每个查询读取的页数。
  final int pagesPerQuery;

  /// 从第几页开始读取，用于结果页分页（第 N 页读取各查询的第 N 页）。
  final int startPage;

  /// 全局并发请求上限；同一漫画源内部始终串行。
  final int maxConcurrency;

  final Duration requestTimeout;
}

/// 一次具体发送给漫画源的请求。
class MultiTagPlannedQuery {
  const MultiTagPlannedQuery(this.keyword, {required this.combined});

  final String keyword;

  /// 组合查询（所有标签拼成一个关键词）。
  final bool combined;
}

/// 为单个漫画源生成查询计划。
List<MultiTagPlannedQuery> planQueriesForSource(
  MultiTagSourceAdapter source,
  List<MultiTagTermGroup> groups,
  MultiTagSearchOptions options,
) {
  var positive = groups.where((g) => !g.excluded).toList();
  if (positive.isEmpty) return const [];

  List<String> queriesFor(MultiTagTermGroup group) {
    var tagQueries = <String>[];
    var textQueries = <String>[];
    for (var v in group.variants) {
      if (v.tagRef != null) {
        var formatted = source.formatTag?.call(v.tagRef!);
        if (formatted != null && formatted.trim().isNotEmpty) {
          tagQueries.add(formatted.trim());
        } else if (v.kind != MultiTagVariantKind.fuzzy) {
          textQueries.add(v.text);
        }
      } else {
        textQueries.add(v.text);
      }
    }
    // 支持标签语法的源优先发送精确标签查询，其余源按原词→繁简→同义词顺序。
    var ordered = <String>[];
    for (var q in [
      if (source.formatTag != null) ...tagQueries.take(1),
      ...textQueries,
      ...tagQueries,
    ]) {
      if (!ordered.contains(q)) ordered.add(q);
    }
    return ordered;
  }

  var result = <MultiTagPlannedQuery>[];
  if (positive.length > 1) {
    var combined = positive
        .map((g) => queriesFor(g).firstOrNull ?? g.input)
        .join(' ');
    result.add(MultiTagPlannedQuery(combined, combined: true));
  }
  var limit = options.maxQueriesPerTerm < 1 ? 1 : options.maxQueriesPerTerm;
  for (var q in queriesFor(positive.first).take(limit)) {
    if (result.any((e) => e.keyword == q)) continue;
    result.add(MultiTagPlannedQuery(q, combined: false));
  }
  return result;
}

/// 用于本地匹配的文本：按 [normalize] 归一化后去掉空白，同时记住原文的词边界。
///
/// 中文等没有词边界的文字仍按子串匹配；英文、数字开头或结尾的匹配键必须落在词
/// 边界上，否则 `ntr` 会命中 “mind control”“country”，`bl` 会命中 “blowjob”。
/// 结尾允许一个复数 `s`（`maid` 命中 `maids`）。
class MatchText {
  MatchText(String raw, String Function(String) normalize)
    : namespace = parseNamespacedTerm(raw)?.namespace {
    final buffer = StringBuffer();
    _boundaries.add(0);
    for (final part in raw.split(RegExp(r'[\s_]+'))) {
      buffer.write(normalize(part));
      _boundaries.add(buffer.length);
    }
    compact = buffer.toString();
  }

  late final String compact;

  /// 标签自带的命名空间。
  final String? namespace;

  final _boundaries = <int>{};

  static bool _isWordChar(int c) =>
      (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x7a);

  bool _boundaryAt(int index) =>
      index <= 0 ||
      index >= compact.length ||
      _boundaries.contains(index) ||
      !_isWordChar(compact.codeUnitAt(index - 1)) ||
      !_isWordChar(compact.codeUnitAt(index));

  bool contains(String key) {
    if (key.isEmpty) return false;
    final needStart = _isWordChar(key.codeUnitAt(0));
    final needEnd = _isWordChar(key.codeUnitAt(key.length - 1));
    var from = 0;
    while (true) {
      final i = compact.indexOf(key, from);
      if (i < 0) return false;
      final end = i + key.length;
      final startOk = !needStart || _boundaryAt(i);
      final endOk =
          !needEnd ||
          _boundaryAt(end) ||
          (end < compact.length &&
              compact.codeUnitAt(end) == 0x73 &&
              _boundaryAt(end + 1));
      if (startOk && endOk) return true;
      from = i + 1;
    }
  }

  /// 是否命中 [group] 的任一匹配键。
  bool matches(MultiTagTermGroup group) =>
      (group.namespace == null ||
          namespace == null ||
          namespace == group.namespace) &&
      group.matchKeys.any(contains);
}

/// 本地匹配：返回漫画是否满足 [group]。`null` 表示信息不足无法判断。
///
/// 漫画带有标签时只比对标签、标题和副标题，不看简介，避免简介里随口提到的词
/// （例如“全彩”）被当成标签；没有标签时才退而比对简介，找不到则无法判断。
bool? comicMatchesGroup(
  Comic comic,
  MultiTagTermGroup group,
  String Function(String) normalize,
) {
  var hasTags = comic.tags != null && comic.tags!.isNotEmpty;
  var haystack = <String>[
    if (hasTags) ...comic.tags!,
    comic.title,
    if (comic.subtitle != null) comic.subtitle!,
    if (!hasTags) comic.description,
  ];
  for (var text in haystack) {
    if (MatchText(text, normalize).matches(group)) return true;
  }
  return hasTags ? false : null;
}

/// 返回漫画命中的正向标签组数量（不含排除组），用于“部分符合”排序。
int countMatchedGroups(
  Comic comic,
  List<MultiTagTermGroup> groups,
  String Function(String) normalize,
) {
  var n = 0;
  for (var g in groups) {
    if (g.excluded) continue;
    if (comicMatchesGroup(comic, g, normalize) == true) n++;
  }
  return n;
}

/// 把命中的标签排到最前面，并去掉重复的标签（例如标签与分类同名时）。
Comic reorderMatchedTags(
  Comic comic,
  List<MultiTagTermGroup> groups,
  String Function(String) normalize,
) {
  var tags = comic.tags;
  if (tags == null || tags.isEmpty) return comic;
  var seen = <String>{};
  var unique = <String>[];
  for (var t in tags) {
    if (seen.add(normalize(t))) unique.add(t);
  }
  var matched = matchedTagsOf(comic, groups, normalize);
  var ordered = [
    ...unique.where(matched.contains),
    ...unique.where((t) => !matched.contains(t)),
  ];
  var same = ordered.length == tags.length;
  for (var i = 0; same && i < ordered.length; i++) {
    if (ordered[i] != tags[i]) same = false;
  }
  if (same) return comic;
  return Comic.fromJson({
    ...comic.toJson(),
    'tags': ordered,
    'stars': comic.stars,
  }, comic.sourceKey);
}

enum MultiTagSourceState { waiting, loading, done, error }

class MultiTagSourceStatus {
  MultiTagSourceStatus(this.source);

  final MultiTagSourceAdapter source;

  MultiTagSourceState state = MultiTagSourceState.waiting;

  int totalRequests = 0;

  int finishedRequests = 0;

  int rawResults = 0;

  int matchedResults = 0;

  /// 因列表缺少标签信息而无法校验、被略过的数量。
  int get unverifiedSkipped => unverifiedIds.length;

  final Set<String> unverifiedIds = {};

  final List<String> errors = [];
}

class MultiTagSearchResult {
  MultiTagSearchResult(this.comic, this.sourceKey);

  final Comic comic;

  final String sourceKey;

  /// 命中的查询数量，越多越靠前。
  int hits = 0;

  bool fromCombined = false;

  int get score => hits + (fromCombined ? 2 : 0);
}

class _Limiter {
  _Limiter(this.max);

  final int max;

  int _running = 0;

  final Queue<Completer<void>> _waiters = Queue();

  Future<T> run<T>(Future<T> Function() task) async {
    if (_running >= max) {
      var c = Completer<void>();
      _waiters.add(c);
      await c.future; // 名额由释放者直接移交，不再重复计数
    } else {
      _running++;
    }
    try {
      return await task();
    } finally {
      if (_waiters.isNotEmpty) {
        _waiters.removeFirst().complete();
      } else {
        _running--;
      }
    }
  }
}

/// 执行一次多标签搜索。调用 [cancel] 后不会再发出新的请求。
class MultiTagSearchRunner {
  MultiTagSearchRunner({
    required this.sources,
    required this.groups,
    required this.normalize,
    this.options = const MultiTagSearchOptions(),
  }) : statuses = {for (var s in sources) s.key: MultiTagSourceStatus(s)};

  final List<MultiTagSourceAdapter> sources;

  final List<MultiTagTermGroup> groups;

  final String Function(String) normalize;

  final MultiTagSearchOptions options;

  final Map<String, MultiTagSourceStatus> statuses;

  final Map<String, MultiTagSearchResult> _results = {};

  /// 未全部符合、但至少命中一个正向标签的漫画及命中数，用于“部分符合”。
  final Map<String, (Comic, int)> partial = {};

  final List<String> _order = [];

  bool _cancelled = false;

  bool get cancelled => _cancelled;

  void cancel() => _cancelled = true;

  /// 已经读取过的“源、关键词、页”，值表示读取后是否继续读下一页。
  /// 续跑时跳过这些请求，不重复计数。
  final Map<String, bool> _visited = {};

  int get totalRequests =>
      statuses.values.fold(0, (a, b) => a + b.totalRequests);

  int get finishedRequests =>
      statuses.values.fold(0, (a, b) => a + b.finishedRequests);

  /// 当前已合并的结果，按得分排序；同分时保持首次出现顺序。
  List<MultiTagSearchResult> get results {
    var list = _order.map((e) => _results[e]!).toList();
    var index = {for (var i = 0; i < _order.length; i++) _order[i]: i};
    list.sort((a, b) {
      var c = b.score.compareTo(a.score);
      if (c != 0) return c;
      return index['${a.sourceKey}\u0000${a.comic.id}']!.compareTo(
        index['${b.sourceKey}\u0000${b.comic.id}']!,
      );
    });
    return list;
  }

  /// 执行搜索；每当有新结果或状态变化时调用 [onUpdate]。
  ///
  /// 传入 [pageCount] 时覆盖每个查询读取的页数，用于续跑：已经读取过的页
  /// 直接跳过，只请求新的页，结果累加到同一个 runner 中。
  Future<void> run({void Function()? onUpdate, int? pageCount}) async {
    if (pageCount != null) _cancelled = false;
    var limiter = _Limiter(
      options.maxConcurrency < 1 ? 1 : options.maxConcurrency,
    );
    var positive = groups.where((g) => !g.excluded).toList();
    var excluded = groups.where((g) => g.excluded).toList();
    // 主标签也在本地校验：来源的关键词搜索可能只因简介或标题提到该词就返回。
    var others = positive;

    Future<void> runSource(MultiTagSourceAdapter source) async {
      var status = statuses[source.key]!;
      var plan = planQueriesForSource(source, groups, options);
      var pages =
          pageCount ?? (options.pagesPerQuery < 1 ? 1 : options.pagesPerQuery);
      status.totalRequests = plan.length * pages;
      if (plan.isEmpty) {
        status.state = MultiTagSourceState.done;
        return;
      }
      status.state = MultiTagSourceState.loading;
      onUpdate?.call();
      // 连续的网络类失败次数；任何一次成功就清零。
      var failures = 0;
      queries:
      for (var query in plan) {
        var first = options.startPage < 1 ? 1 : options.startPage;
        for (var page = first; page < first + pages; page++) {
          if (_cancelled) return;
          var visitKey = '${source.key}\u0000${query.keyword}\u0000$page';
          var visited = _visited[visitKey];
          if (visited != null) {
            if (!visited) break;
            continue;
          }
          Res<List<Comic>> res;
          try {
            res = await limiter.run(() {
              if (_cancelled) {
                return Future.value(const Res<List<Comic>>([]));
              }
              final request = source.search(query.keyword, page);
              return source.timesRequests
                  ? request
                  : request.timeout(options.requestTimeout);
            });
          } catch (e) {
            res = Res(null, errorMessage: e.toString());
          }
          if (_cancelled) return;
          status.finishedRequests++;
          if (res.error) {
            var msg = res.errorMessage ?? 'Unknown error';
            if (!status.errors.contains(msg)) status.errors.add(msg);
            // 出错的页不记录，续跑时重新请求。
            onUpdate?.call();
            // 限流、需要登录或验证时，其余查询也只会同样失败，不再继续请求。
            if (isSourceBlocked(res.errorMessage)) break queries;
            if (SourceRequestThrottle.isRetryable(res.errorMessage) &&
                ++failures >= kMaxConsecutiveFailures) {
              break queries;
            }
            break; // 本查询后续分页不再请求
          }
          failures = 0;
          var comics = res.data;
          _visited[visitKey] = comics.isNotEmpty;
          status.rawResults += comics.length;
          for (var comic in comics) {
            _accept(comic, source.key, query, others, excluded, status);
          }
          onUpdate?.call();
          if (comics.isEmpty) break;
        }
      }
      status.state = status.errors.isNotEmpty && status.rawResults == 0
          ? MultiTagSourceState.error
          : MultiTagSourceState.done;
      onUpdate?.call();
    }

    await Future.wait(sources.map(runSource));
  }

  void _accept(
    Comic comic,
    String sourceKey,
    MultiTagPlannedQuery query,
    List<MultiTagTermGroup> others,
    List<MultiTagTermGroup> excluded,
    MultiTagSourceStatus status,
  ) {
    for (var group in excluded) {
      if (comicMatchesGroup(comic, group, normalize) == true) return;
    }
    var id = '$sourceKey\u0000${comic.id}';
    var existing = _results[id];
    for (var (i, group) in others.indexed) {
      var match = comicMatchesGroup(comic, group, normalize);
      if (match == false) {
        if (existing == null && !partial.containsKey(id)) {
          var n = countMatchedGroups(comic, others, normalize);
          if (n > 0) partial[id] = (comic, n);
        }
        return;
      }
      // 主标签由查询本身保证；没有标签信息时不因主标签无法判断而略过。
      if (i == 0 && match == null) continue;
      if (match == null && !query.combined && existing == null) {
        // 列表没有标签信息，单标签查询的结果无法确认其余标签，略过。
        status.unverifiedIds.add(comic.id);
        return;
      }
    }
    status.unverifiedIds.remove(comic.id);
    partial.remove(id);
    if (existing == null) {
      existing = MultiTagSearchResult(comic, sourceKey);
      _results[id] = existing;
      _order.add(id);
      status.matchedResults++;
    }
    existing.hits++;
    if (query.combined) existing.fromCombined = true;
  }
}

/// 返回漫画标签中命中任一正向标签组的标签，用于在卡片上高亮显示。
Set<String> matchedTagsOf(
  Comic comic,
  List<MultiTagTermGroup> groups,
  String Function(String) normalize,
) {
  var result = <String>{};
  for (var tag in comic.tags ?? const <String>[]) {
    var n = MatchText(tag, normalize);
    for (var g in groups) {
      if (g.excluded) continue;
      if (n.matches(g)) {
        result.add(tag);
        break;
      }
    }
  }
  return result;
}

/// 从哪个标签开始在线搜索。
enum MultiTagStartStrategy {
  /// 沿用当前页面的列表（标签页、分类页），保留原有排序。
  current,

  /// 自动：先估算每个标签的结果量，从最少见的开始搜索，其余在本地筛选。
  auto,

  /// 按输入顺序：从第一个标签开始搜索。
  input;

  static MultiTagStartStrategy parse(
    Object? value, {
    MultiTagStartStrategy fallback = MultiTagStartStrategy.auto,
  }) {
    for (var v in values) {
      if (v.name == value) return v;
    }
    return fallback;
  }
}

/// 同一漫画源连续这么多次超时、断网或服务器错误后，本次不再试其余写法。
const int kMaxConsecutiveFailures = 2;

/// 限流、需要登录或人机验证：同一漫画源继续发其他请求只会同样失败。
bool isSourceBlocked(String? message) {
  if (message == null) return false;
  var m = message.toLowerCase();
  return SourceRequestThrottle.isRateLimited(message) ||
      RegExp(r'(^|[^0-9])401([^0-9]|$)').hasMatch(m) ||
      m.contains('cloudflare') ||
      m.contains('login') ||
      m.contains('登录') ||
      m.contains('登入') ||
      m.contains('unauthorized') ||
      m.contains('authentication');
}

/// 估算一个标签组在该漫画源的结果量：从这个组开始扫描时会依次搜索它的每个
/// 写法（原词、繁简、同义词），所以逐个读取这些查询的第一页并把总页数相加。
/// 只看第一个写法会误判：例如简体“连裤丝袜”只有 1 页，繁体却有数百页。
/// 返回 0 表示没有结果，null 表示无法估算（全部出错或来源不提供总页数）。
Future<int?> estimateGroupSize(
  MultiTagSourceAdapter source,
  MultiTagTermGroup group, {
  MultiTagSearchOptions options = const MultiTagSearchOptions(),
  bool Function()? isCancelled,
  void Function()? onBlocked,
}) async {
  var plan = planQueriesForSource(source, [group], options);
  if (plan.isEmpty) return null;
  int? total;
  var failures = 0;
  for (var query in plan) {
    if (isCancelled?.call() ?? false) return null;
    var res = await source.search(query.keyword, 1);
    if (res.error) {
      if (isSourceBlocked(res.errorMessage) ||
          (SourceRequestThrottle.isRetryable(res.errorMessage) &&
              ++failures >= kMaxConsecutiveFailures)) {
        onBlocked?.call();
        return null;
      }
      continue;
    }
    failures = 0;
    if (res.data.isEmpty) {
      total ??= 0;
      continue;
    }
    var max = res.subData;
    // 有结果但不知道页数时无法和其他组比较。
    if (max is! int || max <= 0) return null;
    total = (total ?? 0) + max;
  }
  return total;
}

/// 估算起点时最多比较的标签数。每个标签要发几个请求，粘贴一长串词（例如整个
/// 标题）时不能全部估算一遍。
const int kMaxEstimatedTags = 8;

/// 依次估算前 [kMaxEstimatedTags] 个组的结果量。被取消、限流或需要登录、验证时立即停止并返回
/// null，不再向该漫画源发请求。
Future<List<int?>?> estimateGroupSizes(
  MultiTagSourceAdapter source,
  List<MultiTagTermGroup> groups, {
  MultiTagSearchOptions options = const MultiTagSearchOptions(),
  bool Function()? isCancelled,
}) async {
  var blocked = false;
  bool cancelled() =>
      (isCancelled?.call() ?? false) || (source.isCancelled?.call() ?? false);
  var sizes = <int?>[];
  for (var g in groups.take(kMaxEstimatedTags)) {
    if (cancelled()) return null;
    sizes.add(
      await estimateGroupSize(
        source,
        g,
        options: options,
        isCancelled: cancelled,
        onBlocked: () => blocked = true,
      ),
    );
    if (blocked || cancelled()) return null;
  }
  return sizes;
}

/// 在 [sizes] 中挑出结果量最少、但不为 0 的下标；都无法比较时返回 null。
int? pickRarest(List<int?> sizes) {
  int? best;
  for (var i = 0; i < sizes.length; i++) {
    var s = sizes[i];
    if (s == null || s <= 0) continue;
    if (best == null || s < sizes[best]!) best = i;
  }
  return best;
}

/// 按策略调整标签组顺序：把作为在线搜索起点的正向标签放到最前面。
Future<List<MultiTagTermGroup>> orderGroupsForSource(
  MultiTagSourceAdapter source,
  List<MultiTagTermGroup> groups,
  MultiTagStartStrategy strategy, {
  MultiTagSearchOptions options = const MultiTagSearchOptions(),
  bool Function()? isCancelled,
}) async {
  var positive = groups.where((g) => !g.excluded).toList();
  if (strategy != MultiTagStartStrategy.auto || positive.length < 2) {
    return groups;
  }
  var sizes = await estimateGroupSizes(
    source,
    positive,
    options: options,
    isCancelled: isCancelled,
  );
  if (sizes == null) return groups;
  var best = pickRarest(sizes);
  if (best == null || best == 0) return groups;
  var start = positive[best];
  return [start, ...groups.where((g) => !identical(g, start))];
}
