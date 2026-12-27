// The platform interface comes with file_selector; tests replace it.
// ignore_for_file: depend_on_referenced_packages
import 'dart:collection';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/image_provider/base_image_provider.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/network/download.dart';
import 'package:venera_netmatic/utils/import_comic.dart';
import 'package:venera_netmatic/utils/io.dart';

/// Answers the system file dialogs.
class _Dialogs extends FileSelectorPlatform {
  _Dialogs({this.open, this.save});

  final String? open;
  final String? save;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => open == null ? null : XFile(open!);

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async => save == null ? null : FileSaveLocation(save!);
}

class _Task extends Fake implements DownloadTask {}

class _FailingImage extends BaseImageProvider<_FailingImage> {
  const _FailingImage();

  @override
  Future<Uint8List> load(chunkEvents, checkStop) async =>
      throw Exception('Invalid Status Code: 404');

  @override
  Future<_FailingImage> obtainKey(ImageConfiguration configuration) async =>
      this;

  @override
  String get key => 'failing';
}

void main() {
  late Directory root;

  setUp(() async {
    Log.isMuted = true;
    root = await Directory.systemTemp.createTemp('venera-next-');
    App.dataPath = App.cachePath = root.path;
  });

  tearDown(() async {
    await root.delete(recursive: true);
    Log.isMuted = false;
  });

  test('a multi-select search option without a default selects nothing', () {
    final options = LinkedHashMap<String, String>.of({'a': 'A', 'b': 'B'});
    expect(
      SearchOptions(options, 'multi', 'multi-select', null).defaultValue,
      '[]',
    );
    expect(SearchOptions(options, 'one', 'select', null).defaultValue, 'a');
  });

  test('moving a finished download to the front changes nothing', () {
    final manager = LocalManager();
    manager.moveToFirst(_Task());
    expect(manager.downloadingTasks, isEmpty);

    final waiting = _Task();
    manager.downloadingTasks.add(waiting);
    addTearDown(manager.downloadingTasks.clear);
    manager.moveToFirst(_Task());
    expect(manager.downloadingTasks, [waiting]);
  });

  testWidgets('sharing a picture on Linux saves it', (tester) async {
    final previous = FileSelectorPlatform.instance;
    addTearDown(() => FileSelectorPlatform.instance = previous);
    final target = '${root.path}/saved.png';
    FileSelectorPlatform.instance = _Dialogs(save: target);
    await tester.runAsync(() async {
      Share.shareFile(
        data: Uint8List.fromList([1, 2, 3]),
        filename: 'page.png',
        mime: 'image/png',
      );
      for (var i = 0; i < 100 && !File(target).existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    expect(File(target).readAsBytesSync(), [1, 2, 3]);
  }, skip: !Platform.isLinux);

  testWidgets('a cover that fails after its page is gone is not unhandled', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final stream = const _FailingImage().resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener((_, _) {});
      stream.addListener(listener);
      stream.removeListener(listener);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('the reason a damaged archive failed stays on screen', (
    tester,
  ) async {
    final previous = FileSelectorPlatform.instance;
    addTearDown(() => FileSelectorPlatform.instance = previous);
    final archive = File('${root.path}/broken.cbz')
      ..writeAsStringSync('not an archive ' * 100);
    FileSelectorPlatform.instance = _Dialogs(open: archive.path);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.rootNavigatorKey,
        builder: (context, child) => OverlayWidget(child!),
        home: const Scaffold(),
      ),
    );
    var imported = true;
    await tester.runAsync(() async {
      await LocalManager().openLibrary();
      imported = await const ImportComic().cbz();
    });
    await tester.pump();
    expect(imported, isFalse);
    expect(find.textContaining('Imported'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 3));
  });
}
