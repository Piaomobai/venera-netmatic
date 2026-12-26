import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/network/cache.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'cli.dart';
import 'commands.dart';

/// Commands that change data on a comic source's server. Sending one of them
/// again can post a second comment or undo the first change, so they are never
/// retried here and never reported as retryable once sent.
const accountWriteCommands = {
  'network-favorites add',
  'network-favorites remove',
  'network-favorites create-folder',
  'network-favorites delete-folder',
  'comments send',
  'comments like',
  'comments unlike',
  'comments vote',
  'comic like',
  'comic unlike',
  'comic rate',
};

const accountCommands = {
  'network-favorites folders',
  'network-favorites list',
  'comments list',
  ...accountWriteCommands,
};

/// Whether a finished command keeps its answer although it was stopped or ran
/// out of time meanwhile. Reporting `timeout` for a change that already reached
/// the source would invite the client to send it again.
bool keepsAnswerWhenStopped(String command, String? code, int exitCode) =>
    accountWriteCommands.contains(command) &&
    (exitCode == 0 || code == 'outcome_unknown');

const _voteValues = ['up', 'down', 'cancel-up', 'cancel-down'];

/// Which account features a source script provides, for `sources list`.
Map<String, dynamic> accountCapabilities(ComicSource s) {
  final favorites = s.favoriteData;
  return {
    'networkFavorites': favorites == null
        ? false
        : {
            'multiFolder': favorites.multiFolder,
            'createFolder': favorites.addFolder != null,
            'deleteFolder': favorites.deleteFolder != null,
            'singleFolderForSingleComic': favorites.singleFolderForSingleComic,
            'pagination': favorites.loadComic != null ? 'page' : 'cursor',
          },
    'comments': s.commentsLoader != null,
    'sendComment': s.sendCommentFunc != null,
    'chapterComments': s.chapterCommentsLoader != null,
    'sendChapterComment': s.sendChapterCommentFunc != null,
    'likeComment': s.likeCommentFunc != null,
    'voteComment': s.voteCommentFunc != null,
    'likeComic': s.likeOrUnlikeComic != null,
    'rating': s.starRatingFunc != null,
  };
}

/// Network favorites, comments, likes and ratings.
extension AccountCommands on HeadlessCommands {
  Future<CliResult> account() async {
    // Commands checked here fail before the source is contacted.
    if (request.command == 'network-favorites delete-folder' &&
        !request.options.containsKey('yes')) {
      throw const CliException(
        'confirmation_required',
        'Deleting a folder on the source website cannot be undone. Add --yes '
            'to confirm.',
        exitCode: 2,
      );
    }
    final rating = request.command == 'comic rate'
        ? int.tryParse(args[2])
        : null;
    if (request.command == 'comic rate' &&
        (rating == null || rating < 0 || rating > 10)) {
      throw const CliException(
        'invalid_arguments',
        'Rating must be a whole number from 0 to 10. 10 is five stars.',
        exitCode: 2,
      );
    }
    if (request.command == 'comments vote' && !_voteValues.contains(args[3])) {
      throw CliException(
        'invalid_arguments',
        'Vote must be ${_voteValues.join(', ')}.',
        exitCode: 2,
      );
    }
    final s = await source(args[0]);
    return switch (request.command) {
      'network-favorites folders' => _favoriteFolders(s),
      'network-favorites list' => _favoriteList(s),
      'network-favorites add' => _setFavorite(s, true),
      'network-favorites remove' => _setFavorite(s, false),
      'network-favorites create-folder' => _createFolder(s),
      'network-favorites delete-folder' => _deleteFolder(s),
      'comments list' => _listComments(s),
      'comments send' => _sendComment(s),
      'comments like' => _likeComment(s, true),
      'comments unlike' => _likeComment(s, false),
      'comments vote' => _voteComment(s),
      'comic like' => _likeComic(s, true),
      'comic unlike' => _likeComic(s, false),
      _ => _rateComic(s, rating!),
    };
  }

