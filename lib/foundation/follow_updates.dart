import 'dart:async';
import 'dart:convert';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/scheduler/source_failure_guard.dart';
import 'package:venera_netmatic/foundation/notify/webhook_notifier.dart';
import 'package:venera_netmatic/utils/channel.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'package:venera_netmatic/utils/translations.dart';

class ComicUpdateResult {
  final bool updated;
  final String? errorMessage;

  ComicUpdateResult(this.updated, this.errorMessage);
}

Future<ComicUpdateResult> updateComic(
  FavoriteItemWithUpdateInfo c,
  String folder, {
  bool Function()? isCancelled,
}) async {
  int retries = 3;
  while (true) {
    try {
      var comicSource = c.type.comicSource;
      if (comicSource == null) {
        return ComicUpdateResult(false, "Comic source not found");
      }
      await comicSource.ensureInitialized();
      // Shares the per-source queue and rate limit cooldown with searches.
      var newInfo = (await SourceRequestThrottle.instance.run(
        comicSource.key,
        () => comicSource.loadComicInfo!(c.id),
        maxRetries: 0,
        requestTimeout: const Duration(minutes: 2),
        isCancelled: isCancelled,
      )).data;

      var newTags = <String>[];
      for (var entry in newInfo.tags.entries) {
        const shouldIgnore = ['author', 'artist', 'time'];
        var namespace = entry.key;
        if (shouldIgnore.contains(namespace.toLowerCase())) {
          continue;
        }
        for (var tag in entry.value) {
          newTags.add("$namespace:$tag");
        }
      }

      var item = FavoriteItem(
        id: c.id,
        name: newInfo.title,
        coverPath: newInfo.cover,
        author:
            newInfo.subTitle ?? newInfo.tags['author']?.firstOrNull ?? c.author,
        type: c.type,
        tags: newTags,
      );

      LocalFavoritesManager().updateInfo(folder, item, false);

      var updated = false;
      var updateTime = newInfo.findUpdateTime();
      if (updateTime != null && updateTime != c.updateTime) {
        LocalFavoritesManager().updateUpdateTime(
          folder,
          c.id,
          c.type,
          updateTime,
        );
        updated = true;
      } else {
        LocalFavoritesManager().updateCheckTime(folder, c.id, c.type);
      }
      return ComicUpdateResult(updated, null);
    } catch (e, s) {
      Log.error("Check Updates", e, s);
      final message = e.toString();
      retries--;
      // Asking again within seconds cannot lift a rate limit or fix a login.
      if (retries == 0 ||
          (isCancelled?.call() ?? false) ||
          SourceRequestThrottle.isRateLimited(message) ||
          !SourceRequestThrottle.isRetryable(message)) {
        return ComicUpdateResult(false, message);
      }
      await Future.delayed(const Duration(seconds: 2));
      if (isCancelled?.call() ?? false) {
        return ComicUpdateResult(false, message);
      }
    }
  }
}

class UpdateProgress {
  final int total;
  final int current;
  final int errors;
  final int updated;
  final FavoriteItemWithUpdateInfo? comic;
  final String? errorMessage;

  UpdateProgress(
    this.total,
    this.current,
    this.errors,
    this.updated, [
    this.comic,
    this.errorMessage,
  ]);
}

/// Sources the background check leaves alone for a while after they were
/// blocked, so its ten-minute timer does not keep asking them again.
final _pausedSources = <int, DateTime>{};

const _sourcePause = Duration(hours: 1);

void updateFolderBase(
  String folder,
  StreamController<UpdateProgress> stream,
  bool ignoreCheckTime,
) async {
  // Cancelling the subscription has to stop the requests, not only the events.
  var cancelled = false;
  stream.onCancel = () {
    cancelled = true;
  };
  await _checkFolder(folder, stream, ignoreCheckTime, () => cancelled);
  stream.close();
}

