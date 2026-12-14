import 'package:flutter/services.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/pages/aggregated_search_page.dart';

bool _isHandling = false;

String? _pendingText;

/// Handle text share event.
/// App will navigate to [AggregatedSearchPage] with the shared text as keyword.
void handleTextShare() {
  if (_isHandling) return;
  _isHandling = true;

  var channel = EventChannel('venera/text_share');
  channel.receiveBroadcastStream().listen(
    (event) {
      if (event is String) _openSharedText(event);
    },
    onError: (Object e) => Log.error("Text Share", e),
  );
}

/// Opens text shared during a cold start once the main page exists.
void flushPendingTextShare() {
  final pending = _pendingText;
  if (pending == null) return;
  _pendingText = null;
  _openSharedText(pending);
}

Future<void> _openSharedText(String text) async {
  // On a cold start the share arrives before the navigator is built.
  for (var i = 0; i < 5 && App.mainNavigatorKey?.currentContext == null; i++) {
    await Future.delayed(const Duration(milliseconds: 100));
  }
  final ctx = App.mainNavigatorKey?.currentContext;
  if (ctx == null) {
    _pendingText = text;
    return;
  }
  try {
    ctx.to(() => AggregatedSearchPage(keyword: text));
  } catch (e, s) {
    Log.error("Text Share", e, s);
  }
}
