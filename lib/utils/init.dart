import 'dart:async';

import 'package:flutter/foundation.dart';

/// A mixin class that provides a way to ensure the class is initialized.
abstract mixin class Init {
  bool _isInit = false;
  bool _failed = false;
  Future<void>? _initFuture;

  bool get isInitialized => _isInit;

  final _initCompleter = <Completer<void>>[];

  /// Ensure the class is initialized.
  Future<void> ensureInit() {
    if (_isInit) {
      return Future<void>.value();
    }
    if (_initFuture != null) {
      return _initFuture!;
    }
    // After a failure nothing else may ever call [init] again, and waiting for
    // it would never end. Startup once stopped on a blank screen that way.
    if (_failed) {
      return init();
    }
    var completer = Completer<void>();
    _initCompleter.add(completer);
    return completer.future;
  }

  @protected
  void resetInitState() {
    _isInit = false;
    _failed = false;
    _initFuture = null;
  }

  @protected
  Future<void> doInit();

  /// Initialize the class.
  Future<void> init() {
    if (_isInit) {
      return Future<void>.value();
    }
    return _initFuture ??= _runInit();
  }

  Future<void> _runInit() async {
    try {
      await doInit();
      _isInit = true;
      _failed = false;
      for (var completer in _initCompleter) {
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
      _initCompleter.clear();
    } catch (e, s) {
      _initFuture = null;
      _failed = true;
      for (var completer in _initCompleter) {
        if (!completer.isCompleted) {
          completer.completeError(e, s);
        }
      }
      _initCompleter.clear();
      rethrow;
    }
  }
}
