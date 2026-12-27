import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'package:uuid/uuid.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:venera_netmatic/foundation/async_control.dart';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show protected;
import 'package:flutter/widgets.dart' show ChangeNotifier;
import 'package:flutter_saf/flutter_saf.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/nas/nas_library.dart';
import 'package:venera_netmatic/foundation/nas/nas_error_text.dart';
import 'package:venera_netmatic/foundation/nas/nas_manager.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/network/images.dart';
import 'package:venera_netmatic/utils/comic_files.dart';
import 'package:venera_netmatic/utils/ext.dart';
import 'package:venera_netmatic/utils/file_type.dart';
import 'package:venera_netmatic/utils/io.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'package:path/path.dart' as path_util;

import 'file_downloader.dart';

abstract class DownloadTask with ChangeNotifier {
  int _activityToken = 0;

  /// Monotonically advances across non-byte-rate phases (chapter enumeration,
  /// archive extraction, NAS upload) so idle stall detection does not abort them.
  int get activityToken => _activityToken;

  /// The NAS connection the finished download is uploaded to; null keeps it on
  /// this device only.
  String? get nasConnectionId => null;

  set nasConnectionId(String? value) {}

  /// Downloaded, but the NAS did not take it. The comic is not in the local
  /// library until the upload succeeds or is given up.
  bool get failedAtNasUpload =>
      isError &&
      nasConnectionId != null &&
      message.startsWith(_nasUploadFailed);

  /// Takes a failed task out of the error state without starting it.
  void clearError() {}

  /// Gives up the NAS upload of this task and of every queued download bound
  /// for the same connection, so the queue can go on while the NAS is away.
  /// Those that already failed to upload are queued again. A later NAS sync
  /// uploads the comics.
  void keepLocalOnly() {
    final connectionId = nasConnectionId;
    if (connectionId == null) return;
    for (final task in LocalManager().downloadingTasks) {
      if (task.nasConnectionId != connectionId) continue;
      if (task.failedAtNasUpload) task.clearError();
      task.nasConnectionId = null;
    }
    // Only the first task of the queue may run.
    LocalManager().moveToFirst(this);
    resume();
    unawaited(LocalManager().saveCurrentDownloadingTasks());
  }

  @protected
  void markActivity() {
    _activityToken++;
  }

  /// Completes only after all writes and optional NAS finalization settle.
  Future<void> get settled => Future<void>.value();

  /// 0-1
  double get progress;

  bool get isError;

  bool get isPaused;

  /// bytes per second
  int get speed;

  void cancel();

  void pause();

  void resume();

  String get title;

  String? get cover;

  String get message;

  /// root path for the comic. If null, the task is not scheduled.
  String? path;

  /// Paused by itself with Headless `downloads pause`. Headless runs skip such
  /// a task until `downloads unpause`; the app keeps the flag but does not act
  /// on it.
  bool held = false;

  /// convert current state to json, which can be used to restore the task
  Map<String, dynamic> toJson();

  LocalComic toLocalComic();

  String get id;

  ComicType get comicType;

  static DownloadTask? fromJson(Map<String, dynamic> json) {
    final task = switch (json["type"]) {
      "ImagesDownloadTask" => ImagesDownloadTask.fromJson(json),
      "ArchiveDownloadTask" => ArchiveDownloadTask.fromJson(json),
      _ => null,
    };
    return task?..held = json["held"] == true;
  }

  @override
  bool operator ==(Object other) {
    return other is DownloadTask &&
        other.id == id &&
        other.comicType == comicType;
  }

  @override
  int get hashCode => Object.hash(id, comicType);
}

/// Whether [message] says the download folder cannot be written at all, so
/// every other queued task would fail the same way.
bool isStorageFailure(String message) {
  final text = message.toLowerCase();
  return const [
    'enospc',
    'no space left',
    'disk full',
    'not enough space',
    'errno = 28',
    '磁盘空间不足',
    '磁碟空間不足',
    'permission denied',
    'read-only file system',
  ].any(text.contains);
}

const _nasUploadFailed = 'NAS upload failed: ';

/// Whether [message] says the comic source rate limits this device or wants
/// the user to log in or pass a check, so its other comics would fail too.
bool isSourceRefusal(String message) {
  if (message.startsWith(_nasUploadFailed)) return false;
  if (SourceRequestThrottle.isRateLimited(message)) return true;
  final text = message.toLowerCase();
  return const [
    'cloudflare',
    'login',
    'not logged in',
    '登录',
    '登入',
    'unauthorized',
  ].any(text.contains);
}

class ImagesDownloadTask extends DownloadTask with _TransferSpeedMixin {
  Future<void>? _activeRun;
  @override
  Future<void> get settled => _activeRun ?? Future<void>.value();
  final ComicSource source;

  final String comicId;

  /// comic details. If null, the comic details will be fetched from the source.
  ComicDetails? comic;

  /// chapters to download. If null, all chapters will be downloaded.
  final List<String>? chapters;

  @override
  String get id => comicId;

  @override
  ComicType get comicType => ComicType(source.key.hashCode);

  String? comicTitle;

  ImagesDownloadTask({
    required this.source,
    required this.comicId,
    this.comic,
    this.chapters,
    this.comicTitle,
    this.nasConnectionId,
  });

  @override
  String? nasConnectionId;

