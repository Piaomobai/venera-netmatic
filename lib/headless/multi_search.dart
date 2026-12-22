part of 'commands.dart';

/// Multi-source search sessions can be resumed or paged in the same worker.
extension MultiSearchCommands on HeadlessCommands {
  /// 多标签模糊搜索：与 GUI 的“多标签模糊搜索”页面共用同一套扩展、
  /// 查询计划、并发控制和本地校验逻辑。
  ///
  /// 结果保存在本进程内（常驻 worker 中保留 30 分钟），返回 `searchId`：
  /// `--search-id ID --offset N` 直接翻页，不再请求漫画源；
  /// `--resume ID` 补完未完成的查询，或在已完成时每个查询多读 `--pages` 页。
  Future<CliResult> multiSearch() async {
    final searchId = request.options['search-id'];
    final resumeId = request.options['resume'];
    if (searchId != null || resumeId != null) {
      if (args.isNotEmpty) {
        throw const CliException(
          'invalid_arguments',
          'Do not pass tags with --search-id or --resume.',
          exitCode: 2,
        );
      }
      final session = MultiSearchSession.find(searchId ?? resumeId!);
      if (session == null) {
        throw const CliException(
          'search_expired',
          'The search is no longer cached. Run multi-search again.',
        );
      }
      if (resumeId != null) {
        await _runMultiSearch(session, resume: true);
      }
      return CliResult(_multiSearchResult(session));
    }
    if (args.isEmpty) {
      throw const CliException(
        'invalid_arguments',
        'Provide at least one tag, --search-id or --resume.',
        exitCode: 2,
      );
    }
    // An argument containing spaces is one tag, e.g. `female:"big breasts"`.
    final terms = {
      for (final a in args)
        if (a.trim().contains(RegExp(r'\s')))
          cleanSearchTerm(a)
        else
          ...splitMultiTagInput(a),
    }..remove('');
    final fuzzy =
        !request.options.containsKey('no-fuzzy') &&
        appdata.settings['multiTagSearchFuzzy'] != false;
    final expander = MultiTagQueryExpander.forApp(
      enableFuzzy: fuzzy,
      customSynonyms: [
        (appdata.settings['multiTagSearchSynonyms'] as String?) ?? '',
        ...?request.strings('synonyms'),
      ].join('\n'),
    );
    final groups = expander.expandAll(terms);
    if (groups.where((g) => !g.excluded).isEmpty) {
      throw const CliException(
        'invalid_arguments',
        'Provide at least one tag that is not excluded.',
        exitCode: 2,
      );
    }
    final conflict = findContradiction(groups, expander.normalize);
    if (conflict != null) {
      throw CliException(
        'invalid_arguments',
        '-${conflict.$2.input} excludes ${conflict.$1.input}, '
            'so nothing can match.',
        exitCode: 2,
      );
    }

    final searchable = ComicSource.all()
        .where((s) => s.searchPageData != null)
        .map((s) => s.key)
        .toSet();
    List<String> keys;
    final requested = request.strings('sources');
    if (requested != null) {
      for (final key in requested) {
        if (!searchable.contains(key)) {
          throw CliException(
            'not_found',
            'Comic source not found or not searchable: $key',
          );
        }
      }
      keys = requested.toSet().toList();
    } else {
      final configured = appdata.settings['searchSources'];
      keys = configured is List
          ? configured.whereType<String>().where(searchable.contains).toList()
          : <String>[];
      if (keys.isEmpty) keys = searchable.toList();
    }
    if (keys.isEmpty) {
      throw const CliException('not_found', 'No searchable comic sources.');
    }
    late final MultiSearchSession session;
    final sources = <MultiTagSourceAdapter>[];
    for (final key in keys) {
      sources.add(
        MultiTagSourceAdapter.fromComicSource(
          await source(key),
          minInterval: requestInterval,
          isCancelled: () => session.cancelled,
        ),
      );
    }

    final maxQueries = request.integer(
      'max-queries',
      ((appdata.settings['multiTagSearchMaxQueries'] as num?) ?? 4)
          .toInt()
          .clamp(1, 8),
      min: 1,
      max: 8,
    );
    final pages = request.integer(
      'pages',
      ((appdata.settings['multiTagSearchPages'] as num?) ?? 1).toInt().clamp(
        1,
        3,
      ),
      min: 1,
      max: 3,
    );
    final startOption =
        request.options['start'] ??
        appdata.settings['multiTagStartStrategy'] ??
        'auto';
    if (!['auto', 'input'].contains(startOption)) {
      throw const CliException(
        'invalid_arguments',
        '--start must be auto or input.',
        exitCode: 2,
      );
    }
    session = MultiSearchSession(
      keys: keys,
      sources: sources,
      groups: groups,
      normalize: expander.normalize,
      start: MultiTagStartStrategy.parse(startOption as String),
      options: MultiTagSearchOptions(
        maxQueriesPerTerm: maxQueries,
        pagesPerQuery: pages,
        requestTimeout: const Duration(seconds: 60),
      ),
      fuzzy: fuzzy,
    );
    await _runMultiSearch(session, resume: false);
    MultiSearchSession.store(session);
    return CliResult(_multiSearchResult(session));
  }

