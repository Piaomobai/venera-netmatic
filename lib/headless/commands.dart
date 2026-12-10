import 'dart:async';
import 'dart:convert';
import 'package:uuid/uuid.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/follow_updates.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/nas/nas_connection.dart';
import 'package:venera_netmatic/foundation/nas/nas_library.dart';
import 'package:venera_netmatic/foundation/nas/nas_manager.dart';
import 'package:venera_netmatic/foundation/notify/webhook_notifier.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/foundation/scheduler/engine.dart';
import 'package:venera_netmatic/foundation/scheduler/schedule.dart';
import 'package:venera_netmatic/foundation/scheduler/task.dart';
import 'package:venera_netmatic/foundation/scheduler/tasks/comic_download_planner.dart';
import 'package:venera_netmatic/foundation/scheduler/tasks/incremental_download.dart';
import 'package:venera_netmatic/network/download.dart';
import 'package:venera_netmatic/pages/comic_source_page.dart';
import 'package:venera_netmatic/pages/multi_tag_search_page.dart'
    show MultiTagSourceFetcher;
import 'package:venera_netmatic/pages/tag_filter.dart' show plainTagTerm;
import 'package:venera_netmatic/utils/data_sync.dart';
import 'package:venera_netmatic/utils/filtered_pager.dart';
import 'package:venera_netmatic/utils/multi_tag_search.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'cli.dart';
import 'download_queue.dart';
import 'download_session.dart';
import 'help.dart';
import 'jobs.dart';
import 'manage_commands.dart';
import 'credentials.dart';
import 'source_auth.dart';

class HeadlessCommands {
  HeadlessCommands(
    this.request,
    this.control,
    this.jobs,
    this.report, {
    this.managedScheduler = false,
    this.downloadSession,
  });
  final bool managedScheduler;
  final DownloadSession? downloadSession;
  final CliRequest request;
  final CliControl control;
  final CliJobs jobs;
  final void Function(Map<String, dynamic>) report;
  LocalManager get local => LocalManager();
  SchedulerEngine get engine => SchedulerEngine();
  List<String> get args => request.arguments;
  late final queue = CliDownloadQueue(
    tasks: () => local.downloadingTasks,
    flush: local.flushDownloadingTasks,
    jobs: jobs,
    control: control,
    report: report,
  );

  Future<T> network<T>(Future<T> future) => control.wait(
    future,
    timeout: Duration(
      seconds: request.integer('timeout', 60, min: 1, max: 86400),
    ),
  );

  /// Per-request source spacing from `--request-interval`; it can only make
  /// requests slower than the app-wide interval, never faster.
  Duration? get requestInterval =>
      request.options.containsKey('request-interval')
      ? Duration(
          milliseconds: request.integer(
            'request-interval',
            300,
            min: 0,
            max: 10000,
          ),
        )
      : null;

  /// Every comic source read goes through the shared throttle: requests to the
  /// same source are serialized and spaced, transient failures back off and
  /// rate-limited sources cool down before the next request.
  Future<Res<T>> sourceRead<T>(
    String sourceKey,
    Future<Res<T>> Function() load,
  ) => network(
    SourceRequestThrottle.instance.run(
      sourceKey,
      load,
      isCancelled: () => control.cancelled || control.timedOut,
      minInterval: requestInterval,
    ),
  );

  T checked<T>(Res<T> result, [String? sourceKey]) {
    if (result.error) {
      final message = result.errorMessage!;
      if (SourceRequestThrottle.isRateLimited(message)) {
        final wait = sourceKey == null
            ? null
            : SourceRequestThrottle.instance.cooldownRemaining(sourceKey);
        throw CliException(
          'rate_limited',
          'The comic source is limiting requests. Wait before retrying.',
          retryAfter: wait == null || wait == Duration.zero
              ? SourceRequestThrottle.instance.rateLimitCooldown
              : wait,
        );
      }
      if (message.contains('authentication_required') ||
          message.contains('Not logged in')) {
        throw const CliException(
          'authentication_required',
          'Log in or reauthenticate this source before retrying.',
        );
      }
      if (message.contains('authentication_failed')) {
        throw const CliException(
          'authentication_failed',
          'Source login failed. Submit new credentials.',
        );
      }
      if (message.contains('auth_network_error')) {
        throw const CliException(
          'network_error',
          'The source could not be reached.',
        );
      }
      if (message.contains('auth_rate_limited')) {
        throw const CliException(
          'auth_rate_limited',
          'Login rate limited. Wait before retrying.',
        );
      }
      if (message.contains('interaction_required')) {
        throw const CliException(
          'interaction_required',
          'Complete the required interaction in the GUI.',
        );
      }
      throw CliException('source_error', message);
    }
    return result.data;
  }

