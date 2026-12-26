import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:flutter/widgets.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/data_recovery.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/notify/webhook_notifier.dart';
import 'package:venera_netmatic/foundation/process_lock.dart';
import 'package:venera_netmatic/foundation/scheduler/engine.dart';
import 'package:venera_netmatic/init.dart';
import 'package:venera_netmatic/utils/io.dart' show overrideIO;
import 'headless/cli.dart';
import 'headless/help.dart';
import 'headless/account_commands.dart';
import 'headless/commands.dart';
import 'headless/jobs.dart';
import 'headless/service.dart';
import 'headless/policy.dart';

/// Kept for integrations which recognize the legacy output prefix.
void cliPrint(Map<String, dynamic> data) =>
    stdout.writeln('[CLI PRINT] ${jsonEncode(data)}');

final class _PollFd extends Struct {
  @Int32()
  external int fd;

  @Int16()
  external int events;

  @Int16()
  external int revents;
}

/// A duplicate of the caller's stdout, kept separate from native plugin logs.
/// Pipes cannot be reopened as Dart files: doing so attempts to seek on them.
final class _LinuxProtocolOutput {
  _LinuxProtocolOutput._(
    this._fd,
    this._write,
    this._poll,
    this._errnoLocation,
    this._malloc,
    this._free,
    this._close,
  );

  static const _fDupfdCloexec = 1030;
  static const _oWronly = 1;
  static const _eintr = 4;
  static const _eagain = 11;
  static const _einval = 22;
  static const _enosys = 38;
  static const _pollOut = 0x0004;

  final int _fd;
  final int Function(int, Pointer<Void>, int) _write;
  final int Function(Pointer<_PollFd>, int, int) _poll;
  final Pointer<Int32> Function() _errnoLocation;
  final Pointer<Void> Function(int) _malloc;
  final void Function(Pointer<Void>) _free;
  final int Function(int) _close;

  static _LinuxProtocolOutput create() {
    final libc = DynamicLibrary.process();
    final dup = libc.lookupFunction<Int32 Function(Int32), int Function(int)>(
      'dup',
    );
    final fcntl = libc
        .lookupFunction<
          Int32 Function(Int32, Int32, Int32),
          int Function(int, int, int)
        >('fcntl');
    final dup2 = libc
        .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
          'dup2',
        );
    final open = libc
        .lookupFunction<
          Int32 Function(Pointer<Uint8>, Int32),
          int Function(Pointer<Uint8>, int)
        >('open');
    final close = libc.lookupFunction<Int32 Function(Int32), int Function(int)>(
      'close',
    );
    final write = libc
        .lookupFunction<
          IntPtr Function(Int32, Pointer<Void>, IntPtr),
          int Function(int, Pointer<Void>, int)
        >('write');
    final poll = libc
        .lookupFunction<
          Int32 Function(Pointer<_PollFd>, Uint64, Int32),
          int Function(Pointer<_PollFd>, int, int)
        >('poll');
    final errnoLocation = libc
        .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
          '__errno_location',
        );
    final malloc = libc
        .lookupFunction<
          Pointer<Void> Function(IntPtr),
          Pointer<Void> Function(int)
        >('malloc');
    final free = libc
        .lookupFunction<
          Void Function(Pointer<Void>),
          void Function(Pointer<Void>)
        >('free');

    var fd = fcntl(1, _fDupfdCloexec, 0);
    if (fd < 0) {
      final err = errnoLocation().value;
      if (err == _einval || err == _enosys) {
        fd = dup(1);
      }
    }
    if (fd < 0) throw const FileSystemException('Cannot duplicate stdout');

    if (dup2(2, 1) < 0) {
      // Redirect native stdout to /dev/null if stderr (fd 2) is closed.
      final devNull = utf8.encode('/dev/null\x00');
      final pathPtr = malloc(devNull.length);
      var devNullFd = -1;
      if (pathPtr != nullptr) {
        try {
          pathPtr.cast<Uint8>().asTypedList(devNull.length).setAll(0, devNull);
          devNullFd = open(pathPtr.cast<Uint8>(), _oWronly);
        } finally {
          free(pathPtr);
        }
      }
      if (devNullFd >= 0) {
        final redirected = dup2(devNullFd, 1);
        close(devNullFd);
        if (redirected < 0) {
          close(fd);
          throw const FileSystemException('Cannot redirect native stdout');
        }
      } else {
        close(fd);
        throw const FileSystemException('Cannot redirect native stdout');
      }
    }
    return _LinuxProtocolOutput._(
      fd,
      write,
      poll,
      errnoLocation,
      malloc,
      free,
      close,
    );
  }

  void writeln(String value) {
    final bytes = utf8.encode('$value\n');
    final memory = _malloc(bytes.length);
    if (memory == nullptr) throw const FileSystemException('Out of memory');
    final pfd = _malloc(sizeOf<_PollFd>()).cast<_PollFd>();
    try {
      final buffer = memory.cast<Uint8>();
      buffer.asTypedList(bytes.length).setAll(0, bytes);
      var offset = 0;
      while (offset < bytes.length) {
        final count = _write(
          _fd,
          (buffer + offset).cast<Void>(),
          bytes.length - offset,
        );
        if (count > 0) {
          offset += count;
          continue;
        }
        if (count == 0) {
          throw const FileSystemException('Cannot write stdout');
        }
        final err = _errnoLocation().value;
        if (err == _eintr) continue;
        if (err == _eagain && pfd != nullptr) {
          pfd.ref.fd = _fd;
          pfd.ref.events = _pollOut;
          pfd.ref.revents = 0;
          var ready = 0;
          do {
            ready = _poll(pfd, 1, 5000);
          } while (ready < 0 && _errnoLocation().value == _eintr);
          if (ready > 0) continue;
        }
        throw FileSystemException(
          'Cannot write stdout',
          null,
          OSError('write failed', err),
        );
      }
    } finally {
      if (pfd != nullptr) _free(pfd.cast<Void>());
      _free(memory);
    }
  }

  void close() => _close(_fd);
}