  /// 在时间预算内执行（或续跑）一次多标签搜索。预算用完时停止并保留已找到
  /// 的结果，`complete` 为 false，可用 `--resume` 继续。
  Future<void> _runMultiSearch(
    MultiSearchSession session, {
    required bool resume,
  }) async {
    if (session.running) {
      throw const CliException(
        'busy',
        'This search is already running. Wait for it to finish.',
        retryAfter: Duration(seconds: 5),
      );
    }
    if (resume && session.complete) {
      session.targetPages =
          (session.targetPages + session.options.pagesPerQuery).clamp(1, 50);
    }
    session.running = true;
    final budget = scanBudget;
    var budgetHit = false;
    var stopped = false;
    final previous = session.settling;
    Future<void> runAll() async {
      // A budget stop returns partial results while a callback is settling.
      // Do not reactivate the shared cancellation flag for that old run.
      if (previous != null) await previous;
      if (stopped || budgetHit) return;
      control.check();
      session.cancelled = false;
      if (session.start == MultiTagStartStrategy.auto &&
          session.groups.where((g) => !g.excluded).length > 1) {
        // 自动模式下每个源各自估算结果量，从最少见的标签开始搜索。估算被
        // 时间预算打断的源不建立执行器，续跑时重新估算，不会固定成输入顺序。
        final started = {for (final r in session.runners) r.sources.first.key};
        await Future.wait([
          for (final r in session.runners)
            r.run(pageCount: session.targetPages),
          for (final source in session.sources)
            if (!started.contains(source.key))
              () async {
                final ordered = await orderGroupsForSource(
                  source,
                  session.groups,
                  session.start,
                  options: session.options,
                );
                if (session.cancelled) return;
                session.startTerms[source.key] = ordered
                    .firstWhere((g) => !g.excluded)
                    .input;
                final runner = MultiTagSearchRunner(
                  sources: [source],
                  groups: ordered,
                  normalize: session.normalize,
                  options: session.options,
                );
                session.runners.add(runner);
                await runner.run(pageCount: session.targetPages);
              }(),
        ]);
        return;
      }
      if (session.runners.isEmpty) {
        session.runners.add(
          MultiTagSearchRunner(
            sources: session.sources,
            groups: session.groups,
            normalize: session.normalize,
            options: session.options,
          ),
        );
      }
      await Future.wait(
        session.runners.map((r) => r.run(pageCount: session.targetPages)),
      );
    }

    final hit = Completer<void>();
    final timer = Timer(budget, () {
      budgetHit = true;
      hit.complete();
    });
    try {
      final run = runAll();
      // Errors are delivered to this invocation through Future.any below.
      // A subsequent resume only needs to wait for the previous run to exit.
      session.settling = run.catchError((Object _) {});
      await control.wait(
        Future.any([run, hit.future]),
        timeout: budget + const Duration(seconds: 5),
      );
      if (budgetHit) {
        session.cancelled = true;
        for (final r in session.runners) {
          r.cancel();
        }
      }
      session.complete = !budgetHit;
      session.stopReason = budgetHit ? 'budget' : null;
    } catch (_) {
      session.cancelled = true;
      for (final r in session.runners) {
        r.cancel();
      }
      session.complete = false;
      rethrow;
    } finally {
      stopped = true;
      timer.cancel();
      session.running = false;
      session.touch();
    }
    final statuses = session.statuses;
    if (session.results.isEmpty &&
        statuses.isNotEmpty &&
        statuses.every((s) => s.state == MultiTagSourceState.error)) {
      // 所有源均失败时沿用单源搜索的错误分类（登录、网络、限流等）。
      checked(
        Res<void>(null, errorMessage: statuses.first.errors.first),
        statuses.first.source.key,
      );
    }
  }

