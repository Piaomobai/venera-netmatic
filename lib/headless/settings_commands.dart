import 'dart:convert';

import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/cache_manager.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/nas/nas_connection.dart';
import 'package:venera_netmatic/foundation/nas/nas_manager.dart';
import 'package:venera_netmatic/utils/data_sync.dart';

import 'cli.dart';
import 'credentials.dart';

/// Hides `user:password@` in a URL or proxy address before it is reported.
String redactUserInfo(String value) => value.replaceFirstMapped(
  RegExp(r'^([a-zA-Z][a-zA-Z0-9+.\-]*://)?[^/]*@'),
  (match) => match[1] ?? '',
);

/// A NAS connection as reported to clients. User names and passwords are
/// write-only, so a read-only client cannot learn them.
Map<String, dynamic> describeNas(NasConnection c) => {
  'id': c.id,
  'name': c.name,
  'protocol': c.protocol.name,
  'host': redactUserInfo(c.host),
  'port': c.effectivePort,
  'remotePath': c.remotePath,
  if (c.protocol == NasProtocol.smb) ...{
    'share': c.share,
    'domain': c.domain,
    'smbEncryption': c.smbEncryption,
  },
  'hasUsername': c.username.isNotEmpty,
  'hasPassword': c.password.isNotEmpty,
  'isDefault': c.id == NasManager.instance.defaultConnectionId,
};

/// One app setting that scripts and AI tools may read and change.
class AppSetting {
  const AppSetting.boolean(this.description, {this.headless = true})
    : type = 'boolean',
      min = null,
      max = null,
      values = null;
  const AppSetting.integer(
    this.description,
    int this.min,
    int this.max, {
    this.headless = true,
  }) : type = 'integer',
       values = null;
  const AppSetting.choice(
    this.description,
    List<String> this.values, {
    this.headless = true,
  }) : type = 'enum',
       min = null,
       max = null;
  const AppSetting.of(this.type, this.description, {this.headless = true})
    : min = null,
      max = null,
      values = null;

  /// boolean, integer, enum, string, string-list or string-map.
  final String type;
  final String description;

  /// True when Headless itself uses the value. Otherwise only the app window
  /// that shares this data directory does.
  final bool headless;
  final int? min;
  final int? max;
  final List<String>? values;

  /// Reading and display settings are left to the app window, and accounts and
  /// NAS connections have their own commands.
  static const all = <String, AppSetting>{
    'proxy': AppSetting.of(
      'string',
      'system, direct, or an HTTP/SOCKS proxy such as 127.0.0.1:7890 or socks5h://127.0.0.1:1080.',
    ),
    'sni': AppSetting.boolean('Send SNI in TLS connections to sources.'),
    'ignoreBadCertificate': AppSetting.boolean(
      'Accept invalid TLS certificates from sources.',
    ),
    'enableDnsOverrides': AppSetting.boolean('Use dnsOverrides.'),
    'dnsOverrides': AppSetting.of(
      'string-map',
      'Host name to IP address, for example {"example.com":"1.2.3.4"}.',
    ),
    'downloadThreads': AppSetting.integer(
      'Images downloaded at once per comic.',
      1,
      16,
    ),
    'cacheSize': AppSetting.integer('Image cache limit in MB.', 1, 1048576),
    'sourceRequestInterval': AppSetting.integer(
      'Milliseconds between bulk requests to one source.',
      0,
      10000,
    ),
    'comicSourceListUrl': AppSetting.of(
      'string',
      'URL of the comic source index used to find source updates.',
    ),
    'searchSources': AppSetting.of(
      'string-list',
      'Source keys used by multi-search. An empty list means every source.',
    ),
    'multiTagSearchFuzzy': AppSetting.boolean('Fuzzy tag matching.'),
    'multiTagSearchSynonyms': AppSetting.of(
      'string',
      'Custom synonyms, one comma-separated group per line.',
    ),
    'multiTagSearchMaxQueries': AppSetting.integer(
      'Queries per tag in multi-search.',
      1,
      8,
    ),
    'multiTagSearchPages': AppSetting.integer(
      'Pages per query in multi-search.',
      1,
      3,
    ),
    'multiTagStartStrategy': AppSetting.choice(
      'Which tag multi-search queries first.',
      ['auto', 'input'],
    ),
    'language': AppSetting.choice('Language of the app and of source labels.', [
      'system',
      'zh-CN',
      'zh-TW',
      'en-US',
    ]),
    'followUpdatesFolder': AppSetting.of(
      'string',
      'Favorite folder checked for updates. Empty turns it off.',
    ),
    'newFavoriteAddTo': AppSetting.choice(
      'Where new favorites go in their folder.',
      ['start', 'end'],
    ),
    'moveFavoriteAfterRead': AppSetting.choice(
      'Move a favorite after reading it.',
      ['none', 'start', 'end'],
      headless: false,
    ),
    'autoAddLanguageFilter': AppSetting.choice(
      'Language added to searches in the app window.',
      ['none', 'chinese', 'english', 'japanese'],
      headless: false,
    ),
    'blockedWords': AppSetting.of(
      'string-list',
      'Titles and tags hidden in the app window.',
      headless: false,
    ),
    'blockedCommentWords': AppSetting.of(
      'string-list',
      'Words whose comments are hidden in the app window.',
      headless: false,
    ),
    'multiTagPreviewPages': AppSetting.integer(
      'Pages scanned per source in the multi-source preview.',
      1,
      20,
      headless: false,
    ),
    'tagFilterStartStrategy': AppSetting.choice(
      'Which tag the app window searches first when filtering.',
      ['current', 'auto', 'input'],
      headless: false,
    ),
    'tagFilterScanPages': AppSetting.integer(
      'Source pages the app window scans per filter.',
      1,
      500,
      headless: false,
    ),
    'tagFilterShowPartial': AppSetting.boolean(
      'Show partial matches after a filter scan in the app window.',
      headless: false,
    ),
    'checkUpdateOnStart': AppSetting.boolean(
      'Check for app updates when the app window starts.',
      headless: false,
    ),
  };
}