  @override
  void clearError() {
    _isError = false;
    _message = "";
    notifyListeners();
  }

  @override
  void cancel() {
    // Cancelling the task that owns the queue hands it to the next one,
    // unless the user had paused it.
    final startNext =
        LocalManager().isQueueHead(this) &&
        (_isRunning || _resumeRequested || _isError);
    _isRunning = false;
    _resumeRequested = false;
    _coverCancellation?.cancel();
    stopRecorder();
    final pendingTasks = tasks.values.toList();
    for (final t in pendingTasks) {
      if (!t.isComplete) {
        t.cancel();
      }
    }
    for (final t in _inFlightImages.toList()) {
      t.cancel();
    }
    LocalManager().removeTask(this, startNext: startNext);
    final targetPath = path;
    final local = LocalManager().find(id, comicType);
    final chs = chapters;
    if (targetPath == null) {
      // The folder may still be being created.
      if (local == null) {
        settled.whenComplete(() {
          final created = path;
          if (created != null) LocalManager().removeEmptyDirectories(created);
        });
      }
    } else {
      // A new download of the same book must not be given this directory
      // while it is still being removed.
      if (local == null) LocalManager().reserveDirectory(targetPath);
      Future.sync(() async {
        await Future.wait(pendingTasks.map((t) => t.wait()));
        await Future.wait(_inFlightImages.toList().map((t) => t.wait()));
        await settled;
        if (local == null) {
          try {
            await Directory(targetPath).delete(recursive: true);
          } catch (e) {
            Log.error("Download", "Failed to delete directory: $e");
          } finally {
            LocalManager().releaseDirectory(targetPath);
            LocalManager().removeEmptyDirectories(targetPath);
          }
        } else if (chs != null) {
          final canonicalRoot = path_util.canonicalize(targetPath);
          for (var c in chs) {
            // Chapters finished by an earlier download stay.
            if (local.downloadedChapters.contains(c)) continue;
            final safeName = LocalManager.getChapterDirectoryName(c);
            if (safeName.isEmpty || safeName == '.' || safeName == '..') {
              continue;
            }
            final chapterPath = FilePath.join(targetPath, safeName);
            final canonicalChapter = path_util.canonicalize(chapterPath);
            if (!path_util.isWithin(canonicalRoot, canonicalChapter)) {
              continue;
            }
            var dir = Directory(chapterPath);
            if (dir.existsSync()) {
              dir.deleteSync(recursive: true);
            }
          }
        }
      });
    }
  }

  @override
  String? get cover => _cover ?? comic?.cover;

  @override
  String get message => _message;

  @override
  void pause() {
    if (isPaused) {
      _resumeRequested = false;
      return;
    }
    _isRunning = false;
    _resumeRequested = false;
    _coverCancellation?.cancel();
    _message = "Paused";
    // A failed write is logged by the queue; a full disk must not turn into
    // an unhandled error here.
    LocalManager().checkpoint(this).ignore();
    _currentSpeed = 0;
    var shouldMove = <int>[];
    for (var entry in tasks.entries) {
      if (!entry.value.isComplete) {
        entry.value.cancel();
        shouldMove.add(entry.key);
      }
    }
    for (var i in shouldMove) {
      tasks.remove(i);
    }
    stopRecorder();
    notifyListeners();
  }

  @override
  double get progress => _totalCount == 0 ? 0 : _downloadedCount / _totalCount;

  bool _isRunning = false;
  bool _resumeRequested = false;
  CancelToken? _coverCancellation;

  bool _isError = false;

  String _message = "Fetching comic info...";

  String? _cover;

  /// All images to download, key is chapter name
  Map<String, List<String>>? _images;

  /// Downloaded image count
  int _downloadedCount = 0;

  /// Total image count
  int _totalCount = 0;

  /// Current downloading image index
  int _index = 0;

  /// Current downloading chapter, index of [_images]
  int _chapter = 0;

  // A unique plan id prevents a cancelled job's cursor being applied to a new
  // download of the same book. Legacy plans acquire one on their next save.
  String _planId = const Uuid().v4();
  File get _checkpoint =>
      File(FilePath.join(App.dataPath, 'progress-$_planId.json'));

