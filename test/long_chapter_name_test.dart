import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/remote_library/remote_library.dart';

void main() {
  test('short chapter folder names are unchanged', () {
    expect(LocalManager.getChapterDirectoryName('ch/1'), 'ch_1');
    final name = 'a' * 255;
    expect(LocalManager.getChapterDirectoryName(name), name);
  });

  test('over-long chapter ids get a short stable folder name', () {
    final id = 'b:${base64Url.encode(utf8.encode('x' * 400))}';
    final folder = LocalManager.getChapterDirectoryName(id);
    expect(utf8.encode(folder).length, lessThanOrEqualTo(255));
    expect(LocalManager.getChapterDirectoryName(id), folder);
    expect(
      LocalManager.getChapterDirectoryName('${id}x'),
      isNot(folder),
    );
  });

  test('network errors keep only the host of URLs', () {
    final text = RemoteLibraryHttp.redactUrls(
      'Connection failed: https://kavita.lan:5000/api/Plugin/authenticate'
      '?apiKey=secret-key&pluginName=Venera (os error 111)',
    );
    expect(text, isNot(contains('secret-key')));
    expect(text, contains('https://kavita.lan:5000/'));
    expect(text, contains('(os error 111)'));
  });
}
