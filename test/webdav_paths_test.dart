import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/utils/webdav_paths.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;

void main() {
  test('uploads and reads where OPTIONS does not answer 200', () async {
    // WsgiDAV answers 404 for OPTIONS below non-ASCII folders, some proxies
    // answer 204; the client's own write and read would both give up.
    final stored = <String, List<int>>{};
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final body = await request.expand((chunk) => chunk).toList();
      final response = request.response;
      switch (request.method) {
        case 'OPTIONS':
          response.statusCode = stored.containsKey(request.uri.path)
              ? 204
              : 404;
        case 'PUT':
          stored[request.uri.path] = body;
          response.statusCode = 201;
        case 'GET':
          final file = stored[request.uri.path];
          if (file == null) {
            response.statusCode = 404;
          } else {
            response.add(file);
          }
        default:
          response.statusCode = 405;
      }
      await response.close();
    });
    final client = webdav.newClient('http://127.0.0.1:${server.port}');
    final path = encodeWebDavPath('漫画/1.jpg');

    await webDavPut(client, path, () => Stream.value(utf8.encode('page')), 4);

    expect(utf8.decode(await webDavGet(client, path)), 'page');
    await expectLater(
      webDavGet(client, encodeWebDavPath('漫画/2.jpg')),
      throwsStateError,
    );
  });
}
