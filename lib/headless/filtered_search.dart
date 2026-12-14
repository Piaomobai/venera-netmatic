part of 'commands.dart';

/// Category, tag and single-source search share the same filter scanner.
extension FilteredSearchCommands on HeadlessCommands {
  Future<List<CategoryComicsOptions>> categoryOptions(
    String sourceKey,
    CategoryComicsData data,
    String category,
    String? param,
  ) async {
    final options = data.optionsLoader == null
        ? data.options ?? const <CategoryComicsOptions>[]
        : checked(
            await sourceRead(
              sourceKey,
              () => data.optionsLoader!(category, param),
            ),
            sourceKey,
          );
    control.check();
    return options
        .where(
          (option) =>
              !option.notShowWhen.contains(category) &&
              (option.showWhen == null || option.showWhen!.contains(category)),
        )
        .toList();
  }

  Future<CliResult> queryCategory(
    ComicSource s,
    String category,
    String? param, {
    List<String>? initialOptions,
    bool optionsOnly = false,
  }) async {
    if (request.options.containsKey('cursor')) {
      throw const CliException(
        'invalid_arguments',
        'Category queries require page pagination.',
        exitCode: 2,
      );
    }
    final categories = s.categoryComicsData;
    if (categories == null) {
      throw const CliException(
        'unsupported',
        'Source does not support category browsing.',
      );
    }
    final available = await categoryOptions(s.key, categories, category, param);
    if (optionsOnly) {
      return CliResult({
        'sourceKey': s.key,
        'category': category,
        'param': param,
        'options': available
            .map(
              (option) => {
                'label': option.label,
                'values': option.options,
                'default': option.options.keys.firstOrNull ?? '',
              },
            )
            .toList(),
      });
    }
    final options =
        request.strings('options') ??
        List.generate(
          available.length,
          (i) =>
              initialOptions?.elementAtOrNull(i) ??
              available[i].options.keys.firstOrNull ??
              '',
        );
    if (options.length != available.length ||
        Iterable.generate(
          options.length,
        ).any((i) => !available[i].options.containsKey(options[i]))) {
      throw const CliException(
        'invalid_arguments',
        'Category options must match categories options output.',
        exitCode: 2,
      );
    }
    if (scanMode) {
      final scan = await scanFiltered(
        s: s,
        baseTerms: [category],
        baseIsCategory: true,
        loadPage: (page) => categories.load(category, param, options, page),
        startPage: request.integer('page', 1, min: 1),
      );
      return CliResult({
        'sourceKey': s.key,
        'category': category,
        'param': param,
        ...scan,
        'pagination': 'page',
      });
    }
    final number = request.integer('page', 1, min: 1);
    final result = await sourceRead(
      s.key,
      () => categories.load(category, param, options, number),
    );
    return CliResult({
      'sourceKey': s.key,
      'category': category,
      'param': param,
      ...filterItems(checked(result, s.key), [category]),
      'pagination': 'page',
      'page': number,
      'maxPage': result.subData,
    });
  }

  /// 搜索、标签、分类、排行和多标签搜索的列表结果默认不返回简介
  /// （`description`），减少输出体积；传入 `--with-description` 时保留。
  /// 漫画详情（`comic get`）使用相同规则。
  Map<String, dynamic> listComicJson(Comic comic) {
    final json = comic.toJson();
    if (!request.options.containsKey('with-description')) {
      json.remove('description');
    }
    return json;
  }

  /// 扫描模式：`--filter` 搭配 `--scan-pages`、`--limit` 或
  /// `--start auto|input` 时，连续读取多个来源页并在本地筛选，与 GUI 的
  /// “筛选标签”相同。
  bool get scanMode => isScanRequest(request.command, request.options);

  /// 扫描的时间预算：到期后停止并返回已找到的结果。显式传入 `--timeout`
  /// 时预算不超过它减 5 秒，保证部分结果能在执行期限前返回。
  Duration get scanBudget {
    var budget = Duration(
      seconds: request.integer('scan-budget', 240, min: 1, max: 3600),
    );
    if (request.options.containsKey('timeout')) {
      final hard = request.integer('timeout', 60, min: 1, max: 86400) - 5;
      final limit = Duration(seconds: hard < 1 ? 1 : hard);
      if (limit < budget) budget = limit;
    }
    return budget;
  }

  MultiTagQueryExpander appExpander({List<String> extraSynonyms = const []}) =>
      MultiTagQueryExpander.forApp(
        enableFuzzy: appdata.settings['multiTagSearchFuzzy'] != false,
        customSynonyms: [
          (appdata.settings['multiTagSearchSynonyms'] as String?) ?? '',
          ...extraSynonyms,
        ].join('\n'),
      );