/// `nas`, `webdav` and `settings` commands that change the configuration.
class SettingsCommands {
  SettingsCommands(this.request, this.control, this.network, this.loadSource);

  final CliRequest request;
  final CliControl control;
  final Future<T> Function<T>(Future<T> future) network;
  final Future<ComicSource> Function(String key) loadSource;

  static const commands = {
    'nas get',
    'nas add',
    'nas update',
    'nas remove',
    'nas default',
    'webdav get',
    'webdav set',
    'webdav test',
    'webdav clear',
    'settings list',
    'settings get',
    'settings set',
    'settings reset',
  };

  List<String> get args => request.arguments;
  Map<String, String> get options => request.options;
  NasManager get nas => NasManager.instance;

  Future<CliResult> execute() => switch (request.command) {
    'nas get' => Future.value(CliResult(describeNas(_connection(args[0])))),
    'nas add' => _addNas(),
    'nas update' => _updateNas(),
    'nas remove' => _removeNas(),
    'nas default' => _defaultNas(),
    'webdav get' => Future.value(CliResult(_describeWebDav())),
    'webdav set' => _setWebDav(),
    'webdav test' => _testWebDav(),
    'webdav clear' => _clearWebDav(),
    'settings list' => _listSettings(),
    'settings get' => _getSetting(),
    'settings set' => _changeSetting(reset: false),
    'settings reset' => _changeSetting(reset: true),
    _ => throw const CliException(
      'invalid_arguments',
      'Unknown command.',
      exitCode: 2,
    ),
  };

  static CliException _invalid(String message) =>
      CliException('invalid_arguments', message, exitCode: 2);

  void _confirmed(String message) {
    if (!options.containsKey('yes')) {
      throw CliException(
        'confirmation_required',
        '$message Rerun with --yes.',
        exitCode: 2,
      );
    }
  }

  bool? _boolOption(String name) => switch (options[name]) {
    null => null,
    'true' => true,
    'false' => false,
    _ => throw _invalid('--$name must be true or false.'),
  };

  /// The account sent with the request, or read from a file or stdin.
  Future<Map<String, String>?> _secrets() async {
    final given = await readSecrets(request, control);
    if (given == null) return null;
    if (given.keys.every(const {'username', 'password'}.contains) &&
        given.values.every((v) => v is String && v.length <= 8192)) {
      return Map<String, String>.from(given);
    }
    throw const CliException(
      'invalid_credentials',
      'Provide username and password as strings.',
      exitCode: 2,
    );
  }