  Future<void> writeCheckpoint() async {
    if (_images == null) return;
    final file = _checkpoint;
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({'pages': _downloadedCount}),
      flush: true,
    );
    await tmp.rename(file.path);
  }

  Future<void> deleteCheckpoint() async {
    await _checkpoint.deleteIgnoreError();
    await File('${_checkpoint.path}.tmp').deleteIgnoreError();
  }

  /// Never advance past missing or empty files. Only trust a contiguous prefix
  /// that this plan actually recorded, not unrelated pages in the destination.
  void _restoreProgress(String? planId) {
    final hasId = planId != null && RegExp(r'^[a-f0-9-]{36}$').hasMatch(planId);
    if (hasId) _planId = planId;
    final images = _images;
    if (images == null || path == null) return;
    var target = _downloadedCount;
    if (hasId && _checkpoint.existsSync()) {
      try {
        final pages =
            jsonDecode(_checkpoint.readAsStringSync())['pages'] as int;
        if (pages >= 0 && pages <= _totalCount) target = pages;
      } catch (error) {
        Log.error('Download', 'Invalid page checkpoint: $error');
      }
    }
    _chapter = _index = _downloadedCount = 0;
    if (_cover != null && !File(_cover!.split('file://').last).existsSync()) {
      _cover = null;
    }
    for (final entry in images.entries) {
      if (_downloadedCount >= target) break;
      final dir = Directory(
        entry.key.isEmpty
            ? path!
            : FilePath.join(
                path!,
                LocalManager.getChapterDirectoryName(entry.key),
              ),
      );
      if (!dir.existsSync()) break;
      final present = <int>{};
      for (final file in dir.listSync(followLinks: false).whereType<File>()) {
        final page = int.tryParse(
          path_util.basenameWithoutExtension(file.path),
        );
        if (page != null && file.lengthSync() > 0) present.add(page);
      }
      while (_index < entry.value.length) {
        if (_downloadedCount >= target || !present.contains(_index)) return;
        _index++;
        _downloadedCount++;
      }
      _chapter++;
      _index = 0;
    }
  }

  var tasks = <int, _ImageDownloadWrapper>{};
  final Set<_ImageDownloadWrapper> _inFlightImages = {};

  int get _maxConcurrentTasks =>
      (appdata.settings["downloadThreads"] as num).toInt();

  void _scheduleTasks() {
    if (!_isRunning || _chapter >= _images!.length) return;
    var images = _images![_images!.keys.elementAt(_chapter)]!;
    var downloading = 0;
    for (var i = _index; i < images.length; i++) {
      if (downloading >= _maxConcurrentTasks) {
        return;
      }
      if (tasks[i] != null) {
        if (!tasks[i]!.isComplete) {
          downloading++;
        }
        if (tasks[i]!.error == null) {
          continue;
        }
      }
      Directory saveTo;
      if (comic!.chapters != null) {
        saveTo = Directory(
          FilePath.join(
            path!,
            LocalManager.getChapterDirectoryName(
              _images!.keys.elementAt(_chapter),
            ),
          ),
        );
        if (!saveTo.existsSync()) {
          saveTo.createSync(recursive: true);
        }
      } else {
        saveTo = Directory(path!);
      }
      var task = _ImageDownloadWrapper(
        this,
        _images!.keys.elementAt(_chapter),
        images[i],
        saveTo,
        i,
      );
      tasks[i] = task;
      _inFlightImages.add(task);
      task.wait().then((task) {
        _inFlightImages.remove(task);
        if (task.isComplete) {
          _scheduleTasks();
        }
      });
      downloading++;
    }
  }

  @override
  void resume() {
    if (_isRunning) return;
    if (_activeRun != null) {
      _resumeRequested = true;
      return;
    }
    _resumeRequested = false;
    _activeRun = _resume()
        .catchError((Object error, StackTrace stack) {
          Log.error('Download', error, stack);
          _setError('Error: $error');
        })
        .whenComplete(() async {
          final pending = _inFlightImages.toList();
          for (final image in pending) {
            image.cancel();
          }
          await Future.wait(pending.map((image) => image.wait()));
          _activeRun = null;
          if (_resumeRequested) {
            _resumeRequested = false;
            resume();
          }
        });
  }

  Future<Res<T>> _runWithRetry<T>(
    Future<T> Function() task, {
    bool readsOnly = true,
  }) async {
    void check() {
      if (!_isRunning) throw StateError('Download paused');
    }

    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        check();
        final operation = task();
        final value = readsOnly
            ? await waitCancellable(operation, checkCancelled: check)
            : await operation;
        check();
        return Res(value);
      } catch (error) {
        if (!_isRunning || attempt == 2) return Res.error(error.toString());
        await Future<void>.delayed(Duration(seconds: attempt + 1));
      }
    }
    throw StateError('Download retry budget exhausted');
  }

  Future<void> _resume() async {
    if (_isRunning) return;
    _isError = false;
    _coverCancellation = CancelToken();
    _message = "Resuming...";
    _isRunning = true;
    notifyListeners();
    runRecorder();

    if (comic == null) {
      _message = "Fetching comic info...";
      notifyListeners();
      var res = await _runWithRetry(() async {
        var r = await source.loadComicInfo!(comicId);
        if (r.error) {
          throw r.errorMessage!;
        } else {
          return r.data;
        }
      });
      if (!_isRunning) {
        return;
      }
      if (res.error) {
        _setError("Error: ${res.errorMessage}");
        return;
      } else {
        comic = res.data;
      }
    }

    if (path == null) {
      try {
        var dir = await LocalManager().findValidDirectory(
          comicId,
          comicType,
          comic!.title,
          author: comic!.findAuthor() ?? comic!.subTitle ?? comic!.uploader,
        );
        if (!(await dir.exists())) {
          await dir.create();
        }
        path = dir.path;
      } catch (e, s) {
        Log.error("Download", e.toString(), s);
        _setError("Error: $e");
        return;
      }
    } else if (!Directory(path!).existsSync()) {
      // The folder was removed while the task waited: start over in the same
      // place instead of failing on every write.
      try {
        await Directory(path!).create(recursive: true);
      } catch (e, s) {
        Log.error("Download", e.toString(), s);
        _setError("Error: $e");
        return;
      }
      _cover = null;
      _chapter = _index = _downloadedCount = 0;
    }

    await LocalManager().saveCurrentDownloadingTasks();

    // Some books (OPDS entries without an image) have no cover: the first
    // page is used instead once the page list is known.
    if (_cover == null && comic!.cover.isNotEmpty) {
      _message = "Downloading cover...";
      notifyListeners();
      var res = await _runWithRetry(() async {
        Uint8List? data;
        await for (var progress in ImageDownloader.loadThumbnail(
          comic!.cover,
          source.key,
          null,
          _coverCancellation,
        )) {
          if (progress.imageBytes != null) {
            data = progress.imageBytes;
          }
        }
        if (data == null) {
          throw "Failed to download cover";
        }
        var fileType = detectFileType(data);
        var file = File(FilePath.join(path!, "cover${fileType.ext}"));
        file.writeAsBytesSync(data);
        return "file://${file.path}";
      }, readsOnly: false);
      if (!_isRunning) return;
      if (res.error) {
        Log.error("Download", res.errorMessage!);
        _setError("Error: ${res.errorMessage}");
        return;
      } else {
        _cover = res.data;
        notifyListeners();
      }
      await LocalManager().saveCurrentDownloadingTasks();
    }

    final expectedChapters = comic!.chapters?.allChapters.keys.where(
      (chapter) => chapters == null || chapters!.contains(chapter),
    );
    if (_images == null ||
        (expectedChapters?.any((chapter) => !_images!.containsKey(chapter)) ??
            false)) {
      if (comic!.chapters == null) {
        _message = "Fetching image list...";
        notifyListeners();
        var res = await _runWithRetry(() async {
          var r = await source.loadComicPages!(comicId, null);
          if (r.error) {
            throw r.errorMessage!;
          } else {
            return r.data;
          }
        });
        if (!_isRunning) {
          return;
        }
        if (res.error) {
          Log.error("Download", res.errorMessage!);
          _setError("Error: ${res.errorMessage}");
          return;
        } else if (res.data.isEmpty) {
          // Not stored, so that a retry asks the source again.
          _setError("Error: No images found in this comic");
          return;
        } else {
          _images = {'': res.data};
          _totalCount = _images!['']!.length;
        }
      } else {
        _images ??= {};
        _totalCount = 0;
        int cpCount = 0;
        int totalCpCount =
            chapters?.length ?? comic!.chapters!.allChapters.length;
        for (var i in comic!.chapters!.allChapters.keys) {
          if (chapters != null && !chapters!.contains(i)) {
            continue;
          }
          if (_images![i] != null) {
            _totalCount += _images![i]!.length;
            continue;
          }
          _message = "Fetching image list ($cpCount/$totalCpCount)...";
          markActivity();
          notifyListeners();
          var res = await _runWithRetry(() async {
            var r = await source.loadComicPages!(comicId, i);
            if (r.error) {
              throw r.errorMessage!;
            } else {
              return r.data;
            }
          });
          if (!_isRunning) {
            return;
          }
          if (res.error) {
            Log.error("Download", res.errorMessage!);
            _setError("Error: ${res.errorMessage}");
            return;
          } else {
            _images![i] = res.data;
            _totalCount += _images![i]!.length;
            cpCount++;
            markActivity();
          }
        }
      }
      if (_totalCount == 0) {
        _images = null;
        _setError("Error: No images found in this comic");
        return;
      }
      _message = "$_downloadedCount/$_totalCount";
      notifyListeners();
      await LocalManager().saveCurrentDownloadingTasks();
    }

    if (!_isRunning) return;
    if (_cover == null) {
      final first = _images!.entries
          .where((e) => e.value.isNotEmpty)
          .firstOrNull;
      if (first == null) {
        _setError("Error: No images found in this comic");
        return;
      }
      _message = "Downloading cover...";
      notifyListeners();
      var res = await _runWithRetry(() async {
        Uint8List? data;
        await for (var progress in ImageDownloader.loadComicImageUnwrapped(
          first.value.first,
          source.key,
          comicId,
          first.key,
          cancelToken: _coverCancellation,
        )) {
          if (progress.imageBytes != null) {
            data = progress.imageBytes;
          }
        }
        if (data == null) {
          throw "Failed to download cover";
        }
        var fileType = detectFileType(data);
        var file = File(FilePath.join(path!, "cover${fileType.ext}"));
        file.writeAsBytesSync(data);
        return "file://${file.path}";
      }, readsOnly: false);
      if (!_isRunning) return;
      if (res.error) {
        Log.error("Download", res.errorMessage!);
        _setError("Error: ${res.errorMessage}");
        return;
      }
      _cover = res.data;
      notifyListeners();
      await LocalManager().saveCurrentDownloadingTasks();
    }
    final elapsed = Stopwatch()..start();
    while (_chapter < _images!.length) {
      var images = _images![_images!.keys.elementAt(_chapter)]!;
      tasks.clear();
      while (_index < images.length) {
        _scheduleTasks();
        var task = tasks[_index];
        if (task == null) {
          // A pause during a checkpoint cleared the scheduled tasks.
          if (isPaused || !_isRunning) return;
          _setError("Error: page ${_index + 1} was not scheduled");
          return;
        }
        await task.wait();
        if (isPaused) {
          return;
        }
        if (task.error != null) {
          Log.error("Download", task.error.toString());
          _setError("Error: ${task.error}");
          return;
        }
        _index++;
        _downloadedCount++;
        _message = "$_downloadedCount/$_totalCount";
        markActivity();
        if (_index < images.length &&
            (_downloadedCount % 16 == 0 || elapsed.elapsed.inSeconds >= 5)) {
          await LocalManager().checkpoint(this);
          elapsed.reset();
        }
      }
      _index = 0;
      _chapter++;
      await LocalManager().checkpoint(this);
      elapsed.reset();
    }

    if (!_isRunning || !await _uploadToNasIfNeeded()) return;
    if (!_isRunning) return;
    await LocalManager().completeTask(this);
    stopRecorder();
  }

  Future<bool> _uploadToNasIfNeeded() async {
    if (nasConnectionId == null) return true;
    _message = 'Uploading to NAS...';
    markActivity();
    notifyListeners();
    try {
      await NasManager.instance.uploadComicDirectory(
        nasConnectionId!,
        toLocalComic(),
        checkCancelled: () {
          if (!_isRunning) throw StateError('Download paused');
        },
        onProgress: (sent, total) {
          _message =
              'Uploading to NAS: '
              '${bytesToReadableString(sent)}/${bytesToReadableString(total)}';
          markActivity();
          notifyListeners();
        },
      );
      markActivity();
      return true;
    } catch (e, s) {
      Log.error('NAS', 'Failed to upload downloaded comic: $e', s);
      _setError('$_nasUploadFailed${nasErrorText(e)}');
      return false;
    }
  }

  @override
  void onNextSecond(Timer t) {
    notifyListeners();
    super.onNextSecond(t);
  }

  void _setError(String message) {
    final wasRunning = _isRunning;
    _isRunning = false;
    _isError = true;
    LocalManager().checkpoint(this).ignore();
    _message = message;
    notifyListeners();
    stopRecorder();
    if (wasRunning) LocalManager().onTaskFailed(this);
  }

  @override
  int get speed => currentSpeed;

  @override
  String get title => comic?.title ?? comicTitle ?? "Loading...";

  @override
  Map<String, dynamic> toJson() {
    return {
      "type": "ImagesDownloadTask",
      "planId": _planId,
      "source": source.key,
      "comicId": comicId,
      "comic": comic?.toJson(),
      "chapters": chapters,
      "path": path,
      "cover": _cover,
      "images": _images,
      "downloadedCount": _downloadedCount,
      "totalCount": _totalCount,
      "index": _index,
      "chapter": _chapter,
      if (nasConnectionId != null) "nasConnectionId": nasConnectionId,
      if (held) "held": true,
    };
  }

  static ImagesDownloadTask? fromJson(Map<String, dynamic> json) {
    if (json["type"] != "ImagesDownloadTask") {
      return null;
    }

    Map<String, List<String>>? images;
    if (json["images"] != null) {
      images = {};
      for (var entry in json["images"].entries) {
        images[entry.key] = List<String>.from(entry.value);
      }
    }

    return ImagesDownloadTask(
        source: ComicSource.find(json["source"])!,
        comicId: json["comicId"],
        comic: json["comic"] == null
            ? null
            : ComicDetails.fromJson(json["comic"]),
        chapters: ListOrNull.from(json["chapters"]),
        nasConnectionId: json["nasConnectionId"] as String?,
      )
      ..path = json["path"]
      .._cover = json["cover"]
      .._images = images
      .._downloadedCount = json["downloadedCount"]
      .._totalCount = json["totalCount"]
      .._index = json["index"]
      .._chapter = json["chapter"]
      .._restoreProgress(json["planId"] as String?);
  }

  @override
  bool get isError => _isError;

  @override
  bool get isPaused => !_isRunning;

  @override
  LocalComic toLocalComic() {
    final previous = LocalManager().find(comicId, comicType);
    return LocalComic(
      id: comic!.id,
      title: title,
      subtitle: comic!.subTitle ?? '',
      tags: comic!.tags.entries.expand((e) {
        return e.value.map((v) => "${e.key}:$v");
      }).toList(),
      directory: LocalManager().relativeDirectoryOf(path!),
      chapters: comic!.chapters,
      cover: File(_cover!.split("file://").last).name,
      comicType: ComicType(source.key.hashCode),
      originalSourceKey: source.key,
      downloadedChapters: <String>{
        ...?previous?.downloadedChapters,
        // A chapter the source returned no pages for is read online later
        // instead of showing up as an empty downloaded chapter.
        ...?(chapters ?? comic?.chapters?.ids.toList())?.where(
          (chapter) => !(_images?[chapter]?.isEmpty ?? false),
        ),
      }.toList(),
      createdAt: previous?.createdAt ?? DateTime.now(),
    );
  }

  @override
  bool operator ==(Object other) {
    if (other is ImagesDownloadTask) {
      return other.comicId == comicId && other.source.key == source.key;
    }
    return false;
  }

  @override
  int get hashCode => Object.hash(comicId, source.key);
}

