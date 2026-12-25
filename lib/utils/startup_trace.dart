import 'dart:io';

/// Records what startup is doing, so that a launch that never reaches the first
/// page can be diagnosed instead of staying blank.
///
/// On iOS the lines are also appended to `venera-startup.log` in the app's
/// Documents folder, which the Files app shows. The runner starts that file
/// afresh before Dart runs (see `StartupLog` in AppDelegate.swift).
class StartupTrace {
  static final List<String> lines = [];
  static final Set<String> _pending = {};
  static final Stopwatch _clock = Stopwatch();
  static File? _file;

  /// Steps that have started and not finished.
  static Set<String> get pending => Set.unmodifiable(_pending);

  static void begin({File? file}) {
    lines.clear();
    _pending.clear();
    _clock
      ..reset()
      ..start();
    _file = file ?? _defaultFile();
    add('dart: started');
  }

  static File? _defaultFile() {
    if (!Platform.isIOS) return null;
    // tmp and Documents are siblings in the app container. This needs no
    // plugin, which may be the very thing that does not work.
    return File(
      '${Directory.systemTemp.parent.path}/Documents/venera-startup.log',
    );
  }

  static void add(String line) {
    final entry = '[${_clock.elapsedMilliseconds} ms] $line';
    lines.add(entry);
    try {
      _file?.writeAsStringSync('$entry\n', mode: FileMode.append, flush: true);
    } catch (_) {
      // Diagnostics must never break startup.
    }
  }

  static Future<T> track<T>(String step, Future<T> future) async {
    _pending.add(step);
    add('$step: start');
    try {
      final result = await future;
      add('$step: done');
      return result;
    } catch (e) {
      add('$step: failed: $e');
      rethrow;
    } finally {
      _pending.remove(step);
    }
  }
}
