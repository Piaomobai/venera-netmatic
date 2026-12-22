import 'package:venera_netmatic/utils/request_throttle.dart';

/// Stops one run over many comics from hammering a source that keeps failing,
/// for example because it is rate limiting or the login has expired.
///
/// A source is blocked at once when it reports a rate limit, and otherwise
/// after [maxConsecutiveFailures] failures in a row. A missing comic says
/// nothing about the source and is not counted.
class SourceFailureGuard {
  static const int maxConsecutiveFailures = 5;

  final _failures = <String, int>{};

  final _blocked = <String>{};

  /// Whether any source was blocked for rate limiting.
  bool rateLimited = false;

  bool isBlocked(String sourceKey) => _blocked.contains(sourceKey);

  void succeeded(String sourceKey) => _failures.remove(sourceKey);

  /// Records a failed request. Returns true when it blocks the source.
  bool failed(String sourceKey, String? message) {
    if (_blocked.contains(sourceKey)) return false;
    if (SourceRequestThrottle.isRateLimited(message)) {
      rateLimited = true;
      return _blocked.add(sourceKey);
    }
    if (_isMissing(message)) return false;
    final count = _failures.update(sourceKey, (n) => n + 1, ifAbsent: () => 1);
    return count >= maxConsecutiveFailures && _blocked.add(sourceKey);
  }

  static bool _isMissing(String? message) {
    if (message == null) return false;
    final text = message.toLowerCase();
    return text.contains('not found') ||
        RegExp(r'(^|[^0-9])(404|410)([^0-9]|$)').hasMatch(text);
  }
}