class _ImageDownloadWrapper {
  final ImagesDownloadTask task;

  final String chapter;

  final int index;

  final String image;

  final Directory saveTo;

  _ImageDownloadWrapper(
    this.task,
    this.chapter,
    this.image,
    this.saveTo,
    this.index,
  ) {
    start();
  }

  bool isComplete = false;

  String? error;

  bool isCancelled = false;
  bool _hasSettled = false;
  final _cancellation = CancelToken();

  void cancel() {
    isCancelled = true;
    _cancellation.cancel();
  }

  var completers = <Completer<_ImageDownloadWrapper>>[];

  var retry = 3;

  Future<void> start() async {
    int lastBytes = 0;
    try {
      await for (var p in ImageDownloader.loadComicImageUnwrapped(
        image,
        task.source.key,
        task.comicId,
        chapter,
        cancelToken: _cancellation,
      )) {
        if (isCancelled) {
          return;
        }
        task.onData(p.currentBytes - lastBytes);
        lastBytes = p.currentBytes;
        if (p.imageBytes != null) {
          var fileType = detectFileType(p.imageBytes!);
          var file = saveTo.joinFile("$index${fileType.ext}");
          await file.writeAsBytes(p.imageBytes!);
          isComplete = true;
          break;
        }
      }
      if (!isComplete && !isCancelled) {
        throw StateError('Image stream ended without image data');
      }
    } catch (e, s) {
      if (isCancelled) {
        return;
      }
      Log.error("Download", e.toString(), s);
      retry--;
      if (retry > 0) {
        // Three immediate attempts all fail during a short network drop.
        await Future.any([
          Future<void>.delayed(Duration(seconds: 3 - retry)),
          _cancellation.whenCancel,
        ]);
        if (isCancelled) return;
        await start();
        return;
      }
      error = e.toString();
    } finally {
      if (isComplete || isCancelled || error != null) {
        _hasSettled = true;
        for (final c in completers) {
          if (!c.isCompleted) c.complete(this);
        }
        completers.clear();
      }
    }
  }

