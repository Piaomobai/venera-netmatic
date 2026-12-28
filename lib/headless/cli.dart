import 'dart:async';
import 'dart:convert';
import 'package:venera_netmatic/foundation/async_control.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'credentials.dart';
import 'policy.dart';

class CliException implements Exception {
  const CliException(
    this.code,
    this.message, {
    this.exitCode = 1,
    this.retryAfter,
  });
  final String code;
  final String message;
  final int exitCode;

  /// Suggested wait before retrying, when the cause is known to be transient.
  final Duration? retryAfter;
  @override
  String toString() => message;
}

/// Error codes a client may retry unchanged after waiting.
const retryableErrorCodes = {
  'network_error',
  'timeout',
  'queue_timeout',
  'queue_full',
  'rate_limited',
  'auth_rate_limited',
  'interrupted',
  'stopping',
  'busy',
  'worker_unavailable',
  'nas_locked',
};

/// Whether a failed result can be retried unchanged. Source errors are
/// classified from their message: missing resources or parse errors are not.
bool isRetryableError(String? code, String message) {
  if (code == null) return false;
  if (retryableErrorCodes.contains(code)) return true;
  return code == 'source_error' && SourceRequestThrottle.isRetryable(message);
}

class CliResult {
  const CliResult(
    this.data, {
    this.message = 'Completed.',
    this.status = 'success',
    this.code,
    this.exitCode = 0,
    this.retryAfterMs,
  });
  final Object? data;
  final String message;
  final String status;
  final String? code;
  final int exitCode;
  final int? retryAfterMs;
  Map<String, dynamic> toJson() => {
    'protocolVersion': 1,
    'status': status,
    'message': message,
    if (code != null) 'code': code,
    if (status == 'error') 'retryable': isRetryableError(code, message),
    if (retryAfterMs != null) 'retryAfterMs': retryAfterMs,
    'data': data,
  };
}

/// Commands that take a password or key, and the JSON they accept. The CLI reads
/// it from `--credentials-file` or `--credentials-stdin`; the service takes it
/// as the request's `secrets` object, which is never journaled or returned. A
/// new command that needs a secret belongs here and reads it with
/// `readSecrets` (credentials.dart).
const secretCommands = <String, String>{
  'sources login': '{"username","password"} or {"cookies":[...]}',
  'libraries add': '{"username","password"} and/or {"apiKey"}',
  'nas add': '{"username","password"}',
  'nas update': '{"username","password"}, either may be left out',
  'webdav set': '{"username","password"}',
  'settings set': '{"username","password"} of the proxy, only for proxy',
  'notify set': '{"webhook"}',
};

/// Options only a one-shot CLI command may use. The service refuses them and
/// its `help` does not list them.
const localOnlyOptions = {
  'data-dir',
  'cache-dir',
  'socket',
  'ipc-token-file',
  'json',
  'ignore-disheadless-log',
  'credentials-file',
  'credentials-stdin',
  // Local file output and installing scripts from arbitrary URLs.
  'output',
  'url',
  // Holds a token for most services, so the service takes it as a secret.
  'webhook',
};

/// Validates syntax before touching the profile, network or databases.
class CliRequest {
  CliRequest._(this.command, this.arguments, this.options);
  final String command;
  final List<String> arguments;
  final Map<String, String> options;
  SourceCredentials? credentials;

  /// The service request's `secrets` object, for [secretCommands] other than
  /// `sources login`, which uses [credentials].
  Map<String, Object?>? secrets;
  bool get json => options.containsKey('json');

