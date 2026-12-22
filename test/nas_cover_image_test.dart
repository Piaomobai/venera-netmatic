import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/image_provider/nas_cover_image.dart';
import 'package:venera_netmatic/foundation/nas/nas_library.dart';

class _Service implements NasLibraryService {
  final open = <Completer<Uint8List?>>[];
  var requests = 0;

  @override
  Future<Uint8List?> readComicFile(NasLibraryComic comic, String path) {
    requests++;
    final request = Completer<Uint8List?>();
    open.add(request);
    return request.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Comic implements NasLibraryComic {
  _Comic(this.directory);

  @override
  final String directory;
  @override
  String get cover => 'cover.jpg';
  @override
  ComicType get comicType => ComicType.local;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Cover extends NasCoverImageProvider {
  const _Cover(super.comic, super.service);

  @override
  String get key => comic.directory;
}

void main() {
  test('covers open only a few connections at a time', () async {
    final service = _Service();
    var stopped = false;
    final loads = [
      for (var i = 0; i < 6; i++)
        _Cover(_Comic('limit-$i'), service).load(StreamController(), () {
          if (stopped && i == 5) throw StateError('stopped');
        }),
    ];
    final last = expectLater(loads.last, throwsStateError);
    await pumpEventQueue();
    expect(service.requests, 3);

    // A cover scrolled out of view while waiting is not requested at all.
    stopped = true;
    // One failure must free its place like a success does.
    service.open.removeAt(0).completeError(StateError('gone'));
    await expectLater(loads.first, throwsStateError);
    while (service.open.isNotEmpty) {
      service.open.removeAt(0).complete(Uint8List(1));
      await pumpEventQueue();
    }
    await last;
    await Future.wait(loads.sublist(1, 5));
    expect(service.requests, 5);
  });
}
