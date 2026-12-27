import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/nas/nas_manager.dart';
import 'package:venera_netmatic/headless/cli.dart';
import 'package:venera_netmatic/headless/commands.dart';
import 'package:venera_netmatic/headless/jobs.dart';

class SettingsSource implements ComicSource {
  @override
  String get key => 'settings-test';
  @override
  final Map<String, dynamic> data = {};
  var saves = 0;
  @override
  Future<void> saveData() async => saves++;
  @override
  Future<void> ensureInitialized() async {}
  @override
  Map<String, Map<String, dynamic>>? getSettingsDynamic() => {
    'quality': {
      'type': 'select',
      'title': 'Quality',
      'default': 'high',
      'options': [
        {'value': 'high'},
        {'value': 'low', 'text': 'Low'},
      ],
    },
    'compact': {'type': 'switch', 'title': 'Compact', 'default': false},
    'domain': {
      'type': 'input',
      'title': 'Domain',
      'default': 'a.example',
      'validator': r'^[a-z.]+$',
    },
    'refresh': {'type': 'callback', 'title': 'Refresh'},
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory temp;
  late Map<String, dynamic> before;
  late Map<String, dynamic> implicit;

  Future<CliResult> run(List<String> args, {Map<String, String>? secrets}) =>
      cliGuard(() {
        final request = CliRequest.parse(args)..secrets = secrets;
        return HeadlessCommands(
          request,
          CliControl(),
          CliJobs(temp.path),
          (_) {},
        ).execute();
      });

  Map<String, dynamic> data(CliResult result) {
    expect(result.exitCode, 0, reason: result.message);
    return result.data as Map<String, dynamic>;
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('headless-settings-');
    Log.isMuted = true;
    App.isHeadless = true;
    App.dataPath = temp.path;
    before = jsonDecode(jsonEncode(appdata.toJson())) as Map<String, dynamic>;
    implicit = Map.of(appdata.implicitData);
    appdata.settings['nasConnections'] = [];
    appdata.settings['defaultNasConnectionId'] = null;
    appdata.settings['webdav'] = [];
    appdata.implicitData.clear();
  });

  tearDown(() async {
    ComicSourceManager().remove('settings-test');
    await appdata.flushPendingData();
    appdata.restoreSnapshot(before);
    appdata.implicitData = implicit;
    App.isHeadless = false;
    await temp.delete(recursive: true);
  });

  test('NAS connections can be added, changed and removed', () async {
    final added = data(
      await run(
        ['nas', 'add', 'smb', 'Home', '10.0.0.2', '--share', 'comics'],
        secrets: {'username': 'private-user', 'password': 'private-secret'},
      ),
    );
    final id = added['id'] as String;
    expect(added['isDefault'], isTrue);
    expect(added['port'], 445);
    expect(added['hasPassword'], isTrue);
    expect(added.toString(), isNot(contains('private-')));
    final saved = await File('${temp.path}/appdata.json').readAsString();
    expect(saved, contains('private-secret'));

    final renamed = data(await run(['nas', 'update', id, '--name', 'Attic']));
    expect(renamed['name'], 'Attic');
    expect(renamed['share'], 'comics');
    expect(NasManager.instance.find(id)!.password, 'private-secret');

    // A new address must not receive the saved password.
    final moved = await run(['nas', 'update', id, '--host', 'other.invalid']);
    expect(moved.code, 'credentials_required');
    expect(NasManager.instance.find(id)!.host, '10.0.0.2');
    data(
      await run(
        ['nas', 'update', id, '--host', 'other.invalid', '--port', '1445'],
        secrets: {'password': 'new-secret'},
      ),
    );
    expect(NasManager.instance.find(id)!.username, 'private-user');
    expect(NasManager.instance.find(id)!.port, 1445);
    expect(data(await run(['nas', 'get', id]))['port'], 1445);

    final second = data(await run(['nas', 'add', 'ftp', 'F', 'ftp.invalid']));
    expect(second['isDefault'], isFalse);
    data(await run(['nas', 'default', second['id'] as String]));
    expect(NasManager.instance.defaultConnectionId, second['id']);

    expect((await run(['nas', 'remove', id])).code, 'confirmation_required');
    data(await run(['nas', 'remove', id, '--yes']));
    expect(NasManager.instance.find(id), isNull);
    expect(NasManager.instance.connections, hasLength(1));
  });

