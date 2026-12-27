/// 对漫画源请求的保护，GUI 的批量扫描（标签筛选、多标签搜索）与 Headless
/// 的所有源读取共用：同一漫画源的请求按顺序发送并保持最小间隔，失败时按指数
/// 退避重试；漫画源返回限流（HTTP 429 等）时，该源进入冷却期，期间同源请求
/// 一律等待，避免短时间内请求过多过快导致漫画源无响应、报错或封号。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:venera_netmatic/foundation/res.dart';

/// Comes before a website's words in an error. The part before it is the source
/// script's own message.
const siteMessageMark = ' (website: ';

class _RequestCancelled implements Exception {}

class _SourceBusy implements Exception {}

class SourceRequestThrottle {
  SourceRequestThrottle._();

  static final instance = SourceRequestThrottle._();

  /// 同一漫画源两次请求之间的最小间隔（全局设置）。
  /// 单次调用可通过 `minInterval` 要求更长的间隔，但不能更短。
  Duration interval = const Duration(milliseconds: 300);

  /// 失败后最多重试的次数。
  int maxRetries = 2;

  /// 第一次重试前的等待时间，之后每次翻倍。
  Duration retryDelay = const Duration(seconds: 1);

  /// 单个请求的超时时间。
  Duration timeout = const Duration(seconds: 30);

  /// 漫画源返回限流后的首次冷却时间；连续限流时翻倍，最长 [maxCooldown]。
  Duration rateLimitCooldown = const Duration(seconds: 5);

  /// 冷却时间上限。
  Duration maxCooldown = const Duration(minutes: 2);

  final Map<String, Future<void>> _chains = {};

  // Future.timeout does not stop JS requests. Keep the source reserved until
  // the original callback settles, even after its caller has stopped waiting.
  // Each entry is a token, so a late release cannot clear a newer timeout.
  final Map<String, Object> _draining = {};

  /// 超时请求最多占住该源的时间。原请求一直不结束时，到点后解除忙碌，
  /// 避免长期运行的 Headless worker 中该源永远不可用。
  Duration maxDrain = const Duration(minutes: 3);

  final Map<String, DateTime> _lastStart = {};

  final Map<String, DateTime> _cooldownUntil = {};

  final Map<String, Duration> _cooldownStep = {};

  final Map<String, SourceThrottleStats> _stats = {};

  /// 清除冷却与统计，仅供测试使用。
  void resetForTesting() {
    _cooldownUntil.clear();
    _cooldownStep.clear();
    _stats.clear();
    _lastStart.clear();
    _draining.clear();
  }

  /// 各漫画源的排队、限流与错误统计，供 Headless 状态接口使用。
  Map<String, Map<String, dynamic>> snapshot() {
    final now = DateTime.now();
    return {
      for (final e in _stats.entries)
        e.key: {
          'pending': e.value.pending,
          'waitingForTimedOutRequest': _draining.containsKey(e.key),
          'requests': e.value.requests,
          'errors': e.value.errors,
          'rateLimited': e.value.rateLimited,
          if (e.value.lastError != null) 'lastError': e.value.lastError,
          if (e.value.lastErrorAt != null)
            'lastErrorAt': e.value.lastErrorAt!.toUtc().toIso8601String(),
          'cooldownRemainingMs': math.max(
            0,
            (_cooldownUntil[e.key]?.difference(now).inMilliseconds ?? 0),
          ),
        },
    };
  }

