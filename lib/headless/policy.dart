/// Keep command routing, execution deadlines and worker slot accounting in
/// agreement. A single-page filter without a scan option stays lightweight.
const filterCommands = {'search', 'categories get', 'tags search'};
const filterScanOptions = {
  'scan-pages',
  'scan-budget',
  'limit',
  'offset',
  'start',
};

bool isScanRequest(String command, Map<String, String> options) =>
    command == 'multi-search' ||
    (filterCommands.contains(command) &&
        options.containsKey('filter') &&
        filterScanOptions.any(
          (key) => key == 'start'
              ? (options[key] ?? 'current') != 'current'
              : options.containsKey(key),
        ));

/// Explicit limits also apply to one-shot CLI commands. Downloads use idle
/// detection by default; other ordinary requests retain an execution budget.
Duration? defaultExecutionTimeout(
  String command, {
  Map<String, String> options = const {},
}) {
  if ([
    'service serve',
    'scheduler serve',
    'help',
    'downloads add',
    'downloads run',
  ].contains(command)) {
    return null;
  }
  if (['nas upload', 'nas download'].contains(command)) {
    return const Duration(hours: 6);
  }
  if ([
    'library import',
    'library restore',
    'library export',
    'library delete',
  ].contains(command)) {
    return const Duration(hours: 1);
  }
  if (command == 'library size') return const Duration(minutes: 5);
  if (['scheduler run', 'scheduler rundue'].contains(command)) {
    return const Duration(hours: 1);
  }
  if ([
    'webdav up',
    'webdav down',
    'updatescript all',
    'updatesubscribe',
  ].contains(command)) {
    return const Duration(minutes: 5);
  }
  if ([
    'sources install',
    'sources update',
    'sources available',
    'comic image',
  ].contains(command)) {
    return const Duration(minutes: 2);
  }
  // Scans stop on their own --scan-budget (default 240 s) and return what
  // they found; the hard limit leaves room for that partial result.
  if (isScanRequest(command, options)) {
    return const Duration(minutes: 6);
  }
  if ([
        'nas test',
        'nas library',
        'nas lock',
        'nas unlock',
        'webdav test',
      ].contains(command) ||
      options.containsKey('test')) {
    return const Duration(minutes: 2);
  }
  return const Duration(minutes: 1);
}

class ServiceQueuePolicy {
  const ServiceQueuePolicy({
    this.queryQueueTimeout = const Duration(seconds: 30),
    this.commandQueueTimeout = const Duration(minutes: 10),
    this.backgroundQueueTimeout = const Duration(hours: 1),
    this.executionTimeout,
    this.exclusiveGrace = const Duration(seconds: 1),
    this.backgroundDeferral = const Duration(seconds: 2),
    this.writerAging = const Duration(seconds: 30),
    this.queryBurstLimit = 8,
    this.maxPending = 256,
    this.reservedInteractivePending = 32,
    this.maxBackgroundPending = 192,
    this.maxConcurrentQueries = 4,
    this.maxHeavyQueries = 2,
    this.resultCacheTtl = Duration.zero,
    this.apiResultRetention = const Duration(minutes: 15),
    this.terminalRecordLimit = 100,
  }) : assert(maxPending > reservedInteractivePending),
       assert(maxConcurrentQueries > 0),
       assert(maxHeavyQueries > 0),
       assert(reservedInteractivePending >= 0),
       assert(maxBackgroundPending > 0),
       assert(maxBackgroundPending <= maxPending - reservedInteractivePending);

  final Duration queryQueueTimeout;
  final Duration commandQueueTimeout;
  final Duration backgroundQueueTimeout;
  final Duration? executionTimeout;
  final Duration exclusiveGrace;
  final Duration backgroundDeferral;
  final Duration writerAging;
  final int queryBurstLimit;
  final int maxPending;
  final int reservedInteractivePending;
  final int maxBackgroundPending;

  /// Queries running at once (search, details, lists).
  final int maxConcurrentQueries;

  /// Long scans (multi-search, multi-page filters) running at once, within
  /// [maxConcurrentQueries], so they cannot occupy every query slot.
  final int maxHeavyQueries;

  /// Identical read-only source queries completed within this window return
  /// the earlier request instead of contacting the source again. Off by
  /// default, so a repeated query always sees fresh data; identical queries
  /// that are still queued or running are shared regardless.
  final Duration resultCacheTtl;

  /// API request results are kept at least this long for polling clients,
  /// even when internal scheduler or download records churn.
  final Duration apiResultRetention;

  /// Terminal records kept per origin group (API, internal) beyond retention.
  final int terminalRecordLimit;

  /// Reads `VENERA_QUERY_SLOTS` and `VENERA_HEAVY_QUERY_SLOTS` (1–16), and
  /// `VENERA_RESULT_CACHE_SECONDS` (0–600, default 0).
  factory ServiceQueuePolicy.fromEnvironment(Map<String, String> env) {
    int read(String name, int fallback) {
      final value = int.tryParse(env[name] ?? '');
      if (value == null || value < 1 || value > 16) return fallback;
      return value;
    }

    final queries = read('VENERA_QUERY_SLOTS', 4);
    final heavy = read('VENERA_HEAVY_QUERY_SLOTS', 2);
    final cache = int.tryParse(env['VENERA_RESULT_CACHE_SECONDS'] ?? '');
    return ServiceQueuePolicy(
      maxConcurrentQueries: queries,
      maxHeavyQueries: heavy > queries ? queries : heavy,
      resultCacheTtl: Duration(
        seconds: cache == null || cache < 0 || cache > 600 ? 0 : cache,
      ),
    );
  }
}
