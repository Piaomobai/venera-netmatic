import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/image_provider/cached_image.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/network/images.dart';
import 'package:venera_netmatic/pages/comic_details_page/comic_page.dart';
import 'package:venera_netmatic/utils/io.dart';

void main() {
  test('a like the page was loaded with is not counted twice', () {
    int shown(bool loaded, bool now, [int count = 10]) =>
        displayedLikes(count, likedWhenLoaded: loaded, isLiked: now);
    expect(shown(false, false), 10);
    expect(shown(false, true), 11);
    expect(shown(true, true), 10);
    expect(shown(true, false), 9);
    // Some sources report 0 whatever the truth is.
    expect(shown(true, true, 0), 1);
    expect(shown(true, false, 0), 0);
  });

  testWidgets('a picture without an address is not requested or logged', (
    tester,
  ) async {
    final root = await tester.runAsync(
      () => Directory.systemTemp.createTemp('venera-small-'),
    );
    App.dataPath = App.cachePath = root!.path;
    Log.clear();
    final errors = <Object>[];
    await tester.runAsync(() async {
      final stream = const CachedImageProvider(
        '',
        sourceKey: 'nothing',
      ).resolve(ImageConfiguration.empty);
      stream.addListener(
        ImageStreamListener(
          (_, _) {},
          onError: (error, _) => errors.add(error),
        ),
      );
      for (var i = 0; i < 50 && errors.isEmpty; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
      await root.delete(recursive: true);
    });
    expect(errors.single, isA<NoImageUrlException>());
    expect(Log.logs, isEmpty);
  });
}
