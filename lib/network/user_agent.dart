import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/consts.dart';

/// The User-Agent for a request whose source did not set one.
///
/// Comic sites generally expect a browser. MangaDex is the opposite: its API
/// rules forbid a spoofed User-Agent and it answers a browser one that is not a
/// browser with a bot challenge page, so its hosts get the app's own name.
String defaultUserAgent(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  for (final domain in const ['mangadex.org', 'mangadex.network']) {
    if (host == domain || host.endsWith('.$domain')) {
      return 'venera/v${App.version}';
    }
  }
  return webUA;
}