  static const _global = {
    'json',
    'ignore-disheadless-log',
    'data-dir',
    'cache-dir',
    'timeout',
    'queue-timeout',
  };
  static const _flags = {
    'json',
    'yes',
    'ignore-disheadless-log',
    'disabled',
    'run-on-start',
    'enqueue-only',
    'credentials-stdin',
    'replace',
    'no-fuzzy',
    'partial',
    'with-description',
    'create-folder',
    'only-new',
    'test',
    'default',
    'keep-files',
    'keep-records',
    'no-copy',
    'unfavorited',
    'builtin',
  };
  // Options that collect several source pages through the local tag filter.
  static const _scanOptions = {'filter', ...filterScanOptions};
  // command -> (minimum positional arguments, maximum, accepted options).
  static const specs = <String, (int, int, Set<String>)>{
    'help': (0, 2, {}),
    'service serve': (
      0,
      0,
      {'socket', 'ipc-token-file', 'opds-listen', 'opds-credentials-file'},
    ),
    'sources list': (0, 0, {}),
    'sources status': (1, 1, {}),
    'sources login': (
      1,
      1,
      {'credentials-file', 'credentials-stdin', 'replace'},
    ),
    'sources logout': (1, 1, {}),
    'sources verify': (1, 1, {}),
    'sources reauth': (1, 1, {}),
    'sources available': (0, 0, {'query', 'offset', 'limit', 'builtin'}),
    'sources install': (0, 1, {'url', 'builtin'}),
    'sources update': (1, 1, {}),
    'sources remove': (1, 1, {}),
    'explore list': (1, 1, {}),
    'explore get': (2, 2, {'page', 'cursor', 'with-description'}),
    'search': (
      2,
      2,
      {'page', 'cursor', 'options', ..._scanOptions, 'with-description'},
    ),
    'multi-search': (
      0,
      32,
      {
        'sources',
        'max-queries',
        'pages',
        'no-fuzzy',
        'synonyms',
        'offset',
        'limit',
        'start',
        'partial',
        'request-interval',
        'with-description',
        'search-id',
        'resume',
        'scan-budget',
      },
    ),
    'ranking options': (1, 1, {}),
    'ranking get': (2, 2, {'page', 'cursor', 'with-description'}),
    'categories list': (1, 1, {'query', 'offset', 'limit'}),
    'categories options': (2, 2, {'param'}),
    'categories get': (
      2,
      2,
      {'param', 'options', 'page', ..._scanOptions, 'with-description'},
    ),
    'tags resolve': (3, 3, {}),
    'tags search': (
      3,
      3,
      {'page', 'cursor', 'options', ..._scanOptions, 'with-description'},
    ),
    'comic get': (2, 2, {'with-description'}),
    'comic chapters': (2, 2, {}),
    'comic pages': (2, 2, {'chapter'}),
    'comic image': (2, 2, {'chapter', 'page', 'max-width', 'output'}),
    'library list': (0, 0, {'query', 'offset', 'limit'}),
    'favorites list': (0, 0, {'folder', 'query', 'offset', 'limit'}),
    'favorites add': (2, 2, {'folder', 'create-folder'}),
    'favorites remove': (2, 2, {'folder'}),
    'favorites move': (2, 2, {'folder', 'to'}),
    'favorites find': (2, 2, {}),
    'favorites create-folder': (1, 1, {}),
    'favorites delete-folder': (1, 1, {'yes'}),
    'favorites rename-folder': (2, 2, {}),
    'history list': (0, 0, {'query', 'offset', 'limit'}),
    'history remove': (2, 2, {}),
    'history clear': (0, 0, {'unfavorited', 'yes'}),
    'library size': (0, 2, {'query', 'offset', 'limit'}),
    'library delete': (2, 2, {'chapters', 'keep-files', 'keep-records', 'yes'}),
    'library import': (1, 1, {'type', 'folder', 'no-copy', 'ehviewer-db'}),
    'library restore': (0, 0, {}),
    'library export': (2, 2, {'format', 'output', 'replace'}),
    'image-favorites list': (0, 0, {'query', 'offset', 'limit'}),
    'image-favorites add': (3, 3, {'chapter'}),
    'image-favorites remove': (2, 2, {'chapter', 'page', 'yes'}),
    'network-favorites folders': (1, 1, {'comic'}),
    'network-favorites list': (
      1,
      1,
      {'folder', 'page', 'cursor', 'with-description'},
    ),
    'network-favorites add': (2, 2, {'folder'}),
    'network-favorites remove': (2, 2, {'folder', 'favorite-id'}),
    'network-favorites create-folder': (2, 2, {}),
    'network-favorites delete-folder': (2, 2, {'yes'}),
    'comments list': (2, 2, {'chapter', 'sub-id', 'reply-to', 'page'}),
    'comments send': (3, 3, {'chapter', 'sub-id', 'reply-to'}),
    'comments like': (3, 3, {'chapter', 'sub-id'}),
    'comments unlike': (3, 3, {'chapter', 'sub-id'}),
    'comments vote': (4, 4, {'chapter', 'sub-id'}),
    'comic like': (2, 2, {}),
    'comic unlike': (2, 2, {}),
    'comic rate': (3, 3, {}),
    'jobs list': (0, 0, {}),
    'jobs get': (1, 1, {}),
    'downloads list': (0, 0, {'offset', 'limit'}),
    'downloads start': (
      0,
      0,
      {'max-attempts', 'retry-delay', 'idle-timeout', 'max-runtime'},
    ),
    'downloads resume': (
      0,
      0,
      {'max-attempts', 'retry-delay', 'idle-timeout', 'max-runtime'},
    ),
    'downloads status': (0, 0, {'offset', 'limit'}),
    'downloads stop': (0, 0, {}),
    'downloads step': (2, 2, {}),
    'downloads add': (2, 2, {'chapters', 'nas', 'enqueue-only'}),
    'downloads run': (0, 0, {}),
    'downloads remove': (2, 2, {}),
    'downloads pause': (2, 2, {}),
    'downloads unpause': (2, 2, {}),
    'downloads move': (3, 3, {}),
    'nas list': (0, 0, {}),
    'nas get': (1, 1, {}),
    'nas add': (
      3,
      3,
      {
        'port',
        'path',
        'share',
        'domain',
        'smb-encryption',
        'default',
        'test',
        'credentials-file',
        'credentials-stdin',
      },
    ),
    'nas update': (
      1,
      1,
      {
        'name',
        'protocol',
        'host',
        'port',
        'path',
        'share',
        'domain',
        'smb-encryption',
        'default',
        'test',
        'credentials-file',
        'credentials-stdin',
      },
    ),
    'nas remove': (1, 1, {'yes'}),
    'nas default': (1, 1, {}),
    'nas test': (1, 1, {}),
    'nas library': (1, 1, {'query', 'offset', 'limit'}),
    'nas lock': (1, 1, {}),
    'nas unlock': (1, 1, {'yes'}),
    'nas upload': (1, 3, {}),
    'nas download': (3, 3, {}),
    'libraries list': (0, 0, {}),
    'libraries test': (1, 1, {}),
    'libraries add': (3, 3, {'credentials-file', 'credentials-stdin'}),
    'libraries refresh': (1, 1, {}),
    'libraries remove': (1, 1, {}),
    'webdav get': (0, 0, {}),
    'webdav set': (
      0,
      1,
      {
        'auto-sync',
        'disable-sync-fields',
        'test',
        'credentials-file',
        'credentials-stdin',
      },
    ),
    'webdav test': (0, 0, {}),
    'webdav clear': (0, 0, {'yes'}),
    'settings list': (0, 0, {'query', 'source'}),
    'settings get': (1, 1, {'source'}),
    'settings set': (
      2,
      2,
      {'source', 'credentials-file', 'credentials-stdin'},
    ),
    'settings reset': (1, 1, {'source'}),
    'webdav up': (0, 0, {}),
    'webdav down': (0, 0, {}),
    'data status': (0, 0, {}),
    'data dismiss': (1, 1, {}),
    'updatescript all': (0, 0, {}),
    'updatesubscribe': (0, 2, {'folder'}),
    'updates status': (
      0,
      0,
      {'folder', 'only-new', 'query', 'offset', 'limit'},
    ),
    'updates mark-read': (0, 2, {'folder'}),
    'notify get': (0, 0, {}),
    'notify set': (
      0,
      0,
      {
        'webhook',
        'format',
        'chat-id',
        'events',
        'disabled',
        'credentials-file',
        'credentials-stdin',
      },
    ),
    'notify test': (0, 0, {}),
    'notify clear': (0, 0, {}),
    'scheduler list': (0, 0, {}),
    'scheduler types': (0, 0, {}),
    'scheduler run': (1, 1, {}),
    'scheduler rundue': (0, 0, {'max-tasks'}),
    'scheduler serve': (0, 0, {}),
    'scheduler history': (1, 1, {'limit'}),
    'scheduler create': (
      1,
      1,
      {'name', 'config', 'schedule', 'disabled', 'run-on-start'},
    ),
    'scheduler update': (1, 1, {'name', 'config', 'schedule'}),
    'scheduler enable': (1, 1, {}),
    'scheduler disable': (1, 1, {}),
    'scheduler delete': (1, 1, {}),
  };

