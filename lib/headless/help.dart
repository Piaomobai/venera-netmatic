import 'cli.dart';

/// Machine-readable command reference for `help` and `help <command>`.
/// Descriptions are short English sentences meant for scripts and AI tools.

const commandSummaries = <String, String>{
  'help': 'List commands, or describe one command with `help <command>`.',
  'service serve': 'Run the resident worker that owns the data directory.',
  'sources list':
      'Installed sources, search options, capabilities and login state.',
  'sources status': 'Login capability and local session state of a source.',
  'sources login': 'Log in to a source with a credentials file or stdin.',
  'sources logout': 'Clear the session of a source.',
  'sources verify': 'Check the current session remotely.',
  'sources reauth': 'Log in again with the saved password.',
  'search': 'Search one source. Add --filter to filter results by tags.',
  'multi-search':
      'Fuzzy multi-tag search across sources with synonyms and local checks.',
  'ranking options': 'Ranking periods of a source.',
  'ranking get': 'Read a ranking page.',
  'categories list': 'Category and tag catalog of a source.',
  'categories options': 'Filter values of a category.',
  'categories get': 'Comics in a category. Add --filter to filter by tags.',
  'tags resolve':
      'Resolve a detail tag to the source search or category target.',
  'tags search': 'Comics for a tag, following the source click rule.',
  'comic get': 'Comic details. Descriptions only with --with-description.',
  'comic chapters': 'Chapter list of a comic.',
  'library list': 'Local library.',
  'favorites list': 'Favorite folders, or comics in --folder.',
  'history list': 'Reading history and progress.',
  'jobs list': 'CLI job records.',
  'jobs get': 'One job record.',
  'downloads list': 'Saved download queue.',
  'downloads add': 'Add a comic to the download queue.',
  'downloads run': 'Run the saved download queue.',
  'downloads remove': 'Remove a stopped queue item, keeping downloaded files.',
  'downloads start': 'Start the managed download session (worker only).',
  'downloads status': 'Managed download session state.',
  'downloads stop': 'Pause the managed download session.',
  'downloads resume': 'Resume the managed download session.',
  'nas list': 'NAS connections without credentials.',
  'nas test': 'Test a NAS connection.',
  'nas library': 'NAS library index.',
  'nas lock': 'Show who holds the NAS write lock, if anyone.',
  'nas unlock':
      'Remove a NAS write lock left by an interrupted device. Requires --yes.',
  'nas upload': 'Upload the local library to a NAS.',
  'nas download': 'Download one comic from a NAS.',
  'libraries list':
      'Remote libraries (OPDS, Komga, Kavita) and their source keys, without secrets.',
  'libraries test': 'Check a remote library and list its libraries or sections.',
  'libraries add':
      'Add an OPDS, Komga or Kavita server as a source (secrets as JSON on stdin or a file).',
  'libraries refresh': 'Reload the library list (categories) of a remote library.',
  'libraries remove': 'Remove a remote library, keeping downloaded comics.',
  'webdav up': 'Upload the app configuration backup.',
  'webdav down': 'Restore the app configuration backup.',
  'data status': 'Damaged data files that were started over.',
  'data dismiss': 'Go on without a damaged file, for example history.db.',
  'updatescript all': 'Update all source scripts.',
  'updatesubscribe': 'Check followed comics for updates.',
  'scheduler list': 'Scheduled tasks.',
  'scheduler types': 'Task types and default configuration.',
  'scheduler run': 'Run one task now.',
  'scheduler rundue': 'Run due tasks once.',
  'scheduler serve': 'Run the scheduler loop (one-shot CLI only).',
  'scheduler history': 'Runs of a task.',
  'scheduler create': 'Create a task.',
  'scheduler update': 'Update a task.',
  'scheduler enable': 'Enable a task.',
  'scheduler disable': 'Disable a task.',
  'scheduler delete': 'Delete a task.',
};

const commandArguments = <String, List<String>>{
  'help': ['command'],
  'sources status': ['sourceKey'],
  'sources login': ['sourceKey'],
  'sources logout': ['sourceKey'],
  'sources verify': ['sourceKey'],
  'sources reauth': ['sourceKey'],
  'search': ['sourceKey', 'query'],
  'multi-search': ['tag'],
  'ranking options': ['sourceKey'],
  'ranking get': ['sourceKey', 'option'],
  'categories list': ['sourceKey'],
  'categories options': ['sourceKey', 'category'],
  'categories get': ['sourceKey', 'category'],
  'tags resolve': ['sourceKey', 'namespace', 'tag'],
  'tags search': ['sourceKey', 'namespace', 'tag'],
  'comic get': ['sourceKey', 'comicId'],
  'comic chapters': ['sourceKey', 'comicId'],
  'jobs get': ['jobId'],
  'downloads add': ['sourceKey', 'comicId'],
  'downloads remove': ['sourceKey', 'comicId'],
  'nas test': ['connectionId'],
  'nas library': ['connectionId'],
  'nas lock': ['connectionId'],
  'nas unlock': ['connectionId'],
  'nas upload': ['connectionId'],
  'nas download': ['connectionId', 'sourceKey', 'comicId'],
  'libraries test': ['libraryId'],
  'libraries add': ['type', 'name', 'url'],
  'libraries refresh': ['libraryId'],
  'libraries remove': ['libraryId'],
  'updatesubscribe': ['comicId', 'sourceKey'],
  'scheduler run': ['taskId'],
  'scheduler history': ['taskId'],
  'scheduler create': ['type'],
  'scheduler update': ['taskId'],
  'scheduler enable': ['taskId'],
  'scheduler disable': ['taskId'],
  'scheduler delete': ['taskId'],
};