  /// 当前搜索词、标签或分类拆分后的标签，与 GUI 搜索结果页相同，去掉语言限定。
  List<String> plainBaseTerms(List<String> baseTerms) => baseTerms
      .expand(splitMultiTagInput)
      .where((t) => !t.startsWith('language:'))
      .toList();

  /// 筛选词与当前标签、分类的冲突检查，返回可用的词和被拒绝的词。
  (List<String>, List<Map<String, dynamic>>) checkFilterTerms(
    List<String> baseTerms,
    MultiTagQueryExpander expander,
  ) {
    final checks = checkTagFilterTerms(
      baseTerms: plainBaseTerms(baseTerms),
      existing: const [],
      input: request.strings('filter')!.expand(splitMultiTagInput).toList(),
      expander: expander,
    );
    return (
      checks.where((c) => c.ok).map((c) => c.term).toList(),
      [
        for (final c in checks)
          if (!c.ok)
            {'term': c.term, 'reason': c.issue!.name, 'conflictsWith': c.other},
      ],
    );
  }

  /// 连续扫描来源页并在本地筛选，直到凑够 `--limit` 本、扫描了
  /// `--scan-pages` 页、来源到底或用完时间预算。`--start auto|input` 时
  /// 可改从最少见（或第一个）追加标签在同一漫画源搜索，其余条件在本地校验。
  /// 页码源续查使用 filter.nextPage 和 filter.nextOffset，游标源只需
  /// filter.nextCursor。未读完的页会重读，跳过已处理的命中项。
  Future<Map<String, dynamic>> scanFiltered({
    required ComicSource s,
    required List<String> baseTerms,
    Future<Res<List<Comic>>> Function(int page)? loadPage,
    Future<Res<List<Comic>>> Function(String? cursor)? loadNext,
    required int startPage,
    String? startCursor,
    bool baseIsCategory = false,
    List<String>? searchOptions,
    String keywordSuffix = '',
  }) async {
    final expander = appExpander();
    final (accepted, rejected) = checkFilterTerms(baseTerms, expander);
    final filterGroups = expander.expandAll(accepted);
    final filter = LocalTagFilter(filterGroups, expander.normalize);
    final baseGroups = expander.expandAll(
      plainBaseTerms(baseTerms).map(plainTagTerm),
    );
    final counter = PartialMatchCounter(
      baseGroups: baseGroups,
      filterGroups: filterGroups,
      normalize: expander.normalize,
    );
    final scanPages = request.integer('scan-pages', 1, min: 1, max: 100);
    final limit = request.integer('limit', 50, min: 1, max: 1000);
    final strategy = request.options['start'] ?? 'current';
    final budget = scanBudget;
    final deadline = DateTime.now().add(budget);
    if (loadNext != null && request.options.containsKey('offset')) {
      throw const CliException(
        'invalid_arguments',
        'Use only --cursor to resume a cursor-based filter.',
        exitCode: 2,
      );
    }
    final cursor = ScanCursor.parse(startCursor);
    var offset = loadNext == null
        ? request.integer('offset', 0, min: 0)
        : cursor.offset;
    final cursors = <int, String?>{startPage: cursor.source};
    final rawCache = <int, Res<List<Comic>>>{};
    var finished = false;
    bool cancelled() =>
        finished ||
        control.cancelled ||
        control.timedOut ||
        !DateTime.now().isBefore(deadline);

    Future<Res<List<Comic>>> cached(int page) async {
      final hit = rawCache[page];
      if (hit != null) return hit;
      final res = await SourceRequestThrottle.instance.run(
        s.key,
        () => loadPage != null ? loadPage(page) : loadNext!(cursors[page]),
        isCancelled: cancelled,
        minInterval: requestInterval,
      );
      if (res.success) rawCache[page] = res;
      return res;
    }

    Future<Res<FilteredFetchResult>> cursorFetch(int page) async {
      final res = await cached(page);
      if (res.error) return Res.fromErrorRes(res);
      final next = res.subData;
      final hasNext =
          next is String && next.isNotEmpty && !cursors.containsValue(next);
      if (hasNext) cursors[page + 1] = next;
      return Res(filter.apply(res.data, hasMore: hasNext));
    }

    FilteredFetch fetch = counter.wrap(
      loadNext == null ? filteredFetchFromPages(cached, filter) : cursorFetch,
      baseFromList: true,
    );
    MultiTagSourceFetcher? fetcher;
    String? startTag;
    final positive = filterGroups.where((g) => !g.excluded).toList();
    if (strategy != 'current' &&
        loadPage != null &&
        s.searchPageData != null &&
        positive.isNotEmpty) {
      final adapter = MultiTagSourceAdapter.fromComicSource(
        s,
        minInterval: requestInterval,
        isCancelled: cancelled,
        searchOptions: searchOptions,
        keywordSuffix: keywordSuffix,
      );
      final maxQueries =
          ((appdata.settings['multiTagSearchMaxQueries'] as num?) ?? 4)
              .toInt()
              .clamp(1, 8);
      MultiTagTermGroup? start;
      // 分类名不是标签时无法在本地校验，只能沿用当前列表（与图形界面相同）。
      var categoryVerifiable = true;
      if (baseIsCategory && baseGroups.isNotEmpty) {
        final first = await control.wait(cached(1), timeout: budget);
        categoryVerifiable =
            first.success &&
            baseLooksLikeTag(first.data, baseGroups, expander.normalize);
      }
      if (!categoryVerifiable) {
        start = null;
      } else if (strategy == 'input') {
        start = positive.first;
      } else {
        // 自动：比较当前列表与各筛选词的结果量，从最少见的开始。
        final first = await control.wait(cached(1), timeout: budget);
        int? baseSize;
        if (first.success) {
          final max = first.subData;
          baseSize = first.data.isEmpty
              ? 0
              : (max is int && max > 0 ? max : null);
        }
        final sizes = <int?>[baseSize];
        for (final g in positive) {
          sizes.add(
            await control.wait(
              estimateGroupSize(
                adapter,
                g,
                options: MultiTagSearchOptions(maxQueriesPerTerm: maxQueries),
              ),
              timeout: budget,
            ),
          );
        }
        final best = pickRarest(sizes);
        if (best != null && best != 0) start = positive[best - 1];
      }
      if (start != null) {
        final chosen = start;
        fetcher = MultiTagSourceFetcher(
          adapter: adapter,
          groups: [
            chosen,
            ...baseGroups,
            ...filterGroups.where((g) => !identical(g, chosen)),
          ],
          normalize: expander.normalize,
          maxQueries: maxQueries,
        );
        fetch = counter.wrap(fetcher.call, baseFromList: false);
        startTag = chosen.input;
      }
    }

    final items = <Comic>[];
    final seen = <String>{};
    final partial = <(Comic, int)>[];
    final partialSeen = <String>{};
    var rawCount = 0;
    var unverified = 0;
    var untagged = 0;
    var scanned = 0;
    var page = startPage;
    var hasMore = true;
    String stopReason;
    String? error;
    try {
      while (true) {
        if (items.length >= limit) {
          stopReason = 'limit';
          break;
        }
        if (scanned >= scanPages) {
          stopReason = 'scanLimit';
          break;
        }
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) {
          stopReason = 'budget';
          break;
        }
        Res<FilteredFetchResult> res;
        try {
          res = await control.wait(fetch(page), timeout: remaining);
        } on TimeoutException {
          stopReason = 'budget';
          break;
        }
        control.check();
        if (res.error) {
          if (cancelled()) {
            stopReason = 'budget';
            break;
          }
          if (scanned == 0) {
            checked(Res<void>(null, errorMessage: res.errorMessage), s.key);
          }
          error = res.errorMessage;
          stopReason = 'error';
          break;
        }
        scanned++;
        final r = res.data;
        rawCount += r.rawCount;
        unverified += r.unverified;
        untagged += r.untagged;
        if (offset > r.items.length) {
          throw const CliException(
            'invalid_arguments',
            'Scan offset exceeds the matches on this page. Restart this page.',
            exitCode: 2,
          );
        }
        // Advance over source matches, including duplicate IDs. Count only
        // newly returned comics toward the limit. The first unconsumed match
        // stays on this page, even if the source has no subsequent page.
        seen.addAll(r.items.take(offset).map((c) => c.id));
        while (offset < r.items.length) {
          final c = r.items[offset];
          if (!seen.contains(c.id)) {
            if (items.length >= limit) break;
            items.add(c);
            seen.add(c.id);
          }
          offset++;
        }
        for (final (c, n) in r.partial) {
          if (!seen.contains(c.id) && partialSeen.add(c.id)) {
            partial.add((c, n));
          }
        }
        if (offset < r.items.length) {
          stopReason = 'limit';
          break;
        }
        offset = 0;
        hasMore = r.hasMore;
        page++;
        if (!hasMore) {
          stopReason = 'exhausted';
          break;
        }
      }
    } finally {
      finished = true;
      fetcher?.cancel();
    }
    partial.removeWhere((e) => seen.contains(e.$1.id));
    partial.sort((a, b) => b.$2.compareTo(a.$2));
    return {
      'items': items.map(listComicJson).toList(),
      'filter': {
        'terms': accepted,
        'rejected': rejected,
        'strategy': startTag == null ? 'current' : strategy,
        if (startTag != null) 'startTag': startTag,
        'rawCount': rawCount,
        'matched': items.length,
        'unverified': unverified,
        'untagged': untagged,
        'tagCount': counter.total,
        // 部分符合按命中数排序后只返回前 limit 条，避免扫描多页时输出过大。
        'partial': [
          for (final (comic, n) in partial.take(limit))
            {...listComicJson(comic), 'matchedTags': n},
        ],
        'partialTotal': partial.length,
        'startPage': startPage,
        'scannedPages': scanned,
        'exhausted': !hasMore,
        'stopReason': stopReason,
        if (error != null) 'error': error,
        'nextPage': hasMore ? page : null,
        if (loadNext != null)
          'nextCursor': hasMore
              ? ScanCursor(cursors[page], offset).encode()
              : null
        else
          'nextOffset': hasMore ? offset : null,
      },
    };
  }

  /// `--filter`：按追加的标签在本地筛选这一页结果，与 GUI 的“筛选标签”一致。
  /// 只筛选当前这一页，需要更多结果时由调用方继续翻页。
  Map<String, dynamic> filterItems(List<Comic> items, List<String> baseTerms) {
    final terms = request.strings('filter');
    if (terms == null) {
      return {'items': items.map(listComicJson).toList()};
    }
    final expander = appExpander();
    final (accepted, rejected) = checkFilterTerms(baseTerms, expander);
    final filterGroups = expander.expandAll(accepted);
    final filter = LocalTagFilter(filterGroups, expander.normalize);
    final counter = PartialMatchCounter(
      baseGroups: expander.expandAll(
        plainBaseTerms(baseTerms).map(plainTagTerm),
      ),
      filterGroups: filterGroups,
      normalize: expander.normalize,
    );
    final result = filter.apply(items, hasMore: true);
    return {
      'items': result.items.map(listComicJson).toList(),
      'filter': {
        'terms': accepted,
        'rejected': rejected,
        'rawCount': result.rawCount,
        'matched': result.items.length,
        'unverified': result.unverified,
        'untagged': result.untagged,
        'tagCount': counter.total,
        'partial': [
          for (final (comic, _) in result.partial)
            if (counter.count(comic, baseFromList: true) case final n
                when n > 0)
              {...listComicJson(comic), 'matchedTags': n},
        ],
      },
    };
  }

  Future<CliResult> querySearch(
    ComicSource s,
    String query, {
    List<String>? initialOptions,
  }) async {
    final search = s.searchPageData;
    if (search == null) {
      throw const CliException(
        'unsupported',
        'Source does not support search.',
      );
    }
    final defaults =
        search.searchOptions?.map((o) => o.defaultValue).toList() ?? <String>[];
    final options =
        request.strings('options') ??
        (initialOptions?.length == defaults.length
            ? initialOptions!
            : defaults);
    if (options.length != (search.searchOptions?.length ?? 0)) {
      throw const CliException(
        'invalid_arguments',
        'Search option count does not match source.',
        exitCode: 2,
      );
    }
    for (var i = 0; i < options.length; i++) {
      final option = search.searchOptions![i];
      if (option.type == 'select' && !option.options.containsKey(options[i])) {
        throw const CliException(
          'invalid_arguments',
          'Invalid search option.',
          exitCode: 2,
        );
      }
    }
    Res<List<Comic>> result;
    String pagination;
    final useCursor =
        request.options.containsKey('cursor') || search.loadPage == null;
    if (useCursor &&
        (search.loadNext == null || request.options.containsKey('page'))) {
      throw const CliException(
        'invalid_arguments',
        'This search requires cursor pagination.',
        exitCode: 2,
      );
    }
    if (scanMode) {
      final scan = await scanFiltered(
        s: s,
        baseTerms: [query],
        loadPage: useCursor
            ? null
            : (page) => search.loadPage!(query, page, options),
        loadNext: useCursor
            ? (cursor) => search.loadNext!(query, cursor, options)
            : null,
        startPage: useCursor ? 1 : request.integer('page', 1, min: 1),
        startCursor: request.options['cursor'],
        searchOptions: options,
        keywordSuffix: splitMultiTagInput(
          query,
        ).where((e) => e.startsWith('language:')).join(' '),
      );
      return CliResult({
        'sourceKey': s.key,
        ...scan,
        'pagination': useCursor ? 'cursor' : 'page',
      });
    }
    if (useCursor) {
      result = await sourceRead(
        s.key,
        () => search.loadNext!(query, request.options['cursor'], options),
      );
      pagination = 'cursor';
    } else {
      result = await sourceRead(
        s.key,
        () => search.loadPage!(
          query,
          request.integer('page', 1, min: 1),
          options,
        ),
      );
      pagination = 'page';
    }
    return CliResult({
      'sourceKey': s.key,
      ...filterItems(checked(result, s.key), [query]),
      'pagination': pagination,
      if (pagination == 'page') 'page': request.integer('page', 1),
      if (pagination == 'page') 'maxPage': result.subData,
      if (pagination == 'cursor') 'nextCursor': result.subData,
    });
  }
}
