import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:uuid/uuid.dart';
import 'account_commands.dart'
    show accountWriteCommands, keepsAnswerWhenStopped;
import 'cli.dart';
import 'jobs.dart';
import 'policy.dart';
import 'credentials.dart';

export 'policy.dart' show ServiceQueuePolicy;

typedef ServiceExecutor =
    Future<CliResult> Function(
      CliRequest,
      CliControl,
      void Function(Map<String, dynamic>) report,
    );

class ServiceRequest {
  ServiceRequest(
    this.id,
    this.request, {
    this.origin = 'api',
    this.idempotencyKey,
  });
  final String id;
  final CliRequest request;
  final String origin;

  /// Client-supplied key; resubmitting the same key returns this request.
  final String? idempotencyKey;

  /// The request came with a password or key, which is only held in memory.
  bool hadSecrets = false;

  // Further client keys assigned when active download drains coalesce.
  // Like the original key, these are private and expire with this record.
  final Set<String> _aliases = {};

  /// Read results are not journaled. After a restart their result is gone.
  bool resultExpired = false;
  final control = CliControl();
  String state = 'queued';
  String createdAt = DateTime.now().toUtc().toIso8601String();
  String updatedAt = DateTime.now().toUtc().toIso8601String();
  late DateTime queueDeadline;
  late Duration? executionTimeout;
  DateTime? startedAt;
  DateTime? executionDeadline;
  Map<String, dynamic>? progress;
  CliResult? result;
  bool savingResult = false;
  String? _stateDuringSave;
  bool _accepted = false;
  Timer? _queueTimer;
  Future<void>? running;
  Future<void>? _acceptance;

  bool get isEnqueueOnly =>
      request.command == 'downloads add' &&
      request.options.containsKey('enqueue-only');
  bool get isRead =>
      ServiceQueue._reads.contains(request.command) || isEnqueueOnly;

  /// Long scans that must not occupy every query slot.
  bool get isHeavy => isScanRequest(request.command, request.options);

  /// Read-only results that are cheap to keep in memory only.
  bool get isVolatileResult =>
      isRead &&
      !isEnqueueOnly &&
      !request.command.startsWith('downloads ') &&
      (!request.command.startsWith('sources ') ||
          request.command == 'sources available');

  /// Identical requests of these commands share one execution.
  bool get isCacheable =>
      ServiceQueue._cacheable.contains(request.command) &&
      !request.options.containsKey('resume');

  /// Arguments that identify the work, without queue/execution budgets.
  String get cacheKey {
    final options = Map.of(request.options)
      ..remove('timeout')
      ..remove('queue-timeout');
    final keys = options.keys.toList()..sort();
    return jsonEncode([
      request.command,
      request.arguments,
      [for (final k in keys) '$k=${options[k]}'],
    ]);
  }

  bool get isBackground =>
      origin == 'scheduler' ||
      origin == 'download-session' ||
      ServiceQueue._background.contains(request.command);
  String get priority => isBackground
      ? 'background'
      : isRead
      ? 'interactive'
      : 'normal';
  Map<String, dynamic> summary() => {
    'id': id,
    'command': request.command,
    if (request.command.startsWith('sources ') && request.arguments.isNotEmpty)
      'sourceKey': request.arguments.first,
    'origin': origin,
    'priority': priority,
    'state': savingResult ? _stateDuringSave : state,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'queueDeadlineAt': queueDeadline.toIso8601String(),
    'timeoutMs': executionTimeout?.inMilliseconds,
    if (result?.code != null) 'stopReason': result!.code,
    if (startedAt != null) 'startedAt': startedAt!.toIso8601String(),
    if (executionDeadline != null)
      'executionDeadlineAt': executionDeadline!.toIso8601String(),
    if (state == 'running')
      'stopRequested': control.cancelled || control.timedOut,
  };
  Map<String, dynamic> publicJson() => {
    ...summary(),
    if (progress != null) 'progress': progress,
    if (result != null && !savingResult) 'result': result!.toJson(),
    if (result != null && !savingResult) 'exitCode': result!.exitCode,
    if (resultExpired) 'resultExpired': true,
    if (resultExpired) 'exitCode': exitCodeWithoutResult,
  };

