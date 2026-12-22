import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/nas/nas_connection.dart';
import 'package:venera_netmatic/foundation/nas/nas_library.dart';
import 'package:venera_netmatic/foundation/nas/nas_manager.dart';
import 'package:venera_netmatic/foundation/nas/nas_manifest.dart';
import 'package:venera_netmatic/foundation/nas/nas_remote_client.dart';
import 'package:venera_netmatic/foundation/nas/smb_guard.dart';
import 'package:venera_netmatic/utils/webdav_paths.dart';

const _target = NasConnection(
  id: 'nas',
  name: 'test',
  protocol: NasProtocol.webdav,
  host: 'https://example.test',
  username: '',
  password: '',
);
const _index = 'Venera/_venera/library-index.json';
const _manifest = 'Venera/_venera/sync-manifest.json';

class _MemoryNas implements NasRemoteClient, NasExclusiveDirectories {
  final files = <String, Uint8List>{};
  final locked = <String>{};
  final reads = <String, int>{};
  int writes = 0;
  bool rejectManifest = false;
  void Function()? afterManifest;
  void Function(String)? afterStaging;
  bool unreadableManifest = false;
  void Function(String path)? onUploadFile;
  void Function(bool preservePrevious)? onPreserve;
  @override
  Future<void> connect() async {}
  @override
  Future<void> close() async {}
  @override
  Future<void> ensureDirectory(String path) async {}
  @override
  Future<void> createExclusive(String path) async {
    if (!locked.add(path)) throw StateError('Busy');
  }

  bool failRelease = false;

  @override
  Future<void> removeEmpty(String path) async {
    if (failRelease) throw StateError('release failed');
    expect(locked.remove(path), isTrue);
  }

  @override
  Future<void> deleteFile(String path) async {
    files.remove(path);
  }

  @override
  NasRemoteClient spawn() => this;

  @override
  Future<Uint8List?> readBytes(String path) async =>
      path == _manifest && unreadableManifest ? null : files[path];
  @override
  Future<int?> fileSize(String path) async => files[path]?.length;
  @override
  Future<List<NasRemoteEntry>> listDirectory(String path) async {
    reads.update(path, (n) => n + 1, ifAbsent: () => 1);
    return [
      for (final dir in locked)
        if (dir.startsWith('$path/') &&
            !dir.substring(path.length + 1).contains('/'))
          NasRemoteEntry(name: dir.split('/').last, isDirectory: true),
      for (final entry in files.entries)
        if (entry.key.startsWith('$path/') &&
            !entry.key.substring(path.length + 1).contains('/'))
          NasRemoteEntry(
            name: entry.key.split('/').last,
            isDirectory: false,
            size: entry.value.length,
          ),
    ];
  }

  @override
  Future<void> uploadBytes(
    Uint8List data,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
  }) async {
    if (path == _manifest) {
      writes++;
      if (rejectManifest) throw StateError('failed manifest write');
    }
    afterStaging?.call(path);
    if (beforeCommit != null) await beforeCommit();
    files[path] = data;
    if (path == _manifest) afterManifest?.call();
  }

  @override
  Future<void> uploadFile(
    File file,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
    bool preservePrevious = false,
  }) async {
    final data = await file.readAsBytes();
    afterStaging?.call(path);
    if (beforeCommit != null) await beforeCommit();
    files[path] = data;
    onUploadFile?.call(path);
    if (path.contains('/library/')) onPreserve?.call(preservePrevious);
  }

  void put(String path, Object content) {
    files[path] = Uint8List.fromList(
      utf8.encode(content is String ? content : jsonEncode(content)),
    );
  }
}

class _RejectingNas extends _MemoryNas {
  @override
  Future<void> createExclusive(String path) async =>
      throw StateError('MKCOL 403');
}

/// Can lose its connection, also between the two renames of a holder update.
class _RenamingNas extends _MemoryNas {
  bool offline = false;
  bool cutOffNextHolder = false;

  void _online() {
    if (offline) throw const SocketException('offline');
  }

  @override
  Future<List<NasRemoteEntry>> listDirectory(String path) async {
    _online();
    return super.listDirectory(path);
  }

  @override
  Future<void> deleteFile(String path) async {
    _online();
    return super.deleteFile(path);
  }

  @override
  Future<void> removeEmpty(String path) async {
    _online();
    return super.removeEmpty(path);
  }

  @override
  Future<void> uploadBytes(
    Uint8List data,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
  }) async {
    _online();
    if (cutOffNextHolder && path.endsWith('write.lock.json')) {
      cutOffNextHolder = false;
      files['$path.venera-backup-1'] = files.remove(path)!;
      throw const SocketException('cut off');
    }
    return super.uploadBytes(
      data,
      path,
      onProgress: onProgress,
      beforeCommit: beforeCommit,
    );
  }
}

LocalComic book(String dir, {String id = '1', String? chapter}) => LocalComic(
  id: id,
  title: dir,
  subtitle: '',
  tags: const [],
  cover: '',
  directory: dir,
  chapters: chapter == null
      ? null
      : ComicChapters({chapter: 'chapter $chapter'}),
  downloadedChapters: chapter == null ? [] : [chapter],
  comicType: chapter == null ? ComicType.local : ComicType.fromKey('demo'),
  originalSourceKey: chapter == null ? null : 'demo',
  createdAt: DateTime.utc(2026),
);

