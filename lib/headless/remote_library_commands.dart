import 'dart:convert';

import 'package:venera_netmatic/foundation/remote_library/remote_library.dart';

import 'cli.dart';
import 'credentials.dart';

/// `libraries ...` commands: OPDS, Komga and Kavita servers added as
/// built-in comic sources. Once added, `search`, `comic get`,
/// `categories get`, `multi-search` and `downloads add` use them like any
/// other source key.
class RemoteLibraryCommands {
  RemoteLibraryCommands(this.request, this.control, this.network);

  final CliRequest request;
  final CliControl control;
  final Future<T> Function<T>(Future<T> future) network;

  static const commands = {
    'libraries list',
    'libraries test',
    'libraries add',
    'libraries refresh',
    'libraries remove',
  };

  RemoteLibraryManager get manager => RemoteLibraryManager.instance;

  List<String> get args => request.arguments;

  RemoteLibraryConnection _find(String idOrKey) {
    return manager.find(idOrKey) ??
        (throw const CliException(
          'not_found',
          'Remote library not found. Use the id or source key from `libraries list`.',
        ));
  }

  Future<CliResult> execute() async {
    switch (request.command) {
      case 'libraries list':
        return CliResult({
          'libraries': manager.connections.map((c) => c.describe()).toList(),
        });
      case 'libraries test':
        final categories = await _test(_find(args[0]));
        return CliResult({
          'categories': categories.map((c) => c.toJson()).toList(),
        }, message: 'Connection succeeded.');
      case 'libraries refresh':
        final saved = await _save(_find(args[0]));
        return CliResult(saved.describe(), message: 'Categories refreshed.');
      case 'libraries add':
        final type = RemoteLibraryType.tryParse(args[0]);
        if (type == null) {
          throw const CliException(
            'invalid_arguments',
            'Type must be opds, komga or kavita.',
            exitCode: 2,
          );
        }
        final secrets =
            request.options.containsKey('credentials-file') ||
                request.options.containsKey('credentials-stdin')
            ? _parseSecrets(await SourceCredentials.readInput(request, control))
            : const <String, String>{};
        final connection = RemoteLibraryConnection.create(
          name: args[1],
          type: type,
          url: args[2],
          username: secrets['username'] ?? '',
          password: secrets['password'] ?? '',
          apiKey: secrets['apiKey'] ?? '',
        );
        final saved = await _save(connection);
        return CliResult(
          saved.describe(),
          message: 'Added. Use sourceKey with search, comic get and downloads.',
        );
      case 'libraries remove':
        final connection = _find(args[0]);
        await manager.delete(connection.id);
        return CliResult({
          'id': connection.id,
          'sourceKey': connection.sourceKey,
        }, message: 'Removed. Downloaded comics are kept.');
    }
    throw const CliException('invalid_arguments', 'Unknown command.');
  }

  Future<List<RemoteLibraryCategory>> _test(
    RemoteLibraryConnection connection,
  ) async {
    try {
      return await network(manager.test(connection));
    } on RemoteLibraryException catch (e) {
      throw CliException(
        e.statusCode == 401 || e.statusCode == 403
            ? 'auth_failed'
            : 'network_error',
        e.message,
      );
    }
  }

  Future<RemoteLibraryConnection> _save(
    RemoteLibraryConnection connection,
  ) async {
    final error = connection.validationError();
    if (error != null) {
      throw CliException('invalid_arguments', error, exitCode: 2);
    }
    final categories = await _test(connection);
    try {
      return await manager.save(
        connection.copyWith(categories: categories),
        refresh: false,
      );
    } on RemoteLibraryException catch (e) {
      throw CliException('invalid_arguments', e.message, exitCode: 2);
    }
  }

  /// `{"apiKey": "..."}` and/or `{"username": "...", "password": "..."}`.
  static Map<String, String> _parseSecrets(List<int> bytes) {
    Object? json;
    try {
      if (bytes.length <= SourceCredentials.maxBytes) {
        json = jsonDecode(utf8.decode(bytes));
      }
    } catch (_) {}
    if (json is Map &&
        json.isNotEmpty &&
        json.keys.every(
          (k) => const {'username', 'password', 'apiKey'}.contains(k),
        ) &&
        json.values.every((v) => v is String && v.length <= 8192)) {
      return Map<String, String>.from(json);
    }
    throw const CliException(
      'invalid_credentials',
      'Provide JSON with apiKey and/or username and password.',
      exitCode: 2,
    );
  }
}