  /// Exit code kept for expired read results so clients still see success.
  int? exitCodeWithoutResult;

  Map<String, dynamic> privateJson() {
    final keep = result != null && !(isVolatileResult && result!.exitCode == 0);
    return {
      ...summary(),
      'state': state,
      if (keep) 'result': result!.toJson(),
      if (result != null)
        'exitCode': result!.exitCode
      else if (exitCodeWithoutResult != null)
        'exitCode': exitCodeWithoutResult,
      if (idempotencyKey != null) 'idempotencyKey': idempotencyKey,
      if (hadSecrets) 'hadSecrets': true,
      if (_aliases.isNotEmpty) 'idempotencyAliases': _aliases.toList(),
      'args': request.toArguments(),
    };
  }
}

/// Queries bypass queued writes and share ordinary transfers. Import/reload
/// still requires an exclusive barrier. Aging and a bounded query burst let
/// exclusive changes eventually acquire that barrier without queue-head stalls.
class ServiceQueue {
  ServiceQueue({
    required this.directory,
    required this.execute,
    this.onCancel,
    this.policy = const ServiceQueuePolicy(),
  });
  final String directory;
  final ServiceExecutor execute;
  final void Function(ServiceRequest)? onCancel;
  final ServiceQueuePolicy policy;
  final Map<String, ServiceRequest> records = {};
  final List<ServiceRequest> _pending = [];
  final Set<ServiceRequest> _readers = {};
  final Set<Future<void>> _finishing = {};
  ServiceRequest? _writer;
  bool _stopping = false;
  bool _pausedForLoad = false;
  int _queryBurst = 0;
  Timer? _wake;

  static const _reads = {
    'help',
    'sources list',
    'sources status',
    'search',
    'multi-search',
    'ranking options',
    'ranking get',
    'categories list',
    'categories options',
    'categories get',
    'tags resolve',
    'tags search',
    'comic get',
    'comic chapters',
    'library list',
    'favorites list',
    'history list',
    'library size',
    'image-favorites list',
    'network-favorites folders',
    'network-favorites list',
    'comments list',
    'data status',
    'jobs list',
    'jobs get',
    'downloads list',
    'downloads start',
    'downloads status',
    'downloads stop',
    'downloads resume',
    // These only mark the queue, so they must not wait behind the download
    // they are meant to pause or reorder.
    'downloads pause',
    'downloads unpause',
    'downloads move',
    'nas list',
    'nas get',
    'webdav get',
    'webdav test',
    'settings list',
    'settings get',
    'nas test',
    'nas library',
    'nas lock',
    'libraries list',
    'libraries test',
    'scheduler list',
    'scheduler types',
    'scheduler history',
    'sources available',
    'explore list',
    'explore get',
    'comic pages',
    'comic image',
    'favorites find',
    'updates status',
    'notify get',
  };
  static const _cacheable = {
    'search',
    'multi-search',
    'ranking options',
    'ranking get',
    'categories list',
    'categories options',
    'categories get',
    'tags resolve',
    'tags search',
    'comic get',
    'comic chapters',
    'explore list',
    'explore get',
    'comic pages',
  };

  /// Account commands carry credentials that are never journaled.
  static const _accountCommands = {
    'sources login',
    'sources logout',
    'sources verify',
    'sources reauth',
  };
  static const _background = {
    'nas upload',
    'nas download',
    'nas test',
    'nas library',
    'nas lock',
    'nas unlock',
    'webdav up',
    'webdav test',
  };
  static const _transferWrites = {
    'downloads add',
    'downloads run',
    'downloads step',
    'nas upload',
    'nas download',
    'scheduler run',
    'scheduler rundue',
    // Short favorite/history edits may run beside queries: each database
    // change is a single synchronous step in the worker isolate.
    'favorites add',
    'favorites remove',
    'favorites move',
    'favorites create-folder',
    'favorites rename-folder',
    'favorites delete-folder',
    'history remove',
    'updates mark-read',
    'notify test',
    'library import',
    'library restore',
    'library export',
    'image-favorites add',
  };

