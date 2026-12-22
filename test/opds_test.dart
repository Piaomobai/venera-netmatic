import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZipDecoder;
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/opds_server/cbz_stream.dart';
import 'package:venera_netmatic/foundation/opds_server/opds_library.dart';
import 'package:venera_netmatic/foundation/opds_server/opds_server.dart';
import 'package:venera_netmatic/foundation/remote_library/opds_feed.dart';
import 'package:venera_netmatic/foundation/remote_library/opds_source.dart';
import 'package:venera_netmatic/foundation/remote_library/remote_library.dart';

/// Serves files from a temporary folder, like a downloaded comic.
class _FakeLibrary implements OpdsLibrary {
  _FakeLibrary(this.dir);

  final Directory dir;

  @override
  String get key => 'local';

  @override
  String get title => 'Local';

  @override
  bool get inlineBooks => true;

  late final comics_ = [
    OpdsComic(
      id: encodeOpdsId('0:single'),
      title: 'Single & <Book>',
      author: 'Author',
      tags: const ['tag1'],
      source: 'single',
    ),
    OpdsComic(
      id: encodeOpdsId('0:series'),
      title: '系列',
      chapters: const {'ch 1': '第1话', 'ch 2': '第2话'},
      source: 'series',
    ),
  ];

  @override
  Future<List<OpdsComic>> comics({
    String? query,
    String sort = 'recent',
  }) async =>
      comics_.where((c) => query == null || c.title.contains(query)).toList();

  @override
  Future<OpdsComic?> find(String comicId) async =>
      comics_.where((c) => c.id == comicId).firstOrNull;

  @override
  Future<List<OpdsPage>> pages(OpdsComic comic, String? chapterId) async {
    final folder = Directory(
      '${dir.path}/${comic.source}${chapterId == null ? '' : '/$chapterId'}',
    );
    final files = folder.listSync().whereType<File>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    return [for (final f in files) OpdsPage.file(f.uri.pathSegments.last, f)];
  }

  @override
  Future<OpdsPage?> cover(OpdsComic comic) async => null;
}

Future<HttpClientResponse> _get(
  int port,
  String path, {
  bool auth = true,
}) async {
  final client = HttpClient();
  final request = await client.getUrl(Uri.parse('http://127.0.0.1:$port$path'));
  if (auth) {
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Basic ${base64Encode(utf8.encode('reader:secret'))}',
    );
  }
  final response = await request.close();
  client.close();
  return response;
}

Future<Uint8List> _bytes(HttpClientResponse response) async {
  final builder = BytesBuilder();
  await for (final chunk in response) {
    builder.add(chunk);
  }
  return builder.takeBytes();
}

