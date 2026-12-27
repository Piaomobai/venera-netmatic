import 'dart:async';
import 'dart:convert';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/data_recovery.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/follow_updates.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/nas/nas_connection.dart';
import 'package:venera_netmatic/foundation/nas/nas_library.dart';
import 'package:venera_netmatic/foundation/nas/nas_manager.dart';
import 'package:venera_netmatic/foundation/nas/nas_remote_client.dart';
import 'package:venera_netmatic/foundation/notify/webhook_notifier.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/foundation/scheduler/source_failure_guard.dart';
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
import 'account_commands.dart';
import 'cli.dart';
import 'download_queue.dart';
import 'download_session.dart';
import 'help.dart';
import 'jobs.dart';
import 'policy.dart';
import 'scan_cursor.dart';
import 'library_commands.dart';
import 'manage_commands.dart';
import 'credentials.dart';
import 'remote_library_commands.dart';
import 'settings_commands.dart';
import 'source_auth.dart';

part 'filtered_search.dart';
part 'multi_search.dart';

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
  ) async {
    var finished = false;
    try {
      final result = await network(
        SourceRequestThrottle.instance.run(
          sourceKey,
          load,
          isCancelled: () => finished || control.cancelled || control.timedOut,
          minInterval: requestInterval,
        ),
      );
      control.check();
      return result;
    } finally {
      // A local network wait may expire before the command-level timer.
      finished = true;
    }
  }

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
        // `{host: reason}`, see HeadlessSourceRuntime.unreachable.
        final detail = RegExp(
          r'auth_network_error \{([^{}]*)\}',
        ).firstMatch(message)?.group(1);
        throw CliException(
          'network_error',
          detail == null
              ? 'The source could not be reached.'
              : 'The source could not be reached ($detail).',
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

  LocalComic imported(String id) {
    final comic = local.find(id, ComicType.local);
    if (comic == null) {
      throw const CliException('not_found', 'Local comic not found.');
    }
    return comic;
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
    'position': local.downloadingTasks.indexOf(t) + 1,
    if (t.held) 'pausedByUser': true,
    'state': t.isError
        ? 'failed'
        : t.held
        ? 'paused'
        : t.isPaused
        ? 'queued'
        : 'running',
    'progress': t.progress,
    'paused': t.isPaused,
    'bytesPerSecond': t.speed,
    if (t.isError) 'error': downloadFailure(t.message),
    'jobId': jobs.pendingDownload(t.comicType.sourceKey, t.id),
  };

  /// A queue entry that cannot run until its source is installed again.
  Map<String, dynamic> unavailableItem(UnavailableDownload t) => {
    'sourceKey': t.sourceKey,
    'comicId': t.comicId,
    'title': t.title,
    'state': 'source_unavailable',
    'progress': 0,
    'paused': true,
    'bytesPerSecond': 0,
    'jobId': jobs.pendingDownload(t.sourceKey, t.comicId),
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
      case final command when SettingsCommands.commands.contains(command):
        return SettingsCommands(request, control, network, source).execute();
      case 'libraries list':
      case 'libraries test':
      case 'libraries add':
      case 'libraries refresh':
      case 'libraries remove':
        return RemoteLibraryCommands(request, control, network).execute();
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
                    ...accountCapabilities(s),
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
        // Imported comics have no source; their details are in the library.
        final Map<String, dynamic> detail;
        if (args[0] == 'local') {
          final comic = imported(args[1]);
          detail = {
            ...comic.toJson(),
            'downloadedChapters': comic.downloadedChapters,
          };
        } else {
          detail = (await details(args[0], args[1])).toJson();
        }
        if (!request.options.containsKey('with-description')) {
          detail.remove('description');
        }
        return CliResult(detail);
      case 'comic chapters':
        final chapters = args[0] == 'local'
            ? imported(args[1]).chapters
            : (await details(args[0], args[1])).chapters;
        return CliResult({
          'sourceKey': args[0],
          'comicId': args[1],
          'chapters': chapters?.toJson(),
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
      case 'data status':
        final recovery = DataRecovery.instance;
        return CliResult({
          'syncPaused': recovery.holdsSync,
          'problems': [
            for (final problem in recovery.problems)
              {
                'file': problem.file,
                'kind': problem.kind.name,
                'original': ?problem.keptAs,
              },
          ],
        });
      case 'data dismiss':
        if (!DataRecovery.instance.problems.any(
          (problem) =>
              problem.file == args[0] &&
              problem.kind == DataProblemKind.damaged,
        )) {
          throw const CliException(
            'not_found',
            'No damaged file has that name. See "data status".',
          );
        }
        DataRecovery.instance.dismiss(args[0]);
        return CliResult({'dismissed': args[0]});
      case 'jobs list':
        return CliResult({'jobs': jobs.all});
      case 'jobs get':
        final job = jobs.find(args[0]);
        if (job == null) {
          throw const CliException('not_found', 'Job not found.');
        }
        return CliResult(job);
      case 'downloads list':
        final tasks = [
          ...local.downloadingTasks.map(queueItem),
          ...local.unavailableDownloads.map(unavailableItem),
        ];
        final offset = request.integer('offset', 0);
        final limit = request.integer('limit', 1000, min: 1, max: 1000);
        return CliResult({
          'total': tasks.length,
          'offset': offset,
          'limit': limit,
          'nextOffset': offset + limit < tasks.length ? offset + limit : null,
          'tasks': tasks.skip(offset).take(limit).toList(),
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
          return CliResult(
            session.statusPage(
              offset: request.integer('offset', 0),
              limit: request.integer('limit', 1000, min: 1, max: 1000),
            ),
          );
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
        final unavailable = local.unavailableDownloads
            .where((t) => t.sourceKey == args[0] && t.comicId == args[1])
            .toList();
        if (matches.isEmpty && unavailable.isEmpty) {
          throw const CliException('not_found', 'Download not found.');
        }
        for (final entry in unavailable) {
          await local.removeUnavailableDownload(entry);
          final id = jobs.pendingDownload(args[0], args[1]);
          if (id != null) await jobs.update(id, 'cancelled');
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
              .map(describeNas)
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
      case 'nas lock':
        final lock = await network(
          NasManager.instance.lockStatus(connection(args[0])),
        );
        return CliResult({
          'locked': lock != null,
          if (lock != null) ...{
            'holder': lock.toJson(),
            'stale': lock.isStale(DateTime.now()),
            'autoExpires': lock.lockId != null,
          },
        });
      case 'nas unlock':
        if (!request.options.containsKey('yes')) {
          throw const CliException(
            'confirmation_required',
            'Stop every device and scheduled task that writes to this NAS, '
                'then rerun with --yes to remove the write lock.',
            exitCode: 2,
          );
        }
        final removed = await network(
          NasManager.instance.forceUnlock(connection(args[0])),
        );
        return CliResult(
          {'removed': removed},
          message: removed
              ? 'NAS write lock removed.'
              : 'This NAS library is not locked.',
        );
      case 'nas upload':
        connection(args[0]);
        final single = args.length == 3 ? localComic(args[1], args[2]) : null;
        return transferJob(
          'nasUpload',
          {
            'connectionId': args[0],
            if (single != null) ...{'sourceKey': args[1], 'comicId': args[2]},
          },
          () async {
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
              if (single != null) {
                await manager.uploadComicDirectory(
                  args[0],
                  single,
                  checkCancelled: control.check,
                );
                return {
                  'uploadedFiles': manager.progress?.uploadedFiles,
                  'skippedFiles': manager.progress?.skippedFiles,
                  'uploadedBytes': manager.progress?.uploadedBytes,
                };
              }
              final r = await manager.syncAll(
                args[0],
                checkCancelled: control.check,
              );
              return {
                'uploadedFiles': r.uploadedFiles,
                'skippedFiles': r.skippedFiles,
                'uploadedBytes': r.totalBytes,
              };
            } on NasPartialSyncError catch (error) {
              throw CliException('nas_partial', error.message);
            } on NasLockBusyError catch (error) {
              // Another device is writing: wait for it, or for its lock to
              // expire. Locks from older clients never expire on their own.
              if (error.autoExpires) {
                throw CliException(
                  'nas_locked',
                  error.message,
                  retryAfter: nasLockHeartbeat,
                );
              }
              throw CliException('nas_unlock_required', error.message);
            } finally {
              manager.removeListener(onProgress);
            }
          },
        );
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
            return {...c.toJson(), 'verified': service.lastDownloadVerified};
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
          // Keep the exclusive worker slot until a restore or commit settles.
          // An outer cancellable wait would leave a background mutation.
          final result = request.command == 'webdav up'
              ? await DataSync().uploadData()
              : await DataSync().downloadData();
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
        if (accountCommands.contains(request.command)) return account();
        if (request.command.startsWith('scheduler ')) return scheduler();
        if (HeadlessLibraryCommands.commands.contains(request.command)) {
          return manageLibrary();
        }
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
    } else if (!await ComicDownloadPlanner.enqueue(
      plan,
      nasConnectionId: nas,
    )) {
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
    final guard = SourceFailureGuard();
    final failures = <Map<String, dynamic>>[];
    final updatedTitles = <String>[];
    // Listed so the caller can retry them or switch to another source.
    void fail(FavoriteItemWithUpdateInfo comic, String error) {
      errors++;
      failures.add({
        'id': comic.id,
        'sourceKey': comic.sourceKey,
        'title': comic.name,
        'error': error,
      });
    }

    for (var i = 0; i < comics.length; i++) {
      control.check();
      final sourceKey = '${comics[i].type.value}';
      if (guard.isBlocked(sourceKey)) {
        fail(comics[i], 'Skipped after repeated failures from this source');
      } else {
        final result = await network(
          updateComic(
            comics[i],
            folder,
            isCancelled: () => control.cancelled || control.timedOut,
          ),
        );
        if (result.errorMessage == null) {
          guard.succeeded(sourceKey);
        } else {
          guard.failed(sourceKey, result.errorMessage);
          fail(comics[i], result.errorMessage!);
        }
        if (result.updated) {
          updated++;
          updatedTitles.add(comics[i].name);
        }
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
      try {
        await engine.init(
          databasePath: '${App.dataPath}/scheduler.db',
          startTimer: false,
          recoverRuns: executing,
          markRunOnStart: sub == 'serve',
          strict: true,
        );
      } on SqliteException catch (e) {
        throw CliException(
          'data_unavailable',
          DataUnavailableException.of('scheduler.db', e).toString(),
          exitCode: 3,
        );
      }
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
    // `update` would otherwise accept a cron expression that never matches,
    // which then runs daily on the fallback.
    if (schedule == null || schedule.validationError() != null) {
      final reason =
          schedule?.validationError() ?? ScheduleSpec.jsonError(json);
      throw CliException(
        'invalid_arguments',
        'Invalid schedule${reason == null ? '' : ': $reason'}. Examples: '
            '{"type":"interval","intervalSeconds":3600}, '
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
    if (nas != null && nas is! String) {
      throw const CliException(
        'invalid_arguments',
        'nasConnectionId must be a string.',
        exitCode: 2,
      );
    }
    if (nas is String) connection(nas);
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
