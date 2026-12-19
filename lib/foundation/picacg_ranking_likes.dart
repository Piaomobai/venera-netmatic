import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/js_engine.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';

/// The leaderboard's totalLikes can be stale even when nonzero. Request only
/// the detail record: loadComicInfo also fetches chapters and recommendations.
Future<Res<int>> loadPicacgRankingLikes(String id) async {
  if (!RegExp(r'^[a-fA-F0-9]{24}$').hasMatch(id)) {
    return const Res.error('Invalid Picacg id');
  }
  final result = await JsEngine().runCode('''
    (async () => {
      const source = ComicSource.sources.picacg;
      const id = ${jsonEncode(id)};
      const token = source?.loadData('token');
      if (!token || typeof source.buildHeaders !== 'function') return null;
      const path = 'comics/' + id;
      const res = await Network.get(
        source.loadSetting('base_url') + '/' + path,
        source.buildHeaders('GET', path, token)
      );
      if (res.status !== 200) return {status: res.status};
      const book = JSON.parse(res.body)?.data?.comic;
      if (book?._id !== id) return null;
      const count = book.likesCount;
      return Number.isSafeInteger(count) && count >= 0 ? count : null;
    })()
  ''');
  if (result is int && result >= 0) return Res(result);
  if (result is Map && result['status'] == 429) {
    return const Res.error('HTTP 429');
  }
  return const Res.error('No verified Picacg likes');
}

class PicacgRankingLikes {
  PicacgRankingLikes({
    this.load = loadPicacgRankingLikes,
    this.now = DateTime.now,
  });

  // Do not carry entries across source replacement. Never persist any data.
  static final _stores = Expando<PicacgRankingLikes>();
  static PicacgRankingLikes forSource(ComicSource source) =>
      _stores[source] ??= PicacgRankingLikes();

  final Future<Res<int>> Function(String) load;
  final DateTime Function() now;
  final _cache = <String, ({int? count, DateTime until})>{};
  final _pending = <String, Set<ValueChanged<int?>>>{};

  /// Only visible tiles subscribe. Removing the last listener before a
  /// queued request starts cancels it without holding up interactive reads.
  VoidCallback watch(String id, ValueChanged<int?> listener) {
    final cached = _cache[id];
    if (cached != null && now().isBefore(cached.until)) {
      listener(cached.count);
      return () {};
    }
    final listeners = _pending[id];
    if (listeners != null) {
      listeners.add(listener);
      return () => listeners.remove(listener);
    }
    final waiting = _pending[id] = {listener};
    unawaited(_fetch(id, waiting));
    return () => waiting.remove(listener);
  }

  Future<void> _fetch(String id, Set<ValueChanged<int?>> listeners) async {
    // Use an independent serial lane so a slow card cannot stall search,
    // downloads or tag filtering. Honour the app's spacing and 429 cooldown.
    final result = await SourceRequestThrottle.instance.run<int>(
      'picacg:ranking-likes',
      () => load(id),
      isCancelled: () => listeners.isEmpty,
      maxRetries: 0,
      requestTimeout: const Duration(seconds: 12),
    );
    _pending.remove(id);
    if (listeners.isEmpty) return;
    final count = result.dataOrNull;
    final ttl = count == null
        ? const Duration(seconds: 30)
        : const Duration(minutes: 5);
    _cache.remove(id);
    if (_cache.length >= 160) _cache.remove(_cache.keys.first);
    _cache[id] = (count: count, until: now().add(ttl));
    for (final listener in listeners.toList()) {
      listener(count);
    }
  }
}