  Never _unsupported(ComicSource s, String what) => throw CliException(
    'unsupported',
    'Source ${s.key} does not support $what. Run sources list and check '
        'capabilities before using account commands.',
  );

  /// Refuses an account action on a source that has a login and no session.
  void _requireLogin(ComicSource s) {
    if (s.account != null && !s.isLogged) {
      throw CliException(
        'authentication_required',
        'Log in to ${s.key} before using this command (sources login).',
      );
    }
  }

  /// Errors after which nothing changed, shared by reads and writes.
  CliException? _rejection(ComicSource s, String message) {
    // Source scripts and the favorites wrapper use these two phrases.
    if (message.contains('Login expired') || message.contains('Not login')) {
      return CliException(
        'authentication_required',
        'The session of ${s.key} is missing or expired. Run sources reauth or '
            'sources login, then try again.',
      );
    }
    if (message.toLowerCase().contains('cloudflare')) {
      return const CliException(
        'interaction_required',
        'Complete the required interaction in the GUI.',
      );
    }
    return null;
  }

  Future<Res<T>> _accountRead<T>(
    ComicSource s,
    Future<Res<T>> Function() load,
  ) async {
    final result = await sourceRead(s.key, load);
    if (result.error) {
      final rejection = _rejection(s, result.errorMessage!);
      if (rejection != null) throw rejection;
      checked(result, s.key);
    }
    return result;
  }

  CliException _unknownOutcome(String message) => CliException(
    'outcome_unknown',
    '$message The change may or may not have been applied on the source. '
        'Read the current state before sending it again.',
  );

  /// Sends one change to a source: spaced like other requests to it, but never
  /// retried, because the source may have applied a request that looked failed.
  Future<T> _write<T>(ComicSource s, Future<Res<T>> Function() action) async {
    control.check();
    var sent = false;
    var done = false;
    Res<T>? answer;
    Res<T> result;
    try {
      result = await network(
        SourceRequestThrottle.instance.run(
          s.key,
          () {
            sent = true;
            return action().then((value) => answer = value);
          },
          maxRetries: 0,
          isCancelled: () => done || control.cancelled || control.timedOut,
          minInterval: requestInterval,
        ),
      );
    } on Exception catch (e) {
      // The command was stopped or ran out of time while waiting.
      if (!sent) rethrow;
      if (answer == null || answer!.error) {
        throw _unknownOutcome('No answer arrived for the request sent ($e).');
      }
      result = answer!;
    } finally {
      done = true;
    }
    // A success that arrived counts even if the command was stopped meanwhile.
    if (answer != null && !answer!.error) result = answer!;
    if (!result.error) {
      // Cached pages would still show the state from before the change.
      NetworkCacheManager().clear();
      return result.data;
    }
    if (!sent) {
      control.check();
      return checked(result, s.key);
    }
    final message = result.errorMessage!;
    final rejection = _rejection(s, message);
    if (rejection != null) throw rejection;
    if (SourceRequestThrottle.isRateLimited(message)) {
      return checked(result, s.key);
    }
    NetworkCacheManager().clear();
    if (SourceRequestThrottle.isRetryable(message)) {
      throw _unknownOutcome(message);
    }
    throw CliException('source_error', message);
  }

  FavoriteData _favorites(ComicSource s) {
    final data = s.favoriteData;
    if (data == null) _unsupported(s, 'network favorites');
    _requireLogin(s);
    return data;
  }

  String? _nonEmpty(String key) {
    final value = request.options[key];
    if (value != null && value.isEmpty) {
      throw CliException(
        'invalid_arguments',
        '--$key must not be empty.',
        exitCode: 2,
      );
    }
    return value;
  }