  static CliRequest validate(
    List<dynamic> args, {
    bool allowLogin = false,
    bool allowInternal = false,
  }) {
    if (args.isEmpty ||
        args.length > 64 ||
        args.any((e) => e is! String) ||
        args.fold<int>(0, (n, e) => n + (e as String).length) > 65536) {
      throw const CliException(
        'invalid_arguments',
        'Expected a bounded array of command strings.',
        exitCode: 2,
      );
    }
    final request = CliRequest.parse(args.cast<String>());
    if (request.command == 'downloads step' && !allowInternal) {
      throw const CliException(
        'invalid_arguments',
        'Internal download operation.',
      );
    }
    if (request.options.keys.any(
      (k) => k == 'credentials-file' || k == 'credentials-stdin',
    )) {
      throw const CliException(
        'invalid_arguments',
        'The service does not read credential files. Send a secrets object with the request.',
        exitCode: 2,
      );
    }
    if (request.options.containsKey('webhook')) {
      throw const CliException(
        'invalid_arguments',
        'A webhook address works like a password. Send it as the request\'s '
            'secrets object: {"webhook":"https://..."}.',
        exitCode: 2,
      );
    }
    final splitAt = args.indexOf('--');
    final optionTokens = splitAt < 0 ? args : args.sublist(0, splitAt);
    if (request.command == 'service serve' ||
        request.command == 'scheduler serve' ||
        request.options.keys.any(localOnlyOptions.contains) ||
        optionTokens.any((a) => a == '--headless' || a == '--help')) {
      throw const CliException(
        'invalid_arguments',
        'Service requests cannot change runtime options or start another service.',
        exitCode: 2,
      );
    }
    if (request.command == 'sources login' && !allowLogin) {
      throw const CliException(
        'credentials_required',
        'Send the account as the request\'s secrets object: '
            '{"username","password"} or {"cookies":[...]}. To have the user '
            'type it in a browser instead, ask the gateway for a login link '
            '(venera_source_login or POST /v1/login-links).',
        exitCode: 2,
      );
    }
    return request;
  }

  Duration _queueLimit(ServiceRequest r) {
    if (r.request.options.containsKey('queue-timeout')) {
      return Duration(
        seconds: r.request.integer('queue-timeout', 30, min: 1, max: 86400),
      );
    }
    return r.isBackground
        ? policy.backgroundQueueTimeout
        : r.isRead || r.request.command == 'sources login'
        ? policy.queryQueueTimeout
        : policy.commandQueueTimeout;
  }

  Duration? _executionLimit(ServiceRequest r) =>
      r.origin == 'download-session' && r.request.command == 'downloads step'
      ? null
      : r.request.options.containsKey('timeout')
      ? Duration(seconds: r.request.integer('timeout', 60, min: 1, max: 86400))
      : policy.executionTimeout ??
            defaultExecutionTimeout(
              r.request.command,
              options: r.request.options,
            );

  bool get stopping => _stopping;
  bool get hasScheduledBatch => records.values.any(
    (r) => r.origin == 'scheduler' && ['queued', 'running'].contains(r.state),
  );
  Map<String, dynamic> get status => {
    'pid': pid,
    'queued': _pending.length,
    'queuedByPriority': {
      for (final priority in ['interactive', 'normal', 'background'])
        priority: _pending.where((r) => r.priority == priority).length,
    },
    'activeRequestId': _writer?.id,
    'activeQueries': _readers.map((r) => r.id).toList(),
    'stopping': _stopping,
    'queuePolicy': {
      'maxConcurrentQueries': policy.maxConcurrentQueries,
      'maxHeavyQueries': policy.maxHeavyQueries,
      'maxBackgroundQueries': 1,
      'resultCacheTtlMs': policy.resultCacheTtl.inMilliseconds,
      'apiResultRetentionMs': policy.apiResultRetention.inMilliseconds,
      'maxPending': policy.maxPending,
      'reservedInteractivePending': policy.reservedInteractivePending,
      'maxBackgroundPending': policy.maxBackgroundPending,
      'queryQueueTimeoutMs': policy.queryQueueTimeout.inMilliseconds,
      'commandQueueTimeoutMs': policy.commandQueueTimeout.inMilliseconds,
      'backgroundQueueTimeoutMs': policy.backgroundQueueTimeout.inMilliseconds,
      'writerAgingMs': policy.writerAging.inMilliseconds,
    },
  };