  factory CliRequest.parse(List<String> raw) {
    final args = List<String>.from(raw);
    // After `--` every word is data, including ones that look like flags.
    final headless = args.takeWhile((a) => a != '--').toList();
    final marker = headless.indexOf('--headless');
    if (marker >= 0) {
      args.removeAt(marker);
      headless.removeAt(marker);
    }
    if (headless.contains('--help')) {
      return CliRequest._('help', [], {
        if (headless.contains('--json')) 'json': 'true',
      });
    }
    final positional = <String>[];
    final options = <String, String>{};
    var literal = false;
    for (var i = 0; i < args.length; i++) {
      final value = args[i];
      if (!literal && value == '--') {
        literal = true;
        continue;
      }
      if (!literal && value == '--update-comic-by-id-type') {
        if (i + 2 >= args.length) {
          throw const CliException(
            'invalid_arguments',
            'Expected comic id and source key.',
            exitCode: 2,
          );
        }
        positional.addAll(args.sublist(i + 1, i + 3));
        i += 2;
        continue;
      }
      if (!literal && value.startsWith('--')) {
        final equal = value.indexOf('=');
        final key = value.substring(2, equal < 0 ? null : equal);
        if (options.containsKey(key)) {
          throw CliException(
            'invalid_arguments',
            'Repeated option --$key.',
            exitCode: 2,
          );
        }
        if (_flags.contains(key)) {
          if (equal >= 0) {
            throw CliException(
              'invalid_arguments',
              '--$key does not take a value.',
              exitCode: 2,
            );
          }
          options[key] = 'true';
        } else if (equal >= 0) {
          options[key] = value.substring(equal + 1);
        } else {
          if (i + 1 >= args.length || args[i + 1].startsWith('--')) {
            if (!specs.values.any((spec) => spec.$3.contains(key)) &&
                !_global.contains(key)) {
              // Report the unknown option below, not its missing value.
              options[key] = '';
              continue;
            }
            throw CliException(
              'invalid_arguments',
              'Missing value for --$key.',
              exitCode: 2,
            );
          }
          options[key] = args[++i];
        }
      } else {
        positional.add(value);
      }
    }
    if (positional.isEmpty) {
      throw const CliException(
        'invalid_arguments',
        'No command. Use --headless help.',
        exitCode: 2,
      );
    }
    var command = positional.removeAt(0);
    if (!specs.containsKey(command) && positional.isNotEmpty) {
      command += ' ${positional.removeAt(0)}';
    }
    final spec = specs[command];
    if (spec == null) {
      throw CliException(
        'invalid_arguments',
        'Unknown command: $command',
        exitCode: 2,
      );
    }
    for (final key in options.keys) {
      if (!_global.contains(key) && !spec.$3.contains(key)) {
        throw CliException(
          'invalid_arguments',
          'Unsupported option --$key for $command. Valid options: '
              '${spec.$3.isEmpty ? '(none)' : (spec.$3.toList()..sort()).map((e) => '--$e').join(', ')}.',
          exitCode: 2,
        );
      }
    }
    if (positional.length < spec.$1 ||
        positional.length > spec.$2 ||
        (['updatesubscribe', 'updates mark-read'].contains(command) &&
            positional.length == 1) ||
        (command == 'library size' && positional.length == 1) ||
        (command == 'nas upload' && positional.length == 2)) {
      throw CliException(
        'invalid_arguments',
        'Invalid arguments for $command. Use --headless help.',
        exitCode: 2,
      );
    }
    final result = CliRequest._(command, positional, options);
    for (final key in [
      'page',
      'limit',
      'max-tasks',
      'timeout',
      'queue-timeout',
    ]) {
      if (options.containsKey(key)) {
        result.integer(key, 1, min: 1, max: key == 'limit' ? 1000 : 86400);
      }
    }
    result.integer('offset', 0, min: 0);
    result.integer('max-queries', 4, min: 1, max: 8);
    result.integer('pages', 1, min: 1, max: 3);
    result.integer('scan-pages', 1, min: 1, max: 100);
    result.integer('scan-budget', 240, min: 1, max: 3600);
    result.integer('max-width', 1600, min: 64, max: 8192);
    for (final key in ['output', 'url', 'chapter', 'to', 'webhook']) {
      if (options[key]?.trim().isEmpty == true) {
        throw CliException(
          'invalid_arguments',
          '--$key must not be empty.',
          exitCode: 2,
        );
      }
    }
    if (options.containsKey('start')) {
      final allowed = command == 'multi-search'
          ? const ['auto', 'input']
          : const ['auto', 'input', 'current'];
      if (!allowed.contains(options['start'])) {
        throw CliException(
          'invalid_arguments',
          '--start must be ${allowed.join(', ')}.',
          exitCode: 2,
        );
      }
    }
    if (filterCommands.contains(command) &&
        filterScanOptions.any(options.containsKey) &&
        !options.containsKey('filter')) {
      throw const CliException(
        'invalid_arguments',
        '--scan-pages, --start, --limit, --offset and --scan-budget require --filter.',
        exitCode: 2,
      );
    }
    if (options.containsKey('search-id') && options.containsKey('resume')) {
      throw const CliException(
        'invalid_arguments',
        'Use either --search-id or --resume.',
        exitCode: 2,
      );
    }
    for (final key in ['config', 'schedule']) {
      if (options.containsKey(key)) result.object(key);
    }
    for (final (name, key, allowed) in const [
      ('library export', 'format', ['cbz', 'pdf', 'epub']),
      (
        'library import',
        'type',
        ['auto', 'archive', 'archives', 'folder', 'folders'],
      ),
    ]) {
      if (command == name &&
          options.containsKey(key) &&
          !allowed.contains(options[key])) {
        throw CliException(
          'invalid_arguments',
          '--$key must be ${allowed.join(', ')}.',
          exitCode: 2,
        );
      }
    }
    // Checked here: --filter is otherwise read after the source was queried.
    for (final key in [
      'options',
      'chapters',
      'sources',
      'synonyms',
      'filter',
      'events',
    ]) {
      if (options.containsKey(key)) result.strings(key);
    }
    if (options.containsKey('page') && options.containsKey('cursor')) {
      throw const CliException(
        'invalid_arguments',
        'Use either --page or --cursor.',
        exitCode: 2,
      );
    }
    if (options.containsKey('credentials-file') &&
        options.containsKey('credentials-stdin')) {
      throw const CliException(
        'invalid_arguments',
        'Use one credentials input method.',
        exitCode: 2,
      );
    }
    if (options['credentials-file']?.trim().isEmpty == true) {
      throw const CliException(
        'invalid_arguments',
        'Credentials file path must not be empty.',
        exitCode: 2,
      );
    }
    for (final key in ['data-dir', 'cache-dir']) {
      if (options.containsKey(key) && options[key]!.trim().isEmpty) {
        throw CliException(
          'invalid_arguments',
          '--$key must not be empty.',
          exitCode: 2,
        );
      }
    }
    return result;
  }