void main() {
  late Directory temp;
  late _MemoryNas remote;
  late NasManager manager;
  late NasLibraryService library;

  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('venera-nas-regression-');
    App.dataPath = temp.path;
    App.cachePath = temp.path;
    await LocalManager().openLibrary();
  });
  tearDownAll(() async {
    LocalManager().dispose();
    await temp.delete(recursive: true);
  });

  setUp(() async {
    remote = _MemoryNas();
    appdata.settings['nasLocalBooks'] = <String, dynamic>{};
    appdata.settings['nasSyncedComics'] = <String, dynamic>{};
    manager = NasManager.testing((_) => remote, (sync, cookies) async {
      expect(sync, isTrue);
      expect(cookies, isFalse);
      return File('${temp.path}/fixture.venera').writeAsString('backup');
    });
    await manager.saveConnection(_target);
    library = NasLibraryService(_target, clientFactory: (_) => remote);
  });

  test(
    'a lock whose writer stopped refreshing expires and is taken over',
    () async {
      remote.locked.add('meta/write.lock');
      remote.put(
        'meta/write.lock.json',
        NasLockInfo(
          lockId: 'old',
          device: 'phone',
          startedAt: DateTime.now().subtract(const Duration(hours: 1)),
          heartbeatAt: DateTime.now().subtract(const Duration(minutes: 11)),
        ).toJson(),
      );
      expect(
        (await readNasLock(remote, 'meta'))!.isStale(DateTime.now()),
        isTrue,
      );
      var ran = false;
      await withNasWriter(
        remote,
        'meta',
        heartbeat: const Duration(milliseconds: 10),
        (_) async {
          ran = true;
          final mine = await readNasLock(remote, 'meta');
          expect(mine?.lockId, isNot('old'));
        },
      );
      expect(ran, isTrue);
      expect(remote.locked, isEmpty);
      expect(remote.files.containsKey('meta/write.lock.json'), isFalse);
    },
  );

  test('a lock refreshed within ten minutes is not taken over', () async {
    remote.locked.add('meta/write.lock');
    remote.put(
      'meta/write.lock.json',
      NasLockInfo(
        lockId: 'busy',
        device: 'laptop',
        startedAt: DateTime.now().subtract(const Duration(hours: 2)),
        heartbeatAt: DateTime.now().subtract(const Duration(minutes: 9)),
      ).toJson(),
    );
    await expectLater(
      withNasWriter(remote, 'meta', (_) async => fail('entered while busy')),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('laptop'),
        ),
      ),
    );
    expect(remote.locked, contains('meta/write.lock'));
  });

  test('a running writer refreshes its heartbeat', () async {
    final started = DateTime.now().subtract(const Duration(minutes: 30));
    final holder = NasLockInfo(
      lockId: 'mine',
      device: 'pc',
      startedAt: started,
      heartbeatAt: started,
    );
    await withNasWriter(
      remote,
      'meta',
      holder: holder,
      heartbeat: const Duration(milliseconds: 10),
      (_) async {
        await Future<void>.delayed(const Duration(milliseconds: 80));
        final lock = await readNasLock(remote, 'meta');
        expect(lock?.lockId, 'mine');
        expect(lock!.heartbeatAt!.isAfter(started), isTrue);
        expect(lock.isStale(DateTime.now()), isFalse);
      },
    );
    expect(remote.locked, isEmpty);
  });

  test(
    'a writer whose lock was taken over reports it and keeps the new lock',
    () async {
      await expectLater(
        withNasWriter(
          remote,
          'meta',
          heartbeat: const Duration(milliseconds: 10),
          (_) async {
            remote.put(
              'meta/write.lock.json',
              NasLockInfo(
                lockId: 'other',
                heartbeatAt: DateTime.now(),
              ).toJson(),
            );
            await Future<void>.delayed(const Duration(milliseconds: 60));
          },
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('took over'),
          ),
        ),
      );
      expect(remote.locked, contains('meta/write.lock'));
      expect((await readNasLock(remote, 'meta'))?.lockId, 'other');
    },
  );

  Future<LocalComic> localBook(String dir, String id) async {
    final comic = book(dir, id: id);
    await Directory(comic.baseDir).create(recursive: true);
    await File('${comic.baseDir}/1.jpg').writeAsString(dir);
    await LocalManager().add(comic);
    return comic;
  }

  test('a full sync skips broken comics and uploads the others', () async {
    final good = await localBook('partial-good', '11');
    final empty = await localBook('partial-empty', '12');
    final unstorable = await localBook('partial-colon', '13');
    await Directory(empty.baseDir).delete(recursive: true);
    await File('${unstorable.baseDir}/a:b.jpg').writeAsString('x');
    addTearDown(() {
      for (final comic in [good, empty, unstorable]) {
        LocalManager().remove(comic.id, comic.comicType);
      }
    });

    await expectLater(
      manager.syncAll(_target.id),
      throwsA(
        isA<NasPartialSyncError>().having(
          (e) => e.skipped.keys,
          'skipped',
          containsAll([empty.title, unstorable.title]),
        ),
      ),
    );
    final index = jsonDecode(utf8.decode(remote.files[_index]!));
    expect((index['comics'] as List).map((c) => c['title']), [good.title]);
    expect(remote.files.keys, contains('Venera/library/partial-good/1.jpg'));
    expect(manager.isComicSynced(_target.id, good), isTrue);
    expect(manager.isComicSynced(_target.id, unstorable), isFalse);
    // A single upload reports its own problem directly.
    await expectLater(
      manager.uploadComicDirectory(_target.id, empty),
      throwsA(isNot(isA<NasPartialSyncError>())),
    );
  });

  test('chapter folders with reserved characters use their NAS name', () async {
    final comic = LocalComic(
      id: '14',
      title: 'reserved chapters',
      subtitle: '',
      tags: const [],
      directory: 'reserved-chapters',
      chapters: const ComicChapters({'Why?': 'Why?', 'b': 'b'}),
      cover: 'Why?/1.jpg',
      comicType: ComicType.local,
      downloadedChapters: const ['Why?', 'b'],
      createdAt: DateTime.utc(2026),
    );
    for (final chapter in ['Why?', 'b']) {
      final file = File('${comic.baseDir}/$chapter/1.jpg');
      await file.parent.create(recursive: true);
      await file.writeAsString(chapter);
    }
    await LocalManager().add(comic);
    addTearDown(() => LocalManager().remove(comic.id, comic.comicType));

    await manager.uploadComicDirectory(_target.id, comic);
    expect(
      remote.files.keys,
      containsAll([
        'Venera/library/reserved-chapters/Why_/1.jpg',
        'Venera/library/reserved-chapters/b/1.jpg',
      ]),
    );
    final index = jsonDecode(utf8.decode(remote.files[_index]!));
    final record = (index['comics'] as List).singleWhere(
      (c) => c['title'] == comic.title,
    );
    expect(record['cover'], 'Why_/1.jpg');
    expect(record['downloadedChapters'], ['Why?', 'b']);
  }, skip: Platform.isWindows);

  test('an interrupted replacement does not empty the library', () async {
    final first = await localBook('cut-first', '21');
    final second = await localBook('cut-second', '22');
    addTearDown(() {
      LocalManager().remove(first.id, first.comicType);
      LocalManager().remove(second.id, second.comicType);
    });
    await manager.uploadComicDirectory(_target.id, first);
    // What FTP or SMB leave when cut off between the two renames.
    for (final path in [_index, _manifest]) {
      remote.files['$path.venera-backup-1'] = remote.files.remove(path)!;
    }
    expect((await library.loadComics()).map((c) => c.title), [first.title]);

    await manager.uploadComicDirectory(_target.id, second);

    expect(
      (await library.loadComics()).map((c) => c.title),
      containsAll([first.title, second.title]),
    );
    expect(
      (await readNasManifest(remote, _target))!.keys,
      containsAll(['cut-first/1.jpg', 'cut-second/1.jpg']),
    );
  });

  test(
    'same local number keeps A bytes and row, gives B one reusable local ID',
    () async {
      final a = book('a');
      final original = File('${a.baseDir}/1.jpg');
      await original.parent.create();
      await original.writeAsString('A');
      await LocalManager().add(a);
      remote.put(_index, {
        'format': 1,
        'comics': [
          for (final dir in ['a', 'b'])
            {...book(dir).toJson(), 'directory': dir},
        ],
      });
      remote.put('Venera/library/b/1.jpg', 'B');
      await writeNasManifest(remote, _target, {
        'b/1.jpg': (size: 1, hash: sha256.convert([66]).toString()),
      });
      final books = await library.loadComics();
      expect(books.map((c) => c.id).toSet(), hasLength(2));
      final b = books.singleWhere((c) => c.directory == 'b');
      expect(library.historyId(b), isNot(a.id));
      final downloaded = await library.downloadComic(b);
      expect(downloaded.id, isNot(a.id));
      expect(downloaded.baseDir, isNot(a.baseDir));
      expect(library.lastDownloadVerified, isTrue);
      expect(await File('${downloaded.baseDir}/1.jpg').readAsString(), 'B');
      expect((await library.downloadComic(b)).id, downloaded.id);
      expect(LocalManager().count, 2);
      expect(LocalManager().find('1', ComicType.local)!.title, 'a');
      expect(await original.readAsString(), 'A');
      expect(library.historyId(b), downloaded.id);
    },
  );

  test(
    'same source with disjoint chapters preserves both catalogs in either order',
    () {
      for (final order in [
        ['one', 'two'],
        ['two', 'one'],
      ]) {
        final first = mergeNasLibraryIndex(null, [
          book('source/work', chapter: order.first),
        ]);
        final second = mergeNasLibraryIndex(first, [
          book('source/work', chapter: order.last),
        ]);
        final record = (second['comics'] as List).single;
        expect(record['downloadedChapters'], unorderedEquals(order));
        expect(record['chapters'].keys, unorderedEquals(order));
      }
    },
  );

  test('grouped chapters keep old groups and move a renamed chapter once', () {
    final combined = mergeNasChapters(
      const ComicChapters.grouped({
        'A': {'1': 'a', '2': 'b'},
      }),
      const ComicChapters.grouped({
        'B': {'2': 'new', '3': 'c'},
      }),
    )!;
    expect(combined.getGroup('A'), {'1': 'a'});
    expect(combined.getGroup('B'), {'2': 'new', '3': 'c'});
  });

  test(
    'a path occupied by another local book refuses a conflicting upload before writes',
    () async {
      final local = book('collision', id: '11');
      await Directory(local.baseDir).create();
      await File('${local.baseDir}/1.jpg').writeAsString('new');
      remote.put(_index, {
        'format': 1,
        'comics': [
          {
            'sourceKey': 'local',
            'id': '11',
            'directory': 'collision',
            'title': 'Different',
          },
        ],
      });
      remote.put('Venera/library/collision/1.jpg', 'original');
      await expectLater(
        manager.uploadComicDirectory('nas', local),
        throwsStateError,
      );
      expect(
        utf8.decode(remote.files['Venera/library/collision/1.jpg']!),
        'original',
      );
      expect(remote.locked, isEmpty);
    },
  );

  test(
    'two writers cannot read the same snapshot and stale writer can retry',
    () async {
      final start = Completer<void>(), finish = Completer<void>();
      final first = withNasWriter(remote, 'meta', (_) async {
        start.complete();
        await finish.future;
        remote.put('meta/first', 'one');
      });
      await start.future;
      await expectLater(
        withNasWriter(remote, 'meta', (_) async {
          fail('entered while busy');
        }),
        throwsStateError,
      );
      finish.complete();
      await first;
      await withNasWriter(remote, 'meta', (_) async {
        expect(remote.files.containsKey('meta/first'), isTrue);
        remote.put('meta/second', 'two');
      });
      expect(remote.files, hasLength(2));
      expect(remote.locked, isEmpty);
    },
  );

  test('a lock left by an interrupted writer reports its holder and can be '
      'removed', () async {
    final holder = NasLockInfo(
      device: 'phone',
      platform: 'android',
      startedAt: DateTime.utc(2026, 12, 1),
    );
    // An interrupted writer leaves its lock directory and holder details.
    remote.locked.add('meta/write.lock');
    remote.put('meta/write.lock.json', holder.toJson());
    final lock = await readNasLock(remote, 'meta');
    expect(lock?.device, 'phone');
    expect(lock?.platform, 'android');
    await expectLater(
      withNasWriter(remote, 'meta', (_) async {}),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('phone'),
        ),
      ),
    );
    expect(await forceRemoveNasLock(remote, 'meta'), isTrue);
    expect(await readNasLock(remote, 'meta'), isNull);
    expect(remote.files.containsKey('meta/write.lock.json'), isFalse);
    expect(await forceRemoveNasLock(remote, 'meta'), isFalse);
    await withNasWriter(remote, 'meta', (_) async {});
    expect(remote.locked, isEmpty);
  });

  test(
    'a failed write releases the lock and keeps the original error',
    () async {
      await expectLater(
        withNasWriter(
          remote,
          'meta',
          (_) async => throw const FormatException('x'),
        ),
        throwsFormatException,
      );
      expect(remote.locked, isEmpty);
      remote.failRelease = true;
      await expectLater(
        withNasWriter(
          remote,
          'meta',
          (_) async => throw const FormatException('y'),
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'a changed target, remote revision or deleted connection invalidates badges',
    () async {
      final comic = book('marker');
      await manager.markComicsSynced('nas', [comic], revision: '1');
      expect(manager.isComicSynced('nas', comic, revision: '1'), isTrue);
      expect(manager.isComicSynced('nas', comic, revision: '2'), isFalse);
      await manager.saveConnection(
        NasConnection.fromJson({
          ..._target.toJson(),
          'remotePath': 'elsewhere',
        }),
      );
      expect(manager.isComicSynced('nas', comic), isFalse);
      await manager.saveConnection(_target);
      expect(manager.isComicSynced('nas', comic), isFalse);
      await manager.markComicSynced('nas', comic);
      await manager.deleteConnection('nas');
      expect(manager.isComicSynced('nas', comic), isFalse);
    },
  );

  test(
    'cover only, missing listed page and missing checksum all abort installation',
    () async {
      final c = NasLibraryComic.fromJson({
        'id': '10',
        'directory': 'c',
        'cover': 'cover.jpg',
      });
      remote.put('Venera/library/c/cover.jpg', 'C');
      await expectLater(library.downloadComic(c), throwsStateError);
      remote.put('Venera/library/c/1.jpg', 'A');
      await writeNasManifest(remote, _target, {
        'c/2.jpg': (size: 1, hash: sha256.convert([66]).toString()),
      });
      await expectLater(library.downloadComic(c), throwsStateError);
      await writeNasManifest(remote, _target, {});
      await expectLater(library.downloadComic(c), throwsStateError);
      remote.unreadableManifest = true;
      await expectLater(library.downloadComic(c), throwsStateError);
      expect(library.localCopy(c), isNull);
    },
  );

  test(
    'legacy missing manifest permits reading but never gets a verified marker',
    () async {
      final c = NasLibraryComic.fromJson({'id': '4', 'directory': 'old'});
      remote.put('Venera/library/old/1.jpg', 'X');
      final installed = await library.downloadComic(c);
      expect(library.lastDownloadVerified, isFalse);
      expect(manager.isComicSynced('nas', installed), isFalse);
    },
  );

  test(
    'final manifest failure blocks index, backup and marker, retry commits once',
    () async {
      final comic = book('series', id: '9');
      await Directory(comic.baseDir).create();
      for (var n = 0; n < 55; n++) {
        await File('${comic.baseDir}/$n.jpg').writeAsString('page $n');
      }
      remote.rejectManifest = true;
      await expectLater(
        manager.uploadComicDirectory('nas', comic),
        throwsStateError,
      );
      expect(remote.writes, 1);
      expect(remote.locked, isEmpty);
      expect(remote.files.containsKey(_index), isFalse);
      expect(manager.isComicSynced('nas', comic), isFalse);
      remote.rejectManifest = false;
      await manager.uploadComicDirectory('nas', comic);
      expect(remote.writes, 2);
      expect((await readNasManifest(remote, _target))!, hasLength(55));
      expect(remote.reads['Venera/library/series'], 2);
      expect(manager.isComicSynced('nas', comic), isTrue);
      await manager.uploadComicDirectory('nas', comic);
      expect(remote.writes, 2);
      expect(manager.progress!.skippedFiles, 55);
      expect(manager.lastSyncedAt('nas', comic), isNotNull);
      final savedManifest = remote.files.remove(_manifest)!;
      await expectLater(
        manager.uploadComicDirectory('nas', comic),
        throwsStateError,
      );
      expect(remote.files.containsKey(_manifest), isFalse);
      expect(manager.lastSyncedAt('nas', comic), isNull);
      remote.files[_manifest] = savedManifest;
      await File('${comic.baseDir}/37.jpg').delete();
      await expectLater(
        manager.uploadComicDirectory('nas', comic),
        throwsStateError,
      );
      expect(manager.isComicSynced('nas', comic), isFalse);
      expect(remote.writes, 2);
    },
  );

  void takeOver() {
    remote.put(
      'Venera/_venera/write.lock.json',
      NasLockInfo(lockId: 'other', heartbeatAt: DateTime.now()).toJson(),
    );
  }

  test('takeover during manifest does not publish a sync marker', () async {
    final comic = book('manifest-takeover', id: '201');
    await Directory(comic.baseDir).create();
    await File('${comic.baseDir}/1.jpg').writeAsString('page');
    remote.afterManifest = takeOver;
    await expectLater(
      manager.uploadComicDirectory('nas', comic),
      throwsA(
        isA<NasLockLostError>().having(
          (e) => e.indexCommitted,
          'index committed',
          isFalse,
        ),
      ),
    );
    expect(remote.writes, 1);
    expect(remote.files.containsKey(_index), isFalse);
    expect(remote.files.containsKey('Venera/_venera/app-data.venera'), isFalse);
    expect(manager.isComicSynced('nas', comic), isFalse);
    expect((await readNasLock(remote, 'Venera/_venera'))?.lockId, 'other');
  });

  test(
    'takeover during packing keeps the new backup and published index',
    () async {
      const backupPath = 'Venera/_venera/app-data.venera';
      final comic = book('backup-takeover', id: '202');
      await Directory(comic.baseDir).create();
      await File('${comic.baseDir}/1.jpg').writeAsString('page');
      final packed = File('${temp.path}/stale.venera');
      manager = NasManager.testing((_) => remote, (_, _) async {
        takeOver();
        remote.put(backupPath, 'new writer');
        return packed.writeAsString('old writer');
      });
      await expectLater(
        manager.uploadComicDirectory('nas', comic),
        throwsA(
          isA<NasLockLostError>().having(
            (e) => e.indexCommitted,
            'index committed',
            isTrue,
          ),
        ),
      );
      expect(utf8.decode(remote.files[backupPath]!), 'new writer');
      expect(await packed.exists(), isFalse);
      expect(remote.files.containsKey(_index), isTrue);
      expect(manager.isComicSynced('nas', comic), isTrue);
      expect((await readNasLock(remote, 'Venera/_venera'))?.lockId, 'other');
    },
  );

  const destinations = [_manifest, _index, 'Venera/_venera/app-data.venera'];
  for (final (id, target) in destinations.indexed) {
    test(
      'lost lock while staging leaves the new writer’s $target intact',
      () async {
        final comic = book('staging-$id', id: '${210 + id}');
        await Directory(comic.baseDir).create();
        await File('${comic.baseDir}/1.jpg').writeAsString('page');
        remote.afterStaging = (path) {
          if (path != target) return;
          takeOver();
          remote.put(path, 'new writer');
        };
        final published = target.endsWith('app-data.venera');
        await expectLater(
          manager.uploadComicDirectory('nas', comic),
          throwsA(
            isA<NasLockLostError>().having(
              (e) => e.indexCommitted,
              'index committed',
              published,
            ),
          ),
        );
        expect(utf8.decode(remote.files[target]!), 'new writer');
        expect(manager.isComicSynced('nas', comic), published);
        expect((await readNasLock(remote, 'Venera/_venera'))?.lockId, 'other');
      },
    );
  }

  test(
    'a writer taken over while suspended stops before committing metadata',
    () async {
      final comic = book('slept', id: '12');
      await Directory(comic.baseDir).create();
      for (var n = 0; n < 5; n++) {
        await File('${comic.baseDir}/$n.jpg').writeAsString('page $n');
      }
      var uploads = 0;
      remote.onUploadFile = (path) {
        // Another device takes over after this one stopped refreshing. The
        // heartbeat (once a minute) has not noticed yet.
        if (++uploads == 2) {
          remote.put(
            'Venera/_venera/write.lock.json',
            NasLockInfo(lockId: 'other', heartbeatAt: DateTime.now()).toJson(),
          );
        }
      };
      await expectLater(
        manager.uploadComicDirectory('nas', comic),
        throwsA(isA<NasLockLostError>()),
      );
      expect(remote.writes, 0);
      expect(remote.files.containsKey(_index), isFalse);
      expect(
        remote.files.containsKey('Venera/_venera/app-data.venera'),
        isFalse,
      );
      expect(remote.locked, contains('Venera/_venera/write.lock'));
      expect((await readNasLock(remote, 'Venera/_venera'))?.lockId, 'other');
      expect(manager.isComicSynced('nas', comic), isFalse);
    },
  );

  test(
    'a writer stops uploading files once a heartbeat sees a takeover',
    () async {
      var checked = 0;
      await expectLater(
        withNasWriter(
          remote,
          'meta',
          heartbeat: const Duration(milliseconds: 10),
          (lease) async {
            remote.put(
              'meta/write.lock.json',
              NasLockInfo(
                lockId: 'other',
                heartbeatAt: DateTime.now(),
              ).toJson(),
            );
            await Future<void>.delayed(const Duration(milliseconds: 60));
            checked++;
            lease.check();
            fail('kept writing after losing the lock');
          },
        ),
        throwsA(isA<NasLockLostError>()),
      );
      expect(checked, 1);
      expect(remote.locked, contains('meta/write.lock'));
    },
  );

  test('a busy lock reports whether it expires on its own', () async {
    remote.locked.add('meta/write.lock');
    await expectLater(
      withNasWriter(remote, 'meta', (_) async {}),
      throwsA(
        isA<NasLockBusyError>().having((e) => e.autoExpires, 'auto', isFalse),
      ),
    );
    remote.put(
      'meta/write.lock.json',
      NasLockInfo(lockId: 'busy', heartbeatAt: DateTime.now()).toJson(),
    );
    await expectLater(
      withNasWriter(remote, 'meta', (_) async {}),
      throwsA(
        isA<NasLockBusyError>().having((e) => e.autoExpires, 'auto', isTrue),
      ),
    );
  });

  test('owner lookups choose the longest complete directory prefix', () {
    final first = book('parent'), second = book('parent/nested');
    final map = NasOwnership([first, second]);
    expect(map.owner(File('${second.baseDir}/1/2.jpg')), second);
    expect(map.owner(File('${second.baseDir}-other/1.jpg')), first);
  });

  test('a lock whose heartbeat keeps changing is not taken over', () async {
    remote.locked.add('meta/write.lock');
    var beat = DateTime.now().subtract(const Duration(minutes: 30));
    void write() => remote.put(
      'meta/write.lock.json',
      NasLockInfo(lockId: 'skewed', device: 'fast', heartbeatAt: beat).toJson(),
    );
    write();
    // A live writer whose clock is behind still refreshes its holder.
    final refresher = Timer.periodic(const Duration(milliseconds: 5), (_) {
      beat = beat.add(const Duration(seconds: 1));
      write();
    });
    try {
      await expectLater(
        withNasWriter(
          remote,
          'meta',
          heartbeat: const Duration(milliseconds: 40),
          (_) async => fail('took over a live lock'),
        ),
        throwsA(isA<NasLockBusyError>()),
      );
    } finally {
      refresher.cancel();
    }
    expect(remote.locked, contains('meta/write.lock'));
  });

  test('a failed create without any lock keeps the original error', () async {
    final failing = _RejectingNas();
    await expectLater(
      withNasWriter(failing, 'meta', (_) async => fail('entered')),
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', 'MKCOL 403'),
      ),
    );
  });

  test('a lock that cannot be released still expires on its own', () async {
    remote.failRelease = true;
    final holder = NasLockInfo(
      lockId: 'mine',
      heartbeatAt: DateTime.now().subtract(const Duration(hours: 1)),
    );
    await expectLater(
      withNasWriter(remote, 'meta', holder: holder, (_) async {}),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('expires'),
        ),
      ),
    );
    final left = await readNasLock(remote, 'meta');
    expect(left?.lockId, 'mine');
    expect(left!.isStale(DateTime.now()), isFalse);
  });

  test('a writer whose holder file disappears stops writing', () async {
    await expectLater(
      withNasWriter(
        remote,
        'meta',
        heartbeat: const Duration(milliseconds: 10),
        (lease) async {
          remote.files.remove('meta/write.lock.json');
          await Future<void>.delayed(const Duration(milliseconds: 60));
          lease.check();
        },
      ),
      throwsA(isA<NasLockLostError>()),
    );
  });

  /// The holder file as an FTP or SMB heartbeat leaves it between its two
  /// renames.
  const holderFile = 'meta/write.lock.json';
  const movedHolder = '$holderFile.venera-backup-1';

  test(
    'a holder moved aside by the own heartbeat is not a lost lock',
    () async {
      await withNasWriter(
        remote,
        'meta',
        heartbeat: const Duration(minutes: 1) ~/ 100,
        (lease) async {
          final mine = remote.files.remove(holderFile)!;
          Timer(const Duration(milliseconds: 30), () {
            remote.files[holderFile] = mine;
          });
          await lease.verify();
          expect(lease.lost, isFalse);
        },
      );
      expect(remote.locked, isEmpty);
      expect(remote.files, isEmpty);
    },
  );

  test('a holder that stays missing still counts as lost', () async {
    await expectLater(
      withNasWriter(
        remote,
        'meta',
        heartbeat: const Duration(milliseconds: 600),
        (lease) async {
          remote.files.remove(holderFile);
          await lease.verify();
        },
      ),
      throwsA(isA<NasLockLostError>()),
    );
    expect(remote.locked, contains('meta/write.lock'));
  });

  test('another lock id is reported at once, without waiting', () async {
    final watch = Stopwatch()..start();
    await expectLater(
      withNasWriter(remote, 'meta', (lease) async {
        remote.put(
          holderFile,
          NasLockInfo(lockId: 'other', heartbeatAt: DateTime.now()).toJson(),
        );
        await lease.verify();
      }),
      throwsA(isA<NasLockLostError>()),
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
  });

  test('a heartbeat cut off between its renames restores the holder', () async {
    final flaky = _RenamingNas();
    await withNasWriter(
      flaky,
      'meta',
      heartbeat: const Duration(milliseconds: 60),
      (lease) async {
        flaky.cutOffNextHolder = true;
        while (!flaky.files.containsKey(movedHolder)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(flaky.files.containsKey(holderFile), isFalse);
        await lease.verify();
        expect(flaky.files.containsKey(holderFile), isTrue);
        expect(flaky.files.containsKey(movedHolder), isFalse);
      },
    );
    expect(flaky.locked, isEmpty);
    expect(flaky.files, isEmpty);
  });

  test('a cut-off heartbeat does not hide a deleted holder', () async {
    final flaky = _RenamingNas();
    await expectLater(
      withNasWriter(
        flaky,
        'meta',
        heartbeat: const Duration(milliseconds: 60),
        (lease) async {
          flaky.cutOffNextHolder = true;
          while (!flaky.files.containsKey(movedHolder)) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          // Without our own backup nothing proves that we still own it.
          flaky.files.remove(movedHolder);
          await lease.verify();
        },
      ),
      throwsA(isA<NasLockLostError>()),
    );
  });

  test('an upload can be retried at once after the connection drops', () async {
    final flaky = _RenamingNas();
    await expectLater(
      withNasWriter(flaky, 'meta', (_) async {
        flaky.offline = true;
        throw const SocketException('gone');
      }),
      throwsA(isA<SocketException>()),
    );
    flaky.offline = false;
    expect((await readNasLock(flaky, 'meta'))?.lockId, isNotNull);
    var ran = false;
    await withNasWriter(flaky, 'meta', (_) async => ran = true);
    expect(ran, isTrue);
    expect(flaky.locked, isEmpty);
    // Someone else's lock is still respected.
    flaky.locked.add('meta/write.lock');
    flaky.put(
      holderFile,
      NasLockInfo(lockId: 'other', heartbeatAt: DateTime.now()).toJson(),
    );
    await expectLater(
      withNasWriter(flaky, 'meta', (_) async {}),
      throwsA(isA<NasLockBusyError>()),
    );
  });

  test(
    'a lock left by a closed app of this device is cleared at once',
    () async {
      final folder = NasLockMarkers.directory()!..createSync(recursive: true);
      final marker = File('${folder.path}${Platform.pathSeparator}dead-writer');
      void lockedBy(String id) {
        remote.locked.add('meta/write.lock');
        remote.put(
          holderFile,
          NasLockInfo(lockId: id, heartbeatAt: DateTime.now()).toJson(),
        );
      }

      // A marker copied from another machine proves nothing.
      lockedBy('dead-writer');
      marker.writeAsStringSync('other-machine\n${marker.absolute.path}');
      await expectLater(
        withNasWriter(remote, 'meta', (_) async {}),
        throwsA(isA<NasLockBusyError>()),
      );
      // Left behind by a process that no longer holds its file lock.
      marker.writeAsStringSync(
        '${Platform.localHostname}\n${marker.absolute.path}',
      );
      var ran = false;
      await withNasWriter(remote, 'meta', (_) async {
        ran = true;
        // The running writer is not mistaken for a leftover.
        final mine = (await readNasLock(remote, 'meta'))!.lockId!;
        expect(await NasLockMarkers.isLeftover(mine), isFalse);
        await expectLater(
          withNasWriter(remote, 'meta', (_) async {}),
          throwsA(isA<NasLockBusyError>()),
        );
      });
      expect(ran, isTrue);
      expect(remote.locked, isEmpty);
      expect(marker.existsSync(), isFalse);
    },
  );

  test('retrying a cut off upload does not keep identical copies', () async {
    final comic = Directory('${LocalManager().path}/Retry')
      ..createSync(recursive: true);
    File('${comic.path}/1.jpg').writeAsBytesSync([1, 2, 3]);
    final preserved = <bool>[];
    remote.onPreserve = preserved.add;
    // Left by an upload that was cut off before the manifest was written.
    remote.put('Venera/library/Retry/1.jpg', 'abc');
    await manager.uploadComicDirectory(_target.id, book('Retry'));
    expect(preserved, [false]);
    // A verified version that changes is kept as before.
    File('${comic.path}/1.jpg').writeAsBytesSync([4, 5, 6]);
    await manager.uploadComicDirectory(_target.id, book('Retry'));
    expect(preserved, [false, true]);
    comic.deleteSync(recursive: true);
  });

  test('the next upload removes files of a cut off upload', () async {
    final comic = Directory('${LocalManager().path}/Leftover')
      ..createSync(recursive: true);
    File('${comic.path}/1.jpg').writeAsBytesSync([1, 2, 3]);
    const meta = 'Venera/_venera';
    const stale = [
      '$meta/library-index.json.venera-uploading-1',
      'Venera/library/Leftover/1.jpg.venera-uploading-22',
    ];
    const kept = [
      '$meta/write.lock.json.venera-uploading-3',
      '$meta/app-data.venera.venera-backup-4',
      'Venera/library/Leftover/notes.venera-uploading-old.jpg',
    ];
    for (final path in [...stale, ...kept]) {
      remote.put(path, 'x');
    }
    await manager.uploadComicDirectory(_target.id, book('Leftover'));
    for (final path in stale) {
      expect(remote.files, isNot(contains(path)));
    }
    for (final path in kept) {
      expect(remote.files, contains(path));
    }
    comic.deleteSync(recursive: true);
  });

  test('reserved characters are stored as private use characters', () {
    const name = 'a?b*c"d<e>f|g\x01 中文.';
    final stored = portableRemotePath('root/$name/1.jpg');
    expect(stored, isNot(matches(RegExp(r'["*<>?|\x01]'))));
    expect(
      stored.split('/')[1],
      'a\uf025b\uf021c\uf020d\uf023e\uf024f\uf027g\uf001 中文.',
    );
    expect(portableLocalName(stored.split('/')[1]), name);
  });

  test('every protocol uses the same stored names', () async {
    final client = PortableNamesNasClient(remote);
    await client.uploadBytes(Uint8List.fromList([1]), 'root/a?/1.jpg');
    expect(remote.files.keys, contains('root/a\uf025/1.jpg'));
    // A file that an earlier version stored under its real name.
    remote.put('root/a?/old.jpg', 'x');
    expect((await client.listDirectory('root/a?')).map((e) => e.name), [
      '1.jpg',
      'old.jpg',
    ]);
    expect(await client.readBytes('root/a?/1.jpg'), [1]);
    expect(await client.readBytes('root/a?/old.jpg'), utf8.encode('x'));
    expect(await client.fileSize('root/a?/old.jpg'), 1);
  });

  test(
    'a call that never returns fails and the connection is replaced',
    () async {
      var opened = 0;
      var dropped = 0;
      var reachable = true;
      final guard = NasCallGuard<int>(
        () async => reachable ? ++opened : await Completer<int>().future,
        (_) async => dropped++,
        isConnectionError: (error) => error is SocketException,
        connectLimit: const Duration(milliseconds: 50),
      );
      await guard.open();
      const limit = Duration(milliseconds: 50);
      Future<void> stuck() =>
          guard.run((_, _) => Completer<void>().future, limit: limit);
      await expectLater(stuck(), throwsA(isA<TimeoutException>()));
      expect(dropped, 1);
      // The next call gets one new connection.
      expect(await guard.run((client, _) async => client), 2);
      // Progress keeps a slow transfer alive beyond the limit.
      await guard.run((_, alive) async {
        for (var i = 0; i < 5; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          alive();
        }
      }, limit: limit);
      // Once reconnecting fails, later calls fail at once.
      await expectLater(stuck(), throwsA(isA<TimeoutException>()));
      reachable = false;
      await expectLater(stuck(), throwsA(isA<TimeoutException>()));
      await expectLater(stuck(), throwsStateError);
      expect(opened, 2);
    },
  );

  test('a lock read during a heartbeat keeps its holder', () async {
    remote.locked.add('meta/write.lock');
    Timer(const Duration(milliseconds: 100), () {
      remote.put(
        holderFile,
        NasLockInfo(lockId: 'busy', heartbeatAt: DateTime.now()).toJson(),
      );
    });
    expect((await readNasLock(remote, 'meta'))?.lockId, 'busy');
  });

  test('WebDAV paths encode reserved characters per segment', () {
    expect(
      encodeWebDavPath('Venera/Batman #1/1.jpg'),
      '/Venera/Batman%20%231/1.jpg',
    );
    expect(encodeWebDavPath('a/100%/b'), '/a/100%25/b');
    expect(
      encodeWebDavPath('漫画/第1话'),
      '/${Uri.encodeComponent('漫画')}/${Uri.encodeComponent('第1话')}',
    );
    expect(
      encodeWebDavPath('_venera/write.lock', directory: true),
      '/_venera/write.lock/',
    );
    expect(encodeWebDavPath('', directory: true), '/');
  });
}