  Future<void> load() async {
    _pausedForLoad = true;
    final file = File('$directory/service_requests.json');
    if (!await file.exists()) return;
    // Decode here: readAsString reports invalid UTF-8 (a write cut inside a
    // character) as a FileSystemException.
    final bytes = await file.readAsBytes();
    Object? raw;
    try {
      raw = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      raw = null;
    }
    if (raw is! List) {
      await setAsideDamagedFile(file);
      return;
    }
    var skipped = 0;
    for (final item in raw) {
      try {
        _loadRecord(item);
      } catch (_) {
        // One bad or outdated record (for example a command removed in a
        // newer version) must not discard the rest of the journal.
        skipped++;
      }
    }
    if (skipped > 0) {
      stderr.writeln('Skipped $skipped unreadable service request records');
    }
    // Expired work must never execute after a long outage, including journals
    // from older versions which did not persist an explicit queue deadline.
    for (final r in _pending.toList()) {
      if (!r.queueDeadline.isAfter(DateTime.now().toUtc())) await _expire(r);
    }
    await _save();
  }

  void _loadRecord(Object? item) {
    final map = Map<String, dynamic>.from(item as Map);
    final r = ServiceRequest(
      map['id'] as String,
      validate(
        map['args'] as List,
        allowLogin: true,
        allowInternal: map['origin'] == 'download-session',
      ),
      origin: map['origin'] as String? ?? 'api',
      idempotencyKey: map['idempotencyKey'] as String?,
    );
    r.hadSecrets = map['hadSecrets'] == true;
    r._aliases.addAll(
      (map['idempotencyAliases'] as List? ?? const []).cast<String>(),
    );
    r.state = map['state'] == 'running'
        ? 'interrupted'
        : map['state'] as String;
    r.createdAt = map['createdAt'] as String;
    r.updatedAt = map['updatedAt'] as String;
    r.queueDeadline =
        DateTime.tryParse(map['queueDeadlineAt'] as String? ?? '') ??
        DateTime.parse(r.createdAt).toUtc().add(_queueLimit(r));
    r.executionTimeout = map['timeoutMs'] is int
        ? Duration(milliseconds: map['timeoutMs'] as int)
        : _executionLimit(r);
    r.startedAt = DateTime.tryParse(map['startedAt'] as String? ?? '');
    r.executionDeadline = DateTime.tryParse(
      map['executionDeadlineAt'] as String? ?? '',
    );
    if (map['result'] is Map) {
      final result = map['result'] as Map;
      r.result = CliResult(
        result['data'],
        status: result['status'] as String,
        code: result['code'] as String?,
        message: result['message'] as String,
        exitCode: map['exitCode'] as int? ?? 1,
      );
    } else if (!['queued', 'running', 'interrupted'].contains(r.state)) {
      r.resultExpired = true;
      r.exitCodeWithoutResult = map['exitCode'] as int?;
    }
    if (_accountCommands.contains(r.request.command) &&
        ['queued', 'interrupted'].contains(r.state)) {
      r.state = 'interrupted';
      r.result = const CliResult(
        null,
        status: 'error',
        code: 'interrupted',
        message:
            'Account operation interrupted. Check source status and explicitly resubmit; credentials are never journaled.',
        exitCode: 1,
      );
    }
    if (map['state'] == 'running' &&
        accountWriteCommands.contains(r.request.command)) {
      r.result = const CliResult(
        null,
        status: 'error',
        code: 'outcome_unknown',
        message:
            'The worker stopped while this change was being sent. Read the current state before sending it again.',
        exitCode: 1,
      );
    }
    if (r.hadSecrets &&
        r.result == null &&
        ['queued', 'interrupted'].contains(r.state)) {
      r.state = 'interrupted';
      r.result = const CliResult(
        null,
        status: 'error',
        code: 'interrupted',
        message:
            'The worker stopped before this request finished. Check what it changed, then resubmit it with its secrets.',
        exitCode: 1,
      );
    }
    if (r.state == 'interrupted' && r.result == null) {
      r.result = const CliResult(
        null,
        status: 'error',
        code: 'interrupted',
        message:
            'The worker stopped while this request was running. Check what it changed before resubmitting.',
        exitCode: 1,
      );
    }
    r._accepted = true;
    records[r.id] = r;
    if (r.state == 'queued') _pending.add(r);
  }