  int integer(String key, int fallback, {int min = 0, int max = 1000000}) {
    final value = options[key];
    if (value == null) return fallback;
    final number = int.tryParse(value);
    if (number == null || number < min || number > max) {
      throw CliException(
        'invalid_arguments',
        '--$key must be between $min and $max.',
        exitCode: 2,
      );
    }
    return number;
  }

  Map<String, dynamic> object(String key) {
    try {
      final value = jsonDecode(options[key] ?? '{}');
      if (value is Map<String, dynamic>) return value;
    } catch (_) {}
    throw CliException(
      'invalid_arguments',
      '--$key must be a JSON object.',
      exitCode: 2,
    );
  }

  List<String> toArguments() => [
    for (final option in options.entries)
      _flags.contains(option.key)
          ? '--${option.key}'
          : '--${option.key}=${option.value}',
    '--',
    ...command.split(' '),
    ...arguments,
  ];

  List<String>? strings(String key) {
    if (!options.containsKey(key)) return null;
    try {
      final value = jsonDecode(options[key]!);
      if (value is List && value.every((e) => e is String)) {
        return value.cast<String>();
      }
    } catch (_) {}
    throw CliException(
      'invalid_arguments',
      '--$key must be a JSON array of strings.',
      exitCode: 2,
    );
  }
}