  Future<ComicSource> source(String key) async {
    final source = ComicSource.find(key);
    if (source == null) {
      throw CliException('not_found', 'Comic source not found: $key');
    }
    try {
      await network(source.ensureInitialized());
    } catch (error) {
      if (error.toString().contains('source_cleanup_failed')) {
        throw const CliException(
          'source_cleanup_failed',
          'Source cleanup failed. Restart the worker before retrying.',
        );
      }
      rethrow;
    }
    control.check();
    return source;
  }

  Future<ComicDetails> details(String sourceKey, String id) async {
    final s = await source(sourceKey);
    if (s.loadComicInfo == null) {
      throw const CliException(
        'unsupported',
        'This source cannot load comic details.',
      );
    }
    return checked(await sourceRead(s.key, () => s.loadComicInfo!(id)), s.key);
  }

  NasConnection connection(String id) {
    final result = NasManager.instance.find(id);
    if (result == null) {
      throw const CliException('not_found', 'NAS connection not found.');
    }
    return result;
  }

  Map<String, dynamic> page(Iterable<Map<String, dynamic>> values) {
    final query = request.options['query']?.toLowerCase() ?? '';
    final filtered = values
        .where(
          (v) =>
              query.isEmpty ||
              '${v['title'] ?? v['name'] ?? v['label'] ?? ''} ${v['tags'] ?? ''}'
                  .toLowerCase()
                  .contains(query),
        )
        .toList();
    final offset = request.integer('offset', 0);
    final limit = request.integer('limit', 50, min: 1, max: 1000);
    return {
      'total': filtered.length,
      'offset': offset,
      'limit': limit,
      'items': filtered.skip(offset).take(limit).toList(),
      'nextOffset': offset + limit < filtered.length ? offset + limit : null,
    };
  }

  Map<String, dynamic> queueItem(DownloadTask t) => {
    'sourceKey': t.comicType.sourceKey,
    'comicId': t.id,
    'title': t.title,
    'state': t.isError
        ? 'failed'
        : t.isPaused
        ? 'queued'
        : 'running',
    'progress': t.progress,
    'paused': t.isPaused,
    'bytesPerSecond': t.speed,
    if (t.isError) 'error': downloadFailure(t.message),
    'jobId': jobs.pendingDownload(t.comicType.sourceKey, t.id),
  };