  test('invalid NAS input changes nothing', () async {
    for (final args in [
      ['nas', 'add', 'nfs', 'A', 'host'],
      ['nas', 'add', 'smb', 'A', 'host'],
      ['nas', 'add', 'webdav', 'A', 'host'],
      ['nas', 'add', 'ftp', 'A', 'host', '--port', '70000'],
      ['nas', 'add', 'ftp', 'A', 'host', '--path', '../up'],
    ]) {
      expect((await run(args)).code, 'invalid_arguments', reason: '$args');
    }
    expect(NasManager.instance.connections, isEmpty);
    expect((await run(['nas', 'get', 'missing'])).code, 'not_found');
  });

  test('a NAS that cannot be reached is not saved with --test', () async {
    final result = await run([
      'nas',
      'add',
      'ftp',
      'A',
      '127.0.0.1',
      '--port',
      '1',
      '--test',
    ]);
    expect(result.code, 'connection_failed');
    expect(NasManager.instance.connections, isEmpty);
  });

  test('WebDAV is configured without exposing the account', () async {
    final saved = data(
      await run(
        ['webdav', 'set', 'https://dav.invalid/venera'],
        secrets: {'username': 'private-user', 'password': 'private-secret'},
      ),
    );
    expect(saved['configured'], isTrue);
    expect(saved['autoSync'], isFalse);
    expect(saved.toString(), isNot(contains('private-')));
    expect(appdata.settings['webdav'], [
      'https://dav.invalid/venera',
      'private-user',
      'private-secret',
    ]);
    // The app window must not take the missing flag as "turn on".
    expect(appdata.implicitData['webdavAutoSync'], isFalse);

    final options = data(
      await run([
        'webdav',
        'set',
        '--auto-sync',
        'true',
        '--disable-sync-fields',
        'proxy, language',
      ]),
    );
    expect(options['autoSync'], isTrue);
    expect(options['disableSyncFields'], ['proxy', 'language']);

    expect(
      (await run(['webdav', 'set', 'https://evil.invalid/'])).code,
      'credentials_required',
    );
    expect(appdata.implicitData['webdavAutoSync'], isTrue);
    final moved = data(
      await run(
        ['webdav', 'set', 'https://two.invalid/'],
        secrets: {'password': 'other'},
      ),
    );
    expect(moved['autoSync'], isFalse);
    expect(appdata.settings['webdav'][1], '');

    expect((await run(['webdav', 'clear'])).code, 'confirmation_required');
    expect(
      data(await run(['webdav', 'clear', '--yes']))['configured'],
      isFalse,
    );
    expect((await run(['webdav', 'test'])).code, 'not_configured');
  });

