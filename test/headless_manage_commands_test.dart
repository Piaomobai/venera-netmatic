import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/notify/webhook_notifier.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/headless/cli.dart';
import 'package:venera_netmatic/headless/commands.dart';
import 'package:venera_netmatic/utils/file_type.dart';
import 'package:venera_netmatic/headless/jobs.dart';
import 'package:venera_netmatic/headless/service_queue.dart';

const _key = 'manage-test';

class _ManageSource implements ComicSource {
  _ManageSource({this.explore = const []});
  final List<ExplorePageData> explore;
  int pageRequests = 0;
  String path = '/nonexistent/manage.js';

  @override
  String get filePath => path;
  @override
  bool get isBuiltin => path.startsWith(ComicSource.builtinPathPrefix);

  @override
  String get key => _key;
  @override
  String get name => 'Manage Test';
  @override
  String get version => '1.0.0';
  @override
  List<ExplorePageData> get explorePages => explore;
  @override
  Future<void> ensureInitialized() async {}
  @override
  LoadComicFunc? get loadComicInfo =>
      (id) async => Res(
        ComicDetails.fromJson({
          'title': 'Title $id',
          'subtitle': 'Author',
          'cover': 'https://example.invalid/$id.jpg',
          'tags': {
            'Tags': ['冒险'],
          },
          'chapters': {'c1': 'Chapter 1', 'c2': 'Chapter 2'},
          'sourceKey': _key,
          'comicId': id,
          'updateTime': '2026-12-01',
        }),
      );
  @override
  LoadComicPagesFunc? get loadComicPages => (id, ep) async {
    pageRequests++;
    if (id == 'offline') {
      return const Res.error(
        'Error: auth_network_error {api.example.com: timed out}',
      );
    }
    return Res(['https://example.invalid/$id/$ep/1.jpg', '$ep-2']);
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Profile extends HistoryMixin {
  @override
  String get id => 'h1';
  @override
  String get title => 'History title';
  @override
  String? get subTitle => null;
  @override
  String get cover => '';
  @override
  HistoryType get historyType => HistoryType(_key.hashCode);
}

void main() {
  // The built-in sources are read from the asset bundle.
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late _ManageSource source;

  Future<CliResult> run(List<String> args) => cliGuard(
    () => HeadlessCommands(
      CliRequest.parse(args),
      CliControl(),
      CliJobs(temp.path),
      (_) {},
    ).execute(),
  );

  Map data(CliResult result) => result.data as Map;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('headless-manage-');
    Log.isMuted = true;
    App.dataPath = temp.path;
    App.cachePath = '${temp.path}/cache';
    App.isInitialized = true;
    App.isHeadless = true;
    await Directory(App.cachePath).create(recursive: true);
    await appdata.init();
    await LocalFavoritesManager().init();
    await HistoryManager().init();
    await Directory('${temp.path}/local').create();
    await File('${temp.path}/local_path').writeAsString('${temp.path}/local');
    // LocalManager.init() ends waiting for the JS engine, which tests lack;
    // the database and library path are ready before that point.
    unawaited(LocalManager().init());
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      try {
        if (LocalManager().path == '${temp.path}/local') break;
      } catch (_) {}
    }
    source = _ManageSource(
      explore: [
        ExplorePageData(
          'Home',
          ExplorePageType.singlePageWithMultiPart,
          null,
          null,
          () async => Res([
            ExplorePagePart('Hot', [
              Comic('A', '', 'a', null, null, 'desc', _key, null, null),
            ], null),
          ]),
          null,
        ),
        ExplorePageData(
          'Latest',
          ExplorePageType.multiPageComicList,
          (page) async => Res([
            Comic('B', '', 'b$page', null, null, 'desc', _key, null, null),
          ], subData: 9),
          null,
          null,
          null,
        ),
      ],
    );
    ComicSourceManager().add(source);
  });

  tearDown(() async {
    ComicSourceManager().remove(_key);
    await HistoryManager().closeAsync();
    HistoryManager.cache = null;
    LocalFavoritesManager().close();
    LocalFavoritesManager.cache = null;
    App.isInitialized = false;
    App.isHeadless = false;
    await temp.delete(recursive: true);
  });

  test('built-in sources are listed without a source list', () async {
    // An unusable list address must not matter.
    appdata.settings['comicSourceListUrl'] = 'not a url';
    final listed = await run([
      'sources',
      'available',
      '--builtin',
      '--query',
      '包子',
    ]);
    expect(listed.exitCode, 0, reason: listed.message);
    expect(data(listed)['builtin'], isTrue);
    expect(data(listed)['listUrl'], isNull);
    final baozi = (data(listed)['items'] as List).cast<Map>().firstWhere(
      (e) => e['key'] == 'baozi',
    );
    expect(baozi['installed'], isFalse);
    expect(baozi['shipped'], isTrue);

    final unknown = await run(['sources', 'install', 'nope', '--builtin']);
    expect(unknown.code, 'not_found');
    final both = await run([
      'sources',
      'install',
      '--builtin',
      '--url',
      'https://example.invalid/a.js',
    ]);
    expect(both.code, 'invalid_arguments');
  });

  test(
    'favorites can be added, found, moved, removed and folders managed',
    () async {
      expect(
        (await run(['favorites', 'add', _key, '1'])).code,
        'invalid_arguments',
      );
      expect(
        (await run(['favorites', 'add', _key, '1', '--folder', 'Read'])).code,
        'not_found',
      );
      final added = await run([
        'favorites',
        'add',
        _key,
        '1',
        '--folder',
        'Read',
        '--create-folder',
      ]);
      expect(added.exitCode, 0, reason: added.message);
      expect(data(added)['folderCreated'], isTrue);
      expect(data(added)['title'], 'Title 1');
      final again = await run([
        'favorites',
        'add',
        _key,
        '1',
        '--folder',
        'Read',
      ]);
      expect(again.status, 'skipped');

      final item = LocalFavoritesManager().getFolderComics('Read').single;
      expect(item.tags, ['Tags:冒险']);
      expect(item.author, 'Author');

      expect((await run(['favorites', 'create-folder', 'Later'])).exitCode, 0);
      expect(
        (await run(['favorites', 'create-folder', 'Later'])).status,
        'skipped',
      );
      expect(
        (await run(['favorites', 'create-folder', 'bad"name'])).code,
        'invalid_arguments',
      );

      final moved = await run([
        'favorites',
        'move',
        _key,
        '1',
        '--folder',
        'Read',
        '--to',
        'Later',
      ]);
      expect(moved.exitCode, 0, reason: moved.message);
      expect(data(moved)['folders'], ['Later']);

      final found = await run(['favorites', 'find', _key, '1']);
      expect(data(found)['favorited'], isTrue);
      expect(data(found)['folders'], ['Later']);

      final renamed = await run([
        'favorites',
        'rename-folder',
        'Later',
        'Done',
      ]);
      expect(renamed.exitCode, 0, reason: renamed.message);
      expect(LocalFavoritesManager().existsFolder('Done'), isTrue);

      final removed = await run(['favorites', 'remove', _key, '1']);
      expect(data(removed)['removedFrom'], ['Done']);
      expect((await run(['favorites', 'remove', _key, '1'])).code, 'not_found');

      appdata.settings['quickFavorite'] = 'Done';
      expect(
        (await run(['favorites', 'delete-folder', 'Done'])).code,
        'confirmation_required',
      );
      expect(LocalFavoritesManager().existsFolder('Done'), isTrue);
      final deleted = await run([
        'favorites',
        'delete-folder',
        'Done',
        '--yes',
      ]);
      expect(deleted.exitCode, 0, reason: deleted.message);
      expect(LocalFavoritesManager().existsFolder('Done'), isFalse);
      expect(appdata.settings['quickFavorite'], isNull);
    },
  );

  test('folder names follow the rules of the favorites database', () async {
    await run(['favorites', 'create-folder', 'ABC']);
    expect(
      (await run(['favorites', 'create-folder', 'abc'])).code,
      'already_exists',
    );
    expect(
      (await run([
        'favorites',
        'add',
        _key,
        '1',
        '--folder',
        'abc',
        '--create-folder',
      ])).code,
      'already_exists',
    );
    for (final name in ['folder_order', 'Folder_Sync', 'sqlite_x']) {
      expect(
        (await run(['favorites', 'create-folder', name])).code,
        'invalid_arguments',
      );
    }
    final renamed = await run(['favorites', 'rename-folder', 'ABC', 'abc']);
    expect(renamed.exitCode, 0, reason: renamed.message);
    expect(LocalFavoritesManager().folderNames, ['abc']);
  });

  test('moving a favorite keeps its translated tags', () async {
    final manager = LocalFavoritesManager();
    await run(['favorites', 'create-folder', 'From']);
    await run(['favorites', 'create-folder', 'To']);
    await run(['favorites', 'add', _key, '1', '--folder', 'From']);
    final before = manager.search('冒险').length;
    expect(before, 1);
    await run([
      'favorites',
      'move',
      _key,
      '1',
      '--folder',
      'From',
      '--to',
      'To',
    ]);
    expect(manager.search('冒险'), hasLength(1));
    expect(manager.folderComics('From'), 0);
    expect(manager.folderComics('To'), 1);
  });

  test('remote libraries are not updated or removed as scripts', () async {
    source.path = '${ComicSource.builtinPathPrefix}manage';
    for (final action in ['update', 'remove']) {
      expect((await run(['sources', action, _key])).code, 'unsupported');
    }
    expect(ComicSource.find(_key), isNotNull);
  });

  test('updates status summarizes the subscription folder', () async {
    expect((await run(['updates', 'status'])).code, 'not_configured');
    LocalFavoritesManager().createFolder('Follow');
    appdata.settings['followUpdatesFolder'] = 'Follow';
    await run(['favorites', 'add', _key, '1', '--folder', 'Follow']);
    await run(['favorites', 'add', _key, '2', '--folder', 'Follow']);
    LocalFavoritesManager().prepareTableForFollowUpdates('Follow', false);
    LocalFavoritesManager().updateUpdateTime(
      'Follow',
      '2',
      ComicType(_key.hashCode),
      '2026-12-09',
    );

    final status = await run(['updates', 'status']);
    expect(status.exitCode, 0, reason: status.message);
    final summary = data(status)['summary'] as Map;
    expect(summary['total'], 2);
    expect(summary['withNewUpdates'], 1);
    final items = data(status)['items'] as List;
    expect((items.first as Map)['id'], '2');
    expect((items.first as Map)['state'], 'updated');

    final onlyNew = await run(['updates', 'status', '--only-new']);
    expect(data(onlyNew)['total'], 1);

    final marked = await run(['updates', 'mark-read', _key, '2']);
    expect(data(marked)['marked'], 1);
    expect(data(marked)['remaining'], 0);
  });

  test('history entries can be removed', () async {
    HistoryManager().addHistory(
      History.fromModel(model: _Profile(), ep: 1, page: 2),
    );
    expect(HistoryManager().find('h1', ComicType(_key.hashCode)), isNotNull);
    final removed = await run(['history', 'remove', _key, 'h1']);
    expect(removed.exitCode, 0, reason: removed.message);
    expect(HistoryManager().find('h1', ComicType(_key.hashCode)), isNull);
    expect((await run(['history', 'remove', _key, 'h1'])).code, 'not_found');
  });

  test('explore pages are listed and read', () async {
    final list = await run(['explore', 'list', _key]);
    expect((data(list)['pages'] as List).map((p) => p['title']), [
      'Home',
      'Latest',
    ]);
    final home = await run(['explore', 'get', _key, 'Home']);
    final part = (data(home)['parts'] as List).single as Map;
    expect(part['title'], 'Hot');
    expect((part['items'] as List).single, isNot(contains('description')));
    final latest = await run(['explore', 'get', _key, 'Latest', '--page', '2']);
    expect(data(latest)['maxPage'], 9);
    expect(((data(latest)['items'] as List).single as Map)['id'], 'b2');
    expect(
      (await run(['explore', 'get', _key, 'Home', '--page', '2'])).exitCode,
      2,
    );
    expect((await run(['explore', 'get', _key, 'Nope'])).code, 'not_found');
  });

  test('comic pages list a chapter and are cached for page reads', () async {
    final pages = await run(['comic', 'pages', _key, '7']);
    expect(pages.exitCode, 0, reason: pages.message);
    expect(data(pages)['chapter'], 'c1');
    expect(data(pages)['totalPages'], 2);
    final second = await run(['comic', 'pages', _key, '7', '--chapter', 'c2']);
    expect(data(second)['chapter'], 'c2');
    expect(
      (await run(['comic', 'pages', _key, '7', '--chapter', 'x'])).exitCode,
      2,
    );
    final before = source.pageRequests;
    final outOfRange = await run(['comic', 'image', _key, '7', '--page', '3']);
    expect(outOfRange.exitCode, 2);
    expect(source.pageRequests, before, reason: 'page list is cached');
  });

  test('an unreachable source is reported with its host and reason', () async {
    final result = await run(['comic', 'pages', _key, 'offline']);
    expect(result.code, 'network_error');
    expect(
      result.message,
      'The source could not be reached (api.example.com: timed out).',
    );
  });

  test('comic image reads downloaded pages and resizes on request', () async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(
      const ui.Rect.fromLTWH(0, 0, 300, 600),
      ui.Paint()..color = const ui.Color(0xff3366cc),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(300, 600);
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    final dir = Directory('${temp.path}/local/book');
    await dir.create(recursive: true);
    await File('${dir.path}/1.png').writeAsBytes(png.buffer.asUint8List());
    await LocalManager().add(
      LocalComic(
        id: 'book',
        title: 'Book',
        subtitle: '',
        tags: const [],
        directory: dir.path,
        chapters: null,
        cover: '1.png',
        comicType: ComicType.local,
        downloadedChapters: const [],
        createdAt: DateTime.now(),
      ),
    );

    final pages = await run(['comic', 'pages', 'local', 'book']);
    expect(pages.exitCode, 0, reason: pages.message);
    expect(data(pages)['local'], isTrue);
    expect(data(pages)['totalPages'], 1);

    final full = await run(['comic', 'image', 'local', 'book']);
    expect(full.exitCode, 0, reason: full.message);
    expect(data(full)['mimeType'], 'image/png');
    expect(data(full)['width'], 300);
    expect(data(full)['resized'], isFalse);
    final bytes = base64Decode((data(full)['image'] as Map)['base64']);
    expect(bytes.length, data(full)['bytes']);

    final small = await run([
      'comic',
      'image',
      'local',
      'book',
      '--max-width',
      '100',
    ]);
    expect(small.exitCode, 0, reason: small.message);
    expect(data(small)['width'], 100);
    expect(data(small)['height'], 200);
    expect(data(small)['resized'], isTrue);

    final output = '${temp.path}/out/page.png';
    final saved = await run([
      'comic',
      'image',
      'local',
      'book',
      '--output',
      output,
    ]);
    expect(data(saved)['output'], File(output).absolute.path);
    expect(data(saved), isNot(contains('image')));
    expect(await File(output).length(), data(full)['bytes']);
  });

  test('comic image keeps both sides within 8000 pixels', () async {
    Future<List<int>> blank(int width, int height) async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawRect(
        ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        ui.Paint()..color = const ui.Color(0xff3366cc),
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(width, height);
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      picture.dispose();
      image.dispose();
      return png.buffer.asUint8List();
    }

    final dir = Directory('${temp.path}/local/strip');
    await dir.create(recursive: true);
    // A long webtoon strip, a wide spread, a very narrow strip and a page at
    // exactly the limit.
    await File('${dir.path}/1.png').writeAsBytes(await blank(1000, 10000));
    await File('${dir.path}/2.png').writeAsBytes(await blank(9000, 900));
    await File('${dir.path}/3.png').writeAsBytes(await blank(200, 10000));
    await File('${dir.path}/4.png').writeAsBytes(await blank(100, 8000));
    await LocalManager().add(
      LocalComic(
        id: 'strip',
        title: 'Strip',
        subtitle: '',
        tags: const [],
        directory: dir.path,
        chapters: null,
        cover: '1.png',
        comicType: ComicType.local,
        downloadedChapters: const [],
        createdAt: DateTime.now(),
      ),
    );

    Future<Map> page(int number, [List<String> more = const []]) async {
      final result = await run([
        'comic',
        'image',
        'local',
        'strip',
        '--page',
        '$number',
        ...more,
      ]);
      expect(result.exitCode, 0, reason: result.message);
      return data(result);
    }

    for (final (number, width, height) in [
      (1, 800, 8000),
      (2, 1600, 160),
      (3, 160, 8000),
    ]) {
      final shrunk = await page(number);
      expect((shrunk['width'], shrunk['height']), (width, height));
      expect(shrunk['resized'], isTrue);
    }
    // Asking for a width cannot push the height over the limit.
    final asked = await page(1, ['--max-width', '1000']);
    expect((asked['width'], asked['height']), (800, 8000));
    expect((await page(4))['resized'], isFalse);
  });

  test('comic image returns AVIF pages of any header size', () async {
    // hitomi.la serves a 32 byte `ftyp` box; other encoders write 24 or 28.
    final avif = [0, 0, 0, 0x20, ...ascii.encode('ftypavif'), 0, 0, 0, 0];
    final dir = Directory('${temp.path}/local/avif');
    await dir.create(recursive: true);
    await File('${dir.path}/1.avif').writeAsBytes(avif);
    await LocalManager().add(
      LocalComic(
        id: 'avif',
        title: 'Avif',
        subtitle: '',
        tags: const [],
        directory: dir.path,
        chapters: null,
        cover: '1.avif',
        comicType: ComicType.local,
        downloadedChapters: const [],
        createdAt: DateTime.now(),
      ),
    );

    final page = await run(['comic', 'image', 'local', 'avif']);
    expect(page.exitCode, 0, reason: page.message);
    expect(data(page)['mimeType'], 'image/avif');
    expect(detectFileType(avif).ext, '.avif');
  });

  test('comic details and chapters of an imported comic', () async {
    final dir = Directory('${temp.path}/local/series');
    await Directory('${dir.path}/ch1').create(recursive: true);
    await File('${dir.path}/ch1/1.png').writeAsBytes([1]);
    await LocalManager().add(
      LocalComic(
        id: 'series',
        title: 'Series',
        subtitle: 'Author',
        tags: const ['tag'],
        directory: dir.path,
        chapters: ComicChapters({'ch1': 'Chapter 1'}),
        cover: 'ch1/1.png',
        comicType: ComicType.local,
        downloadedChapters: const ['ch1'],
        createdAt: DateTime.now(),
      ),
    );

    final detail = await run(['comic', 'get', 'local', 'series']);
    expect(detail.exitCode, 0, reason: detail.message);
    expect(data(detail)['title'], 'Series');
    expect(data(detail), isNot(contains('description')));
    expect(data(detail)['downloadedChapters'], ['ch1']);

    final chapters = await run(['comic', 'chapters', 'local', 'series']);
    expect(chapters.exitCode, 0, reason: chapters.message);
    expect(data(chapters)['chapters'], {'ch1': 'Chapter 1'});

    // An unknown chapter is a wrong argument, not a missing comic source.
    final unknown = await run([
      'comic',
      'pages',
      'local',
      'series',
      '--chapter',
      '1',
    ]);
    expect(unknown.code, 'invalid_arguments', reason: unknown.message);

    expect(
      (await run(['comic', 'chapters', 'local', 'nope'])).code,
      'not_found',
    );
  });

  test('webhook settings hide the address and send each format', () async {
    final sent = <(String, Object)>[];
    WebhookNotifier.debugSender = (url, body, _) async => sent.add((url, body));
    addTearDown(() => WebhookNotifier.debugSender = null);

    expect(data(await run(['notify', 'get']))['configured'], isFalse);
    expect((await run(['notify', 'test'])).code, 'not_configured');
    expect((await run(['notify', 'set', '--webhook', 'ftp://x'])).exitCode, 2);
    expect(
      (await run([
        'notify',
        'set',
        '--webhook',
        'https://api.telegram.org/botSECRET',
        '--format',
        'telegram',
      ])).exitCode,
      2,
      reason: 'telegram needs a chat id',
    );
    final saved = await run([
      'notify',
      'set',
      '--webhook',
      'https://ntfy.example/secret-topic',
      '--format',
      'ntfy',
      '--events',
      '["taskFailed","taskSucceeded"]',
    ]);
    expect(saved.exitCode, 0, reason: saved.message);
    expect(data(saved)['host'], 'ntfy.example');
    expect(data(saved).toString(), isNot(contains('secret-topic')));

    expect((await run(['notify', 'test'])).exitCode, 0);
    expect(sent.single.$1, 'https://ntfy.example/');
    expect((sent.single.$2 as Map)['topic'], 'secret-topic');

    sent.clear();
    expect(
      await WebhookNotifier.taskFinished(
        taskId: 't',
        taskName: 'Daily',
        type: 'nasSync',
        state: 'failed',
        error: 'boom',
      ),
      isTrue,
    );
    expect((sent.single.$2 as Map)['message'], 'boom');
    expect(
      await WebhookNotifier.updatesFound('Follow', ['A']),
      isFalse,
      reason: 'updatesFound is not subscribed',
    );

    final file = File('${temp.path}/hook.json');
    await file.writeAsString('{"webhook":"https://hook.example/TOKEN"}');
    if (!Platform.isWindows) await Process.run('chmod', ['600', file.path]);
    final fromFile = await run([
      'notify',
      'set',
      '--credentials-file',
      file.path,
    ]);
    expect(data(fromFile)['host'], 'hook.example', reason: fromFile.message);
    expect(data(fromFile)['format'], 'generic');
    await run([
      'notify',
      'set',
      '--webhook',
      'https://ntfy.example/secret-topic',
      '--format',
      'ntfy',
    ]);

    // Changing only the events keeps the address and format.
    await run(['notify', 'set', '--events', '["updatesFound"]']);
    expect(WebhookNotifier.config!['format'], 'ntfy');
    sent.clear();
    expect(await WebhookNotifier.updatesFound('Follow', ['A', 'B']), isTrue);
    expect((sent.single.$2 as Map)['message'], 'A\nB');

    await run(['notify', 'set', '--disabled']);
    expect(await WebhookNotifier.updatesFound('Follow', ['A']), isFalse);

    final cleared = await run(['notify', 'clear']);
    expect(data(cleared)['configured'], isFalse);
  });

  test('new commands validate arguments and stay out of service file IO', () {
    expect(
      () => CliRequest.parse(['updates', 'mark-read', 'only-one']),
      throwsA(isA<CliException>()),
    );
    expect(
      () => CliRequest.parse(['comic', 'image', 's', 'i', '--max-width', '10']),
      throwsA(isA<CliException>()),
    );
    expect(
      CliRequest.parse([
        'favorites',
        'add',
        's',
        'i',
        '--create-folder',
      ]).options['create-folder'],
      'true',
    );
    for (final args in [
      ['comic', 'image', 's', 'i', '--output', '/tmp/x.png'],
      ['sources', 'install', '--url', 'https://example.invalid/a.js'],
    ]) {
      expect(
        () => ServiceQueue.validate(args),
        throwsA(isA<CliException>()),
        reason: args.join(' '),
      );
    }
    expect(
      ServiceQueue.validate(['sources', 'install', 'key']).command,
      'sources install',
    );
  });
}