  Future<_ImageDownloadWrapper> wait() {
    if (_hasSettled) {
      return Future.value(this);
    }
    var c = Completer<_ImageDownloadWrapper>();
    completers.add(c);
    return c.future;
  }
}

abstract mixin class _TransferSpeedMixin {
  int _bytesSinceLastSecond = 0;

  int _currentSpeed = 0;

  int get currentSpeed => _currentSpeed;

  Timer? timer;

  void onData(int length) {
    if (timer == null) return;
    if (length < 0) {
      return;
    }
    _bytesSinceLastSecond += length;
  }

  void onNextSecond(Timer t) {
    _currentSpeed = _bytesSinceLastSecond;
    _bytesSinceLastSecond = 0;
  }

  void runRecorder() {
    if (timer != null) {
      timer!.cancel();
    }
    _bytesSinceLastSecond = 0;
    timer = Timer.periodic(const Duration(seconds: 1), onNextSecond);
  }

  void stopRecorder() {
    timer?.cancel();
    timer = null;
    _currentSpeed = 0;
    _bytesSinceLastSecond = 0;
  }
}

class ArchiveDownloadTask extends DownloadTask {
  Future<void>? _activeRun;
  @override
  Future<void> get settled => _activeRun ?? Future<void>.value();
  final String archiveUrl;

