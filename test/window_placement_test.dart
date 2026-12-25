import 'dart:async';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/components/window_frame.dart';

void main() {
  test('a slow earlier write cannot replace a newer window size', () async {
    const created = WindowPlacement(Rect.fromLTWH(10, 10, 1280, 720), false);
    const restored = WindowPlacement(Rect.fromLTWH(10, 10, 900, 600), false);
    WindowPlacement.cache = const WindowPlacement(Rect.zero, false);
    final slow = Completer<void>();
    WindowPlacement? saved;
    Future<void> write(WindowPlacement placement) async {
      if (placement == created) await slow.future;
      saved = placement;
    }

    final first = WindowPlacement.saveIfChanged(() async => created, write);
    final second = WindowPlacement.saveIfChanged(() async => restored, write);
    await pumpEventQueue();
    slow.complete();
    await Future.wait([first, second]);

    // The next tick saves what the window has now.
    await WindowPlacement.saveIfChanged(() async => restored, write);
    expect(saved, restored);
  });
}