/// (type, description). Types: integer, string, json-array, json-object, flag.
const optionHelp = <String, (String, String)>{
  'page': ('integer', 'Page number, from 1.'),
  'cursor': ('string', 'Cursor from the previous nextCursor.'),
  'options': ('json-array', 'Source option values in source order.'),
  'filter': (
    'json-array',
    'Extra tags to keep (prefix - to exclude), checked locally with synonyms.',
  ),
  'scan-pages': (
    'integer',
    'With --filter: read up to N source pages (1-100). Resume with filter.nextPage and filter.nextOffset, or just filter.nextCursor.',
  ),
  'start': (
    'string',
    'auto|input (multi-search) or auto|input|current (with --filter): which tag to search online first.',
  ),
  'limit': ('integer', 'Maximum items to return or collect (1-1000).'),
  'yes': (
    'flag',
    'Confirm a destructive step after checking that no other device is writing.',
  ),
  'offset': (
    'integer',
    'Items to skip. With a paged --filter scan, use filter.nextOffset within the returned nextPage.',
  ),
  'query': ('string', 'Text filter on titles and tags.'),
  'with-description': ('flag', 'Include the description field.'),
  'sources': ('json-array', 'Source keys to search.'),
  'max-queries': ('integer', 'Queries per primary tag (1-8).'),
  'pages': ('integer', 'Pages per query (1-3).'),
  'no-fuzzy': ('flag', 'Disable fuzzy tag matching.'),
  'synonyms': (
    'json-array',
    'Extra synonym groups, one comma list per string.',
  ),
  'partial': ('flag', 'Also return comics matching only some tags.'),
  'request-interval': (
    'integer',
    'Minimum milliseconds between requests to one source (0-10000); can only slow down the app setting.',
  ),
  'search-id': (
    'string',
    'Page a cached multi-search result without new requests.',
  ),
  'resume': (
    'string',
    'Continue a cached multi-search: finish an incomplete run, or read more pages.',
  ),
  'scan-budget': (
    'integer',
    'Seconds a scan may run before returning partial results (1-3600, default 240).',
  ),
  'param': ('string', 'Category parameter from categories list.'),
  'folder': ('string', 'Favorite folder name.'),
  'chapters': ('json-array', 'Chapter IDs to download.'),
  'nas': ('string', 'NAS connection ID to upload to after downloading.'),
  'enqueue-only': ('flag', 'Only save the queue item; run it later.'),
  'max-attempts': ('integer', 'Attempts per comic (1-20).'),
  'retry-delay': ('integer', 'Seconds before the first retry (1-3600).'),
  'idle-timeout': (
    'integer',
    'Seconds without progress before retrying (1-3600).',
  ),
  'max-runtime': ('integer', 'Session limit in seconds, 0 for none.'),
  'max-tasks': ('integer', 'Due tasks to run.'),
  'name': ('string', 'Task name.'),
  'config': ('json-object', 'Task configuration.'),
  'schedule': ('json-object', 'Schedule: interval, daily or cron.'),
  'disabled': ('flag', 'Create the task disabled.'),
  'run-on-start': ('flag', 'Run when the scheduler starts.'),
  'credentials-file': ('string', 'Path to a JSON credentials file.'),
  'credentials-stdin': ('flag', 'Read JSON credentials from stdin.'),
  'replace': ('flag', 'Replace the logged-in account.'),
  'socket': ('string', 'Absolute Unix socket path, or tcp://127.0.0.1:PORT.'),
  'ipc-token-file': (
    'string',
    'Shared secret file for TCP IPC (created when missing).',
  ),
  'opds-listen': (
    'string',
    'Serve an OPDS catalog on PORT or HOST:PORT (env VENERA_OPDS_LISTEN).',
  ),
  'opds-credentials-file': (
    'string',
    'JSON {"username","password"} for OPDS Basic auth (env VENERA_OPDS_CREDENTIALS_FILE).',
  ),
  'timeout': ('integer', 'Execution limit in seconds.'),
  'queue-timeout': ('integer', 'Queue limit in seconds (service only).'),
};

const _hidden = {'downloads step'};

/// `help` without arguments lists commands; `help <command>` describes one.
Map<String, dynamic> helpData(
  CliRequest request, {
  required bool service,
  Map<String, dynamic> extra = const {},
}) {
  final hiddenHere = {
    ..._hidden,
    if (service) ...{'service serve', 'scheduler serve'},
  };
  if (request.arguments.isNotEmpty) {
    final name = request.arguments.join(' ');
    final spec = CliRequest.specs[name];
    if (spec == null || hiddenHere.contains(name)) {
      throw CliException(
        'not_found',
        'Unknown command: $name. Run help for the list.',
        exitCode: 2,
      );
    }
    final options = (spec.$3.toList()..sort());
    return {
      'command': name,
      'description': commandSummaries[name] ?? '',
      'arguments': {
        'min': spec.$1,
        'max': spec.$2,
        'names': commandArguments[name] ?? const <String>[],
      },
      'options': [
        for (final o in options)
          {
            'name': '--$o',
            'type': optionHelp[o]?.$1 ?? 'string',
            'description': optionHelp[o]?.$2 ?? '',
          },
      ],
      'globalOptions': [
        for (final o in ['timeout', if (service) 'queue-timeout'])
          {
            'name': '--$o',
            'type': optionHelp[o]!.$1,
            'description': optionHelp[o]!.$2,
          },
      ],
    };
  }
  return {
    ...extra,
    'commands': [
      for (final e in CliRequest.specs.entries)
        if (!hiddenHere.contains(e.key))
          {
            'command': e.key,
            'description': commandSummaries[e.key] ?? '',
            'minArguments': e.value.$1,
            'maxArguments': e.value.$2,
            'options': (e.value.$3.toList()..sort()),
          },
    ],
  };
}