  Future<void> _reach(Future<void> Function() connect) async {
    try {
      await network(connect());
    } on CliException {
      rethrow;
    } catch (e) {
      throw CliException('connection_failed', 'Could not connect: $e');
    }
  }

  /// Addresses are arguments, which the service journals.
  static void _noAccountIn(String address) {
    if (redactUserInfo(address) != address) {
      throw _invalid(
        'Send the user name and password as secrets, not inside the address.',
      );
    }
  }

  /// A query string is where a URL carries a token.
  static void _noTokenIn(String url) {
    _noAccountIn(url);
    if (url.contains('?')) {
      throw _invalid(
        'An address with a query or token can only be set in the app window.',
      );
    }
  }

  // NAS

  NasConnection _connection(String id) =>
      nas.find(id) ??
      (throw const CliException('not_found', 'NAS connection not found.'));

  NasProtocol _protocol(String name) =>
      NasProtocol.values.where((p) => p.name == name).firstOrNull ??
      (throw _invalid('Protocol must be webdav, ftp, ftps or smb.'));

  /// `--port 0` returns to the protocol's usual port.
  int? _port(int? current) {
    if (!options.containsKey('port')) return current;
    final port = request.integer('port', 0, max: 65535);
    return port == 0 ? null : port;
  }

  Future<CliResult> _saveNas(NasConnection connection, String message) async {
    _noTokenIn(connection.host);
    final error = connection.validationError();
    if (error != null) throw _invalid(error);
    if (options.containsKey('test')) {
      await _reach(() => nas.testConnection(connection));
    }
    control.check();
    await nas.saveConnection(connection);
    if (options.containsKey('default')) {
      await nas.setDefaultConnection(connection.id);
    }
    return CliResult(describeNas(connection), message: message);
  }

  Future<CliResult> _addNas() async {
    final secrets = await _secrets();
    return _saveNas(
      NasConnection.create(
        protocol: _protocol(args[0]),
        name: args[1].trim(),
        host: args[2].trim(),
        username: secrets?['username'] ?? '',
        password: secrets?['password'] ?? '',
        port: _port(null),
        remotePath: options['path']?.trim() ?? 'Venera',
        share: options['share']?.trim() ?? '',
        domain: options['domain']?.trim() ?? '',
        smbEncryption: _boolOption('smb-encryption') ?? true,
      ),
      'NAS connection added.',
    );
  }

  Future<CliResult> _updateNas() async {
    final old = _connection(args[0]);
    final secrets = await _secrets();
    const fields = {
      'name',
      'protocol',
      'host',
      'port',
      'path',
      'share',
      'domain',
      'smb-encryption',
      'default',
    };
    if (secrets == null && !options.keys.any(fields.contains)) {
      throw _invalid('Nothing to change. See help nas update.');
    }
    final next = NasConnection(
      id: old.id,
      name: options['name']?.trim() ?? old.name,
      protocol: options.containsKey('protocol')
          ? _protocol(options['protocol']!)
          : old.protocol,
      host: options['host']?.trim() ?? old.host,
      username: secrets?['username'] ?? old.username,
      password: secrets?['password'] ?? old.password,
      port: _port(old.port),
      remotePath: options['path']?.trim() ?? old.remotePath,
      share: options['share']?.trim() ?? old.share,
      domain: options['domain']?.trim() ?? old.domain,
      smbEncryption: _boolOption('smb-encryption') ?? old.smbEncryption,
    );
    // Otherwise a client could read a saved password by pointing the
    // connection at its own server.
    if (old.password.isNotEmpty &&
        secrets?['password'] == null &&
        (next.protocol != old.protocol ||
            next.host != old.host ||
            next.effectivePort != old.effectivePort)) {
      throw const CliException(
        'credentials_required',
        'The server address changes. Send the password again.',
        exitCode: 2,
      );
    }
    return _saveNas(next, 'NAS connection updated.');
  }

  Future<CliResult> _removeNas() async {
    final connection = _connection(args[0]);
    _confirmed(
      'This forgets the connection and its password; files on the NAS stay.',
    );
    await nas.deleteConnection(connection.id);
    return CliResult({
      'id': connection.id,
      'defaultNasConnectionId': nas.defaultConnectionId,
    }, message: 'NAS connection removed.');
  }