  Future<CliResult> _favoriteFolders(ComicSource s) async {
    final data = _favorites(s);
    final load = data.loadFolders;
    if (load == null) {
      _unsupported(s, 'favorite folders (it has a single list)');
    }
    final comic = _nonEmpty('comic');
    NetworkCacheManager().clear();
    final result = await _accountRead(s, () => load(comic));
    return CliResult({
      'sourceKey': s.key,
      'folders': [
        for (final e in result.data.entries) {'id': e.key, 'name': e.value},
      ],
      if (comic != null) ...{
        'comicId': comic,
        // null: the source does not report which folders hold the comic.
        'favorited': result.subData,
      },
    });
  }

  Future<CliResult> _favoriteList(ComicSource s) async {
    final data = _favorites(s);
    final folder = _nonEmpty('folder');
    if (data.multiFolder && folder == null) {
      throw const CliException(
        'invalid_arguments',
        'This source keeps favorites in folders. Pass --folder with an ID from '
            'network-favorites folders.',
        exitCode: 2,
      );
    }
    final useCursor =
        request.options.containsKey('cursor') || data.loadComic == null;
    if (useCursor &&
        (data.loadNext == null || request.options.containsKey('page'))) {
      throw const CliException(
        'invalid_arguments',
        'Unsupported favorites pagination mode. See capabilities in sources '
            'list.',
        exitCode: 2,
      );
    }
    final page = request.integer('page', 1, min: 1);
    final result = await _accountRead(
      s,
      () => useCursor
          ? data.loadNext!(request.options['cursor'], folder)
          : data.loadComic!(page, folder),
    );
    return CliResult({
      'sourceKey': s.key,
      'folder': folder,
      'items': result.data.map(listComicJson).toList(),
      'pagination': useCursor ? 'cursor' : 'page',
      if (useCursor) 'nextCursor': result.subData,
      if (!useCursor) ...{'page': page, 'maxPage': result.subData},
    });
  }

  /// Some sources implement "add" and "remove" as one toggle, so the current
  /// state is read first and a change that is already in place is not sent.
  Future<CliResult> _setFavorite(ComicSource s, bool adding) async {
    final data = _favorites(s);
    final change = data.addOrDelFavorite;
    if (change == null) _unsupported(s, 'changing network favorites');
    final comicId = args[1];
    final folder = _nonEmpty('folder');
    final favoriteId = _nonEmpty('favorite-id');
    if (data.multiFolder && folder == null) {
      throw const CliException(
        'invalid_arguments',
        'This source keeps favorites in folders. Pass --folder with an ID from '
            'network-favorites folders.',
        exitCode: 2,
      );
    }
    Map<String, dynamic> output(bool changed) => {
      'sourceKey': s.key,
      'comicId': comicId,
      'folder': folder,
      'favorite': adding,
      'changed': changed,
    };
    NetworkCacheManager().clear();
    bool? present;
    List<String>? holding;
    final load = data.loadFolders;
    if (data.multiFolder && load != null) {
      final folders = await _accountRead(s, () => load(comicId));
      if (folders.subData is List) {
        holding = List<String>.from(folders.subData as List);
        present = holding.contains(folder);
      }
    } else if (s.loadComicInfo != null && favoriteId == null) {
      present = (await details(s.key, comicId)).isFavorite;
    }
    if (present == adding) {
      return CliResult(
        output(false),
        message: adding
            ? 'Already in favorites. Nothing was sent.'
            : 'The source reports the comic is not in favorites. Nothing was '
                  'sent.',
      );
    }
    if (adding &&
        data.singleFolderForSingleComic &&
        (holding?.isNotEmpty ?? false)) {
      throw CliException(
        'conflict',
        'This source allows one folder per comic and it is in folder '
            '${holding!.first}. Remove it from there first.',
      );
    }
    await _write(s, () => change(comicId, folder ?? '', adding, favoriteId));
    return CliResult(output(true));
  }

  Future<CliResult> _createFolder(ComicSource s) async {
    final data = _favorites(s);
    final add = data.addFolder;
    if (add == null) _unsupported(s, 'creating favorite folders');
    final name = args[1].trim();
    if (name.isEmpty) {
      throw const CliException(
        'invalid_arguments',
        'Folder name must not be empty.',
        exitCode: 2,
      );
    }
    await _write(s, () => add(name));
    return CliResult({
      'sourceKey': s.key,
      'name': name,
      'created': true,
    }, message: 'Run network-favorites folders to get the new folder ID.');
  }