  void start() {
    _pausedForLoad = false;
    for (final r in _pending) {
      _armQueueTimer(r);
    }
    _pump();
  }

  // Reserve keys synchronously, even while the original submission is still
  // being journaled. Concurrent retries must wait for the same durable write.
  final Map<String, Future<void>> _aliasWrites = {};

  Future<void> _persistAlias(ServiceRequest record, String key) async {
    try {
      await record._acceptance;
      record._aliases.add(key);
      await _save();
    } catch (_) {
      record._aliases.remove(key);
      rethrow;
    } finally {
      _aliasWrites.remove(key);
    }
  }

  Future<ServiceRequest> submit(
    List<dynamic> args, {
    String origin = 'api',
    SourceCredentials? credentials,
    Object? secrets,
    String? idempotencyKey,
  }) async {
    if (_stopping) throw const CliException('stopping', 'Worker is stopping.');
    if (idempotencyKey != null &&
        (idempotencyKey.isEmpty ||
            idempotencyKey.length > 128 ||
            !RegExp(r'^[\x21-\x7e]+$').hasMatch(idempotencyKey))) {
      throw const CliException(
        'invalid_arguments',
        'Idempotency keys are 1–128 visible ASCII characters.',
        exitCode: 2,
      );
    }
    final request = validate(
      args,
      allowLogin: credentials != null || secrets != null,
      allowInternal: origin == 'download-session',
    );
    if (secrets != null) {
      if (!secretCommands.containsKey(request.command) || credentials != null) {
        throw CliException(
          'invalid_arguments',
          '${request.command} takes no secrets.',
          exitCode: 2,
        );
      }
      // A retry would be matched without comparing the secrets, so a corrected
      // password would silently return the old result.
      if (idempotencyKey != null) {
        throw const CliException(
          'invalid_arguments',
          'An idempotency key cannot be used with secrets.',
          exitCode: 2,
        );
      }
      if (request.command == 'sources login') {
        credentials = SourceCredentials.parse(secrets);
      } else {
        request.secrets = checkSecrets(secrets);
      }
    }
    if (idempotencyKey != null && credentials == null) {
      final pending = _aliasWrites[idempotencyKey];
      if (pending != null) await pending;
      final previous = records.values
          .where(
            (r) =>
                r.idempotencyKey == idempotencyKey ||
                r._aliases.contains(idempotencyKey),
          )
          .firstOrNull;
      if (previous != null) {
        final candidate = ServiceRequest('', request, origin: origin);
        if (previous.cacheKey != candidate.cacheKey) {
          throw const CliException(
            'idempotency_conflict',
            'This idempotency key was used for a different command.',
            exitCode: 2,
          );
        }
        await previous._acceptance;
        return previous;
      }
    }
    // 带幂等键的请求总是建立自己的记录，这样用同一个键重试时能找回它；
    // 合并到别人的相同查询会让这个键没有记录。
    if (credentials == null && origin == 'api' && idempotencyKey == null) {
      final candidate = ServiceRequest('', request, origin: origin);
      if (candidate.isCacheable) {
        final key = candidate.cacheKey;
        final now = DateTime.now().toUtc();
        final shared = records.values.where((r) {
          if (r.origin != 'api' || !r.isCacheable || r.cacheKey != key) {
            return false;
          }
          // Joining a request that is stopping would return its cancellation.
          if (r.control.cancelled || r.control.timedOut) return false;
          if (['queued', 'running'].contains(r.state)) return true;
          return r.state == 'completed' &&
              r.result != null &&
              now.difference(DateTime.parse(r.updatedAt)) <
                  policy.resultCacheTtl;
        }).lastOrNull;
        if (shared != null) {
          await shared._acceptance;
          return shared;
        }
      }
    }
    if (request.command == 'downloads run') {
      final existing = records.values
          .where(
            (r) =>
                r.request.command == 'downloads run' &&
                ['queued', 'running'].contains(r.state) &&
                !r.control.cancelled &&
                !r.control.timedOut,
          )
          .firstOrNull;
      if (existing != null) {
        if (idempotencyKey == null) {
          await existing._acceptance;
        } else {
          final write = _persistAlias(existing, idempotencyKey);
          _aliasWrites[idempotencyKey] = write;
          await write;
        }
        return existing;
      }
    }
    if (credentials != null && request.command != 'sources login') {
      throw const CliException(
        'invalid_arguments',
        'Credentials are only accepted for source login.',
        exitCode: 2,
      );
    }
    request.credentials = credentials;
    final r = ServiceRequest(
      const Uuid().v4(),
      request,
      origin: origin,
      idempotencyKey: idempotencyKey,
    )..hadSecrets = credentials != null || request.secrets != null;
    final nonInteractive = _pending
        .where((r) => r.priority != 'interactive')
        .length;
    final background = _pending.where((r) => r.isBackground).length;
    if (_pending.length >= policy.maxPending ||
        (r.priority != 'interactive' &&
            nonInteractive >=
                policy.maxPending - policy.reservedInteractivePending) ||
        (r.isBackground && background >= policy.maxBackgroundPending)) {
      throw const CliException(
        'queue_full',
        'The command queue is full for this priority.',
      );
    }
    r.queueDeadline = DateTime.parse(r.createdAt).add(_queueLimit(r));
    r.executionTimeout = _executionLimit(r);
    records[r.id] = r;
    _pending.add(r);
    try {
      r._acceptance = _save();
      await r._acceptance;
    } catch (_) {
      _pending.remove(r);
      records.remove(r.id);
      rethrow;
    }
    r._accepted = true;
    _armQueueTimer(r);
    _pump();
    return r;
  }

