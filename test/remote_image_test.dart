import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/remote_library/opds_feed.dart';
import 'package:venera_netmatic/network/images.dart';

void main() {
  test('an empty or error page is not accepted as an image', () async {
    final directory = await Directory.systemTemp.createTemp('remote_image');
    App.dataPath = directory.path;
    App.cachePath = directory.path;
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);
    var response = Uint8List(0);
    ComicSourceManager().add(
      ComicSource.builtin(
        name: 'Remote',
        key: 'remote_image_test',
        version: '1.0.0',
        loadComicInfo: null,
        loadComicPages: null,
        imageBytesLoader: (key, comicId, epId, {cancelToken}) async => response,
      ),
    );
    addTearDown(() => ComicSourceManager().remove('remote_image_test'));
    Future<Uint8List> load() => ImageDownloader.comicImageBytes(
      'page-1',
      'remote_image_test',
      'comic',
      'chapter',
    );

    await expectLater(load(), throwsA(contains('Empty response')));
    response = utf8.encode('<html><body>Please log in</body></html>');
    await expectLater(load(), throwsA(contains('web page')));
    // Neither answer was cached, so the page loads once the server recovers.
    response = png;
    expect(await load(), png);
  });

  test('links behind a proxy that drops https keep the credentials', () {
    final feed = OpdsFeed.parse(
      '<feed xmlns="http://www.w3.org/2005/Atom">'
          '<link rel="next" href="http://books.example/opds?page=2"/>'
          '<entry><title>a</title>'
          '<link rel="subsection" type="application/atom+xml" '
          'href="http://other.example/opds/a"/></entry></feed>',
      'https://books.example/opds',
    );
    expect(feed.nextUrl, 'https://books.example/opds?page=2');
    // A different server is left as it is.
    expect(
      feed.entries.single.links.single.href,
      'http://other.example/opds/a',
    );
  });
}