  Map<String, dynamic> jumpTarget(PageJumpTarget target) => {
    'sourceKey': target.sourceKey,
    'action': target.page,
    'supported': ['search', 'category'].contains(target.page),
    if (target.page == 'search')
      'query':
          target.attributes?['text'] ?? target.attributes?['keyword'] ?? '',
    if (target.page == 'category') ...{
      'category': target.attributes?['category'],
      'param': target.attributes?['param'],
    },
    if (target.attributes?['options'] != null)
      'options': target.attributes!['options'],
  };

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
  bool get scanMode =>
      request.options.containsKey('filter') &&
      (request.options.containsKey('scan-pages') ||
          request.options.containsKey('scan-budget') ||
          request.options.containsKey('limit') ||
          (request.options['start'] ?? 'current') != 'current');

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
  /// 继续扫描时把返回的 `filter.nextPage`（游标分页为 `filter.nextCursor`）
  /// 作为下一次的 `--page`（`--cursor`）。
  Future<Map<String, dynamic>> scanFiltered({
    required ComicSource s,
    required List<String> baseTerms,
    Future<Res<List<Comic>>> Function(int page)? loadPage,
    Future<Res<List<Comic>>> Function(String? cursor)? loadNext,
    required int startPage,
    String? startCursor,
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
    final cursors = <int, String?>{startPage: startCursor};
    final rawCache = <int, Res<List<Comic>>>{};
    Future<Res<List<Comic>>> raw(int page) async {
      if (loadPage != null) return loadPage(page);
      if (!cursors.containsKey(page)) return const Res([]);
      final res = await loadNext!(cursors[page]);
      if (res.success) {
        final next = res.subData;
        if (res.data.isNotEmpty && next is String && next.isNotEmpty) {
          cursors[page + 1] = next;
        }
        return Res(res.data);
      }
      return Res(null, errorMessage: res.errorMessage);
    }

    Future<Res<List<Comic>>> cached(int page) async {
      final hit = rawCache[page];
      if (hit != null) return hit;
      final res = await SourceRequestThrottle.instance.run(
        s.key,
        () => raw(page),
        isCancelled: () => control.cancelled || control.timedOut,
        minInterval: requestInterval,
      );
      if (res.success) rawCache[page] = res;
      return res;
    }

    FilteredFetch fetch = counter.wrap(
      filteredFetchFromPages(cached, filter),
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
        isCancelled: () => control.cancelled || control.timedOut,
      );
      final maxQueries =
          ((appdata.settings['multiTagSearchMaxQueries'] as num?) ?? 4)
              .toInt()
              .clamp(1, 8);
      MultiTagTermGroup? start;
      if (strategy == 'input') {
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
        if (scanned >= scanPages) {
          stopReason = 'scanLimit';
          break;
        }
        if (items.length >= limit) {
          stopReason = 'limit';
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
        if (res.error) {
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
        for (final c in r.items) {
          if (seen.add(c.id)) items.add(c);
        }
        for (final (c, n) in r.partial) {
          if (!seen.contains(c.id) && partialSeen.add(c.id)) {
            partial.add((c, n));
          }
        }
        hasMore = r.hasMore;
        page++;
        if (!hasMore) {
          stopReason = 'exhausted';
          break;
        }
      }
    } finally {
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
        if (loadNext != null && startTag == null)
          'nextCursor': hasMore ? cursors[page] : null,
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
    final input = args
        .map((a) => a.contains(RegExp(r'\s')) ? '"$a"' : a)
        .join(' ');
    final terms = splitMultiTagInput(input);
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
    session.cancelled = false;
    final budget = scanBudget;
    var budgetHit = false;
    Future<void> runAll() async {
      if (session.runners.isEmpty) {
        if (session.start == MultiTagStartStrategy.auto &&
            session.groups.where((g) => !g.excluded).length > 1) {
          // 自动模式下每个源各自估算结果量，从最少见的标签开始搜索。
          await Future.wait(
            session.sources.map((source) async {
              final ordered = await orderGroupsForSource(
                source,
                session.groups,
                session.start,
                options: session.options,
              );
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
              if (session.cancelled) return;
              await runner.run(pageCount: session.targetPages);
            }),
          );
          return;
        }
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

  Future<CliResult> execute() async {
    control.check();
    SourceRequestThrottle.instance.interval = Duration(
      milliseconds: ((appdata.settings['sourceRequestInterval'] as num?) ?? 300)
          .toInt()
          .clamp(0, 10000),
    );
    switch (request.command) {
      case 'help':
        return CliResult(
          helpData(
            request,
            service: true,
            extra: const {
              'globalOptions': ['--timeout SECONDS', '--queue-timeout SECONDS'],
              'commandHelp': 'help <command> describes arguments and options.',
            },
          ),
        );
      case 'sources list':
        return CliResult({
          'loadErrors': ComicSourceManager().loadErrors,
          'sources': ComicSource.all()
              .map(
                (s) => {
                  'key': s.key,
                  'name': s.name,
                  'version': s.version,
                  'loggedIn': s.isLogged,
                  'account': SourceAuth.describe(s),
                  'capabilities': {
                    'search': s.searchPageData != null,
                    'details': s.loadComicInfo != null,
                    'pages': s.loadComicPages != null,
                    'ranking': s.categoryComicsData?.rankingData != null,
                    'categories': s.categoryData != null,
                    'categoryComics': s.categoryComicsData != null,
                    'tagTargets': s.handleClickTagEvent != null,
                  },
                  'searchOptions':
                      s.searchPageData?.searchOptions
                          ?.map(
                            (o) => {
                              'label': o.label,
                              'type': o.type,
                              'values': o.options,
                              'default': o.defaultValue,
                            },
                          )
                          .toList() ??
                      [],
                },
              )
              .toList(),
        });
      case 'sources status':
        final s = ComicSource.find(args[0]);
        if (s == null) {
          throw const CliException('not_found', 'Comic source not found.');
        }
        return CliResult(SourceAuth.describe(s));
      case 'sources login':
        try {
          final s = await source(args[0]);
          final credentials =
              request.credentials ??
              await SourceCredentials.read(request, control);
          return await SourceAuth(
            s,
            control,
            timeout: Duration(
              seconds: request.integer('timeout', 60, min: 1, max: 86400),
            ),
          ).login(credentials, replace: request.options.containsKey('replace'));
        } finally {
          request.credentials = null;
        }
      case 'sources logout':
        return SourceAuth(
          await source(args[0]),
          control,
          timeout: Duration(
            seconds: request.integer('timeout', 60, min: 1, max: 86400),
          ),
        ).logout();
      case 'sources verify':
        return SourceAuth(
          await source(args[0]),
          control,
          timeout: Duration(
            seconds: request.integer('timeout', 60, min: 1, max: 86400),
          ),
        ).verify();
      case 'sources reauth':
        return SourceAuth(
          await source(args[0]),
          control,
          timeout: Duration(
            seconds: request.integer('timeout', 60, min: 1, max: 86400),
          ),
        ).reauthenticate();
      case 'ranking options':
      case 'ranking get':
        final s = await source(args[0]);
        final ranking = s.categoryComicsData?.rankingData;
        if (ranking == null) {
          throw const CliException(
            'unsupported',
            'Source does not provide rankings.',
          );
        }
        if (request.command == 'ranking options') {
          return CliResult({
            'sourceKey': s.key,
            'options': ranking.options,
            'pagination': ranking.load != null ? 'page' : 'cursor',
          });
        }
        if (!ranking.options.containsKey(args[1])) {
          throw const CliException(
            'invalid_arguments',
            'Unknown ranking option. Query ranking options first.',
            exitCode: 2,
          );
        }
        final useCursor =
            request.options.containsKey('cursor') || ranking.load == null;
        Res<List<Comic>> result;
        if (useCursor) {
          if (ranking.loadWithNext == null ||
              request.options.containsKey('page')) {
            throw const CliException(
              'invalid_arguments',
              'Unsupported ranking pagination mode.',
              exitCode: 2,
            );
          }
          result = await sourceRead(
            s.key,
            () => ranking.loadWithNext!(args[1], request.options['cursor']),
          );
        } else {
          result = await sourceRead(
            s.key,
            () => ranking.load!(args[1], request.integer('page', 1, min: 1)),
          );
        }
        return CliResult({
          'sourceKey': s.key,
          'option': args[1],
          'items': checked(result, s.key).map(listComicJson).toList(),
          'pagination': useCursor ? 'cursor' : 'page',
          if (useCursor) 'nextCursor': result.subData,
          if (!useCursor) ...{
            'page': request.integer('page', 1),
            'maxPage': result.subData,
          },
        });
      case 'categories list':
        final s = await source(args[0]);
        final categories = s.categoryData;
        if (categories == null) {
          throw const CliException(
            'unsupported',
            'Source does not provide a category catalog.',
          );
        }
        final items = <Map<String, dynamic>>[];
        for (final part in categories.categories) {
          control.check();
          final values = part is RandomCategoryPart
              ? part.all
              : part.categories;
          for (final category in values) {
            items.add({
              'section': part.title,
              'label': category.label,
              'target': jumpTarget(category.target),
            });
          }
        }
        return CliResult({
          'sourceKey': s.key,
          'title': categories.title,
          'categoryKey': categories.key,
          ...page(items),
        });
      case 'categories options':
      case 'categories get':
        return queryCategory(
          await source(args[0]),
          args[1],
          request.options['param'],
          optionsOnly: request.command == 'categories options',
        );
      case 'tags resolve':
      case 'tags search':
        final s = await source(args[0]);
        final target = s.handleClickTagEvent?.call(args[1], args[2]);
        if (target == null || !['search', 'category'].contains(target.page)) {
          throw const CliException(
            'unsupported',
            'This tag has no supported headless query target.',
          );
        }
        control.check();
        if (request.command == 'tags resolve') {
          return CliResult({
            'sourceKey': s.key,
            'namespace': args[1],
            'tag': args[2],
            'target': jumpTarget(target),
          });
        }
        final attributes = target.attributes;
        final initialOptions = attributes?['options'];
        if (initialOptions != null &&
            (initialOptions is! List ||
                initialOptions.any((option) => option is! String))) {
          throw const CliException(
            'source_error',
            'Invalid tag target options.',
          );
        }
        final targetSource = target.sourceKey == s.key
            ? s
            : await source(target.sourceKey);
        if (target.page == 'search') {
          final query = attributes?['text'] ?? attributes?['keyword'] ?? '';
          if (query is! String) {
            throw const CliException(
              'source_error',
              'Invalid tag search target.',
            );
          }
          return querySearch(
            targetSource,
            query,
            initialOptions: (initialOptions as List?)?.cast<String>(),
          );
        }
        final category = attributes?['category'];
        final param = attributes?['param'];
        if (category is! String || (param != null && param is! String)) {
          throw const CliException(
            'source_error',
            'Invalid tag category target.',
          );
        }
        return queryCategory(
          targetSource,
          category,
          param as String?,
          initialOptions: (initialOptions as List?)?.cast<String>(),
        );
      case 'search':
        return querySearch(await source(args[0]), args[1]);
      case 'multi-search':
        return multiSearch();
      case 'comic get':
        final detail = (await details(args[0], args[1])).toJson();
        if (!request.options.containsKey('with-description')) {
          detail.remove('description');
        }
        return CliResult(detail);
      case 'comic chapters':
        final comic = await details(args[0], args[1]);
        return CliResult({
          'sourceKey': args[0],
          'comicId': args[1],
          'chapters': comic.chapters?.toJson(),
        });
      case 'library list':
        return CliResult(
          page(
            local
                .getComics(LocalSortType.timeDesc)
                .map(
                  (c) => {
                    ...c.toJson(),
                    'downloadedChapters': c.downloadedChapters,
                  },
                ),
          ),
        );
      case 'favorites list':
        final manager = LocalFavoritesManager();
        final folder = request.options['folder'];
        if (folder == null) return CliResult({'folders': manager.folderNames});
        if (!manager.existsFolder(folder)) {
          throw const CliException('not_found', 'Favorites folder not found.');
        }
        return CliResult(
          page(
            manager
                .getFolderComics(folder)
                .map(
                  (c) => {
                    'id': c.id,
                    'sourceKey': c.sourceKey,
                    'title': c.name,
                    'author': c.author,
                    'tags': c.tags,
                  },
                ),
          ),
        );
      case 'history list':
        return CliResult(
          page(
            HistoryManager().getAll().map(
              (h) => {
                'id': h.id,
                'sourceKey': h.sourceKey,
                'title': h.title,
                'chapter': h.ep,
                'page': h.page,
                'time': h.time.toUtc().toIso8601String(),
              },
            ),
          ),
        );
      case 'jobs list':
        return CliResult({'jobs': jobs.all});
      case 'jobs get':
        final job = jobs.find(args[0]);
        if (job == null) {
          throw const CliException('not_found', 'Job not found.');
        }
        return CliResult(job);
      case 'downloads list':
        return CliResult({
          'tasks': local.downloadingTasks.map(queueItem).toList(),
        });
      case 'downloads start':
      case 'downloads resume':
      case 'downloads status':
      case 'downloads stop':
      case 'downloads step':
        final session = downloadSession;
        if (session == null) {
          throw const CliException(
            'service_required',
            'Download sessions require the service worker API.',
          );
        }
        if (request.command == 'downloads status') {
          return CliResult(session.status);
        }
        if (request.command == 'downloads stop') return session.stop();
        if (request.command == 'downloads step') {
          return session.executeStep(request, control, report);
        }
        return session.start(
          request,
          resume: request.command == 'downloads resume',
        );
      case 'downloads add':
        return addDownload();
      case 'downloads run':
        if (downloadSession?.enabled == true) {
          return CliResult(
            downloadSession!.status,
            status: 'skipped',
            message: 'The download session already owns this queue.',
          );
        }
        return queue.drain();
      case 'downloads remove':
        final matches = local.downloadingTasks
            .where((t) => t.comicType.sourceKey == args[0] && t.id == args[1])
            .toList();
        if (matches.isEmpty) {
          throw const CliException('not_found', 'Download not found.');
        }
        for (final task in matches) {
          // Removing a stopped queue entry deliberately preserves comic files.
          task.pause();
          await task.settled;
          local.removeTask(task);
          final id = jobs.pendingDownload(args[0], args[1]);
          if (id != null) await jobs.update(id, 'cancelled');
        }
        await local.flushDownloadingTasks();
        await downloadSession?.forget(args[0], args[1]);
        return const CliResult(
          null,
          message: 'Removed from queue; downloaded files retained.',
        );
      case 'nas list':
        return CliResult({
          'connections': NasManager.instance.connections
              .map(
                (c) => {
                  'id': c.id,
                  'name': c.name,
                  'protocol': c.protocol.name,
                  'isDefault': c.id == NasManager.instance.defaultConnectionId,
                },
              )
              .toList(),
        });
      case 'nas test':
        await network(NasManager.instance.testConnection(connection(args[0])));
        return const CliResult(null, message: 'NAS connection succeeded.');
      case 'nas library':
        final comics = await network(
          NasLibraryService(connection(args[0])).loadComics(),
        );
        return CliResult(
          page(
            comics.map(
              (c) => {
                'id': c.id,
                'sourceKey': c.resolvedSourceKey,
                'title': c.title,
                'tags': c.tags,
                'chapters': c.chapters?.toJson(),
                'downloadedChapters': c.downloadedChapters,
              },
            ),
          ),
        );
      case 'nas upload':
        connection(args[0]);
        return transferJob('nasUpload', {'connectionId': args[0]}, () async {
          final manager = NasManager.instance;
          void onProgress() {
            final p = manager.progress;
            if (p != null) {
              report({
                'progress': p.fraction,
                'completedBytes': p.completedBytes,
                'totalBytes': p.totalBytes,
                'uploadedFiles': p.uploadedFiles,
              });
            }
          }

          manager.addListener(onProgress);
          try {
            final r = await manager.syncAll(
              args[0],
              checkCancelled: control.check,
            );
            return {
              'uploadedFiles': r.uploadedFiles,
              'skippedFiles': r.skippedFiles,
              'uploadedBytes': r.totalBytes,
            };
          } finally {
            manager.removeListener(onProgress);
          }
        });
      case 'nas download':
        final service = NasLibraryService(connection(args[0]));
        final comics = await network(service.loadComics());
        final matches = comics
            .where((c) => c.resolvedSourceKey == args[1] && c.id == args[2])
            .toList();
        if (matches.length != 1) {
          throw const CliException(
            'not_found',
            'Expected one matching NAS comic.',
          );
        }
        return transferJob(
          'nasDownload',
          {'connectionId': args[0], 'sourceKey': args[1], 'comicId': args[2]},
          () async {
            final c = await service.downloadComic(
              matches.single,
              checkCancelled: control.check,
              onProgress: (done, total, _) =>
                  report({'completedFiles': done, 'totalFiles': total}),
            );
            return c.toJson();
          },
        );
      case 'webdav up':
      case 'webdav down':
        final config = appdata.settings['webdav'];
        if (config is! List ||
            config.length != 3 ||
            config.any((v) => v is! String) ||
            (config.first as String).trim().isEmpty) {
          throw const CliException(
            'not_configured',
            'Configure WebDAV in Venera first.',
          );
        }
        return transferJob(request.command, {}, () async {
          final result = await network(
            request.command == 'webdav up'
                ? DataSync().uploadData()
                : DataSync().downloadData(),
          );
          if (result.error) {
            throw CliException('sync_failed', result.errorMessage!);
          }
          return {'synchronized': result.data};
        });
      case 'updatescript all':
        return updateScripts();
      case 'updatesubscribe':
        return updateSubscriptions();
      default:
        if (request.command.startsWith('scheduler ')) return scheduler();
        if (HeadlessManageCommands.commands.contains(request.command)) {
          return manage();
        }
        throw const CliException(
          'invalid_arguments',
          'Unknown command.',
          exitCode: 2,
        );
    }
  }

  Future<CliResult> addDownload() async {
    final s = await source(args[0]);
    if (s.loadComicPages == null) {
      throw const CliException(
        'unsupported',
        'This source does not expose page downloads.',
      );
    }
    final nas = request.options['nas'];
    if (nas != null) connection(nas);
    final comic = await details(s.key, args[1]);
    var plan = ComicDownloadPlanner.plan(comic, s);
    final requested = request.strings('chapters');
    if (requested != null) {
      if (requested.isEmpty ||
          comic.chapters == null ||
          requested.any((c) => !comic.chapters!.ids.contains(c))) {
        throw const CliException(
          'invalid_arguments',
          'Specify existing chapter IDs in a non-empty array.',
          exitCode: 2,
        );
      }
      plan = DownloadPlan(
        source: s,
        details: comic,
        delta: ChapterDelta(
          missingChapters: plan.missingChapters
              .where(requested.contains)
              .toList(),
        ),
      );
    }
    if (!plan.hasWork) {
      return const CliResult(
        null,
        status: 'skipped',
        message: 'Requested chapters are already downloaded.',
      );
    }
    final targetId = plan.comicId;
    final existing = local.downloadingTasks
        .where(
          (t) =>
              (t.id == targetId || t.id == args[1]) &&
              t.comicType.sourceKey == s.key,
        )
        .firstOrNull;
    if (existing != null) {
      // Do not silently discard new chapters or a different NAS destination.
      if (requested != null || nas != null) {
        throw const CliException(
          'already_queued',
          'Comic is already queued. Run or remove that entry before changing its scope.',
        );
      }
    } else if (!ComicDownloadPlanner.enqueue(plan, nasConnectionId: nas)) {
      throw const CliException(
        'enqueue_failed',
        'Could not queue the download.',
      );
    }
    await local.flushDownloadingTasks();
    final task = local.downloadingTasks
        .where(
          (t) =>
              (t.id == targetId || t.id == args[1]) &&
              t.comicType.sourceKey == s.key,
        )
        .firstOrNull;
    if (task == null) {
      return CliResult(
        {'comicId': targetId, 'sourceKey': s.key},
        status: 'completed',
        message: 'Download completed while queueing.',
      );
    }
    final jobId = await queue.jobFor(task);
    if (request.options.containsKey('enqueue-only') ||
        downloadSession?.enabled == true ||
        downloadSession?.state == 'paused') {
      return CliResult(
        {'jobId': jobId, 'task': queueItem(task)},
        status: 'queued',
        message: 'Queue saved. Run downloads run to process it.',
      );
    }
    return queue.drain();
  }

  Future<CliResult> transferJob(
    String kind,
    Map<String, dynamic> refs,
    Future<Object?> Function() work,
  ) async {
    final id = await jobs.create(kind, refs);
    await jobs.update(id, 'running');
    report({'jobId': id, 'state': 'running'});
    try {
      control.check();
      final result = await work();
      control.check();
      await jobs.update(id, 'completed', result: result);
      return CliResult({'jobId': id, 'result': result});
    } catch (_) {
      await jobs.update(
        id,
        control.cancelled || control.timedOut ? 'cancelled' : 'failed',
        error: 'Transfer did not complete.',
      );
      rethrow;
    }
  }

  Future<CliResult> updateScripts() async {
    final count = await network(ComicSourcePage.checkComicSourceUpdate());
    if (count < 0) {
      throw const CliException(
        'source_error',
        'Failed to check script updates.',
      );
    }
    var updated = 0;
    final failed = <String>[];
    for (final key in ComicSourceManager().availableUpdates.keys.toList()) {
      control.check();
      final s = ComicSource.find(key);
      if (s == null) {
        failed.add(key);
        continue;
      }
      try {
        await network(ComicSourcePage.update(s, false));
        updated++;
      } catch (_) {
        failed.add(key);
      }
      report({'sourceKey': key, 'updated': updated, 'failed': failed.length});
    }
    return CliResult(
      {'updated': updated, 'failedSources': failed},
      status: failed.isEmpty ? 'success' : 'error',
      code: failed.isEmpty ? null : 'partial_failure',
      exitCode: failed.isEmpty ? 0 : 1,
    );
  }

  Future<CliResult> updateSubscriptions() async {
    final folder =
        request.options['folder'] ?? appdata.settings['followUpdatesFolder'];
    final manager = LocalFavoritesManager();
    if (folder is! String || !manager.existsFolder(folder)) {
      throw const CliException(
        'not_configured',
        'Select an existing subscription folder with --folder.',
      );
    }
    manager.prepareTableForFollowUpdates(folder, false);
    final comics = manager
        .getComicsWithUpdatesInfo(folder)
        .where(
          (c) =>
              args.isEmpty || (c.id == args[0] && c.type.sourceKey == args[1]),
        )
        .toList();
    if (args.isNotEmpty && comics.isEmpty) {
      throw const CliException('not_found', 'Subscribed comic not found.');
    }
    var errors = 0;
    var updated = 0;
    final failures = <Map<String, dynamic>>[];
    final updatedTitles = <String>[];
    for (var i = 0; i < comics.length; i++) {
      control.check();
      final result = await network(updateComic(comics[i], folder));
      if (result.errorMessage != null) {
        errors++;
        // 列出检查失败的作品，便于重试或换源。
        failures.add({
          'id': comics[i].id,
          'sourceKey': comics[i].sourceKey,
          'title': comics[i].name,
          'error': result.errorMessage,
        });
      }
      if (result.updated) {
        updated++;
        updatedTitles.add(comics[i].name);
      }
      report({
        'current': i + 1,
        'total': comics.length,
        'updated': updated,
        'errors': errors,
      });
    }
    if (updatedTitles.isNotEmpty) {
      unawaited(WebhookNotifier.updatesFound(folder, updatedTitles));
    }
    return CliResult(
      {
        'total': comics.length,
        'updated': updated,
        'errors': errors,
        'failures': failures,
        'comics': jsonDecode(await getUpdatedComicsAsJson(folder)),
      },
      status: errors > 0 ? 'error' : 'success',
      code: errors > 0 ? 'partial_failure' : null,
      exitCode: errors > 0 ? 1 : 0,
    );
  }

  Future<TaskRunOutcome> settleTask(
    TaskDefinition task,
    TaskRunOutcome outcome,
  ) async {
    if (['incrementalDownload', 'rankingMonitor'].contains(task.typeKey)) {
      if (downloadSession?.enabled == true ||
          downloadSession?.state == 'paused') {
        return outcome;
      }
      final downloads = await queue.drain();
      control.check();
      return TaskRunOutcome(
        success: outcome.success && downloads.exitCode == 0,
        skipped: outcome.skipped && (downloads.data as Map)['completed'] == 0,
        message: outcome.message,
        error: downloads.exitCode != 0 ? downloads.message : outcome.error,
        requestRetry: outcome.requestRetry || downloads.exitCode != 0,
        summary: {...?outcome.summary, 'downloads': downloads.data},
      );
    }
    return outcome;
  }

  Future<CliResult> scheduler() async {
    final sub = request.command.substring('scheduler '.length);
    final executing = ['run', 'rundue', 'serve'].contains(sub);
    if (!managedScheduler) {
      await engine.init(
        databasePath: '${App.dataPath}/scheduler.db',
        startTimer: false,
        recoverRuns: executing,
        markRunOnStart: sub == 'serve',
        strict: true,
      );
    }
    try {
      if (sub == 'list') {
        return CliResult({
          'tasks': engine.tasks.map((t) => t.toJson()).toList(),
        });
      }
      if (sub == 'types') {
        return CliResult({
          'types': TaskRunnerRegistry.all()
              .map(
                (r) => {
                  'type': r.typeKey,
                  'name': r.displayName,
                  'description': r.description,
                  'defaultConfig': r.defaultConfig(),
                },
              )
              .toList(),
        });
      }
      if (sub == 'create') {
        final runner = TaskRunnerRegistry.find(args[0]);
        if (runner == null) {
          throw const CliException(
            'invalid_arguments',
            'Unknown task type.',
            exitCode: 2,
          );
        }
        final config = {...runner.defaultConfig(), ...request.object('config')};
        validateConfig(runner, config);
        final schedule = scheduleOption();
        final task = engine.createTask(
          typeKey: runner.typeKey,
          name: request.options['name'] ?? runner.displayName,
          config: config,
          schedule: schedule,
          enabled: !request.options.containsKey('disabled'),
          runOnStart: request.options.containsKey('run-on-start'),
        );
        if (task == null) {
          throw const CliException(
            'invalid_arguments',
            'Invalid task.',
            exitCode: 2,
          );
        }
        return CliResult(task.toJson());
      }
      if (sub == 'rundue') {
        final ids = await engine.runDueBatch(
          maxTasks: request.integer('max-tasks', 100, min: 1),
          deferNas: true,
          checkCancelled: control.check,
          settle: settleTask,
        );
        control.check();
        return runResults(ids);
      }
      if (sub == 'serve') {
        report({'state': 'ready', 'mode': 'scheduler'});
        while (!control.cancelled && !control.timedOut) {
          final ids = await engine.runDueBatch(
            deferNas: true,
            checkCancelled: control.check,
            settle: settleTask,
          );
          if (ids.isNotEmpty) report(runResults(ids).toJson());
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        control.check();
      }
      final task = engine.findTask(args[0]);
      if (task == null) {
        throw const CliException('not_found', 'Scheduled task not found.');
      }
      switch (sub) {
        case 'history':
          return CliResult({
            'runs': engine
                .runsFor(
                  task.id,
                  limit: request.integer('limit', 20, min: 1, max: 1000),
                )
                .map((r) => r.toJson())
                .toList(),
          });
        case 'run':
          await engine.runNow(task.id, settle: settleTask);
          control.check();
          return runResults([task.id]);
        case 'enable':
          engine.setEnabled(task.id, true);
        case 'disable':
          engine.setEnabled(task.id, false);
        case 'delete':
          engine.deleteTask(task.id);
          return const CliResult(null, message: 'Task deleted.');
        case 'update':
          final runner = TaskRunnerRegistry.find(task.typeKey);
          if (runner == null) {
            throw const CliException(
              'unsupported',
              'Task runner is not installed.',
            );
          }
          final config = {...task.config, ...request.object('config')};
          validateConfig(
            runner,
            config,
            checkFolder: request.options.containsKey('config'),
          );
          engine.updateTask(
            task.copyWith(
              name: request.options['name'],
              config: config,
              schedule: request.options.containsKey('schedule')
                  ? scheduleOption()
                  : null,
            ),
          );
      }
      return CliResult(engine.findTask(task.id)?.toJson());
    } finally {
      if (!managedScheduler) engine.close();
    }
  }

  ScheduleSpec scheduleOption() {
    final json = request.object('schedule');
    if (!ScheduleType.values.any((t) => t.name == json['type'])) {
      throw const CliException(
        'invalid_arguments',
        'Provide a valid --schedule JSON object.',
        exitCode: 2,
      );
    }
    final schedule = ScheduleSpec.fromJson(json);
    if (schedule == null) {
      throw const CliException(
        'invalid_arguments',
        'Invalid schedule. Examples: {"type":"interval","intervalSeconds":3600}, '
            '{"type":"daily","hour":3,"minute":0}.',
        exitCode: 2,
      );
    }
    final scheduleError = schedule.validationError();
    if (scheduleError != null) {
      throw CliException(
        'invalid_arguments',
        'Invalid schedule: $scheduleError.',
        exitCode: 2,
      );
    }
    return schedule;
  }

  void validateConfig(
    SchedulableRunner runner,
    Map<String, dynamic> config, {
    bool checkFolder = true,
  }) {
    final error = runner.validateConfig(config);
    if (error != null) {
      throw CliException('invalid_arguments', error, exitCode: 2);
    }
    final nas = config['nasConnectionId'];
    if (nas != null) connection(nas as String);
    final scope = config['scope'] ?? IncrementalDownloadRunner.scopeFavorites;
    final folder = config['favoriteFolder'];
    if (checkFolder &&
        runner.typeKey == IncrementalDownloadRunner.key &&
        scope == IncrementalDownloadRunner.scopeFavorites &&
        folder is String &&
        !LocalFavoritesManager().existsFolder(folder)) {
      throw CliException(
        'invalid_arguments',
        'Favorites folder not found: $folder. Existing folders: '
            '${LocalFavoritesManager().folderNames.join(', ')}.',
        exitCode: 2,
      );
    }
  }

  CliResult runResults(List<String> ids) {
    final tasks = ids.map((id) => engine.findTask(id)!).toList();
    final failed = tasks
        .where(
          (t) => ![
            TaskRunState.success,
            TaskRunState.skipped,
          ].contains(t.lastState),
        )
        .length;
    return CliResult(
      {
        'executed': ids.length,
        'failed': failed,
        'tasks': [
          for (final t in tasks)
            {
              ...t.toJson(),
              // 跳过或失败时说明原因，例如收藏夹为空。
              if (engine.runsFor(t.id, limit: 1).firstOrNull?.message
                  case final message?)
                'lastMessage': message,
            },
        ],
        'remainingDue': engine.tasks.where((t) => t.isDue).length,
      },
      status: failed > 0 ? 'error' : 'success',
      code: failed > 0 ? 'task_failed' : null,
      exitCode: failed > 0 ? 1 : 0,
    );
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