  Future<CliResult> _defaultNas() async {
    final connection = _connection(args[0]);
    await nas.setDefaultConnection(connection.id);
    return CliResult(describeNas(connection), message: 'Default NAS set.');
  }

  // WebDAV

  static List<String>? get _webDav {
    final config = appdata.settings['webdav'];
    if (config is! List ||
        config.length != 3 ||
        config.any((v) => v is! String) ||
        (config.first as String).trim().isEmpty) {
      return null;
    }
    return List<String>.from(config);
  }

  List<String> _configuredWebDav() =>
      _webDav ??
      (throw const CliException(
        'not_configured',
        'WebDAV is not configured. See help webdav set.',
      ));

  Map<String, dynamic> _describeWebDav() {
    final config = _webDav;
    return {
      'configured': config != null,
      if (config != null) ...{
        'url': redactUserInfo(config[0]),
        'hasUsername': config[1].isNotEmpty,
        'hasPassword': config[2].isNotEmpty,
      },
      'autoSync':
          config != null && appdata.implicitData['webdavAutoSync'] == true,
      'disableSyncFields': appdata.splitField(
        appdata.settings['disableSyncFields'] as String,
      ),
    };
  }

  Future<CliResult> _setWebDav() async {
    final old = _webDav;
    final secrets = await _secrets();
    final autoSync = _boolOption('auto-sync');
    final skipped = options['disable-sync-fields'];
    if (args.isEmpty &&
        secrets == null &&
        autoSync == null &&
        skipped == null) {
      throw _invalid('Nothing to change. See help webdav set.');
    }
    final url = args.isEmpty ? old?.first : args.first.trim();
    if (url == null) throw _invalid('Give the WebDAV directory URL.');
    if (args.isNotEmpty) _noTokenIn(url);
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      throw _invalid('The WebDAV URL must start with http:// or https://.');
    }
    final moved = old != null && old[0] != url;
    if (moved && old[2].isNotEmpty && secrets?['password'] == null) {
      throw const CliException(
        'credentials_required',
        'The server address changes. Send the password again.',
        exitCode: 2,
      );
    }
    final user = secrets?['username'] ?? (moved ? '' : old?[1] ?? '');
    final password = secrets?['password'] ?? (moved ? '' : old?[2] ?? '');
    final config = [url, user, password];
    if (options.containsKey('test')) {
      await _reach(() => DataSync.checkServer(config));
    }
    control.check();
    final changed = old == null || moved || old[1] != user;
    // A new destination never starts transferring on its own.
    final enable =
        autoSync ??
        (!changed &&
            old[2] == password &&
            appdata.implicitData['webdavAutoSync'] == true);
    DataSync.instance?.configurationChanged();
    appdata.implicitData['webdavAutoSync'] = false;
    await appdata.writeImplicitData();
    if (changed) {
      appdata.settings['dataVersion'] = 0;
      appdata.settings['dataRevision'] = '';
    }
    appdata.settings['webdav'] = config;
    if (skipped != null) appdata.settings['disableSyncFields'] = skipped.trim();
    await appdata.saveData(false);
    appdata.implicitData['webdavAutoSync'] = enable;
    await appdata.writeImplicitData();
    DataSync.instance?.configurationChanged();
    return CliResult(_describeWebDav(), message: 'WebDAV saved.');
  }

  Future<CliResult> _testWebDav() async {
    final config = _configuredWebDav();
    var backups = 0;
    await _reach(() async => backups = await DataSync.checkServer(config));
    return CliResult({
      'backups': backups,
    }, message: 'WebDAV connection succeeded.');
  }

  Future<CliResult> _clearWebDav() async {
    _confirmed('This forgets the server and its password; backups on it stay.');
    DataSync.instance?.configurationChanged();
    appdata.implicitData['webdavAutoSync'] = false;
    await appdata.writeImplicitData();
    appdata.settings['webdav'] = <String>[];
    appdata.settings['dataVersion'] = 0;
    appdata.settings['dataRevision'] = '';
    await appdata.saveData(false);
    return CliResult(_describeWebDav(), message: 'WebDAV removed.');
  }

  // Settings

  AppSetting _setting(String key) =>
      AppSetting.all[key] ??
      (throw CliException(
        'not_found',
        'Unknown setting: $key. See "settings list".',
      ));

  Map<String, dynamic> _describeSetting(String key) {
    final setting = _setting(key);
    Object? value = appdata.settings[key];
    Object? fallback = appdata.settings.defaultOf(key);
    var hidden = false;
    if (value is String && (key == 'proxy' || key == 'comicSourceListUrl')) {
      // The app window may have saved an account or a token in the address.
      final shown = redactUserInfo(value).split('?').first;
      hidden = shown != value;
      value = shown;
    }
    if (setting.type == 'string-list') {
      value ??= const <String>[];
      fallback ??= const <String>[];
    }
    return {
      'key': key,
      'type': setting.type,
      'value': value,
      'default': fallback,
      'description': setting.description,
      'scope': setting.headless ? 'headless' : 'app',
      'values': ?setting.values,
      'min': ?setting.min,
      'max': ?setting.max,
      if (hidden) 'hasCredentials': true,
    };
  }

  Future<CliResult> _listSettings() async {
    final query = options['query']?.toLowerCase() ?? '';
    bool matches(Map<String, dynamic> item) =>
        query.isEmpty ||
        '${item['key']} ${item['title'] ?? ''} ${item['description'] ?? ''}'
            .toLowerCase()
            .contains(query);
    final source = options['source'];
    final items = source == null
        ? AppSetting.all.keys.map(_describeSetting)
        : (await _sourceSettings(
            source,
          )).$2.entries.map((e) => _describeSourceSetting(e.key, e.value));
    return CliResult({
      'sourceKey': ?source,
      'settings': items.where(matches).toList(),
    });
  }

  Future<CliResult> _getSetting() async {
    final key = args[0];
    final source = options['source'];
    if (source == null) return CliResult(_describeSetting(key));
    final (_, definitions) = await _sourceSettings(source);
    return CliResult(
      _describeSourceSetting(key, _sourceDefinition(definitions, key)),
    );
  }

  Object? _parse(String key, AppSetting setting, String text) {
    switch (setting.type) {
      case 'boolean':
        if (text == 'true') return true;
        if (text == 'false') return false;
        throw _invalid('$key must be true or false.');
      case 'integer':
        final number = int.tryParse(text);
        if (number == null || number < setting.min! || number > setting.max!) {
          throw _invalid(
            '$key must be between ${setting.min} and ${setting.max}.',
          );
        }
        return number;
      case 'enum':
        if (setting.values!.contains(text)) return text;
        throw _invalid('$key must be ${setting.values!.join(', ')}.');
      case 'string-list':
        final list = _json(text);
        if (list is List && list.every((e) => e is String)) {
          return List<String>.from(list);
        }
        throw _invalid('$key must be a JSON array of strings.');
      case 'string-map':
        final map = _json(text);
        if (map is Map && map.values.every((e) => e is String)) {
          return Map<String, dynamic>.from(map);
        }
        throw _invalid('$key must be a JSON object with string values.');
    }
    return text;
  }

  Object? _json(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  /// Checks that need more than the setting's type.
  Object? _checked(String key, Object? value, Map<String, String>? account) {
    if (account != null && key != 'proxy') {
      throw const CliException(
        'invalid_credentials',
        'Only the proxy setting takes an account.',
        exitCode: 2,
      );
    }
    if (key == 'proxy') {
      final proxy = (value as String).trim();
      _noAccountIn(proxy);
      if (proxy == 'system' || proxy == 'direct') {
        if (account != null) throw _invalid('$proxy takes no account.');
        return proxy;
      }
      final address = RegExp(
        r'^((?:https?|socks5h?|socks)://)?((?:\[[0-9A-Fa-f:.]+\]|[^@:/\s]+):\d{1,5}/?)$',
      ).firstMatch(proxy);
      if (address == null) {
        throw _invalid('proxy must be system, direct or host:port.');
      }
      if (account == null) return proxy;
      // The form the app's own proxy page saves.
      return '${address[1] ?? ''}${account['username'] ?? ''}:'
          '${account['password'] ?? ''}@${address[2]}';
    }
    if (key == 'comicSourceListUrl') {
      final uri = Uri.tryParse((value as String).trim());
      if (uri == null ||
          !(uri.scheme == 'http' || uri.scheme == 'https') ||
          uri.host.isEmpty) {
        throw _invalid('$key must be an http or https URL.');
      }
      _noTokenIn(value);
      return value.trim();
    }
    if (key == 'searchSources') {
      final unknown = (value as List<String>)
          .where((k) => ComicSource.find(k) == null)
          .toList();
      if (unknown.isNotEmpty) {
        throw _invalid('Sources not installed: ${unknown.join(', ')}.');
      }
    }
    if (key == 'followUpdatesFolder') {
      if (value == null || value == '') return null;
      final favorites = LocalFavoritesManager();
      if (!favorites.existsFolder(value as String)) {
        throw _invalid(
          'Favorites folder not found: $value. Existing folders: '
          '${favorites.folderNames.join(', ')}.',
        );
      }
      favorites.prepareTableForFollowUpdates(value, false);
    }
    return value;
  }

  Future<CliResult> _changeSetting({required bool reset}) async {
    final key = args[0];
    if (options['source'] != null) {
      if (!reset && await _secrets() != null) {
        throw const CliException(
          'invalid_credentials',
          'Source settings take no account. Use "sources login".',
          exitCode: 2,
        );
      }
      return _changeSourceSetting(reset: reset);
    }
    final setting = _setting(key);
    final value = reset
        ? appdata.settings.defaultOf(key)
        : _checked(key, _parse(key, setting, args[1]), await _secrets());
    control.check();
    appdata.settings[key] = value;
    if (key == 'cacheSize') CacheManager.instance?.setLimitSize(value as int);
    await appdata.saveData(false);
    return CliResult(
      _describeSetting(key),
      message: reset ? 'Setting reset.' : 'Setting saved.',
    );
  }

  // Comic source settings

  Future<(ComicSource, Map<String, Map<String, dynamic>>)> _sourceSettings(
    String key,
  ) async {
    final source = await loadSource(key);
    final definitions = source.getSettingsDynamic() ?? source.settings ?? {};
    return (
      source,
      {
        // Buttons run source code that expects the app window.
        for (final e in definitions.entries)
          if (const {'select', 'switch', 'input'}.contains(e.value['type']))
            e.key: e.value,
      },
    );
  }

  Map<String, dynamic> _sourceDefinition(
    Map<String, Map<String, dynamic>> definitions,
    String key,
  ) =>
      definitions[key] ??
      (throw CliException(
        'not_found',
        'This source has no setting named $key.',
      ));

  Map<String, dynamic> _describeSourceSetting(
    String key,
    Map<String, dynamic> definition,
  ) {
    final source = ComicSource.find(options['source']!)!;
    final saved = source.data['settings'];
    final type = definition['type'];
    final fallback = definition['default'];
    return {
      'key': key,
      'type': switch (type) {
        'select' => 'enum',
        'switch' => 'boolean',
        _ => 'string',
      },
      'title': '${definition['title'] ?? key}',
      'value': (saved is Map ? saved[key] : null) ?? fallback,
      'default': fallback,
      if (type == 'select')
        'choices': [
          for (final o in definition['options'] as List)
            {'value': o['value'], 'label': o['text'] ?? o['value']},
        ],
    };
  }

  Future<CliResult> _changeSourceSetting({required bool reset}) async {
    final key = args[0];
    final (source, definitions) = await _sourceSettings(options['source']!);
    final definition = _sourceDefinition(definitions, key);
    Object? value;
    if (!reset) {
      final text = args[1];
      switch (definition['type']) {
        case 'switch':
          if (text != 'true' && text != 'false') {
            throw _invalid('$key must be true or false.');
          }
          value = text == 'true';
        case 'select':
          final choices = [
            for (final o in definition['options'] as List) o['value'],
          ];
          value = choices.where((v) => '$v' == text).firstOrNull;
          if (value == null) {
            throw _invalid('$key must be ${choices.join(', ')}.');
          }
        default:
          final validator = definition['validator'];
          if (validator is String && !RegExp(validator).hasMatch(text)) {
            throw _invalid('$key does not match $validator.');
          }
          value = text;
      }
    }
    control.check();
    if (source.data['settings'] is! Map) {
      source.data['settings'] = <String, dynamic>{};
    }
    if (reset) {
      (source.data['settings'] as Map).remove(key);
    } else {
      (source.data['settings'] as Map)[key] = value;
    }
    await source.saveData();
    return CliResult(
      _describeSourceSetting(key, definition),
      message: reset ? 'Setting reset.' : 'Setting saved.',
    );
  }
}
