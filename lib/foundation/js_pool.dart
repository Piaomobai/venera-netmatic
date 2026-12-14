import 'dart:async';
import 'dart:isolate';
import 'package:flutter/services.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:venera_netmatic/foundation/js_engine.dart';
import 'package:venera_netmatic/foundation/log.dart';

class JSPool {
  static final int _maxInstances = 4;
  final List<IsolateJsEngine> _instances = [];
  Future<void>? _initFuture;

  static final JSPool _singleton = JSPool._internal();
  factory JSPool() {
    return _singleton;
  }
  JSPool._internal();

  Future<void> init() => _initFuture ??= _doInit();

  Uint8List? _jsInit;

  Future<void> _doInit() async {
    try {
      var jsInitBuffer = await rootBundle.load("assets/init.js");
      var jsInit = jsInitBuffer.buffer.asUint8List();
      _jsInit = jsInit;
      for (int i = 0; i < _maxInstances; i++) {
        _instances.add(IsolateJsEngine(jsInit));
      }
    } catch (_) {
      _initFuture = null;
      rethrow;
    }
  }

  Future<dynamic> execute(String jsFunction, List<dynamic> args) async {
    await init();
    // A crashed or stuck isolate closes itself. It would otherwise look
    // idle and receive most new tasks, so replace it.
    for (var i = 0; i < _instances.length; i++) {
      if (_instances[i].isClosed) _instances[i] = IsolateJsEngine(_jsInit!);
    }
    var selectedInstance = _instances[0];
    for (var instance in _instances) {
      if (instance.pendingTasks < selectedInstance.pendingTasks) {
        selectedInstance = instance;
      }
    }
    return selectedInstance.execute(jsFunction, args);
  }
}

class _IsolateJsEngineInitParam {
  final SendPort sendPort;

  final Uint8List jsInit;

  _IsolateJsEngineInitParam(this.sendPort, this.jsInit);
}

class IsolateJsEngine {
  Isolate? _isolate;

  SendPort? _sendPort;
  ReceivePort? _receivePort;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  final Completer<SendPort> _ready = Completer<SendPort>();

  int _counter = 0;
  final Map<int, Completer<dynamic>> _tasks = {};

  bool _isClosed = false;

  int get pendingTasks => _tasks.length;

  bool get isClosed => _isClosed;

  /// Tasks run one at a time, so a promise that never settles would block
  /// the isolate for good. Such an isolate is closed and replaced.
  static const taskTimeout = Duration(minutes: 2);

  IsolateJsEngine(Uint8List jsInit) {
    _receivePort = ReceivePort();
    _errorPort = ReceivePort();
    _exitPort = ReceivePort();
    _receivePort!.listen(_onMessage);
    _errorPort!.listen((message) {
      final err = Exception('Isolate error: $message');
      if (!_ready.isCompleted) _ready.completeError(err);
      _failPendingTasks(err);
      close();
    });
    _exitPort!.listen((_) {
      final err = StateError('IsolateJsEngine exited unexpectedly.');
      if (!_ready.isCompleted) _ready.completeError(err);
      _failPendingTasks(err);
      close();
    });
    Isolate.spawn(
      _run,
      _IsolateJsEngineInitParam(_receivePort!.sendPort, jsInit),
      onError: _errorPort!.sendPort,
      onExit: _exitPort!.sendPort,
    ).then(
      (isolate) {
        if (_isClosed) {
          isolate.kill(priority: Isolate.immediate);
        } else {
          _isolate = isolate;
        }
      },
      onError: (Object e, StackTrace s) {
        if (!_ready.isCompleted) _ready.completeError(e, s);
        _failPendingTasks(e);
        close();
      },
    );
  }

  void _failPendingTasks(Object error) {
    for (var completer in _tasks.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    _tasks.clear();
  }

  void _onMessage(dynamic message) {
    if (message is SendPort) {
      _sendPort = message;
      if (!_ready.isCompleted) _ready.complete(message);
    } else if (message is TaskResult) {
      final completer = _tasks.remove(message.id);
      if (completer != null) {
        if (message.error != null) {
          completer.completeError(message.error!);
        } else {
          completer.complete(message.result);
        }
      }
    } else if (message is Exception) {
      Log.error("IsolateJsEngine", message.toString());
      if (!_ready.isCompleted) _ready.completeError(message);
      _failPendingTasks(message);
      close();
    }
  }

  static void _run(_IsolateJsEngineInitParam params) async {
    var sendPort = params.sendPort;
    final port = ReceivePort();
    sendPort.send(port.sendPort);
    final engine = JsEngine();
    try {
      JsEngine.cacheJsInit(params.jsInit);
      await engine.init();
    } catch (e, s) {
      sendPort.send(Exception("Failed to initialize JS engine: $e\n$s"));
      port.close();
      return;
    }
    await for (final message in port) {
      if (message == null) {
        engine.dispose();
        port.close();
        break;
      }
      if (message is Task) {
        JSInvokable? jsFunc;
        try {
          final evaluated = engine.runCode(message.jsFunction);
          if (evaluated is! JSInvokable) {
            throw Exception(
              "The provided code does not evaluate to a function.",
            );
          }
          jsFunc = evaluated;
          var result = jsFunc.invoke(message.args);
          if (result is Future) {
            result = await result;
          }
          sendPort.send(TaskResult(message.id, result, null));
        } catch (e) {
          sendPort.send(TaskResult(message.id, null, e.toString()));
        } finally {
          jsFunc?.free();
        }
      }
    }
  }

  Future<dynamic> execute(String jsFunction, List<dynamic> args) async {
    if (_isClosed) {
      throw Exception("IsolateJsEngine is closed.");
    }
    final port = _sendPort ?? await _ready.future;
    if (_isClosed) {
      throw Exception("IsolateJsEngine is closed.");
    }
    final completer = Completer<dynamic>();
    final taskId = _counter++;
    _tasks[taskId] = completer;
    final task = Task(taskId, jsFunction, args);
    port.send(task);
    return completer.future.timeout(
      taskTimeout,
      onTimeout: () {
        final error = TimeoutException(
          'JS compute task did not finish',
          taskTimeout,
        );
        _failPendingTasks(error);
        close();
        throw error;
      },
    );
  }

  void close() async {
    if (!_isClosed) {
      _isClosed = true;
      if (!_ready.isCompleted) {
        _ready.completeError(StateError("IsolateJsEngine is closed."));
      }
      while (_tasks.isNotEmpty) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
      _sendPort?.send(null);
      _sendPort = null;
      _receivePort?.close();
      _errorPort?.close();
      _exitPort?.close();
      _isolate?.kill(priority: Isolate.immediate);
      _isolate = null;
    }
  }
}

class Task {
  final int id;
  final String jsFunction;
  final List<dynamic> args;

  const Task(this.id, this.jsFunction, this.args);
}

class TaskResult {
  final int id;
  final Object? result;
  final String? error;

  const TaskResult(this.id, this.result, this.error);
}
