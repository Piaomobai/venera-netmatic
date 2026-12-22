import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/network/download.dart';
import 'package:venera_netmatic/utils/translations.dart';

class _Source implements ComicSource {
  @override
  final key = 'fixture';
  @override
  String get name => 'Test';
  @override
  Future<void> ensureInitialized() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Nothing listens on port 1, so this NAS is always "disconnected".
const _offlineNas = {
  'id': 'away',
  'name': 'Away NAS',
  'protocol': 'webdav',
  'host': 'http://127.0.0.1:1/dav',
};

void main() {
  final local = LocalManager();
  final source = _Source();
  late Directory root;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('download-destination-');
    App.dataPath = App.cachePath = root.path;
    App.isInitialized = true;
    Log.isMuted = true;
    AppTranslation.translations = {'zh_CN': {}, 'zh_TW': {}};
    ComicSourceManager().add(source);
    await appdata.init();
    await local.openLibrary();
    await LocalFavoritesManager().init();
    appdata.settings['nasConnections'] = [_offlineNas];
    appdata.settings['defaultNasConnectionId'] = 'away';
  });

  tearDownAll(() async {
    appdata.settings['nasConnections'] = [];
    local.dispose();
    LocalFavoritesManager().close();
    await root.delete(recursive: true);
  });

  test('a NAS that drops after the download can be given up', () async {
    ImagesDownloadTask task(String id) {
      final directory = Directory('${root.path}/$id')..createSync();
      File('${directory.path}/cover.png').writeAsBytesSync([1]);
      File('${directory.path}/0.png').writeAsBytesSync([1]);
      final plan = ImagesDownloadTask(
        source: source,
        comicId: id,
        nasConnectionId: 'away',
      ).toJson();
      plan.addAll({
        'comic': ComicDetails.fromJson({
          'title': id,
          'cover': '',
          'tags': <String, dynamic>{},
          'comicId': id,
          'sourceKey': source.key,
        }).toJson(),
        'path': directory.path,
        'cover': 'file://${directory.path}/cover.png',
        'images': {
          '': ['https://example.invalid/0'],
        },
        'downloadedCount': 1,
        'totalCount': 1,
        'index': 0,
        'chapter': 1,
      });
      return ImagesDownloadTask.fromJson(plan)!;
    }

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 600 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue);
    }

    final first = task('one');
    final second = task('two');
    await local.addTask(first);
    await local.addTask(second);

    first.resume();
    await until(() => first.isError);
    // A second one that failed the same way, as when the queue moves on.
    second.resume();
    await until(() => second.isError);
    expect(first.failedAtNasUpload, isTrue);
    // Until the upload succeeds or is given up, the comic is not listed and
    // the queue waits.
    expect(local.find('one', first.comicType), isNull);
    expect(local.downloadingTasks, hasLength(2));

    first.keepLocalOnly();
    expect(second.nasConnectionId, isNull);
    expect(second.isError, isFalse);
    // Both end up in the library without anyone resuming the second.
    await until(() => local.find('one', first.comicType) != null);
    await until(() => local.find('two', second.comicType) != null);
    expect(local.downloadingTasks, isEmpty);
    await local.flushDownloadingTasks();
  });
}
