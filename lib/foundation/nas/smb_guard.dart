import 'dart:async';

/// Puts a time limit on every call of a connection, and stops using one that
/// exceeded it.
///
/// dart_smb2 waits forever for a server that silently disappeared, such as
/// after leaving the home network with a phone. The timeout of libsmb2 cannot
/// be used: when it fires, the library frees memory twice and the app crashes.
/// Without a limit here an upload never ends, and every later NAS task waits
/// behind it until the app is restarted.
class NasCallGuard<C> {
  NasCallGuard(
    this._connect,
    this._disconnect, {
    required this.isConnectionError,
    this.connectLimit = const Duration(seconds: 45),
  });

  final Future<C> Function() _connect;
  final Future<void> Function(C client) _disconnect;
  final bool Function(Object error) isConnectionError;
  final Duration connectLimit;

  C? _client;

  /// Set after a failed reconnection: every further call would only wait for
  /// another timeout.
  Object? _gone;

  Future<void> open() async {
    final pending = _connect();
    try {
      _client = await pending.timeout(connectLimit);
    } on TimeoutException {
      // Should it still connect, nothing will use that connection.
      pending.then(_dispose).ignore();
      throw TimeoutException('The NAS did not answer', connectLimit);
    }
  }

  /// Runs [step] on a usable connection. It fails once it made no progress for
  /// [limit]; steps that transfer data report progress through `alive`. The
  /// call after a lost connection gets one new connection, so that cleaning up
  /// and releasing the write lock can still work.
  Future<T> run<T>(
    Future<T> Function(C client, void Function() alive) step, {
    Duration limit = const Duration(minutes: 1),
  }) async {
    if (_gone != null) throw StateError('NAS connection lost. $_gone');
    if (_client == null) {
      try {
        await open();
      } catch (error) {
        _gone = error;
        rethrow;
      }
    }
    final client = _client as C;
    final done = Completer<T>();
    Timer? timer;
    void alive() {
      timer?.cancel();
      if (done.isCompleted) return;
      timer = Timer(limit, () {
        if (!done.isCompleted) {
          done.completeError(
            TimeoutException('The NAS stopped responding', limit),
          );
        }
      });
    }

    alive();
    Future.sync(() => step(client, alive))
        .then(
          (value) {
            if (!done.isCompleted) done.complete(value);
          },
          onError: (Object error, StackTrace stack) {
            if (!done.isCompleted) done.completeError(error, stack);
          },
        )
        .whenComplete(() => timer?.cancel());
    try {
      return await done.future;
    } catch (error) {
      if ((error is TimeoutException || isConnectionError(error)) &&
          identical(_client, client)) {
        _client = null;
        unawaited(_dispose(client));
      }
      rethrow;
    }
  }

  Future<void> close() async {
    final client = _client;
    _client = null;
    if (client != null) await _dispose(client);
  }

  /// Disconnecting a stuck connection does not return either.
  Future<void> _dispose(C client) async {
    try {
      await _disconnect(client).timeout(const Duration(seconds: 5));
    } catch (_) {}
  }
}
