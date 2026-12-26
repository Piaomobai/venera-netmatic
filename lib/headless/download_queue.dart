import 'dart:async';
import 'package:venera_netmatic/network/download.dart';
import 'cli.dart';
import 'jobs.dart';

/// Stable diagnostics never include signed URLs, headers or source credentials.
Map<String, dynamic> downloadFailure(String message) {
  final text = message.toLowerCase().replaceAll(
    RegExp(r'https?://\S+'),
    '<url>',
  );
  final status =
      RegExp(
        r'(?:status(?:\s+code)?(?:\s+of)?|http)[^0-9]{0,16}(401|403|404|429)\b',
      ).firstMatch(text)?.group(1) ??
      RegExp(r'^\s*(401|403|404|429)\b').firstMatch(text)?.group(1);
  if (status == '401' ||
      text.contains('authentication') ||
      text.contains('not logged in')) {
    return {
      'code': 'authentication_required',
      'message': 'Source authentication needs attention.',
      'retryable': false,
      'pauseSession': true,
    };
  }
  if (isStorageFailure(text)) {
    final readOnly =
        text.contains('permission denied') ||
        text.contains('read-only file system');
    return {
      'code': readOnly ? 'storage_unavailable' : 'storage_full',
      'message': readOnly
          ? 'Download storage is not writable.'
          : 'Download storage is full.',
      'retryable': false,
      'pauseSession': true,
    };
  }
  // Remote library books offered only as PDF/EPUB/CBR (both the English and
  // the translated messages name the readable formats).
  if (text.contains('cbz/zip')) {
    return {
      'code': 'unsupported_format',
      'message':
          'The server offers this book only in formats Venera cannot read '
          '(CBZ/ZIP/7Z needed).',
      'retryable': false,
    };
  }
  if (status == '429') {
    return {
      'code': 'rate_limited',
      'message': 'The source requested a slower request rate.',
      'retryable': true,
    };
  }
  if (status == '404' || status == '403') {
    return {
      'code': 'resource_unavailable',
      'message': 'The source denied access to this resource.',
      'retryable': status == '403',
    };
  }
  if (text.contains('timeout') ||
      text.contains('timed out') ||
      text.contains('stalled')) {
    return {
      'code': 'download_stalled',
      'message': 'The download made no progress within its idle limit.',
      'retryable': true,
    };
  }
  return {
    'code': 'download_failed',
    'message': 'Download failed; source or network may be unavailable.',
    'retryable': true,
  };
}

/// The CLI owns queue advancement. A task leaving the list is only successful
/// after its operation and the queue's durable write have both completed.
class CliDownloadQueue {
  CliDownloadQueue({
    required this.tasks,
    required this.flush,
    required this.jobs,
    required this.control,
    required this.report,
  });
  final List<DownloadTask> Function() tasks;
  final Future<void> Function() flush;
  final CliJobs jobs;
  final CliControl control;
  final void Function(Map<String, dynamic>) report;

  Future<String> jobFor(DownloadTask task) async =>
      jobs.pendingDownload(task.comicType.sourceKey, task.id) ??
      await jobs.create('download', {
        'sourceKey': task.comicType.sourceKey,
        'comicId': task.id,
      });