void main() {
  test('characters XML cannot contain are left out of titles', () {
    expect(xmlSafeText('a\u0001b\u000bc\ufffed😀\n'), 'abcd😀\n');
    expect(comicInfoXml(title: 'x\u0002y'), contains('<Title>xy</Title>'));
  });

  Log.isMuted = true;

  test(
    'CbzStream writes a valid stored zip with the announced length',
    () async {
      final dir = await Directory.systemTemp.createTemp('cbz');
      addTearDown(() => dir.delete(recursive: true));
      final a = File('${dir.path}/1.jpg')
        ..writeAsBytesSync(List.filled(1000, 7));
      final zip = CbzStream([
        CbzEntry.bytes('ComicInfo.xml', utf8.encode('<ComicInfo/>')),
        CbzEntry.file('001.jpg', a),
        CbzEntry.file('页面.png', a),
      ]);
      final length = await zip.contentLength();
      final builder = BytesBuilder();
      await for (final chunk in zip.write()) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      expect(bytes.length, length);
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);
      expect(archive.files.map((f) => f.name), [
        'ComicInfo.xml',
        '001.jpg',
        '页面.png',
      ]);
      expect(archive.files[1].content, List.filled(1000, 7));
      // Streaming readers (Java ZipInputStream) need the CRC and sizes in
      // each local header; stored entries must not use a data descriptor.
      final view = ByteData.sublistView(bytes);
      var offset = 0;
      for (final expected in [12, 1000, 1000]) {
        expect(view.getUint32(offset, Endian.little), 0x04034b50);
        expect(view.getUint16(offset + 6, Endian.little) & 0x08, 0);
        expect(view.getUint32(offset + 14, Endian.little), isNot(0));
        expect(view.getUint32(offset + 18, Endian.little), expected);
        expect(view.getUint32(offset + 22, Endian.little), expected);
        offset += 30 + view.getUint16(offset + 26, Endian.little) + expected;
      }
      expect(view.getUint32(offset, Endian.little), 0x02014b50);
    },
  );

  test('only CBZ/ZIP/7Z downloads are treated as readable', () {
    expect(isReadableArchive('application/vnd.comicbook+zip', 'x'), isTrue);
    expect(isReadableArchive('application/x-cbz', 'x'), isTrue);
    expect(isReadableArchive('application/x-7z-compressed', 'x'), isTrue);
    expect(isReadableArchive('application/pdf', 'x.cbz'), isFalse);
    expect(isReadableArchive('application/epub+zip', 'x.zip'), isFalse);
    expect(isReadableArchive('application/vnd.comicbook-rar', 'x'), isFalse);
    expect(
      isReadableArchive('application/octet-stream', '/b/1/file.pdf'),
      isFalse,
    );
    expect(
      isReadableArchive('application/octet-stream', '/b/1/file.cbz'),
      isTrue,
    );
    expect(isReadableArchive('', '/b/1/download'), isTrue);
  });

  test('feed author falls back to author tags for downloaded comics', () {
    expect(
      opdsAuthorOf('', ['Author:鍋山たぬき', 'Tags:日常', 'artist: B ']),
      '鍋山たぬき, B',
    );
    expect(opdsAuthorOf('uploader', ['作者:A']), 'A');
    expect(opdsAuthorOf(' Sub ', ['Tags:x', ':y']), 'Sub');
  });

  test('Crc32 matches the zip reference value', () {
    final crc = Crc32()..add(utf8.encode('123456789'));
    expect(crc.value, 0xCBF43926);
  });

  test('OPDS feed parser reads navigation, PSE and acquisition links', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:pse="http://vaemendis.net/opds-pse/ns">
  <id>root</id><title>Catalog</title>
  <link rel="search" type="application/opensearchdescription+xml" href="search.xml"/>
  <link rel="next" type="application/atom+xml;profile=opds-catalog" href="?page=2"/>
  <entry>
    <id>nav</id><title>Libraries</title>
    <link rel="subsection" type="application/atom+xml;profile=opds-catalog;kind=navigation" href="/opds/v1.2/libraries"/>
  </entry>
  <entry>
    <id>book</id><title>Book 1</title>
    <author><name>A</name></author>
    <link rel="http://opds-spec.org/image/thumbnail" href="/thumb/1" type="image/jpeg"/>
    <link rel="http://opds-spec.org/acquisition" href="/file/1" type="application/zip"/>
    <link rel="http://vaemendis.net/opds-pse/stream" type="image/jpeg" pse:count="12" href="/books/1/pages/{pageNumber}?zero_based=true&amp;width={maxWidth}"/>
  </entry>
</feed>''';
    final feed = OpdsFeed.parse(xml, 'https://komga.example/opds/v1.2/catalog');
    expect(feed.nextUrl, 'https://komga.example/opds/v1.2/catalog?page=2');
    expect(feed.searchLink!.href, 'https://komga.example/opds/v1.2/search.xml');
    expect(feed.entries[0].isBook, isFalse);
    expect(
      feed.entries[0].navigationLink!.href,
      'https://komga.example/opds/v1.2/libraries',
    );
    final book = feed.entries[1];
    expect(book.isBook, isTrue);
    expect(book.pseLink!.pseCount, 12);
    expect(
      book.pseLink!.href,
      'https://komga.example/books/1/pages/{pageNumber}?zero_based=true&width={maxWidth}',
    );
    expect(book.image, 'https://komga.example/thumb/1');
    final ref = OpdsBookRef.fromEntry(book)!;
    final decoded = OpdsBookRef.decode(ref.encode())!;
    expect(decoded.pageCount, 12);
    expect(decoded.authors, ['A']);
    expect(
      fillUriTemplate(decoded.pseTemplate!, {
        'pageNumber': '3',
        'maxWidth': '800',
      }),
      'https://komga.example/books/1/pages/3?zero_based=true&width=800',
    );
  });

  test('OpenSearch template and natural sort', () {
    const xml = '''<?xml version="1.0"?>
<OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
  <Url type="application/atom+xml;profile=opds-catalog" template="/opds/search?q={searchTerms}"/>
</OpenSearchDescription>''';
    expect(
      parseOpenSearchTemplate(xml, 'http://h:1/opds/search.xml'),
      'http://h:1/opds/search?q={searchTerms}',
    );
    final list = ['10.jpg', '2.jpg', 'a/1.jpg', '1.jpg']..sort(compareNatural);
    expect(list, ['1.jpg', '2.jpg', '10.jpg', 'a/1.jpg']);
  });

  test('remote library source keys are stable and validated', () {
    final a = RemoteLibraryConnection.create(
      name: 'Home',
      type: RemoteLibraryType.komga,
      url: 'http://nas:25600/',
      apiKey: 'k',
    );
    final b = RemoteLibraryConnection.create(
      name: 'Other name',
      type: RemoteLibraryType.komga,
      url: 'http://NAS:25600',
      apiKey: 'k2',
    );
    expect(a.url, 'http://nas:25600');
    expect(a.sourceKey, b.sourceKey);
    expect(a.sourceKey, startsWith('komga_'));
    expect(a.validationError(), isNull);
    expect(
      RemoteLibraryConnection.create(
        name: 'K',
        type: RemoteLibraryType.kavita,
        url: 'http://k',
      ).validationError(),
      isNotNull,
    );
    final json = RemoteLibraryConnection.fromJson(a.toJson());
    expect(json.apiKey, 'k');
    expect(a.describe().containsKey('apiKey'), isFalse);
  });

  group('OPDS server', () {
    late Directory dir;
    late int port;

    setUpAll(() async {
      dir = await Directory.systemTemp.createTemp('opds');
      Directory('${dir.path}/single').createSync();
      File('${dir.path}/single/1.jpg').writeAsBytesSync([1, 2, 3]);
      File('${dir.path}/single/2.png').writeAsBytesSync([4, 5]);
      for (final ch in ['ch 1', 'ch 2']) {
        Directory('${dir.path}/series/$ch').createSync(recursive: true);
        File('${dir.path}/series/$ch/1.webp').writeAsBytesSync([9]);
      }
      OpdsServer.instance.librariesOverride = () => [_FakeLibrary(dir)];
      await OpdsServer.instance.start(
        OpdsServerConfig(
          address: InternetAddress.loopbackIPv4,
          port: 0,
          username: 'reader',
          password: 'secret',
        ),
      );
      port = OpdsServer.instance.port!;
    });

    tearDownAll(() async {
      await OpdsServer.instance.stop();
      await dir.delete(recursive: true);
    });

    test('requires credentials', () async {
      final response = await _get(port, '/opds', auth: false);
      expect(response.statusCode, 401);
      expect(response.headers.value('www-authenticate'), contains('Basic'));
      await response.drain<void>();
    });

    test('serves a browsable catalog with PSE and CBZ', () async {
      final root = await _get(port, '/opds');
      expect(root.statusCode, 200);
      final rootFeed = OpdsFeed.parse(
        utf8.decode(await _bytes(root)),
        'http://127.0.0.1:$port/opds',
      );
      expect(rootFeed.entries.first.navigationLink, isNotNull);

      final library = await _get(port, '/opds/local');
      final feed = OpdsFeed.parse(
        utf8.decode(await _bytes(library)),
        'http://127.0.0.1:$port/opds/local',
      );
      expect(feed.entries.length, 2);
      final single = feed.entries.firstWhere(
        (e) => e.title == 'Single & <Book>',
      );
      expect(single.pseLink!.pseCount, 2);
      final series = feed.entries.firstWhere((e) => e.title == '系列');
      expect(series.isBook, isFalse);

      final page = await _get(
        port,
        Uri.parse(
          fillUriTemplate(single.pseLink!.href, {
            'pageNumber': '1',
            'maxWidth': '100',
          }),
        ).path,
      );
      expect(page.headers.contentType?.mimeType, 'image/png');
      expect(await _bytes(page), [4, 5]);

      final cbzUrl = Uri.parse(single.acquisitionLinks.first.href);
      final cbz = await _get(port, cbzUrl.path);
      final bytes = await _bytes(cbz);
      expect(cbz.headers.contentLength, bytes.length);
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);
      expect(archive.files.map((f) => f.name), [
        'ComicInfo.xml',
        '001.jpg',
        '002.png',
      ]);

      final chapters = await _get(
        port,
        Uri.parse(series.navigationLink!.href).path,
      );
      final chapterFeed = OpdsFeed.parse(
        utf8.decode(await _bytes(chapters)),
        'http://127.0.0.1:$port/opds',
      );
      expect(chapterFeed.entries.map((e) => e.title), ['第1话', '第2话']);
      expect(chapterFeed.entries.first.pseLink!.pseCount, 1);
    });

    Future<int> attempt(String password, {String? forwardedFor}) async {
      final client = HttpClient();
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:$port/opds'),
      );
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Basic ${base64Encode(utf8.encode('reader:$password'))}',
      );
      if (forwardedFor != null) {
        request.headers.set('X-Forwarded-For', forwardedFor);
      }
      final response = await request.close();
      await response.drain<void>();
      client.close();
      return response.statusCode;
    }

    test('blocks only the forwarded client behind a proxy', () async {
      for (var i = 0; i < 10; i++) {
        expect(await attempt('wrong', forwardedFor: '203.0.113.9'), 401);
      }
      expect(await attempt('secret', forwardedFor: '203.0.113.9'), 429);
      // Another reader behind the same proxy is not affected; a forged
      // first entry does not change who the proxy says the client is.
      expect(
        await attempt('secret', forwardedFor: '203.0.113.9, 198.51.100.7'),
        200,
      );
      // Changing the forwarded address on every guess is bounded by the
      // connecting address's shared budget (50 failures).
      for (var i = 0; i < 40; i++) {
        expect(await attempt('wrong', forwardedFor: '192.0.2.$i'), 401);
      }
      expect(await attempt('secret', forwardedFor: '198.51.100.7'), 429);
      await OpdsServer.instance.start(OpdsServer.instance.config!);
      port = OpdsServer.instance.port!;
      expect(await attempt('secret'), 200);
    });

    test('forwardedClient reads the nearest proxy entry', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final seen = <String?>[];
      server.listen((request) async {
        seen.add(OpdsServer.forwardedClient(request.headers));
        await request.response.close();
      });
      Future<void> send(Map<String, String> headers) async {
        final client = HttpClient();
        final request = await client.getUrl(
          Uri.parse('http://127.0.0.1:${server.port}/'),
        );
        headers.forEach(request.headers.set);
        await (await request.close()).drain<void>();
        client.close();
      }

      await send({});
      await send({'X-Forwarded-For': 'evil, 10.0.0.5'});
      await send({'X-Real-IP': '10.0.0.6'});
      await send({'Forwarded': 'for=1.1.1.1, for="[2001:db8::1]";proto=https'});
      expect(seen, [null, '10.0.0.5', '10.0.0.6', '[2001:db8::1]']);
    });

    test('blocks a client after repeated wrong passwords', () async {
      for (var i = 0; i < 10; i++) {
        expect(await attempt('wrong'), 401);
      }
      expect(await attempt('secret'), 429);
      await OpdsServer.instance.start(OpdsServer.instance.config!);
      port = OpdsServer.instance.port!;
      expect(await attempt('secret'), 200);
    });

    test('searches and rejects writes and unknown paths', () async {
      final search = await _get(
        port,
        '/opds/search?q=${Uri.encodeQueryComponent('系列')}',
      );
      final feed = OpdsFeed.parse(
        utf8.decode(await _bytes(search)),
        'http://127.0.0.1:$port/opds',
      );
      expect(feed.entries.single.title, '系列');
      final missing = await _get(port, '/opds/local/bogus');
      expect(missing.statusCode, 404);
      await missing.drain<void>();
      final traversal = await _get(
        port,
        '/opds/local/${encodeOpdsId('0:single')}/page/-/9',
      );
      expect(traversal.statusCode, 404);
      await traversal.drain<void>();
    });
  });
}
