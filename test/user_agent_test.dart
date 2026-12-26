import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/consts.dart';
import 'package:venera_netmatic/network/user_agent.dart';

void main() {
  test(
    'MangaDex gets the app\'s own User-Agent, other hosts a browser one',
    () {
      // MangaDex forbids a spoofed User-Agent and challenges browser ones.
      for (final url in [
        'https://api.mangadex.org/manga?title=x',
        'https://uploads.mangadex.org/covers/a/b.jpg',
        'https://mangadex.org/title/a',
        'https://abc.def.mangadex.network:443/data/h/1.png',
      ]) {
        expect(defaultUserAgent(url), 'venera/v${App.version}', reason: url);
      }
      for (final url in [
        'https://api.copy2000.online/api/v3/comics',
        'https://notmangadex.org/',
        'https://mangadex.org.example.com/',
        'cover.jpg',
        '::::',
      ]) {
        expect(defaultUserAgent(url), webUA, reason: url);
      }
    },
  );
}