  void _armQueueTimer(ServiceRequest r) {
    r._queueTimer?.cancel();
    if (_stopping || r.state != 'queued') return;
    final remaining = r.queueDeadline.difference(DateTime.now().toUtc());
    r._queueTimer = Timer(remaining.isNegative ? Duration.zero : remaining, () {
      final future = _expire(r);
      _finishing.add(future);
      unawaited(future.whenComplete(() => _finishing.remove(future)));
    });
  }

  Future<void> _expire(ServiceRequest r) async {
    if (!_pending.remove(r)) return;
    r._queueTimer?.cancel();
    await _finish(
      r,
      const CliResult(
        null,
        status: 'error',
        code: 'queue_timeout',
        message: 'Request expired in the queue without executing.',
        exitCode: 124,
      ),
    );
    _pump();
  }

  Future<ServiceRequest> cancel(String id) async {
    final r = records[id];
    if (r == null) throw const CliException('not_found', 'Request not found.');
    if (r.state == 'queued' && _pending.remove(r)) {
      r._queueTimer?.cancel();
      await _finish(
        r,
        const CliResult(
          null,
          status: 'error',
          code: 'cancelled',
          message: 'Cancelled before execution.',
          exitCode: 130,
        ),
      );
      _pump();
    } else if (r.state == 'running') {
      r.control.cancelled = true;
      onCancel?.call(r);
    }
    return r;
  }

  Duration _age(ServiceRequest r) =>
      DateTime.now().toUtc().difference(DateTime.parse(r.createdAt));
  ServiceRequest? _nextWrite() {
    final writes = _pending.where((r) => r._accepted && !r.isRead).toList();
    final now = DateTime.now().toUtc();
    writes.sort((a, b) {
      int rank(ServiceRequest r) =>
          now.difference(DateTime.parse(r.createdAt)) >= policy.writerAging
          ? 0
          : r.isBackground
          ? 2
          : 1;
      final order = rank(a).compareTo(rank(b));
      return order != 0 ? order : a.createdAt.compareTo(b.createdAt);
    });
    return writes.isEmpty ? null : writes.first;
  }

  ServiceRequest? _nextRead() {
    final reads = _pending.where((r) => r._accepted && r.isRead).toList();
    final heavyFull =
        _readers.where((r) => r.isHeavy).length >= policy.maxHeavyQueries;
    for (final r in reads) {
      if (!r.isBackground && !r.isEnqueueOnly && !(heavyFull && r.isHeavy)) {
        return r;
      }
    }
    if (!_readers.any((r) => r.isEnqueueOnly)) {
      final enqueue = reads.where((r) => r.isEnqueueOnly).firstOrNull;
      if (enqueue != null) return enqueue;
    }
    if (_readers.where((r) => r.isBackground).isNotEmpty) return null;
    return reads.where((r) => r.isBackground).firstOrNull;
  }

