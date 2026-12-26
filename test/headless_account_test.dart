import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/headless/account_commands.dart';
import 'package:venera_netmatic/headless/cli.dart';
import 'package:venera_netmatic/headless/commands.dart';
import 'package:venera_netmatic/headless/jobs.dart';
import 'package:venera_netmatic/headless/service_queue.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';

/// A source that records every change sent to it. Nothing leaves the process.
class AccountSource implements ComicSource {
  @override
  String get key => 'account_test';
  @override
  AccountConfig? account;
  @override
  bool isLogged = true;
  @override
  FavoriteData? favoriteData;
  @override
  LoadComicFunc? loadComicInfo;
  @override
  CommentsLoader? commentsLoader;
  @override
  SendCommentFunc? sendCommentFunc;
  @override
  ChapterCommentsLoader? chapterCommentsLoader;
  @override
  SendChapterCommentFunc? sendChapterCommentFunc;
  @override
  LikeCommentFunc? likeCommentFunc;
  @override
  VoteCommentFunc? voteCommentFunc;
  @override
  LikeOrUnlikeComicFunc? likeOrUnlikeComic;
  @override
  StarRatingFunc? starRatingFunc;
  @override
  Future<void> ensureInitialized() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ComicDetails detail({bool? liked, bool? favorite}) => ComicDetails.fromJson({
  'title': 'Title',
  'cover': 'cover',
  'tags': <String, List<String>>{},
  'sourceKey': 'account_test',
  'comicId': 'c1',
  'subId': 'sub-9',
  'isLiked': liked,
  'isFavorite': favorite,
});

Comment comment(String text, {String? id = '1'}) =>
    Comment.fromJson({'userName': 'u', 'content': text, 'id': id});

void main() {
  late AccountSource source;
  late Directory temp;
  late List<String> sent;

  Future<CliResult> run(List<String> args, {CliControl? control}) => cliGuard(
    () => HeadlessCommands(
      CliRequest.parse(args),
      control ?? CliControl(),
      CliJobs(temp.path),
      (_) {},
    ).execute(),
  );
  Map<String, dynamic> data(CliResult r) {
    expect(r.code, isNull, reason: r.message);
    return r.data as Map<String, dynamic>;
  }

  Future<Res<bool>> record(String call) async {
    sent.add(call);
    return const Res(true);
  }

  FavoriteData favorites({
    bool multiFolder = true,
    bool single = false,
    List<String> holding = const [],
    AddOrDelFavFunc? change,
  }) => FavoriteData(
    key: source.key,
    title: 'Favorites',
    multiFolder: multiFolder,
    singleFolderForSingleComic: single,
    loadComic: (page, [folder]) async => Res([
      Comic.fromJson({
        'title': 'A',
        'cover': 'x',
        'id': 'c1',
        'favoriteId': 'fav-7',
      }, source.key),
    ], subData: 3),
    loadNext: null,
    loadFolders: multiFolder
        ? ([comicId]) async => Res({
            'f1': 'One',
            'f2': 'Two',
          }, subData: comicId == null ? null : holding)
        : null,
    addFolder: multiFolder ? (name) => record('addFolder $name') : null,
    deleteFolder: multiFolder ? (id) => record('deleteFolder $id') : null,
    addOrDelFavorite:
        change ??
        (comic, folder, adding, favoriteId) =>
            record('favorite $comic "$folder" $adding $favoriteId'),
  );

  setUp(() async {
    sent = [];
    source = AccountSource();
    ComicSourceManager().add(source);
    temp = await Directory.systemTemp.createTemp('headless-account-');
    appdata.settings['sourceRequestInterval'] = 0;
    SourceRequestThrottle.instance.resetForTesting();
  });
  tearDown(() async {
    appdata.settings['blockedCommentWords'] = [];
    appdata.settings['sourceRequestInterval'] = 300;
    ComicSourceManager().remove(source.key);
    await temp.delete(recursive: true);
  });

  test('sources without a feature answer unsupported', () async {
    for (final args in [
      ['network-favorites', 'folders', source.key],
      ['network-favorites', 'list', source.key],
      ['network-favorites', 'add', source.key, 'c1'],
      ['comments', 'list', source.key, 'c1'],
      ['comments', 'list', source.key, 'c1', '--chapter', 'e1'],
      ['comments', 'send', source.key, 'c1', 'hello'],
      ['comments', 'like', source.key, 'c1', 'm1'],
      ['comments', 'vote', source.key, 'c1', 'm1', 'up'],
      ['comic', 'like', source.key, 'c1'],
      ['comic', 'rate', source.key, 'c1', '8'],
    ]) {
      final result = await run(args);
      expect(result.code, 'unsupported', reason: '$args ${result.message}');
      expect(result.toJson()['retryable'], false);
    }
    final capabilities = accountCapabilities(source);
    expect(capabilities['networkFavorites'], false);
    expect(capabilities.values, everyElement(false));
  });

  test('an unsupported comic comment points at chapter comments', () async {
    source.chapterCommentsLoader = (_, _, _, _) async => const Res([]);
    final result = await run(['comments', 'list', source.key, 'c1']);
    expect(result.code, 'unsupported');
    expect(result.message, contains('--chapter'));
  });

  test('favorite folders, listing and pagination', () async {
    source.favoriteData = favorites(holding: ['f2']);
    final folders = data(
      await run(['network-favorites', 'folders', source.key, '--comic', 'c1']),
    );
    expect(folders['folders'], [
      {'id': 'f1', 'name': 'One'},
      {'id': 'f2', 'name': 'Two'},
    ]);
    expect(folders['favorited'], ['f2']);
    expect(
      (await run(['network-favorites', 'list', source.key])).code,
      'invalid_arguments',
    );
    final list = data(
      await run([
        'network-favorites',
        'list',
        source.key,
        '--folder',
        'f1',
        '--page',
        '2',
      ]),
    );
    expect(list['maxPage'], 3);
    expect(list['page'], 2);
    expect((list['items'] as List).single['favoriteId'], 'fav-7');
    expect(
      (await run([
        'network-favorites',
        'list',
        source.key,
        '--folder',
        'f1',
        '--cursor',
        'n',
      ])).code,
      'invalid_arguments',
    );
    expect(accountCapabilities(source)['networkFavorites'], {
      'multiFolder': true,
      'createFolder': true,
      'deleteFolder': true,
      'singleFolderForSingleComic': false,
      'pagination': 'page',
    });
  });

  test('a favorite change already in place is not sent', () async {
    source.favoriteData = favorites(holding: ['f1']);
    Future<Map<String, dynamic>> change(String action, String folder) async =>
        data(
          await run([
            'network-favorites',
            action,
            source.key,
            'c1',
            '--folder',
            folder,
          ]),
        );
    expect((await change('add', 'f1'))['changed'], false);
    expect((await change('remove', 'f2'))['changed'], false);
    expect(sent, isEmpty);
    expect((await change('add', 'f2'))['changed'], true);
    expect((await change('remove', 'f1'))['changed'], true);
    expect(sent, ['favorite c1 "f2" true null', 'favorite c1 "f1" false null']);
  });

  test('one folder per comic is enforced', () async {
    source.favoriteData = favorites(single: true, holding: ['f1']);
    final result = await run([
      'network-favorites',
      'add',
      source.key,
      'c1',
      '--folder',
      'f2',
    ]);
    expect(result.code, 'conflict');
    expect(sent, isEmpty);
  });

  test('single-list sources check the details before toggling', () async {
    source.favoriteData = favorites(multiFolder: false);
    var favorite = true;
    source.loadComicInfo = (_) async => Res(detail(favorite: favorite));
    expect(
      data(
        await run(['network-favorites', 'add', source.key, 'c1']),
      )['changed'],
      false,
    );
    favorite = false;
    await run(['network-favorites', 'add', source.key, 'c1']);
    // With a favoriteId the item comes from the list, so no check is needed.
    await run([
      'network-favorites',
      'remove',
      source.key,
      'c1',
      '--favorite-id',
      'fav-7',
    ]);
    expect(sent, ['favorite c1 "" true null', 'favorite c1 "" false fav-7']);
    expect(
      (await run(['network-favorites', 'folders', source.key])).code,
      'unsupported',
    );
  });

  test('folders are created and deleted only with confirmation', () async {
    source.favoriteData = favorites();
    data(
      await run(['network-favorites', 'create-folder', source.key, ' New ']),
    );
    expect(
      (await run([
        'network-favorites',
        'delete-folder',
        source.key,
        'f1',
      ])).code,
      'confirmation_required',
    );
    expect(
      (await run([
        'network-favorites',
        'delete-folder',
        source.key,
        'nope',
        '--yes',
      ])).code,
      'not_found',
    );
    final deleted = data(
      await run([
        'network-favorites',
        'delete-folder',
        source.key,
        'f1',
        '--yes',
      ]),
    );
    expect(deleted['name'], 'One');
    expect(sent, ['addFolder New', 'deleteFolder f1']);
  });

  test('account actions need a session', () async {
    source.account = AccountConfig(
      null,
      null,
      null,
      () {},
      null,
      null,
      null,
      null,
    );
    source.isLogged = false;
    source.favoriteData = favorites();
    source.sendCommentFunc = (_, _, text, _) => record(text);
    for (final args in [
      ['network-favorites', 'folders', source.key],
      ['comments', 'send', source.key, 'c1', 'hello'],
    ]) {
      expect((await run(args)).code, 'authentication_required');
    }
    expect(sent, isEmpty);
  });

  test('comments are listed with subId, replies and blocked words', () async {
    source.loadComicInfo = (_) async => Res(detail());
    final calls = <String>[];
    source.commentsLoader = (id, subId, page, replyTo) async {
      calls.add('$id $subId $page $replyTo');
      return Res([
        comment('good'),
        comment('buy SPAM now', id: '2'),
        comment('no id', id: null),
      ], subData: 2);
    };
    appdata.settings['blockedCommentWords'] = ['spam'];
    final result = data(
      await run(['comments', 'list', source.key, 'c1', '--reply-to', 'r1']),
    );
    expect(calls, ['c1 sub-9 1 r1']);
    expect(result['subId'], 'sub-9');
    expect(result['blocked'], 1);
    expect(result['hasMore'], true);
    expect((result['items'] as List).map((c) => c['id']), ['1', null]);
    await run([
      'comments',
      'list',
      source.key,
      'c1',
      '--page',
      '2',
      '--sub-id',
      'mine',
    ]);
    expect(calls.last, 'c1 mine 2 null');
  });

  test('comments, likes and votes reach the matching function', () async {
    source.loadComicInfo = (_) async => Res(detail());
    source.sendCommentFunc = (id, subId, text, replyTo) =>
        record('send $id $subId "$text" $replyTo');
    source.sendChapterCommentFunc = (id, ep, text, replyTo) =>
        record('chapter $id $ep "$text" $replyTo');
    source.likeCommentFunc = (id, subId, comment, liking) async {
      sent.add('like $id $subId $comment $liking');
      return const Res(4);
    };
    source.voteCommentFunc = (id, subId, comment, up, cancel) async {
      sent.add('vote $id $subId $comment $up $cancel');
      return const Res(0);
    };
    data(await run(['comments', 'send', source.key, 'c1', '--', '--hi']));
    data(
      await run([
        'comments',
        'send',
        source.key,
        'c1',
        'yo',
        '--chapter',
        'e1',
        '--reply-to',
        'm1',
      ]),
    );
    expect(
      data(await run(['comments', 'like', source.key, 'c1', 'm1']))['likes'],
      4,
    );
    await run([
      'comments',
      'unlike',
      source.key,
      'c1',
      'm1',
      '--chapter',
      'e1',
    ]);
    expect(
      data(
        await run(['comments', 'vote', source.key, 'c1', 'm1', 'cancel-down']),
      )['score'],
      0,
    );
    expect(sent, [
      'send c1 sub-9 "--hi" null',
      'chapter c1 e1 "yo" m1',
      'like c1 sub-9 m1 true',
      'like c1 e1 m1 false',
      'vote c1 sub-9 m1 false true',
    ]);
    expect(
      (await run(['comments', 'send', source.key, 'c1', '  '])).code,
      'invalid_arguments',
    );
    expect(
      (await run(['comments', 'vote', source.key, 'c1', 'm1', 'x'])).code,
      'invalid_arguments',
    );
  });

  test('like is not sent twice and rating is bounded', () async {
    var liked = false;
    source.loadComicInfo = (_) async => Res(detail(liked: liked));
    source.likeOrUnlikeComic = (id, liking) => record('like $id $liking');
    source.starRatingFunc = (id, rating) => record('rate $id $rating');
    expect(
      data(await run(['comic', 'like', source.key, 'c1']))['changed'],
      true,
    );
    liked = true;
    expect(
      data(await run(['comic', 'like', source.key, 'c1']))['changed'],
      false,
    );
    data(await run(['comic', 'unlike', source.key, 'c1']));
    expect(
      data(await run(['comic', 'rate', source.key, 'c1', '7']))['stars'],
      3.5,
    );
    for (final bad in ['11', '-1', '3.5']) {
      expect(
        (await run(['comic', 'rate', source.key, 'c1', '--', bad])).code,
        'invalid_arguments',
      );
    }
    expect(sent, ['like c1 true', 'like c1 false', 'rate c1 7']);
  });

  test('a failed change is never retried or called retryable', () async {
    var calls = 0;
    var message = 'Connection reset by peer';
    source.sendCommentFunc = (_, _, _, _) async {
      calls++;
      return Res.error(message);
    };
    Future<CliResult> send() =>
        run(['comments', 'send', source.key, 'c1', 'hello', '--sub-id', 's']);
    var result = await send();
    expect(result.code, 'outcome_unknown');
    expect(result.toJson()['retryable'], false);
    message = 'Invalid status code: 400';
    result = await send();
    expect(result.code, 'source_error');
    expect(result.toJson()['retryable'], false);
    message = 'Login expired and re-login failed';
    expect((await send()).code, 'authentication_required');
    message = 'HTTP 429 Too Many Requests';
    expect((await send()).code, 'rate_limited');
    expect(calls, 4);
  });

  test('a change with no answer in time has an unknown outcome', () async {
    final release = Completer<Res<bool>>();
    source.sendCommentFunc = (_, _, _, _) => release.future;
    final result = await run([
      'comments',
      'send',
      source.key,
      'c1',
      'hello',
      '--sub-id',
      's',
      '--timeout',
      '1',
    ]);
    expect(result.code, 'outcome_unknown');
    expect(result.toJson()['retryable'], false);
    release.complete(const Res(true));
  });

  test('the worker keeps the answer of a sent change', () async {
    final queue = ServiceQueue(
      directory: temp.path,
      execute: (request, control, _) async {
        // The deadline passes while the source is answering.
        control.timedOut = true;
        if (request.command == 'comic rate') {
          return const CliResult({'rating': 1});
        }
        if (request.command == 'comic like') {
          return const CliResult(
            null,
            status: 'error',
            code: 'outcome_unknown',
            exitCode: 1,
          );
        }
        return const CliResult(null);
      },
    );
    Future<CliResult> submit(List<String> args) async {
      final request = await queue.submit(args);
      for (var i = 0; i < 200 && request.result == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return request.result!;
    }

    expect((await submit(['comic', 'rate', 'a', 'b', '1'])).code, isNull);
    expect((await submit(['comic', 'like', 'a', 'b'])).code, 'outcome_unknown');
    expect((await submit(['comments', 'list', 'a', 'b'])).code, 'timeout');
    await queue.shutdown();
  });

  test('a change interrupted by a restart has an unknown outcome', () async {
    final release = Completer<void>();
    final queue = ServiceQueue(
      directory: temp.path,
      execute: (_, _, _) async {
        await release.future;
        return const CliResult(null);
      },
    );
    final request = await queue.submit(['comments', 'send', 'a', 'b', 'hi']);
    for (var i = 0; i < 200 && request.state != 'running'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final restored = ServiceQueue(
      directory: temp.path,
      execute: (_, _, _) async => fail('A sent change must not run again'),
    );
    await restored.load();
    expect(restored.records[request.id]!.result?.code, 'outcome_unknown');
    await restored.shutdown();
    release.complete();
    await queue.shutdown();
  });

  test('every account command has help', () async {
    for (final command in accountCommands) {
      final result = data(await run(['help', ...command.split(' ')]));
      expect(result['description'], isNotEmpty);
      final spec = CliRequest.specs[command]!;
      expect((result['arguments'] as Map)['names'], hasLength(spec.$2));
      for (final option in result['options'] as List) {
        expect(option['description'], isNotEmpty, reason: '$command $option');
      }
    }
  });
}