  final ComicDetails comic;

  late ComicSource source;

  /// Download comic by archive url
  ///
  /// Currently only support zip file and comics without chapters
  ArchiveDownloadTask(this.archiveUrl, this.comic, {this.nasConnectionId}) {
    source = ComicSource.find(comic.sourceKey)!;
  }

  @override
  String? nasConnectionId;

  @override
  void clearError() {
    _isError = false;
    _message = "";
    notifyListeners();
  }

  FileDownloader? _downloader;

  Future<void>? _pendingStop;

  Future<void>? _activeFinalization;

  int _runGeneration = 0;

  File get _archiveFile =>
      File(partialArchivePath(comic.sourceKey, comic.id, archiveUrl));

  static String partialArchivePath(
    String sourceKey,
    String comicId,
    String archiveUrl,
  ) {
    final identity = '$sourceKey|$comicId|$archiveUrl';
    final suffix = sha256
        .convert(utf8.encode(identity))
        .toString()
        .substring(0, 20);
    return FilePath.join(App.dataPath, 'archive_downloading_$suffix.zip');
  }

  String _message = "Fetching comic info...";

  bool _isRunning = false;

  bool _resumeRequested = false;

  bool _isError = false;

  void _setError(String message) {
    final wasRunning = _isRunning;
    _isRunning = false;
    _isError = true;
    _message = message;
    notifyListeners();
    Log.error("Download", message);
    if (wasRunning) LocalManager().onTaskFailed(this);
  }

  bool _isCancelled = false;

  @override
  void cancel() async {
    final startNext =
        LocalManager().isQueueHead(this) &&
        (_isRunning || _resumeRequested || _isError);
    // Cleaning up takes a while; nothing may restart this task meanwhile.
    _isCancelled = true;
    _isRunning = false;
    _resumeRequested = false;
    _runGeneration++;
    await _pendingStop;
    try {
      await _activeFinalization;
    } catch (_) {
      // An interrupted operation is cleaned up below.
    }
    if (_downloader != null) {
      await _downloader!.deletePartial();
    } else {
      await FileDownloader.deletePartialFiles(_archiveFile.path);
    }
    final directory = path;
    String? removed;
    if (directory != null) {
      final existing = LocalManager().find(id, comicType);
      if (existing == null || existing.baseDir != directory) {
        await Directory(directory).deleteIgnoreError(recursive: true);
        removed = directory;
      }
    }
    // Cleared first: folders of a queued task count as in use.
    path = null;
    if (removed != null) LocalManager().removeEmptyDirectories(removed);
    LocalManager().removeTask(this, startNext: startNext);
  }