Future<void> _checkFolder(
  String folder,
  StreamController<UpdateProgress> stream,
  bool ignoreCheckTime,
  bool Function() isCancelled,
) async {
  var comics = LocalFavoritesManager().getComicsWithUpdatesInfo(folder);
  int total = comics.length;
  int current = 0;
  int errors = 0;
  int updated = 0;
  final updatedTitles = <String>[];

  stream.add(UpdateProgress(total, current, errors, updated));

  var comicsToUpdate = <FavoriteItemWithUpdateInfo>[];

  for (var comic in comics) {
    if (!ignoreCheckTime) {
      var lastCheckTime = comic.lastCheckTime;
      if (lastCheckTime != null &&
          DateTime.now().difference(lastCheckTime).inDays < 1) {
        current++;
        stream.add(UpdateProgress(total, current, errors, updated));
        continue;
      }
    }
    comicsToUpdate.add(comic);
  }

  total = comicsToUpdate.length;
  current = 0;
  stream.add(UpdateProgress(total, current, errors, updated));

  final guard = SourceFailureGuard();

  bool isBlocked(FavoriteItemWithUpdateInfo comic) {
    if (guard.isBlocked('${comic.type.value}')) return true;
    final until = _pausedSources[comic.type.value];
    return !ignoreCheckTime &&
        until != null &&
        until.isAfter(DateTime.now());
  }

  void report(FavoriteItemWithUpdateInfo comic, ComicUpdateResult result) {
    current++;
    if (result.updated) {
      updated++;
      updatedTitles.add(comic.name);
    }
    if (result.errorMessage != null) {
      errors++;
    }
    stream.add(
      UpdateProgress(
        total,
        current,
        errors,
        updated,
        comic,
        result.errorMessage,
      ),
    );
  }

  final skipped = ComicUpdateResult(
    false,
    "Skipped after repeated failures from this source".tl,
  );

  var channel = Channel<FavoriteItemWithUpdateInfo>(10);

  // Producer
  () async {
    var c = 0;
    for (var comic in comicsToUpdate) {
      if (isCancelled()) break;
      if (isBlocked(comic)) {
        report(comic, skipped);
        continue;
      }
      await channel.push(comic);
      c++;
      // Throttle
      if (c % 5 == 0) {
        var delay = c % 100 + 1;
        if (delay > 10) {
          delay = 10;
        }
        await Future.delayed(Duration(seconds: delay));
      }
    }
    channel.close();
  }();

  // Consumers
  var updateFutures = <Future>[];
  for (var i = 0; i < 5; i++) {
    var f = () async {
      while (true) {
        var comic = await channel.pop();
        if (comic == null) {
          break;
        }
        // Keep draining after a cancel so the producer is never left waiting.
        if (isCancelled()) continue;
        if (isBlocked(comic)) {
          report(comic, skipped);
          continue;
        }
        final sourceKey = '${comic.type.value}';
        // Also drops a request still queued behind the one that got the source
        // blocked, instead of sending it after the cooldown.
        bool dropped() => isCancelled() || guard.isBlocked(sourceKey);
        var result = await updateComic(comic, folder, isCancelled: dropped);
        if (result.errorMessage != null &&
            result.errorMessage!.endsWith('Cancelled') &&
            guard.isBlocked(sourceKey)) {
          report(comic, skipped);
          continue;
        }
        if (result.errorMessage == null) {
          guard.succeeded(sourceKey);
        } else if (guard.failed(sourceKey, result.errorMessage)) {
          _pausedSources[comic.type.value] = DateTime.now().add(_sourcePause);
        }
        report(comic, result);
      }
    }();
    updateFutures.add(f);
  }

  await Future.wait(updateFutures);

  if (updated > 0) {
    LocalFavoritesManager().notifyChanges();
    unawaited(WebhookNotifier.updatesFound(folder, updatedTitles));
  }
}

Stream<UpdateProgress> updateFolder(String folder, bool ignoreCheckTime) {
  var stream = StreamController<UpdateProgress>();
  updateFolderBase(folder, stream, ignoreCheckTime);
  return stream.stream;
}

Future<String> getUpdatedComicsAsJson(String folder) async {
  var comics = LocalFavoritesManager().getComicsWithUpdatesInfo(folder);
  var updatedComics = comics.where((c) => c.hasNewUpdate).toList();
  var jsonList = updatedComics
      .map(
        (c) => {
          'id': c.id,
          'name': c.name,
          'coverUrl': c.coverPath,
          'author': c.author,
          'type': c.type.sourceKey,
          'updateTime': c.updateTime,
          'tags': c.tags,
        },
      )
      .toList();
  return jsonEncode(jsonList);
}