  Future<CliResult> drain({
    DownloadTask? only,
    Duration? idleTimeout = const Duration(minutes: 5),
  }) async {
    final results = <Map<String, dynamic>>[];
    await flush();
    final remaining = only == null ? List<DownloadTask>.from(tasks()) : [only];
    while (true) {
      control.check();
      // Read the queue again every time: `downloads move`, `pause` and
      // `unpause` change it while a comic is downloading.
      final task =
          (only == null ? tasks().where(remaining.contains) : remaining)
              .where((task) => !task.held)
              .firstOrNull;
      if (task == null) break;
      remaining.remove(task);
      final id = await jobFor(task);
      await jobs.update(id, 'running');
      final idle = Stopwatch()..start();
      var previousProgress = task.progress;
      var previousActivity = task.activityToken;
      var stalled = false;
      var heldStop = false;
      // `downloads pause` stops the task itself. Noted at that moment, because
      // the task may be unpaused again before it has settled.
      void noticeHold() {
        if (task.held) heldStop = true;
      }

      void progress() {
        if (task.speed > 0 ||
            task.progress != previousProgress ||
            task.activityToken != previousActivity) {
          idle.reset();
          previousProgress = task.progress;
          previousActivity = task.activityToken;
        }
        if (idleTimeout != null && idle.elapsed >= idleTimeout) {
          stalled = true;
          task.pause();
        }
        noticeHold();
        if (control.cancelled || control.timedOut || heldStop) task.pause();
        report({
          'jobId': id,
          'sourceKey': task.comicType.sourceKey,
          'comicId': task.id,
          'progress': task.progress,
          'bytesPerSecond': task.speed,
          'state': task.isPaused ? 'stopping' : 'running',
        });
      }

      Timer? timer;
      try {
        final source = task.comicType.comicSource;
        if (source != null) {
          try {
            await control.wait(source.ensureInitialized());
          } on TimeoutException {
            throw const CliException(
              'source_initialization_timeout',
              'The source did not finish initializing.',
            );
          }
        }
        control.check();
        if (task.held) {
          await jobs.update(id, 'paused', errorCode: 'paused_by_user');
          results.add(_pausedResult(id, task));
          remaining.add(task);
          continue;
        }
        task.addListener(noticeHold);
        task.resume();
        idle.reset();
        timer = Timer.periodic(
          const Duration(milliseconds: 500),
          (_) => progress(),
        );
        progress();
        await task.settled;
        await flush();
        if (control.cancelled || control.timedOut) {
          await jobs.update(
            id,
            'paused',
            errorCode: control.timedOut ? 'timeout' : 'cancelled',
          );
          control.check();
        }
        final complete = !task.isError && !tasks().contains(task);
        if (!complete && !task.isError && (heldStop || task.held)) {
          await jobs.update(id, 'paused', errorCode: 'paused_by_user');
          results.add(_pausedResult(id, task));
          // Unpaused before the queue ends, it is downloaded in this run.
          remaining.add(task);
          continue;
        }
        final state = complete ? 'completed' : 'failed';
        final error = complete
            ? null
            : downloadFailure(stalled ? 'stalled' : task.message);
        await jobs.update(
          id,
          state,
          error: complete ? null : error!['message'] as String,
          errorCode: error?['code'] as String?,
        );
        results.add({
          'jobId': id,
          'state': state,
          'comicId': task.id,
          'sourceKey': task.comicType.sourceKey,
          if (error != null) 'error': error,
        });
      } catch (error) {
        task.pause();
        await task.settled;
        await flush();
        if (!control.cancelled && !control.timedOut) {
          await jobs.update(
            id,
            'failed',
            error: 'Download or persistence failed.',
            errorCode: error is CliException ? error.code : 'download_failed',
          );
        } else {
          await jobs.update(
            id,
            'paused',
            errorCode: control.timedOut ? 'timeout' : 'cancelled',
          );
        }
        control.check();
        rethrow;
      } finally {
        timer?.cancel();
        task.removeListener(noticeHold);
      }
    }
    final failures = results.where((e) => e['state'] == 'failed').length;
    final completed = results.where((e) => e['state'] == 'completed').length;
    final paused = tasks().where((task) => task.held).length;
    return CliResult(
      {
        'jobs': results,
        'completed': completed,
        'failed': failures,
        if (paused > 0) 'paused': paused,
      },
      status: failures > 0 ? 'error' : 'success',
      code: failures > 0 ? 'download_failed' : null,
      message: failures > 0
          ? 'Some downloads failed; the queue is saved.'
          : paused > 0
          ? 'Download queue completed; paused comics are skipped.'
          : 'Download queue completed.',
      exitCode: failures > 0 ? 1 : 0,
    );
  }

  Map<String, dynamic> _pausedResult(String jobId, DownloadTask task) => {
    'jobId': jobId,
    'state': 'paused',
    'comicId': task.id,
    'sourceKey': task.comicType.sourceKey,
  };
}