  /// 该源冷却期剩余时间；不在冷却期时为 [Duration.zero]。
  Duration cooldownRemaining(String sourceKey) {
    final until = _cooldownUntil[sourceKey];
    if (until == null) return Duration.zero;
    final left = until.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  SourceThrottleStats _statsFor(String key) =>
      _stats.putIfAbsent(key, SourceThrottleStats.new);

  /// 依序发送 [task]：等待同源上一个请求开始后至少 [interval]
  /// （或 [minInterval]，取较大者），并等待冷却期结束。
  Future<T> schedule<T>(
    String sourceKey,
    Future<T> Function() task, {
    Duration? minInterval,
    bool Function()? isCancelled,
  }) {
    final completer = Completer<T>();
    final previous = _chains[sourceKey] ?? Future<void>.value();
    final stats = _statsFor(sourceKey)..pending += 1;
    void check() {
      if (isCancelled?.call() ?? false) throw _RequestCancelled();
      if (_draining.containsKey(sourceKey)) throw _SourceBusy();
    }

    final chain = previous.then((_) async {
      var started = false;
      try {
        check();
        final gap = minInterval != null && minInterval > interval
            ? minInterval
            : interval;
        final last = _lastStart[sourceKey];
        if (last != null && gap > Duration.zero) {
          final wait = gap - DateTime.now().difference(last);
          if (wait > Duration.zero) await _sleep(wait, isCancelled);
          check();
        }
        final cooldown = cooldownRemaining(sourceKey);
        if (cooldown > Duration.zero) await _sleep(cooldown, isCancelled);
        check();
        _lastStart[sourceKey] = DateTime.now();
        started = true;
        stats
          ..pending -= 1
          ..requests += 1;
        completer.complete(await task());
      } catch (e, s) {
        completer.completeError(e, s);
      } finally {
        if (!started) stats.pending--;
      }
    });
    _chains[sourceKey] = chain;
    chain.whenComplete(() {
      if (identical(_chains[sourceKey], chain)) _chains.remove(sourceKey);
    });
    return completer.future;
  }

  /// 带间隔、冷却、超时与重试地执行一个漫画源请求。
  /// 排队和冷却结束后检查 [isCancelled]，取消后不再发起请求。
  /// 未结束的超时请求会暂停该源，其他源仍可用。[minInterval] 只能把间隔调大；
  /// [maxRetries] 覆盖默认重试次数。
  Future<Res<T>> run<T>(
    String sourceKey,
    Future<Res<T>> Function() request, {
    bool Function()? isCancelled,
    Duration? minInterval,
    Duration? requestTimeout,
    int? maxRetries,
  }) async {
    var delay = retryDelay;
    final retries = maxRetries ?? this.maxRetries;
    Res<T> res = const Res(null, errorMessage: 'Unknown error');
    for (var attempt = 0; attempt <= retries; attempt++) {
      if (isCancelled?.call() ?? false) return const Res.error('Cancelled');
      if (attempt > 0) {
        await _sleep(delay, isCancelled);
        delay *= 2;
        if (isCancelled?.call() ?? false) return const Res.error('Cancelled');
      }
      var timedOut = false;
      try {
        res = await schedule(
          sourceKey,
          () {
            final active = request();
            return active.timeout(
              requestTimeout ?? timeout,
              onTimeout: () {
                timedOut = true;
                final token = Object();
                _draining[sourceKey] = token;
                late final Timer cap;
                void release() {
                  cap.cancel();
                  if (identical(_draining[sourceKey], token)) {
                    _draining.remove(sourceKey);
                  }
                }

                // A request that never settles must not block the source for
                // the rest of the process lifetime.
                cap = Timer(maxDrain, release);
                // Discard both late answers and late errors. Neither may affect
                // a result that has already been returned to a caller.
                unawaited(
                  active.then<void>(
                    (_) => release(),
                    onError: (Object _) => release(),
                  ),
                );
                throw TimeoutException('Request timed out');
              },
            );
          },
          minInterval: minInterval,
          isCancelled: isCancelled,
        );
      } on _RequestCancelled {
        return const Res.error('Cancelled');
      } on _SourceBusy {
        return const Res.error('Source busy after timeout. Retry later.');
      } on TimeoutException {
        res = const Res(null, errorMessage: 'Request timed out');
      } catch (e) {
        res = Res(null, errorMessage: e.toString());
      }
      if (isCancelled?.call() ?? false) return const Res.error('Cancelled');
      if (!res.error) {
        _cooldownStep.remove(sourceKey);
        break;
      }
      final stats = _statsFor(sourceKey)
        ..errors += 1
        ..lastError = _shorten(res.errorMessage)
        ..lastErrorAt = DateTime.now();
      if (isRateLimited(res.errorMessage)) {
        stats.rateLimited++;
        _enterCooldown(sourceKey, retryAfter(res.errorMessage));
      }
      if (timedOut || !isRetryable(res.errorMessage)) break;
    }
    return res;
  }

  /// Waits up to [duration], returning early once [isCancelled] is true, so
  /// a cancelled request does not sit out a long cooldown.
  static Future<void> _sleep(
    Duration duration,
    bool Function()? isCancelled,
  ) async {
    if (isCancelled == null) return Future<void>.delayed(duration);
    final end = DateTime.now().add(duration);
    const slice = Duration(milliseconds: 250);
    while (!isCancelled()) {
      final left = end.difference(DateTime.now());
      if (left <= Duration.zero) return;
      await Future<void>.delayed(left < slice ? left : slice);
    }
  }

  /// A source's `Retry-After` is honoured up to this long.
  static const maxRetryAfter = Duration(minutes: 10);

  void _enterCooldown(String sourceKey, Duration? retryAfter) {
    var step = _cooldownStep[sourceKey];
    step = step == null ? rateLimitCooldown : step * 2;
    if (step > maxCooldown) step = maxCooldown;
    _cooldownStep[sourceKey] = step;
    if (retryAfter != null && retryAfter > maxRetryAfter) {
      retryAfter = maxRetryAfter;
    }
    final wait = retryAfter != null && retryAfter > step ? retryAfter : step;
    final until = DateTime.now().add(wait);
    final current = _cooldownUntil[sourceKey];
    if (current == null || until.isAfter(current)) {
      _cooldownUntil[sourceKey] = until;
    }
  }

  static String? _shorten(String? message) {
    if (message == null) return null;
    final line = message.split('\n').first;
    return line.length > 200 ? '${line.substring(0, 200)}…' : line;
  }

  /// 错误信息是否表示漫画源限流。
  static bool isRateLimited(String? message) {
    if (message == null) return false;
    final m = _scriptPart(message).toLowerCase();
    return RegExp(r'(^|[^0-9])429([^0-9]|$)').hasMatch(m) ||
        m.contains('too many requests') ||
        m.contains('rate limit') ||
        m.contains('ratelimit');
  }

  /// 从错误信息中读取 `Retry-After` 秒数（若漫画源脚本提供）。
  static Duration? retryAfter(String? message) {
    if (message == null) return null;
    final match = RegExp(
      r'retry[- ]after[:= ]+(\d{1,5})',
      caseSensitive: false,
    ).firstMatch(message);
    if (match == null) return null;
    return Duration(seconds: int.parse(match.group(1)!));
  }

  /// 需要用户操作的错误（Cloudflare 验证、登录）与明确不会因重试而改变的
  /// 错误（找不到、解析失败）不重试；网络错误、超时、限流与服务端错误重试。
  /// The website's own words, added for the reader, do not decide retries.
  static String _scriptPart(String message) =>
      message.split(siteMessageMark).first;

  static bool isRetryable(String? message) {
    if (message == null) return true;
    final m = _scriptPart(message).toLowerCase();
    if (m == 'cancelled' ||
        m.contains('cloudflare') ||
        m.contains('login') ||
        m.contains('登录') ||
        m.contains('登入') ||
        m.contains('unauthorized') ||
        m.contains('authentication')) {
      return false;
    }
    if (isRateLimited(message)) return true;
    return !(RegExp(r'(^|[^0-9])(400|401|403|404|410)([^0-9]|$)').hasMatch(m) ||
        m.contains('not found') ||
        m.contains('formatexception') ||
        m.contains('invalid argument'));
  }
}

class SourceThrottleStats {
  int pending = 0;
  int requests = 0;
  int errors = 0;
  int rateLimited = 0;
  String? lastError;
  DateTime? lastErrorAt;
}
