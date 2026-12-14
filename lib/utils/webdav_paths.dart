import 'package:webdav_client/webdav_client.dart' as webdav;

/// Percent-encodes each segment of a remote WebDAV path. The client parses
/// request paths as URLs, so a raw `#` would start a fragment and a raw `%`
/// would be read as an escape. Non-ASCII names encode the same way the URL
/// parser would, so existing remote files keep their URLs.
String encodeWebDavPath(String path, {bool directory = false}) {
  final segments = path
      .replaceAll('\\', '/')
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .map(Uri.encodeComponent);
  final encoded = '/${segments.join('/')}';
  return directory && encoded != '/' ? '$encoded/' : encoded;
}

/// The absolute URL of an encoded [path], as the client would request it.
/// The client's own MOVE encodes the Destination header again, which breaks
/// any `%` already in the base URL or the path.
String webDavDestination(webdav.Client client, String path) {
  final base = client.uri.replaceFirst(RegExp(r'/+$'), '');
  return Uri.parse('$base/${path.replaceFirst(RegExp(r'^/+'), '')}').toString();
}

/// Moves [from] to [to] (both already encoded). A missing parent is created
/// once; unlike the client's rename, a second 409 is an error rather than an
/// endless retry.
Future<void> webDavMove(
  webdav.Client client,
  String from,
  String to, {
  required bool overwrite,
}) async {
  for (var attempt = 0; ; attempt++) {
    final response = await client.c.req(
      client,
      'MOVE',
      from,
      optionsHandler: (options) {
        options.headers?['destination'] = webDavDestination(client, to);
        options.headers?['overwrite'] = overwrite ? 'T' : 'F';
      },
    );
    final status = response.statusCode;
    if (status == 201 || status == 204 || status == 207) return;
    if (status == 409 && attempt == 0) {
      final slash = to.lastIndexOf('/');
      if (slash > 0) {
        await client.mkdirAll(to.substring(0, slash + 1));
        continue;
      }
    }
    throw StateError('WebDAV MOVE returned $status for $to');
  }
}