  void _wakeAfter(Duration delay) {
    if (_stopping) return;
    _wake = Timer(delay.isNegative ? Duration.zero : delay, _pump);
  }

  void _pump() {
    if (_stopping || _pausedForLoad) return;
    _wake?.cancel();
    final write = _nextWrite();
    final exclusive =
        write != null && !_transferWrites.contains(write.request.command);
    final grace = write?.isBackground == true
        ? policy.writerAging
        : policy.exclusiveGrace;
    final barrier =
        _writer == null &&
        exclusive &&
        (_age(write) >= grace || _queryBurst >= policy.queryBurstLimit);
    final readsAllowed = _writer == null
        ? !barrier
        : _transferWrites.contains(_writer!.request.command);
    if (readsAllowed) {
      while (_readers.length < policy.maxConcurrentQueries) {
        final next = _nextRead();
        if (next == null) break;
        _start(next);
        if (!next.isBackground) _queryBurst++;
      }
    }
    if (_writer != null || write == null) {
      if (write == null) _queryBurst = 0;
      return;
    }
    if (exclusive && _readers.isNotEmpty) {
      if (!barrier) _wakeAfter(grace - _age(write));
      return;
    }
    final interactiveWork =
        _readers.any((r) => !r.isBackground) ||
        _pending.any((r) => r._accepted && r.isRead && !r.isBackground);
    if (write.isBackground &&
        interactiveWork &&
        _age(write) < policy.backgroundDeferral) {
      _wakeAfter(policy.backgroundDeferral - _age(write));
      return;
    }
    _start(write);
    _queryBurst = 0;
  }

  void _start(ServiceRequest r) {
    if (!_pending.remove(r)) return;
    r._queueTimer?.cancel();
    if (!r.queueDeadline.isAfter(DateTime.now().toUtc())) {
      final future = _finish(
        r,
        const CliResult(
          null,
          status: 'error',
          code: 'queue_timeout',
          message: 'Request expired in the queue without executing.',
          exitCode: 124,
        ),
      );
      _finishing.add(future);
      unawaited(
        future.whenComplete(() {
          _finishing.remove(future);
          _pump();
        }),
      );
      return;
    }
    if (r.isRead) {
      _readers.add(r);
    } else {
      _writer = r;
    }
    r.state = 'running';
    r.startedAt = DateTime.now().toUtc();
    r.executionDeadline = r.executionTimeout == null
        ? null
        : r.startedAt!.add(r.executionTimeout!);
    r.running = _run(r).whenComplete(() {
      _readers.remove(r);
      if (identical(_writer, r)) _writer = null;
      _pump();
    });
  }

  Future<void> _run(ServiceRequest r) async {
    r.updatedAt = r.startedAt!.toIso8601String();
    Timer? timeout;
    var result = await cliGuard(() async {
      await _save();
      r.control.check();
      if (r.executionTimeout != null) {
        r.executionDeadline = DateTime.now().toUtc().add(r.executionTimeout!);
        timeout = Timer(r.executionTimeout!, () {
          r.control.timedOut = true;
          onCancel?.call(r);
        });
      }
      // The executor keeps its slot until safe cleanup/rollback settles. It
      // must not be abandoned by Future.timeout on a mutating operation.
      final outcome = await execute(r.request, r.control, (progress) {
        r.progress = progress;
        r.updatedAt = DateTime.now().toUtc().toIso8601String();
      });
      if (!keepsAnswerWhenStopped(
        r.request.command,
        outcome.code,
        outcome.exitCode,
      )) {
        r.control.check();
      }
      // A page image carries up to 1200 KiB as base64. The gateway still
      // reads at most 2 MiB for one response, and these are never journaled.
      final limit = r.request.command == 'comic image'
          ? 1792 * 1024
          : 1024 * 1024;
      if (utf8.encode(jsonEncode(outcome.toJson())).length > limit) {
        throw const CliException(
          'result_too_large',
          'Use a smaller query page.',
        );
      }
      return outcome;
    });
    timeout?.cancel();
    // A transport may fail while cancellation/timeout is taking effect. Keep
    // the terminal reason consistent with the stop that was requested.
    final completed = result;
    result = await cliGuard(() async {
      if (completed.code == 'persistence_failed') return completed;
      if (keepsAnswerWhenStopped(
        r.request.command,
        completed.code,
        completed.exitCode,
      )) {
        return completed;
      }
      r.control.check();
      return completed;
    });
    if (result.exitCode != 0 &&
        utf8.encode(jsonEncode(result.toJson())).length > 1024 * 1024) {
      result = const CliResult(
        null,
        status: 'error',
        code: 'result_too_large',
        message: 'The command error exceeded the service response limit.',
        exitCode: 1,
      );
    }
    await _finish(r, result);
  }

