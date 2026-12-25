import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/utils/io.dart';

void main() {
  final local = LocalManager();
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('storage-reopen-');
    App.dataPath = App.cachePath = root.path;
    App.isHeadless = true;
    App.isInitialized = true;
    Log.isMuted = true;
    await appdata.init();
    await local.openLibrary();
  });

  tearDown(() async => root.delete(recursive: true));

  File page(String library, String dir) =>
      File(p.join(library, dir, '1.jpg'));

  Future<void> addComic(String id, String dir) async {
    await page(local.path, dir).create(recursive: true);
    await local.add(
      LocalComic(
        id: id,
        title: id,
        subtitle: '',
        tags: [],
        directory: dir,
        chapters: null,
        cover: '1.jpg',
        comicType: ComicType.local,
        downloadedChapters: const [],
        createdAt: DateTime.utc(2026),
      ),
    );
  }

  test('a folder the library lost access to can be chosen again', () async {
    final chosen = p.join(root.path, 'chosen');
    await Directory(chosen).create();
    expect(await local.setNewPath(chosen), isNull);
    await addComic('1', 'old');
    final original = page(chosen, 'old')..writeAsStringSync('original');

    // The folder cannot be opened at the next launch.
    await Directory(chosen).rename('$chosen.away');
    await local.openLibrary();
    final fallback = local.path;
    expect(fallback, isNot(chosen));
    expect(local.unavailablePath, chosen);
    await addComic('2', 'new');
    await Directory('$chosen.away').rename(chosen);

    final unrelated = p.join(root.path, 'unrelated');
    await File(p.join(unrelated, 'note.txt')).create(recursive: true);
    expect(await local.setNewPath(unrelated), 'Directory is not empty');

    expect(await local.setNewPath(chosen), isNull);
    expect(local.path, chosen);
    expect(local.unavailablePath, isNull);
    expect(original.readAsStringSync(), 'original');
    expect(page(chosen, 'new').existsSync(), isTrue);
    expect(page(fallback, 'new').existsSync(), isTrue);

    await local.openLibrary();
    expect(local.path, chosen);
    expect(local.unavailablePath, isNull);
  });

  test('a moved library folder is recognized by its comics', () async {
    final chosen = p.join(root.path, 'chosen');
    await Directory(chosen).create();
    expect(await local.setNewPath(chosen), isNull);
    await addComic('3', 'kept');
    final moved = p.join(root.path, 'moved');
    await Directory(chosen).rename(moved);

    await local.openLibrary();
    expect(local.unavailablePath, chosen);
    expect(await local.setNewPath(moved), isNull);
    expect(local.path, moved);
    expect(page(moved, 'kept').existsSync(), isTrue);
  });
}