  Future<CliResult> _deleteFolder(ComicSource s) async {
    final data = _favorites(s);
    final delete = data.deleteFolder;
    final load = data.loadFolders;
    if (delete == null || load == null) {
      _unsupported(s, 'deleting favorite folders');
    }
    NetworkCacheManager().clear();
    final folders = await _accountRead(s, () => load(null));
    final name = folders.data[args[1]];
    if (name == null) {
      throw const CliException(
        'not_found',
        'Favorite folder not found. Use an ID from network-favorites folders.',
      );
    }
    await _write(s, () => delete(args[1]));
    return CliResult({
      'sourceKey': s.key,
      'folder': args[1],
      'name': name,
      'deleted': true,
    });
  }

  /// Comments on a comic are addressed with the `subId` of its details.
  Future<String?> _subId(ComicSource s, String comicId) async {
    if (request.options.containsKey('sub-id')) return _nonEmpty('sub-id');
    if (s.loadComicInfo == null) return null;
    return (await details(s.key, comicId)).subId;
  }

  String? _chapter(String feature, bool supported, ComicSource s) {
    final chapter = _nonEmpty('chapter');
    if (chapter != null && request.options.containsKey('sub-id')) {
      throw const CliException(
        'invalid_arguments',
        'Use either --chapter or --sub-id.',
        exitCode: 2,
      );
    }
    if (!supported) {
      final other = chapter == null
          ? s.chapterCommentsLoader != null
                ? ' It has chapter comments: pass --chapter with an ID from '
                      'comic chapters.'
                : ''
          : s.commentsLoader != null
          ? ' It has comic comments: drop --chapter.'
          : '';
      throw CliException(
        'unsupported',
        'Source ${s.key} does not support $feature.$other',
      );
    }
    return chapter;
  }

  bool get _chapterRequested => request.options.containsKey('chapter');

  Map<String, dynamic> _commentJson(Comment c) => {
    // Comment.fromJson turns a missing ID into the text "null".
    'id': c.id == 'null' ? null : c.id,
    'userName': c.userName,
    'avatar': c.avatar,
    'content': c.content,
    'time': c.time,
    'replyCount': c.replyCount,
    'score': c.score,
    'isLiked': c.isLiked,
    'voteStatus': c.voteStatus,
  };

  Future<CliResult> _listComments(ComicSource s) async {
    final chapter = _chapter(
      _chapterRequested ? 'chapter comments' : 'comic comments',
      _chapterRequested
          ? s.chapterCommentsLoader != null
          : s.commentsLoader != null,
      s,
    );
    final comicId = args[1];
    final replyTo = _nonEmpty('reply-to');
    final page = request.integer('page', 1, min: 1);
    final subId = chapter == null ? await _subId(s, comicId) : null;
    // A comment sent a moment ago must show up.
    NetworkCacheManager().clear();
    final result = await _accountRead(
      s,
      () => chapter == null
          ? s.commentsLoader!(comicId, subId, page, replyTo)
          : s.chapterCommentsLoader!(comicId, chapter, page, replyTo),
    );
    // The same blocked words that hide comments in the GUI.
    final blocked = [
      for (final word in appdata.settings['blockedCommentWords'] as List)
        word.toString().toLowerCase(),
    ];
    final items = [
      for (final c in result.data)
        if (!blocked.any(c.content.toLowerCase().contains)) _commentJson(c),
    ];
    final maxPage = result.subData;
    return CliResult({
      'sourceKey': s.key,
      'comicId': comicId,
      'chapter': chapter,
      'subId': subId,
      'replyTo': replyTo,
      'page': page,
      'maxPage': maxPage,
      // Without a maximum, an empty page is the end.
      'hasMore': maxPage is int ? page < maxPage : result.data.isNotEmpty,
      'blocked': result.data.length - items.length,
      'items': items,
    });
  }