/// Cancellation is cooperative: callers finish/roll back their current write.
class CliControl {
  bool cancelled = false;
  bool timedOut = false;
  Future<T> wait<T>(Future<T> operation, {Duration? timeout}) =>
      waitCancellable(
        operation,
        checkCancelled: check,
        timeout: timeout ?? const Duration(seconds: 60),
      );
  void check() {
    if (timedOut) {
      throw const CliException(
        'timeout',
        'Operation timed out.',
        exitCode: 124,
      );
    }
    if (cancelled) {
      throw const CliException(
        'cancelled',
        'Operation cancelled.',
        exitCode: 130,
      );
    }
  }
}

Future<CliResult> cliGuard(Future<CliResult> Function() action) async {
  try {
    return await action();
  } on CliException catch (e) {
    return CliResult(
      null,
      status: 'error',
      code: e.code,
      message: e.message,
      exitCode: e.exitCode,
      retryAfterMs: e.retryAfter?.inMilliseconds,
    );
  } on TimeoutException {
    return const CliResult(
      null,
      status: 'error',
      code: 'timeout',
      message: 'Operation timed out.',
      exitCode: 124,
    );
  } catch (e) {
    return CliResult(
      null,
      status: 'error',
      code: 'operation_failed',
      message: e.toString(),
      exitCode: 1,
    );
  }
}