  /// 标签变体与同名的文字变体合并为一条（`tag` 字段写在文字变体上），
  /// 避免输出里出现两个相同的 `text`。搜索计划不受影响。
  static List<Map<String, dynamic>> _variantsJson(
    List<MultiTagVariant> variants,
  ) {
    final out = <Map<String, dynamic>>[];
    for (final v in variants) {
      if (v.tagRef != null) {
        final same = out
            .where((e) => e['text'] == v.text && !e.containsKey('tag'))
            .firstOrNull;
        if (same != null) {
          same['tag'] = v.tagRef.toString();
          continue;
        }
      }
      out.add({
        'text': v.text,
        'kind': v.kind.name,
        if (v.tagRef != null) 'tag': v.tagRef.toString(),
      });
    }
    return out;
  }

  Map<String, dynamic> _multiSearchResult(MultiSearchSession session) {
    final results = session.results;
    final partial = session.partial;
    final offset = request.integer('offset', 0);
    final limit = request.integer('limit', 50, min: 1, max: 1000);
    final groups = session.groups;
    return {
      'searchId': session.id,
      'complete': session.complete,
      if (session.stopReason != null) 'stopReason': session.stopReason,
      'groups': [
        for (final g in groups)
          {
            'input': g.input,
            'role': g.excluded
                ? 'exclude'
                : identical(g, groups.firstWhere((e) => !e.excluded))
                ? 'primary'
                : 'filter',
            'variants': _variantsJson(g.variants),
          },
      ],
      'options': {
        'sources': session.keys,
        'maxQueries': session.options.maxQueriesPerTerm,
        'pages': session.targetPages,
        'fuzzy': session.fuzzy,
        'start': session.start.name,
      },
      'sources': [
        for (final s in session.statuses)
          {
            'sourceKey': s.source.key,
            if (session.startTerms[s.source.key] != null)
              'startTag': session.startTerms[s.source.key],
            'state': s.state.name,
            'requests': s.totalRequests,
            'finishedRequests': s.finishedRequests,
            'rawResults': s.rawResults,
            'matched': s.matchedResults,
            'unverifiedSkipped': s.unverifiedSkipped,
            'errors': s.errors,
          },
      ],
      'total': results.length,
      'offset': offset,
      'limit': limit,
      'items': [
        for (final r in results.skip(offset).take(limit))
          {
            ...listComicJson(r.comic),
            'hits': r.hits,
            'fromCombined': r.fromCombined,
          },
      ],
      'nextOffset': offset + limit < results.length ? offset + limit : null,
      if (request.options.containsKey('partial'))
        'partial': [
          for (final (comic, n) in partial.skip(offset).take(limit))
            {...listComicJson(comic), 'matchedTags': n},
        ],
    };
  }
}

/// 一次多标签搜索的结果，保存在进程内供翻页与续跑使用。
class MultiSearchSession {
  MultiSearchSession({
    required this.keys,
    required this.sources,
    required this.groups,
    required this.normalize,
    required this.start,
    required this.options,
    required this.fuzzy,
  }) : targetPages = options.pagesPerQuery;

  static const ttl = Duration(minutes: 30);
  static const maxSessions = 20;
  static final Map<String, MultiSearchSession> _sessions = {};

  final String id = const Uuid().v4();
  final List<String> keys;
  final List<MultiTagSourceAdapter> sources;
  final List<MultiTagTermGroup> groups;
  final String Function(String) normalize;
  final MultiTagStartStrategy start;
  final MultiTagSearchOptions options;
  final bool fuzzy;
  final List<MultiTagSearchRunner> runners = [];
  final Map<String, String> startTerms = {};
  int targetPages;
  bool complete = false;
  bool running = false;
  Future<void>? settling;
  bool cancelled = false;
  String? stopReason;
  DateTime touched = DateTime.now();

  void touch() => touched = DateTime.now();

  List<MultiTagSourceStatus> get statuses => [
    for (final key in keys)
      for (final r in runners)
        if (r.statuses[key] != null) r.statuses[key]!,
  ];

  List<MultiTagSearchResult> get results => [
    for (final r in runners) ...r.results,
  ];

  List<(Comic, int)> get partial =>
      [for (final r in runners) ...r.partial.values]
        ..sort((a, b) => b.$2.compareTo(a.$2));

  static void _prune() {
    final now = DateTime.now();
    _sessions.removeWhere(
      (_, s) => !s.running && now.difference(s.touched) > ttl,
    );
    while (_sessions.length > maxSessions) {
      final oldest = _sessions.values
          .where((s) => !s.running)
          .fold<MultiSearchSession?>(
            null,
            (a, b) => a == null || b.touched.isBefore(a.touched) ? b : a,
          );
      if (oldest == null) break;
      _sessions.remove(oldest.id);
    }
  }

  static void store(MultiSearchSession session) {
    _sessions[session.id] = session;
    _prune();
  }

  static MultiSearchSession? find(String id) {
    _prune();
    final session = _sessions[id];
    session?.touch();
    return session;
  }
}