  Future<void> _finish(ServiceRequest r, CliResult result) async {
    r.request.credentials = null;
    r.request.secrets = null;
    r._stateDuringSave = r.state;
    r.savingResult = true;
    r.result = result;
    r.state = result.exitCode == 0
        ? 'completed'
        : ['cancelled', 'timeout'].contains(result.code)
        ? 'cancelled'
        : 'failed';
    r.updatedAt = DateTime.now().toUtc().toIso8601String();
    try {
      await _save();
    } catch (_) {
      r.state = 'failed';
      r.result = const CliResult(
        null,
        status: 'error',
        code: 'persistence_failed',
        message: 'Could not persist the final request state.',
        exitCode: 1,
      );
    } finally {
      r.savingResult = false;
    }
  }

  Future<void> shutdown() async {
    _stopping = true;
    _wake?.cancel();
    for (final r in _pending) {
      r._queueTimer?.cancel();
    }
    for (final r in _pending.toList()) {
      if (r.hadSecrets) {
        _pending.remove(r);
        await _finish(
          r,
          const CliResult(
            null,
            status: 'error',
            code: 'interrupted',
            message: 'Worker stopped before this request ran. Resubmit it.',
            exitCode: 1,
          ),
        );
      }
    }
    final active = [..._readers, if (_writer != null) _writer!];
    for (final r in active) {
      r.control.cancelled = true;
      onCancel?.call(r);
    }
    await Future.wait(active.map((r) => r.running!));
    await Future.wait(_finishing.toList());
    await _save();
  }

  Future<void>? _inflight;
  Completer<void>? _queuedSave;

  /// Persists the journal. Saves requested while a write is in progress are
  /// coalesced into one follow-up write that includes all of their changes.
  Future<void> _save() {
    if (_inflight == null) return _startSave();
    final queued = _queuedSave ??= Completer<void>();
    return queued.future;
  }

  Future<void> _startSave() {
    final write = _writeJournal();
    _inflight = write;
    unawaited(
      write.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        _inflight = null;
        final queued = _queuedSave;
        if (queued != null) {
          _queuedSave = null;
          _startSave().then(queued.complete, onError: queued.completeError);
        }
      }),
    );
    return write;
  }

  bool _retain(ServiceRequest r, DateTime now, Map<String, int> counts) {
    if (['queued', 'running'].contains(r.state)) return true;
    final group = r.origin == 'api' ? 'api' : 'internal';
    if (group == 'api' &&
        now.difference(DateTime.parse(r.updatedAt)) <
            policy.apiResultRetention &&
        (counts['recent'] = (counts['recent'] ?? 0) + 1) <= 1000) {
      return true;
    }
    return (counts[group] = (counts[group] ?? 0) + 1) <=
        policy.terminalRecordLimit;
  }

  Future<void> _writeJournal() {
    final now = DateTime.now().toUtc();
    final counts = <String, int>{};
    final ordered = records.values.toList()
      ..sort((a, b) => a.updatedAt.compareTo(b.updatedAt));
    final retained = ordered.reversed
        .where((r) => _retain(r, now, counts))
        .toList()
        .reversed
        .toList();
    final retainedIds = retained.map((r) => r.id).toSet();
    records.removeWhere((id, _) => !retainedIds.contains(id));
    final contents = jsonEncode(retained.map((r) => r.privateJson()).toList());
    return () async {
      final temp = File('$directory/service_requests.json.tmp');
      await temp.writeAsString(contents, flush: true);
      if (!Platform.isWindows) await Process.run('chmod', ['600', temp.path]);
      await temp.rename('$directory/service_requests.json');
    }();
  }
}