  test('settings are validated, saved and reset', () async {
    final listed = data(await run(['settings', 'list']));
    final keys = [for (final s in listed['settings'] as List) s['key']];
    expect(keys, contains('downloadThreads'));
    expect(keys, isNot(contains('readerMode')));
    expect(keys, isNot(contains('webdav')));
    expect(keys, isNot(contains('nasConnections')));
    data(await run(['settings', 'set', 'downloadThreads', '8']));
    expect(appdata.settings['downloadThreads'], 8);
    data(await run(['settings', 'set', 'sni', 'false']));
    data(await run(['settings', 'set', 'blockedWords', '["a","b"]']));
    data(await run(['settings', 'set', 'dnsOverrides', '{"h":"1.2.3.4"}']));
    final stored =
        jsonDecode(await File('${temp.path}/appdata.json').readAsString())
            as Map<String, dynamic>;
    expect(stored['settings']['downloadThreads'], 8);
    expect(stored['settings']['blockedWords'], ['a', 'b']);

    for (final args in [
      ['downloadThreads', '0'],
      ['downloadThreads', 'many'],
      ['sni', 'yes'],
      ['language', 'fr-FR'],
      ['blockedWords', 'a'],
      ['dnsOverrides', '[1]'],
      ['proxy', 'nonsense'],
      ['searchSources', '["missing"]'],
      ['followUpdatesFolder', 'missing'],
      ['comicSourceListUrl', 'file:///etc/passwd'],
    ]) {
      final result = await run(['settings', 'set', ...args]);
      expect(result.exitCode, isNot(0), reason: '$args');
    }
    expect(appdata.settings['downloadThreads'], 8);
    expect((await run(['settings', 'get', 'webdav'])).code, 'not_found');

    // An account in the address would be journaled with the arguments.
    for (final args in [
      ['settings', 'set', 'proxy', 'u:pw@127.0.0.1:7890'],
      ['nas', 'add', 'webdav', 'A', 'https://u:pw@dav.invalid'],
      ['webdav', 'set', 'https://u:pw@dav.invalid/'],
      ['webdav', 'set', 'https://dav.invalid/?token=x'],
      ['settings', 'set', 'comicSourceListUrl', 'https://i.invalid/?t=x'],
    ]) {
      expect((await run(args)).code, 'invalid_arguments', reason: '$args');
    }
    const account = {'username': 'u', 'password': 'pw'};
    expect(
      (await run(['settings', 'set', 'sni', 'true'], secrets: account)).code,
      'invalid_credentials',
    );
    data(
      await run([
        'settings',
        'set',
        'proxy',
        '127.0.0.1:7890',
      ], secrets: account),
    );
    expect(appdata.settings['proxy'], 'u:pw@127.0.0.1:7890');
    final proxy = data(await run(['settings', 'get', 'proxy']));
    expect(proxy['value'], '127.0.0.1:7890');
    expect(proxy['hasCredentials'], isTrue);
    data(await run(['settings', 'set', 'proxy', 'socks5h://[::1]:1080']));

    data(await run(['settings', 'reset', 'downloadThreads']));
    expect(appdata.settings['downloadThreads'], 5);
  });

  test('comic source settings follow the source definitions', () async {
    final source = SettingsSource();
    ComicSourceManager().add(source);
    Future<CliResult> set(String key, String value) =>
        run(['settings', 'set', key, value, '--source', 'settings-test']);

    final listed = data(
      await run(['settings', 'list', '--source', 'settings-test']),
    );
    expect(
      [for (final s in listed['settings'] as List) s['key']],
      ['quality', 'compact', 'domain'],
    );
    expect(data(await set('quality', 'low'))['value'], 'low');
    data(await set('compact', 'true'));
    data(await set('domain', 'b.example'));
    expect(source.data['settings'], {
      'quality': 'low',
      'compact': true,
      'domain': 'b.example',
    });
    expect((await set('quality', 'medium')).code, 'invalid_arguments');
    expect((await set('domain', 'B!')).code, 'invalid_arguments');
    expect((await set('refresh', 'x')).code, 'not_found');
    data(
      await run(['settings', 'reset', 'quality', '--source', 'settings-test']),
    );
    expect((source.data['settings'] as Map).containsKey('quality'), isFalse);
    expect(source.saves, 4);
  });

  test('secrets are read from a file in the one-shot CLI', () async {
    final file = File('${temp.path}/secret.json');
    await file.writeAsString('{"username":"u","password":"p"}');
    if (!Platform.isWindows) await Process.run('chmod', ['600', file.path]);
    final added = data(
      await run([
        'nas',
        'add',
        'ftp',
        'A',
        'h',
        '--credentials-file',
        file.path,
      ]),
    );
    expect(NasManager.instance.find(added['id'] as String)!.password, 'p');
    await file.writeAsString('{"cookie":"x"}');
    final refused = await run([
      'nas',
      'add',
      'ftp',
      'B',
      'h',
      '--credentials-file',
      file.path,
    ]);
    expect(refused.code, 'invalid_credentials');
  });
}
