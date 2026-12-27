import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/data_recovery.dart';
import 'package:venera_netmatic/foundation/opds_server/opds_server.dart';
import 'package:venera_netmatic/foundation/scheduler/engine.dart';
import 'package:venera_netmatic/utils/io.dart' show overrideIO;
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'cli.dart';
import 'commands.dart';
import 'jobs.dart';
import 'service_queue.dart';
import 'credentials.dart';
import 'download_session.dart';

class HeadlessService {
  HeadlessService(this.request, this.control, this.jobs, this.report);
  final CliRequest request;
  final CliControl control;
  final CliJobs jobs;
  final void Function(Map<String, dynamic>) report;
  final engine = SchedulerEngine();
  late final ServiceQueue queue;
  late final DownloadSession downloads;
  bool closing = false;
  final Set<Socket> _activeClients = {};
  static const _maxConcurrentClients = 32;

  /// Shared secret for loopback TCP IPC; null for Unix sockets, which rely on
  /// file permissions instead.
  String? _ipcToken;
  String? _ipcTokenPath;

  /// `tcp://127.0.0.1:PORT` (or `[::1]`/`localhost`) for loopback TCP IPC,
  /// used on Windows where Unix sockets are unavailable to the gateway.
  static (InternetAddress, int)? parseTcpEndpoint(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null || uri.scheme != 'tcp' || !uri.hasPort || uri.port < 1) {
      return null;
    }
    final host = uri.host;
    if (host == '127.0.0.1' || host == 'localhost') {
      return (InternetAddress.loopbackIPv4, uri.port);
    }
    if (host == '::1') return (InternetAddress.loopbackIPv6, uri.port);
    return null;
  }

  /// Reads the IPC token, creating a random one when the file does not exist.
  static Future<String> loadOrCreateIpcToken(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      await file.parent.create(recursive: true);
      final random = Random.secure();
      final token = base64Url
          .encode(List<int>.generate(36, (_) => random.nextInt(256)))
          .replaceAll('=', '');
      try {
        await file.create(exclusive: true);
        if (!Platform.isWindows) await Process.run('chmod', ['600', path]);
        await file.writeAsString(token, flush: true);
      } on FileSystemException {
        // Another process created it first; read theirs below.
      }
    }
    final token = (await file.readAsString()).trim();
    if (token.length < 32 || token.contains(RegExp(r'\s'))) {
      throw const CliException(
        'invalid_arguments',
        'The IPC token must contain at least 32 non-whitespace characters.',
        exitCode: 2,
      );
    }
    return token;
  }

  Future<CliResult> serve() async {
    final path = request.options['socket'];
    final tcp = path == null ? null : parseTcpEndpoint(path);
    if (path != null && path.startsWith('tcp:') && tcp == null) {
      throw const CliException(
        'invalid_arguments',
        'TCP IPC must use a loopback address, such as tcp://127.0.0.1:8765.',
        exitCode: 2,
      );
    }
    if (tcp != null) {
      final tokenPath =
          request.options['ipc-token-file'] ?? '${App.dataPath}/ipc-token';
      _ipcToken = await loadOrCreateIpcToken(tokenPath);
      _ipcTokenPath = tokenPath;
      return _serve(path!, tcp: tcp);
    }
    if (Platform.isWindows) {
      throw const CliException(
        'invalid_arguments',
        'On Windows use --socket tcp://127.0.0.1:PORT.',
        exitCode: 2,
      );
    }
    if (path == null ||
        !path.startsWith('/') ||
        utf8.encode(path).length > (Platform.isMacOS ? 100 : 104)) {
      throw const CliException(
        'invalid_arguments',
        'Provide a short absolute --socket path or tcp://127.0.0.1:PORT.',
        exitCode: 2,
      );
    }
    return _serve(path);
  }

  Future<CliResult> _serve(String path, {(InternetAddress, int)? tcp}) async {
    final socketFile = File(path);
    if (tcp == null) {
      final parent = socketFile.parent;
      if (!await parent.exists()) {
        await parent.create(recursive: true);
        if (!Platform.isWindows) {
          await Process.run('chmod', ['700', parent.path]);
        }
      }
      // Another local user who can write to this directory could replace the
      // socket and receive every command, including source logins. Refuse a
      // directory that group or other users may write to (such as a
      // /tmp/venera made by someone else) unless it is sticky like /tmp.
      final mode = (await parent.stat()).mode;
      // Sticky system temp directories are owned by root, so other users
      // cannot remove this user's socket there.
      final systemTemp =
          mode & 0x200 != 0 &&
          const {
            '/tmp',
            '/private/tmp',
            '/var/tmp',
          }.contains(parent.absolute.path.replaceFirst(RegExp(r'/+$'), ''));
      if (!Platform.isWindows && mode & 0x12 != 0 && !systemTemp) {
        throw CliException(
          'invalid_arguments',
          'The socket directory ${parent.path} is writable by other users. '
              'Use a directory only this user can write to (chmod 700).',
          exitCode: 2,
        );
      }
    }
    final type = tcp != null
        ? FileSystemEntityType.notFound
        : await FileSystemEntity.type(path, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      if (type != FileSystemEntityType.unixDomainSock) {
        throw const CliException(
          'invalid_arguments',
          'Socket path is occupied by another file.',
          exitCode: 2,
        );
      }
      Socket? existing;
      try {
        existing = await Socket.connect(
          InternetAddress(path, type: InternetAddressType.unix),
          0,
        );
      } on SocketException {
        /* stale socket after an interrupted worker */
      }
      if (existing != null) {
        existing.destroy();
        throw const CliException(
          'app_busy',
          'The service socket is already in use.',
          exitCode: 3,
        );
      }
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        await socketFile.delete();
      }
    }
    try {
      await engine.init(
        databasePath: '${App.dataPath}/scheduler.db',
        startTimer: false,
        recoverRuns: true,
        markRunOnStart: true,
        strict: true,
      );
    } on SqliteException catch (e) {
      throw CliException(
        'data_unavailable',
        DataUnavailableException.of('scheduler.db', e).toString(),
        exitCode: 3,
      );
    }
    queue = ServiceQueue(
      directory: App.dataPath,
      policy: ServiceQueuePolicy.fromEnvironment(Platform.environment),
      execute: (request, control, progress) => overrideIO(() async {
        final outcome = await HeadlessCommands(
          request,
          control,
          jobs,
          progress,
          managedScheduler: true,
          downloadSession: downloads,
        ).execute();
        try {
          await App.local.flushDownloadingTasks();
          await appdata.flushPendingData();
          for (final source in ComicSource.all()) {
            await source.flushPendingData();
          }
        } catch (_) {
          throw const CliException(
            'persistence_failed',
            'Could not flush profile storage. Fix storage before retrying.',
          );
        }
        return outcome;
      }),
      onCancel: (r) {
        if (['scheduler run', 'scheduler rundue'].contains(r.request.command)) {
          engine.requestCancel();
        }
      },
    );
    downloads = DownloadSession(
      directory: App.dataPath,
      tasks: () => App.local.downloadingTasks,
      flush: App.local.flushDownloadingTasks,
      jobs: jobs,
      queue: queue,
    );
    await queue.load();
    await downloads.load();
    // Start the optional OPDS catalog before the IPC endpoint exists, so a
    // bad OPDS option cannot leave a socket file behind.
    final opds = await _startOpds();
    final ServerSocket server;
    if (tcp != null) {
      try {
        server = await ServerSocket.bind(tcp.$1, tcp.$2);
      } on SocketException catch (e) {
        // EADDRINUSE on Linux, macOS and Windows.
        if (const {98, 48, 10048}.contains(e.osError?.errorCode)) {
          throw const CliException(
            'app_busy',
            'The service port is already in use.',
            exitCode: 3,
          );
        }
        throw CliException(
          'invalid_arguments',
          'Could not listen on ${tcp.$1.address}:${tcp.$2}: '
              '${e.osError?.message ?? e.message}',
          exitCode: 2,
        );
      }
    } else {
      server = await ServerSocket.bind(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
      );
      // Only the owner may connect: the Unix socket has no IPC token, so a
      // group member could otherwise bypass the gateway's API token. The
      // Docker gateway runs as the same UID as the worker.
      await Process.run('chmod', ['600', path]);
    }
    final subscription = server.listen((socket) {
      if (closing || _activeClients.length >= _maxConcurrentClients) {
        try {
          socket.write(
            '${jsonEncode({'ok': false, 'code': closing ? 'stopping' : 'busy', 'message': closing ? 'Worker is stopping.' : 'Too many concurrent IPC clients.'})}\n',
          );
        } catch (_) {}
        socket.destroy();
        return;
      }
      _activeClients.add(socket);
      unawaited(_client(socket));
    });
    var checking = false;
    Future<void> checkDue() async {
      if (closing ||
          checking ||
          queue.hasScheduledBatch ||
          !engine.tasks.any((t) => t.isDue)) {
        return;
      }
      checking = true;
      try {
        // Release the write slot between due tasks so foreground commands can
        // overtake background work instead of waiting for an entire batch.
        await queue.submit([
          'scheduler',
          'rundue',
          '--max-tasks',
          '1',
        ], origin: 'scheduler');
      } catch (_) {
        if (!closing) report({'state': 'scheduler_enqueue_failed'});
      } finally {
        checking = false;
      }
    }

    final timer = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(checkDue());
      unawaited(downloads.tick());
    });
    queue.start();
    report({
      'state': 'ready',
      'mode': 'service',
      'pid': pid,
      'socket': path,
      if (_ipcTokenPath != null) 'ipcTokenFile': _ipcTokenPath,
      if (opds != null) 'opds': opds,
    });
    try {
      while (!control.cancelled && !control.timedOut) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    } finally {
      closing = true;
      timer.cancel();
      await OpdsServer.instance.stop();
      await server.close();
      await subscription.cancel();
      for (final client in _activeClients.toList()) {
        client.destroy();
      }
      _activeClients.clear();
      try {
        await downloads.close();
      } finally {
        try {
          await queue.shutdown();
        } finally {
          engine.close();
          if (tcp == null &&
              await FileSystemEntity.type(path, followLinks: false) !=
                  FileSystemEntityType.notFound) {
            await socketFile.delete();
          }
        }
      }
    }
    control.check();
    return const CliResult(null, message: 'Worker stopped.');
  }

  /// Starts the read-only OPDS catalog when `--opds-listen` or
  /// `VENERA_OPDS_LISTEN` is set. A non-loopback address requires Basic auth
  /// credentials (`--opds-credentials-file` / `VENERA_OPDS_CREDENTIALS_FILE`,
  /// JSON `{"username": "...", "password": "..."}`).
  Future<String?> _startOpds() async {
    final env = Platform.environment;
    final listen = request.options['opds-listen'] ?? env['VENERA_OPDS_LISTEN'];
    if (listen == null || listen.trim().isEmpty) return null;
    final endpoint = OpdsServerConfig.parseListen(listen);
    if (endpoint == null) {
      throw const CliException(
        'invalid_arguments',
        'Use --opds-listen PORT or HOST:PORT.',
        exitCode: 2,
      );
    }
    final credentialsPath =
        request.options['opds-credentials-file'] ??
        env['VENERA_OPDS_CREDENTIALS_FILE'];
    var username = '';
    var password = '';
    if (credentialsPath != null && credentialsPath.trim().isNotEmpty) {
      final file = File(credentialsPath);
      List<int> bytes;
      try {
        if (await file.length() > SourceCredentials.maxBytes) {
          throw const FormatException();
        }
        bytes = await file.readAsBytes();
      } catch (_) {
        throw const CliException(
          'credentials_unreadable',
          'Could not read the OPDS credentials file.',
          exitCode: 2,
        );
      }
      final credentials = SourceCredentials.decode(bytes);
      if (credentials.password == null) {
        throw const CliException(
          'invalid_credentials',
          'OPDS credentials need a username and password.',
          exitCode: 2,
        );
      }
      username = credentials.username!;
      password = credentials.password!;
    } else if (!endpoint.$1.isLoopback) {
      throw const CliException(
        'invalid_arguments',
        'An OPDS server outside loopback needs --opds-credentials-file.',
        exitCode: 2,
      );
    }
    try {
      await OpdsServer.instance.start(
        OpdsServerConfig(
          address: endpoint.$1,
          port: endpoint.$2,
          username: username,
          password: password,
          includeNas: env['VENERA_OPDS_INCLUDE_NAS'] != 'false',
        ),
      );
    } on SocketException catch (e) {
      throw CliException(
        'app_busy',
        'The OPDS port is not available: ${e.message}',
        exitCode: 3,
      );
    }
    return '${endpoint.$1.address}:${OpdsServer.instance.port}';
  }

  Future<void> _client(Socket socket) async {
    Timer? readDeadline;
    try {
      final bytes = <int>[];
      var complete = false;
      readDeadline = Timer(const Duration(seconds: 5), () {
        socket.destroy();
      });
      await for (final chunk in socket) {
        final newline = chunk.indexOf(10);
        final slice = newline < 0 ? chunk : chunk.sublist(0, newline);
        if (bytes.length + slice.length > 256 * 1024) {
          throw const CliException(
            'invalid_arguments',
            'Request is too large.',
          );
        }
        bytes.addAll(slice);
        if (newline >= 0) {
          complete = true;
          break;
        }
      }
      readDeadline.cancel();
      if (!complete) {
        throw const CliException('invalid_arguments', 'Expected a JSON line.');
      }
      final message = jsonDecode(utf8.decode(bytes));
      if (message is! Map) {
        throw const CliException(
          'invalid_arguments',
          'Expected a JSON object.',
        );
      }
      if (_ipcToken != null) {
        final auth = message.remove('auth');
        if (auth is! String || !_constantTimeEquals(auth, _ipcToken!)) {
          throw const CliException('unauthorized', 'Invalid IPC token.');
        }
      }
      final result = await _rpc(message);
      socket.write('${jsonEncode(result)}\n');
      await socket.flush();
    } on CliException catch (e) {
      try {
        socket.write(
          '${jsonEncode({'ok': false, 'code': e.code, 'message': e.message})}\n',
        );
        await socket.flush();
      } catch (_) {}
    } on FileSystemException {
      // Not a bad request: the worker could not record it.
      try {
        socket.write(
          '${jsonEncode({'ok': false, 'code': 'persistence_failed', 'message': 'Could not save to worker storage. Fix storage before retrying.'})}\n',
        );
        await socket.flush();
      } catch (_) {}
    } catch (_) {
      try {
        socket.write(
          '${jsonEncode({'ok': false, 'code': 'request_failed', 'message': 'Invalid request or worker storage error.'})}\n',
        );
        await socket.flush();
      } catch (_) {}
    } finally {
      readDeadline?.cancel();
      _activeClients.remove(socket);
      socket.destroy();
    }
  }

  Future<Map<String, dynamic>> _rpc(Map message) async {
    if (closing) return {'ok': false, 'code': 'stopping'};
    switch (message['op']) {
      case 'health':
        return {
          'ok': true,
          'data': {'pid': pid},
        };
      case 'status':
        return {
          'ok': true,
          'data': {
            ...queue.status,
            'scheduledTasks': engine.tasks.length,
            'schedulerActiveTaskId': engine.activeTaskId,
            'schedulerProgress': engine.activeProgress,
            'downloadSession': downloads.status,
            'sources': SourceRequestThrottle.instance.snapshot(),
          },
        };
      case 'list':
        return {
          'ok': true,
          'data': {
            'requests': queue.records.values
                .toList()
                .reversed
                .map((r) => r.summary())
                .toList(),
          },
        };
      case 'get':
        final item = queue.records[message['id']];
        if (item == null) {
          throw const CliException('not_found', 'Request not found.');
        }
        return {'ok': true, 'data': item.publicJson()};
      case 'submit':
        if (message['args'] is! List) {
          throw const CliException('invalid_arguments', 'Expected args array.');
        }
        final key = message['idempotencyKey'];
        if (key != null && key is! String) {
          throw const CliException(
            'invalid_arguments',
            'Expected a string idempotency key.',
          );
        }
        final item = await queue.submit(
          message['args'] as List,
          secrets: message['secrets'],
          idempotencyKey: key as String?,
        );
        return {'ok': true, 'data': item.summary()};
      case 'source_auth':
        const allowed = {
          'op',
          'sourceKey',
          'action',
          'credentials',
          'replace',
          'timeout',
          'queueTimeout',
        };
        final action = message['action'];
        final key = message['sourceKey'];
        if (message.keys.any((k) => !allowed.contains(k)) ||
            key is! String ||
            !RegExp(r'^[a-zA-Z0-9_]{1,128}$').hasMatch(key) ||
            ![
              'login',
              'logout',
              'status',
              'verify',
              'reauth',
            ].contains(action) ||
            message['replace'] != null && message['replace'] is! bool ||
            action != 'login' &&
                (message.containsKey('credentials') ||
                    message.containsKey('replace'))) {
          throw const CliException(
            'invalid_arguments',
            'Invalid source-auth request.',
            exitCode: 2,
          );
        }
        for (final name in ['timeout', 'queueTimeout']) {
          final value = message[name];
          if (value != null && (value is! int || value < 1 || value > 86400)) {
            throw const CliException(
              'invalid_arguments',
              'Invalid account operation deadline.',
              exitCode: 2,
            );
          }
        }
        final credentials = action == 'login'
            ? SourceCredentials.parse(message['credentials'])
            : null;
        final auth = await queue.submit([
          'sources',
          action,
          key,
          if (message['replace'] == true) '--replace',
          if (message['timeout'] != null) ...[
            '--timeout',
            '${message['timeout']}',
          ],
          if (message['queueTimeout'] != null) ...[
            '--queue-timeout',
            '${message['queueTimeout']}',
          ],
        ], credentials: credentials);
        return {'ok': true, 'data': auth.summary()};
      case 'cancel':
        if (message['id'] is! String) {
          throw const CliException('invalid_arguments', 'Expected request id.');
        }
        return {
          'ok': true,
          'data': (await queue.cancel(message['id'] as String)).publicJson(),
        };
      default:
        throw const CliException(
          'invalid_arguments',
          'Unknown worker operation.',
        );
    }
  }

  static bool _constantTimeEquals(String a, String b) {
    final x = utf8.encode(a);
    final y = utf8.encode(b);
    var diff = x.length ^ y.length;
    for (var i = 0; i < x.length && i < y.length; i++) {
      diff |= x[i] ^ y[i];
    }
    return diff == 0;
  }
}
