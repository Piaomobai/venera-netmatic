import 'package:app_links/app_links.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/pages/comic_details_page/comic_page.dart';

Uri? _pendingAppLink;

void handleLinks() {
  final appLinks = AppLinks();
  appLinks.uriLinkStream.listen((uri) {
    handleAppLink(uri);
  });
}

void flushPendingAppLink() {
  final pending = _pendingAppLink;
  if (pending == null) return;
  _pendingAppLink = null;
  handleAppLink(pending);
}

Future<bool> handleAppLink(Uri uri) async {
  if (uri.scheme != 'http' && uri.scheme != 'https') {
    return false;
  }
  for (var source in ComicSource.all()) {
    if (source.linkHandler != null) {
      if (source.linkHandler!.domains.contains(uri.host)) {
        String? id;
        try {
          id = source.linkHandler!.linkToId(uri.toString());
        } catch (_) {
          continue;
        }
        if (id != null) {
          final resolvedId = id;
          for (
            var i = 0;
            i < 5 && App.mainNavigatorKey?.currentContext == null;
            i++
          ) {
            await Future.delayed(const Duration(milliseconds: 100));
          }
          final ctx = App.mainNavigatorKey?.currentContext;
          if (ctx == null) {
            _pendingAppLink = uri;
            return true;
          }
          ctx.to(() {
            return ComicPage(id: resolvedId, sourceKey: source.key);
          });
          return true;
        }
        return false;
      }
    }
  }
  return false;
}
