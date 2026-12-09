import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/network/download.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('venera-archive-test-');
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  test('extracts and checks an archive in a staging directory', () async {
    final zip = File('${root.path}/comic.zip');
    final archive = Archive()..addFile(ArchiveFile.string('1.jpg', 'image'));
    await zip.writeAsBytes(ZipEncoder().encode(archive));

    await extractComicArchive(zip.path, '${root.path}/stage');

    expect(await File('${root.path}/stage/1.jpg').readAsString(), 'image');
  });

  test('rejects an archive path that escapes the staging directory', () async {
    final zip = File('${root.path}/comic.zip');
    final archive = Archive()
      ..addFile(ArchiveFile.string('../outside.jpg', 'bad'));
    await zip.writeAsBytes(ZipEncoder().encode(archive));

    await expectLater(
      extractComicArchive(zip.path, '${root.path}/stage'),
      throwsA(isA<FormatException>()),
    );
    expect(await File('${root.path}/outside.jpg').exists(), isFalse);
  });

  test('accepts archives with Zip64 data descriptors (zip_flutter backups)',
      () async {
    // Written by zip_flutter (kuba--/zip): sizes live only in the central
    // directory and a Zip64 data descriptor, which archive 4.0.7 misreads.
    final zip = File('${root.path}/backup.venera');
    await zip.writeAsBytes(base64Decode(
      'UEsDBBQACAgIAItziV0AAAAAAAAAAAAAAAAKAAQAaGlzdG9yeS5kYgEAAADtx8EJ'
      'AAAEBdCJDOWguFBI2d4Sjv/4RlySSa06cmlA8IMHUEsHCJWAM28iAAAAAAAAAFgC'
      'AAAAAAAAUEsDBBQACAgIAItziV0AAAAAAAAAAAAAAAAMAAQAYXBwZGF0YS5qc29u'
      'AQAAAAELAPT/eyJvayI6dHJ1ZX1QSwcIkF/UpxAAAAAAAAAACwAAAAAAAABQSwEC'
      'AAAUAAgICACMc4nFlYAzbyIAAABYAgAACgAEAAAAAAAAAAAAgIEAAAAAaGlzdG9y'
      'eS5kYgEAAABQSwECAAAUAAgICACMc4nFkF/UpxAAAAALAAAADAAEAAAAAAAAAAAA'
      'gIFmAAAAYXBwZGF0YS5qc29uAQAAAFBLBgYsAAAAAAAAAB4DLQAAAAAAAAAAAAIA'
      'AAAAAAAAAgAAAAAAAAB6AAAAAAAAALwAAAAAAAAAUEsGBwAAAAA2AQAAAAAAAAEA'
      'AABQSwUGAAAAAAIAAgB6AAAAvAAAAAAA',
    ));

    await extractComicArchive(zip.path, '${root.path}/stage');

    expect(
      await File('${root.path}/stage/history.db').readAsString(),
      'venera-history-' * 40,
    );
    expect(
      await File('${root.path}/stage/appdata.json').readAsString(),
      '{"ok":true}',
    );
  });
}