  Future<CliResult> _sendComment(ComicSource s) async {
    final chapter = _chapter(
      _chapterRequested ? 'posting chapter comments' : 'posting comic comments',
      _chapterRequested
          ? s.sendChapterCommentFunc != null
          : s.sendCommentFunc != null,
      s,
    );
    final comicId = args[1];
    final content = args[2];
    if (content.trim().isEmpty) {
      throw const CliException(
        'invalid_arguments',
        'Comment text must not be empty.',
        exitCode: 2,
      );
    }
    final replyTo = _nonEmpty('reply-to');
    _requireLogin(s);
    final subId = chapter == null ? await _subId(s, comicId) : null;
    await _write(
      s,
      () => chapter == null
          ? s.sendCommentFunc!(comicId, subId, content, replyTo)
          : s.sendChapterCommentFunc!(comicId, chapter, content, replyTo),
    );
    return CliResult({
      'sourceKey': s.key,
      'comicId': comicId,
      'chapter': chapter,
      'replyTo': replyTo,
      'sent': true,
    });
  }

  /// A chapter comment is addressed with the chapter ID in place of `subId`.
  Future<String?> _commentTarget(ComicSource s) async {
    final chapter = _nonEmpty('chapter');
    if (chapter != null && request.options.containsKey('sub-id')) {
      throw const CliException(
        'invalid_arguments',
        'Use either --chapter or --sub-id.',
        exitCode: 2,
      );
    }
    return chapter ?? await _subId(s, args[1]);
  }

  Future<CliResult> _likeComment(ComicSource s, bool liking) async {
    final like = s.likeCommentFunc;
    if (like == null) _unsupported(s, 'liking comments');
    _requireLogin(s);
    final target = await _commentTarget(s);
    final likes = await _write(s, () => like(args[1], target, args[2], liking));
    return CliResult({
      'sourceKey': s.key,
      'comicId': args[1],
      'commentId': args[2],
      'liked': liking,
      // The source wrapper reports 0 when the script returns no number.
      'likes': likes == 0 ? null : likes,
    });
  }

  Future<CliResult> _voteComment(ComicSource s) async {
    final vote = s.voteCommentFunc;
    if (vote == null) _unsupported(s, 'voting on comments');
    _requireLogin(s);
    final target = await _commentTarget(s);
    final isUp = args[3].endsWith('up');
    final isCancel = args[3].startsWith('cancel-');
    final score = await _write(
      s,
      () => vote(args[1], target, args[2], isUp, isCancel),
    );
    return CliResult({
      'sourceKey': s.key,
      'comicId': args[1],
      'commentId': args[2],
      'vote': args[3],
      // 0 is also what a script that returns no number yields.
      'score': score,
    });
  }

  Future<CliResult> _likeComic(ComicSource s, bool liking) async {
    final like = s.likeOrUnlikeComic;
    if (like == null) _unsupported(s, 'liking comics');
    _requireLogin(s);
    Map<String, dynamic> output(bool changed) => {
      'sourceKey': s.key,
      'comicId': args[1],
      'liked': liking,
      'changed': changed,
    };
    // As with favorites, "like" may be a toggle on the source.
    if (s.loadComicInfo != null) {
      NetworkCacheManager().clear();
      if ((await details(s.key, args[1])).isLiked == liking) {
        return CliResult(
          output(false),
          message: 'Already in the requested state. Nothing was sent.',
        );
      }
    }
    await _write(s, () => like(args[1], liking));
    return CliResult(output(true));
  }

  Future<CliResult> _rateComic(ComicSource s, int rating) async {
    final rate = s.starRatingFunc;
    if (rate == null) _unsupported(s, 'rating comics');
    _requireLogin(s);
    await _write(s, () => rate(args[1], rating));
    return CliResult({
      'sourceKey': s.key,
      'comicId': args[1],
      'rating': rating,
      'stars': rating / 2,
    });
  }
}