  @override
  ComicType get comicType => ComicType(source.key.hashCode);

  @override
  String? get cover => comic.cover;

  @override
  String get id => comic.id;

  @override
  bool get isError => _isError;

  @override
  bool get isPaused => !_isRunning;

  @override
  String get message => _message;

  int _currentBytes = 0;

  int _expectedBytes = 0;

  int _speed = 0;

  @override
  void pause() {
    _isRunning = false;
    _resumeRequested = false;
    _runGeneration++;
    _message = "Paused";
    _pendingStop = () async {
      await _downloader?.stop();
      try {
        await _activeFinalization;
      } catch (_) {
        // The running operation reports its own error.
      }
    }();
    notifyListeners();
  }

  @override
  double get progress =>
      _expectedBytes == 0 ? 0 : _currentBytes / _expectedBytes;

  @override
  void resume() {
    if (_isRunning || _isCancelled) return;
    if (_activeRun != null) {
      _resumeRequested = true;
      return;
    }
    _resumeRequested = false;
    _activeRun = _resume()
        .catchError((Object error, StackTrace stack) {
          Log.error('Download', error, stack);
          _setError('Error: $error');
        })
        .whenComplete(() {
          _activeRun = null;
          if (_resumeRequested) {
            _resumeRequested = false;
            resume();
          }
        });
  }

  Future<void> _resume() async {
    if (_isRunning) {
      return;
    }
    final generation = ++_runGeneration;
    _isError = false;
    _isRunning = true;
    notifyListeners();
    await _pendingStop;
    if (generation != _runGeneration || !_isRunning) return;
    _message = "Downloading...";

    if (path == null) {
      var dir = await LocalManager().findValidDirectory(
        comic.id,
        comicType,
        comic.title,
        author: comic.findAuthor() ?? comic.subTitle ?? comic.uploader,
      );
      if (generation != _runGeneration || !_isRunning) {
        LocalManager().removeEmptyDirectories(dir.path);
        return;
      }
      if (!(await dir.exists())) {
        try {
          await dir.create();
        } catch (e) {
          _setError("Error: $e");
          return;
        }
      }
      path = dir.path;
    } else if (!Directory(path!).existsSync()) {
      try {
        await Directory(path!).create(recursive: true);
      } catch (e) {
        _setError("Error: $e");
        return;
      }
    }

    if (generation != _runGeneration || !_isRunning) return;

    final archiveFile = _archiveFile;

    Log.info("Download", "Downloading $archiveUrl");

    final threads = (appdata.settings['downloadThreads'] as num?)?.toInt() ?? 4;
    _downloader = FileDownloader(
      archiveUrl,
      archiveFile.path,
      maxConcurrent: threads.clamp(1, 8).toInt(),
    );

    bool isDownloaded = false;

    try {
      await for (var status in _downloader!.start()) {
        _currentBytes = status.downloadedBytes;
        _expectedBytes = status.totalBytes;
        _message =
            "${bytesToReadableString(_currentBytes)}/${bytesToReadableString(_expectedBytes)}";
        _speed = status.bytesPerSecond;
        isDownloaded = status.isFinished;
        markActivity();
        notifyListeners();
      }
    } catch (e) {
      _setError("Error: $e");
      return;
    }

    if (!_isRunning || generation != _runGeneration) {
      return;
    }

    if (!isDownloaded) {
      _setError("Error: Download failed");
      return;
    }

    final finalization = _finishArchive(archiveFile, generation);
    _activeFinalization = finalization;
    try {
      await finalization;
    } finally {
      _activeFinalization = null;
    }
  }