Future<void> runHeadlessMode(List<String> args) async {
  // Native plugins may write diagnostics directly to file descriptor 1,
  // bypassing Dart's print zone. Keep the CLI protocol on a separate copy of
  // the original stdout and send native diagnostics to stderr on Linux.
  _LinuxProtocolOutput? linuxOutput;
  final json = args.takeWhile((a) => a != '--').contains('--json');
  final control = CliControl();
  Timer? timeout;
  final signals = <StreamSubscription<ProcessSignal>>[];
  var ready = false;
  var command = '';
  void emit(Map<String, dynamic> data) {
    final encoded = jsonEncode(data);
    final line = json ? encoded : '[CLI PRINT] $encoded';
    final out = linuxOutput;
    if (out != null) {
      out.writeln(line);
    } else {
      stdout.writeln(line);
    }
  }

  final result = await runZoned(
    () => cliGuard(() async {
      if (Platform.isLinux) {
        linuxOutput = _LinuxProtocolOutput.create();
      }
      final request = CliRequest.parse(args);
      command = request.command;
      if (request.command == 'help') {
        final executable = switch (Platform.operatingSystem) {
          'linux' => './venera_netmatic',
          'macos' => '"Venera Netmatic.app/Contents/MacOS/Venera Netmatic"',
          'windows' => r'.\venera-netmatic.exe',
          _ => '<app-executable>',
        };
        if (request.arguments.isNotEmpty) {
          return CliResult(helpData(request, service: false));
        }
        return CliResult({
          'usage':
              '$executable --headless [--json] <command> [arguments] [options]',
          'commandHelp': 'help <command> describes arguments and options.',
          'commands':
              Map.fromEntries(
                CliRequest.specs.entries.where(
                  (entry) => entry.key != 'downloads step',
                ),
              ).map(
                (name, spec) => MapEntry(name, {
                  'description': commandSummaries[name] ?? '',
                  'minArguments': spec.$1,
                  'maxArguments': spec.$2,
                  'options': spec.$3.toList(),
                }),
              ),
          'globalOptions': [
            '--json',
            '--data-dir PATH',
            '--cache-dir PATH',
            '--timeout SECONDS',
          ],
          'notes': [
            'Downloads wait for completion unless --enqueue-only is supplied.',
            'One process owns a data directory. Close the GUI before using this CLI.',
            'SIGINT/SIGTERM stop cooperatively; in-flight file writes settle first.',
          ],
        });
      }
      if (request.options.containsKey('queue-timeout')) {
        throw const CliException(
          'invalid_arguments',
          '--queue-timeout applies to commands submitted to service serve.',
          exitCode: 2,
        );
      }
      WidgetsFlutterBinding.ensureInitialized();
      App.isHeadless = true;
      Log.isMuted = true;
      App.dataPathOverride = request.options['data-dir'] == null
          ? null
          : Directory(request.options['data-dir']!).absolute.path;
      App.cachePathOverride = request.options['cache-dir'] == null
          ? null
          : Directory(request.options['cache-dir']!).absolute.path;
      void cancel() {
        control.cancelled = true;
        SchedulerEngine().requestCancel();
      }

      for (final signal in [
        ProcessSignal.sigint,
        if (!Platform.isWindows) ProcessSignal.sigterm,
      ]) {
        signals.add(signal.watch().listen((_) => cancel()));
      }
      final executionTimeout = request.options.containsKey('timeout')
          ? Duration(
              seconds: request.integer('timeout', 60, min: 1, max: 86400),
            )
          : defaultExecutionTimeout(request.command, options: request.options);
      if (executionTimeout != null) {
        timeout = Timer(executionTimeout, () {
          control.timedOut = true;
          SchedulerEngine().requestCancel();
        });
      }
      try {
        await overrideIO(() => init());
      } on AppBusyException catch (e) {
        throw CliException('app_busy', e.toString(), exitCode: 3);
      } on DataUnavailableException catch (e) {
        throw CliException('data_unavailable', e.toString(), exitCode: 3);
      }
      ready = true;
      control.check();
      final jobs = CliJobs(App.dataPath);
      await jobs.load();
      if (request.command == 'service serve') {
        return await HeadlessService(
          request,
          control,
          jobs,
          (data) => emit({
            'protocolVersion': 1,
            'status': 'running',
            'message': 'Progress',
            'data': data,
          }),
        ).serve();
      }
      final commands = HeadlessCommands(
        request,
        control,
        jobs,
        (data) => emit({
          'protocolVersion': 1,
          'status': 'running',
          'message': 'Progress',
          'data': data,
        }),
      );
      return await overrideIO(commands.execute);
    }),
    zoneSpecification: ZoneSpecification(
      print: (_, _, _, text) => stderr.writeln(text),
    ),
  );

  // Complete writes before reporting a terminal result. The OS releases the
  // profile lock only when this process exits, including on failure.
  var exitCode = 1;
  try {
    final finalResult = await cliGuard(() async {
      if (ready) {
        try {
          await App.local.flushDownloadingTasks();
          await WebhookNotifier.flush();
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
      }
      if (result.code == 'persistence_failed') return result;
      if (keepsAnswerWhenStopped(command, result.code, result.exitCode)) {
        return result;
      }
      control.check();
      return result;
    });
    exitCode = finalResult.exitCode;
    try {
      emit(finalResult.toJson());
      if (linuxOutput == null) await stdout.flush();
      await stderr.flush();
    } catch (_) {}
  } finally {
    timeout?.cancel();
    for (final signal in signals) {
      try {
        await signal.cancel();
      } catch (_) {}
    }
    // Read and release the retained handle at the end of its lifetime. Without
    // this production use, AOT can remove the write-only field and the file's
    // finalizer releases the OS lock while the worker is still running.
    try {
      await App.processLock?.close();
    } catch (_) {}
    App.processLock = null;
    linuxOutput?.close();
  }
  exit(exitCode);
}
