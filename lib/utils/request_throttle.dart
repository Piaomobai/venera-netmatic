/// 批量扫描（标签筛选、多标签搜索）时对漫画源请求的保护：
/// 同一漫画源的请求按顺序发送并保持最小间隔，失败时按指数退避重试，
/// 以免短时间内请求过多过快导致漫画源无响应或报错（例如 HTTP 429）。
library;

import 'dart:async';

import 'package:venera_netmatic/foundation/res.dart';

class SourceRequestThrottle {
  SourceRequestThrottle._();

  static final instance = SourceRequestThrottle._();

  /// 同一漫画源两次请求之间的最小间隔。
  Duration interval = const Duration(milliseconds: 300);

  /// 失败后最多重试的次数。
  int maxRetries = 2;

  /// 第一次重试前的等待时间，之后每次翻倍。
  Duration retryDelay = const Duration(seconds: 1);

  /// 单个请求的超时时间。
  Duration timeout = const Duration(seconds: 30);

  final Map<String, Future<void>> _chains = {};

  final Map<String, DateTime> _lastStart = {};

  /// 依序发送 [task]：等待同源上一个请求开始后至少 [interval]。
  Future<T> schedule<T>(String sourceKey, Future<T> Function() task) {
    var completer = Completer<T>();
    var previous = _chains[sourceKey] ?? Future<void>.value();
    late Future<void> chain;
    chain = previous.then((_) async {
      var last = _lastStart[sourceKey];
      if (last != null && interval > Duration.zero) {
        var wait = interval - DateTime.now().difference(last);
        if (wait > Duration.zero) await Future<void>.delayed(wait);
      }
      _lastStart[sourceKey] = DateTime.now();
      // 同一漫画源的请求逐个完成，避免并发打满。
      try {
        completer.complete(await task());
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    _chains[sourceKey] = chain;
    chain.whenComplete(() {
      if (identical(_chains[sourceKey], chain)) _chains.remove(sourceKey);
    });
    return completer.future;
  }

  /// 带间隔、超时与重试地执行一个漫画源请求。
  /// [isCancelled] 为 true 时不再重试。
  Future<Res<T>> run<T>(
    String sourceKey,
    Future<Res<T>> Function() request, {
    bool Function()? isCancelled,
  }) async {
    var delay = retryDelay;
    Res<T> res = const Res(null, errorMessage: 'Unknown error');
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      if (attempt > 0) {
        if (isCancelled?.call() ?? false) break;
        await Future<void>.delayed(delay);
        delay *= 2;
        if (isCancelled?.call() ?? false) break;
      }
      try {
        res = await schedule(sourceKey, () => request().timeout(timeout));
      } on TimeoutException {
        res = const Res(null, errorMessage: 'Request timed out');
      } catch (e) {
        res = Res(null, errorMessage: e.toString());
      }
      if (!res.error || !isRetryable(res.errorMessage)) break;
    }
    return res;
  }

  /// 需要用户操作的错误（Cloudflare 验证、登录）不重试。
  static bool isRetryable(String? message) {
    if (message == null) return true;
    var m = message.toLowerCase();
    return !(m.contains('cloudflare') ||
        m.contains('login') ||
        m.contains('登录') ||
        m.contains('登入') ||
        m.contains('unauthorized') ||
        m.contains('authentication'));
  }
}