  Future<void> _finishArchive(File archiveFile, int generation) async {
    final staging = Directory(
      '${path!}.venera-download-${DateTime.now().microsecondsSinceEpoch}',
    );
    NasFileInstall? install;
    var committed = false;
    try {
      markActivity();
      await _extractArchive(archiveFile.path, staging.path);
      markActivity();
      if (!_isRunning || generation != _runGeneration) return;

      final files = <String>[];
      await for (final entity in staging.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) {
          files.add(FilePath.relativeTo(staging.path, entity.path));
        }
      }
      final layout = planArchiveLayout(files);
      if (!layout.values.any(
        (target) =>
            !target.contains(RegExp(r'[/\\]')) && isComicImageFileName(target),
      )) {
        throw const FormatException('The archive contains no comic images');
      }
      install = await NasFileInstall.begin(
        staging,
        Directory(path!),
        layout.keys.toList(),
        targetPaths: layout,
      );
      markActivity();
      if (!_isRunning || generation != _runGeneration) return;

      if (!await _uploadToNasIfNeeded(generation)) return;
      if (!_isRunning || generation != _runGeneration) return;

      await LocalManager().completeTask(this);
      committed = true;
      await install.finish();
      await archiveFile.deleteIgnoreError();
    } catch (error) {
      if (_isRunning && generation == _runGeneration) {
        _setError('Failed to install archive: $error');
      }
    } finally {
      if (!committed && install != null) {
        await install.rollback();
      }
      await staging.deleteIgnoreError(recursive: true);
    }
  }

  Future<bool> _uploadToNasIfNeeded(int generation) async {
    if (nasConnectionId == null) return true;
    _message = 'Uploading to NAS...';
    markActivity();
    notifyListeners();
    try {
      await NasManager.instance.uploadComicDirectory(
        nasConnectionId!,
        toLocalComic(),
        checkCancelled: () {
          if (!_isRunning || generation != _runGeneration) {
            throw StateError('Download paused');
          }
        },
        onProgress: (sent, total) {
          _message =
              'Uploading to NAS: '
              '${bytesToReadableString(sent)}/${bytesToReadableString(total)}';
          markActivity();
          notifyListeners();
        },
      );
      markActivity();
      return true;
    } catch (e, s) {
      Log.error('NAS', 'Failed to upload downloaded archive: $e', s);
      _setError('$_nasUploadFailed${nasErrorText(e)}');
      return false;
    }
  }

  static Future<void> _extractArchive(String archive, String outDir) async {
    var out = Directory(outDir);
    if (out is AndroidDirectory) {
      // Saf directory can't be accessed by native code.
      final cacheDir = Directory(
        FilePath.join(
          App.cachePath,
          'archive_downloading_${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      try {
        await Isolate.run(() => extractComicArchive(archive, cacheDir.path));
        await copyDirectoryIsolate(cacheDir, out);
      } finally {
        await cacheDir.deleteIgnoreError(recursive: true);
      }
    } else {
      await Isolate.run(() => extractComicArchive(archive, outDir));
    }
  }

  @override
  int get speed => _speed;

  @override
  String get title => comic.title;

  @override
  Map<String, dynamic> toJson() {
    return {
      "type": "ArchiveDownloadTask",
      "archiveUrl": archiveUrl,
      "comic": comic.toJson(),
      "path": path,
      if (nasConnectionId != null) "nasConnectionId": nasConnectionId,
      if (held) "held": true,
    };
  }

  static ArchiveDownloadTask? fromJson(Map<String, dynamic> json) {
    if (json["type"] != "ArchiveDownloadTask") {
      return null;
    }
    return ArchiveDownloadTask(
      json["archiveUrl"],
      ComicDetails.fromJson(json["comic"]),
      nasConnectionId: json["nasConnectionId"] as String?,
    )..path = json["path"];
  }

  String _findCover() {
    final files = Directory(path!)
        .listSync()
        .whereType<File>()
        .where((file) => isComicImageFileName(file.name))
        .toList();
    if (files.isEmpty) {
      throw const FormatException('The archive contains no comic images');
    }
    for (var f in files) {
      if (f.name.startsWith('cover')) {
        return f.name;
      }
    }
    files.sort((a, b) => compareComicPages(a.name, b.name));
    return files.first.name;
  }

  @override
  LocalComic toLocalComic() {
    return LocalComic(
      id: comic.id,
      title: title,
      subtitle: comic.subTitle ?? '',
      tags: comic.tags.entries.expand((e) {
        return e.value.map((v) => "${e.key}:$v");
      }).toList(),
      directory: LocalManager().relativeDirectoryOf(path!),
      chapters: null,
      cover: _findCover(),
      comicType: ComicType(source.key.hashCode),
      downloadedChapters: [],
      createdAt: DateTime.now(),
    );
  }
}

/// Extracts a ZIP archive to an empty staging directory. Rejects paths that
/// escape it and checks each file before any comic image is replaced.
Future<void> extractComicArchive(String archivePath, String outputPath) async {
  final root = path_util.canonicalize(path_util.absolute(outputPath));
  final input = InputFileStream(archivePath);
  try {
    final decoder = ZipDecoder();
    final archive = decoder.decodeStream(input);
    // Sizes from the central directory. archive 4.0.7 reads Zip64 data
    // descriptors (written by zip_flutter and others) as 32-bit values, which
    // leaves ArchiveFile.size as 0 even though the content is intact.
    final expectedSizes = <String, int>{
      for (final header in decoder.directory.fileHeaders)
        header.filename: header.uncompressedSize,
    };
    Directory(root).createSync(recursive: true);
    for (final entry in archive) {
      final target = path_util.canonicalize(path_util.join(root, entry.name));
      if (path_util.isAbsolute(entry.name) ||
          (target != root && !path_util.isWithin(root, target)) ||
          entry.isSymbolicLink) {
        throw FormatException('Unsafe archive entry: ${entry.name}');
      }
      if (entry.isDirectory) {
        Directory(target).createSync(recursive: true);
        continue;
      }
      if (!entry.isFile) continue;

      final outputFile = File(target);
      outputFile.parent.createSync(recursive: true);
      final output = OutputFileStream(target);
      try {
        entry.writeContent(output);
      } finally {
        output.closeSync();
      }
      final expectedSize = expectedSizes[entry.name] ?? entry.size;
      if (outputFile.lengthSync() != expectedSize) {
        throw FormatException('Truncated archive entry: ${entry.name}');
      }
      if (entry.crc32 case final expectedCrc?) {
        var actualCrc = 0;
        await for (final chunk in outputFile.openRead()) {
          actualCrc = getCrc32(chunk, actualCrc);
        }
        if (actualCrc != expectedCrc) {
          throw FormatException('Corrupt archive entry: ${entry.name}');
        }
      }
    }
  } finally {
    await input.close();
  }
}
