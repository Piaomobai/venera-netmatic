import 'cli.dart';

/// Machine-readable command reference for `help` and `help <command>`.
/// Descriptions are short English sentences meant for scripts and AI tools.

const commandSummaries = <String, String>{
  'help': 'List commands, or describe one command with `help <command>`.',
  'service serve': 'Run the resident worker that owns the data directory.',
  'sources list':
      'Installed sources, search options, capabilities and login state.',
  'sources status': 'Login capability and local session state of a source.',
  'sources login': 'Log in to a source.',
  'sources logout': 'Clear the session of a source.',
  'sources verify': 'Check the current session remotely.',
  'sources reauth': 'Log in again with the saved password.',
  'sources available':
      'Sources in the configured source list (--builtin: those shipped with '
      'the app), with installed and update state.',
  'sources install':
      'Install a source from the source list by key, or with --builtin from '
      'the app (--url only in the local CLI).',
  'sources update': 'Update one installed source script.',
  'sources remove':
      'Remove a source script; favorites, history and downloads are kept.',
  'explore list': 'Explore (home) pages of a source.',
  'explore get': 'Comics on one explore page.',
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
  'comic pages':
      'Page list of a chapter; downloaded chapters are read from local files.',
  'comic image':
      'One page image as base64 (or --output FILE in the local CLI), resized when large.',
  'library list': 'Local library.',
  'favorites list': 'Favorite folders, or comics in --folder.',
  'favorites add':
      'Add a comic to a local favorite folder (--folder, or the quick favorite folder).',
  'favorites remove':
      'Remove a comic from --folder, or from every folder without --folder.',
  'favorites move': 'Move a comic from --folder to --to.',
  'favorites find': 'Folders that contain a comic.',
  'favorites create-folder': 'Create a local favorite folder.',
  'favorites delete-folder': 'Delete a favorite folder and the entries in it.',
  'favorites rename-folder': 'Rename a favorite folder.',
  'history list': 'Reading history and progress.',
  'history remove': 'Remove one comic from the reading history.',
  'history clear':
      'Delete all reading history, or with --unfavorited only that of comics not in favorites. Requires --yes.',
  'library size':
      'Disk space used by the library, largest comics first; with a source key and comic ID, by chapter.',
  'library delete':
      'Delete a comic or some of its chapters from this device. Requires --yes.',
  'library import':
      'Import a CBZ, ZIP, 7Z or CB7 file, or comic folders, from this machine.',
  'library restore':
      'Add comics that are in the storage folder but missing from the library.',
  'library export':
      'Write one comic as CBZ, PDF or EPUB into exports/ in the data directory (--output: local CLI only).',
  'image-favorites list': 'Favorited images, by comic.',
  'image-favorites add':
      'Favorite one page of an online comic; --chapter picks the chapter.',
  'image-favorites remove':
      'Remove favorited images; without --page it requires --yes.',
  'downloads pause': 'Pause one queued comic; the others go on.',
  'downloads unpause': 'Let a paused comic download again.',
  'downloads move': 'Change the order of the download queue.',
  'network-favorites folders':
      'Favorite folders on the source website; --comic shows which hold it.',
  'network-favorites list': 'Comics favorited on the source website.',
  'network-favorites add': 'Favorite a comic on the source website.',
  'network-favorites remove': 'Remove a favorite on the source website.',
  'network-favorites create-folder': 'Create a folder on the source website.',
  'network-favorites delete-folder':
      'Delete a folder on the source website. Requires --yes.',
  'comments list':
      'Comments of a comic, or of a chapter with --chapter; replies with --reply-to.',
  'comments send': 'Post a comment or a reply under the logged-in account.',
  'comments like': 'Like a comment.',
  'comments unlike': 'Take back a like on a comment.',
  'comments vote': 'Vote on a comment: up, down, cancel-up or cancel-down.',
  'comic like': 'Like a comic on the source website.',
  'comic unlike': 'Take back the like of a comic.',
  'comic rate': 'Rate a comic from 0 to 10 (10 is five stars).',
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
  'nas list': 'NAS connections without passwords.',
  'nas get': 'One NAS connection without its password.',
  'nas add':
      'Add a NAS. Type is webdav, ftp, ftps or smb. Send username and password as credentials.',
  'nas update':
      'Change a NAS connection. Omitted fields and the password stay.',
  'nas remove':
      'Forget a NAS connection, keeping its files. Requires --yes.',
  'nas default': 'Use this NAS by default.',
  'nas test': 'Test a NAS connection.',
  'nas library': 'NAS library index.',
  'nas lock': 'Show who holds the NAS write lock, if anyone.',
  'nas unlock':
      'Remove a NAS write lock left by an interrupted device. Requires --yes.',
  'nas upload':
      'Upload the local library, or one comic (source key and comic ID), to a NAS.',
  'nas download': 'Download one comic from a NAS.',
  'libraries list':
      'Remote libraries (OPDS, Komga, Kavita) and their source keys, without secrets.',
  'libraries test':
      'Check a remote library and list its libraries or sections.',
  'libraries add': 'Add an OPDS, Komga or Kavita server as a source.',
  'libraries refresh':
      'Reload the library list (categories) of a remote library.',
  'libraries remove': 'Remove a remote library, keeping downloaded comics.',
  'webdav get': 'WebDAV sync configuration without the password.',
  'webdav set':
      'Configure WebDAV sync. Send username and password as credentials.',
  'webdav test': 'Connect to WebDAV and count its backups.',
  'webdav clear':
      'Forget the WebDAV server, keeping its backups. Requires --yes.',
  'settings list':
      'App settings that scripts may change, or with --source those of a comic source.',
  'settings get': 'One setting.',
  'settings set':
      'Change a setting. Lists and maps are JSON, everything else plain text.',
  'settings reset': 'Return a setting to its default.',
  'webdav up': 'Upload the app configuration backup.',
  'webdav down': 'Restore the app configuration backup.',
  'data status': 'Damaged data files that were started over.',
  'data dismiss': 'Go on without a damaged file, for example history.db.',
  'updatescript all': 'Update all source scripts.',
  'updatesubscribe': 'Check followed comics for updates.',
  'updates status':
      'Follow-update overview: new updates, never checked, due and missing sources.',
  'updates mark-read':
      'Clear the new-update mark of one comic, or of every comic in the folder.',
  'notify get': 'Task result webhook settings (the address is not shown).',
  'notify set':
      'Send task results to a webhook: generic JSON, ntfy, Telegram or Bark.',
  'notify test': 'Send a test notification to the webhook.',
  'notify clear': 'Remove the webhook.',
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
  'sources install': ['sourceKey'],
  'sources update': ['sourceKey'],
  'sources remove': ['sourceKey'],
  'explore list': ['sourceKey'],
  'explore get': ['sourceKey', 'title'],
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
  'comic pages': ['sourceKey', 'comicId'],
  'comic image': ['sourceKey', 'comicId'],
  'favorites add': ['sourceKey', 'comicId'],
  'favorites remove': ['sourceKey', 'comicId'],
  'favorites move': ['sourceKey', 'comicId'],
  'favorites find': ['sourceKey', 'comicId'],
  'favorites create-folder': ['name'],
  'favorites delete-folder': ['name'],
  'favorites rename-folder': ['name', 'newName'],
  'history remove': ['sourceKey', 'comicId'],
  'updates mark-read': ['sourceKey', 'comicId'],
  'network-favorites folders': ['sourceKey'],
  'network-favorites list': ['sourceKey'],
  'network-favorites add': ['sourceKey', 'comicId'],
  'network-favorites remove': ['sourceKey', 'comicId'],
  'network-favorites create-folder': ['sourceKey', 'name'],
  'network-favorites delete-folder': ['sourceKey', 'folderId'],
  'comments list': ['sourceKey', 'comicId'],
  'comments send': ['sourceKey', 'comicId', 'text'],
  'comments like': ['sourceKey', 'comicId', 'commentId'],
  'comments unlike': ['sourceKey', 'comicId', 'commentId'],
  'comments vote': ['sourceKey', 'comicId', 'commentId', 'vote'],
  'comic like': ['sourceKey', 'comicId'],
  'comic unlike': ['sourceKey', 'comicId'],
  'comic rate': ['sourceKey', 'comicId', 'rating'],
  'jobs get': ['jobId'],
  'downloads add': ['sourceKey', 'comicId'],
  'downloads remove': ['sourceKey', 'comicId'],
  'nas get': ['connectionId'],
  'nas add': ['type', 'name', 'host'],
  'nas update': ['connectionId'],
  'nas remove': ['connectionId'],
  'nas default': ['connectionId'],
  'webdav set': ['url'],
  'settings get': ['key'],
  'settings set': ['key', 'value'],
  'settings reset': ['key'],
  'nas test': ['connectionId'],
  'nas library': ['connectionId'],
  'nas lock': ['connectionId'],
  'nas unlock': ['connectionId'],
  'nas upload': ['connectionId', 'sourceKey', 'comicId'],
  'library size': ['sourceKey', 'comicId'],
  'library delete': ['sourceKey', 'comicId'],
  'library import': ['path'],
  'library export': ['sourceKey', 'comicId'],
  'image-favorites add': ['sourceKey', 'comicId', 'page'],
  'image-favorites remove': ['sourceKey', 'comicId'],
  'downloads pause': ['sourceKey', 'comicId'],
  'downloads unpause': ['sourceKey', 'comicId'],
  'downloads move': ['sourceKey', 'comicId', 'position'],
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
  'query': ('string', 'Text filter on titles and tags, or setting names.'),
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
  'folder': (
    'string',
    'Favorite folder: a local folder name, or a folder ID with network-favorites.',
  ),
  'comic': ('string', 'Comic ID whose folders to report.'),
  'favorite-id': (
    'string',
    'favoriteId of the item from network-favorites list, needed by some sources.',
  ),
  'sub-id': (
    'string',
    'subId from comic get; skips loading the details again.',
  ),
  'reply-to': ('string', 'Comment ID to read or write replies of.'),
  'chapters': ('json-array', 'Chapter IDs to download or delete.'),
  'keep-files': ('flag', 'Remove from the library but keep the files.'),
  'keep-records': ('flag', 'Keep favorites and reading history of the comic.'),
  'type': (
    'string',
    'auto, archive, archives (folder of archive files), folder (one comic) or folders (one comic per subfolder).',
  ),
  'no-copy': (
    'flag',
    'Read imported folders where they are instead of copying them into the library.',
  ),
  'ehviewer-db': (
    'string',
    'Exported EhViewer database; the path is then its download folder.',
  ),
  'unfavorited': ('flag', 'Keep the history of favorited comics.'),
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
  'name': ('string', 'Task or NAS connection name.'),
  'port': ('integer', 'Server port (1-65535); 0 for the usual one.'),
  'path': ('string', 'Folder on the NAS for the library (default Venera).'),
  'share': ('string', 'SMB share name.'),
  'domain': ('string', 'SMB domain.'),
  'smb-encryption': ('string', 'true or false (default true).'),
  'protocol': ('string', 'webdav, ftp, ftps or smb.'),
  'host': ('string', 'Server address. WebDAV needs http:// or https://.'),
  'default': ('flag', 'Also make this the default NAS.'),
  'test': ('flag', 'Save only if the server can be reached.'),
  'auto-sync': (
    'string',
    'true or false: sync automatically while the app window is open.',
  ),
  'disable-sync-fields': (
    'string',
    'Comma-separated settings that sync leaves alone.',
  ),
  'source': ('string', 'Comic source key, for that source\'s settings.'),
  'config': ('json-object', 'Task configuration.'),
  'schedule': ('json-object', 'Schedule: interval, daily or cron.'),
  'disabled': ('flag', 'Create the task (or save the webhook) disabled.'),
  'run-on-start': ('flag', 'Run when the scheduler starts.'),
  'credentials-file': ('string', 'Path to a JSON credentials file.'),
  'credentials-stdin': ('flag', 'Read JSON credentials from stdin.'),
  'replace': ('flag', 'Replace the logged-in account or an existing file.'),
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
  'url': ('string', 'Source script URL (local CLI only).'),
  'builtin': ('flag', 'Use the sources shipped with the app, not the list.'),
  'chapter': (
    'string',
    'Chapter ID from comic chapters. Pages and images default to the first; comments use chapter comments; image-favorites remove takes all chapters.',
  ),
  'max-width': ('integer', 'Resize the image to at most this width (64-8192).'),
  'output': (
    'string',
    'Local CLI only: file to write (library export also takes a folder; without it, exports/ in the data directory).',
  ),
  'create-folder': ('flag', 'Create the folder when it does not exist.'),
  'to': ('string', 'Target favorite folder.'),
  'only-new': ('flag', 'Only comics with a new update.'),
  'webhook': (
    'string',
    'Webhook address (http or https). One-shot CLI only; the service takes it '
        'as a secret.',
  ),
  'format': (
    'string',
    'notify: generic, ntfy, telegram or bark. library export: cbz (default), pdf or epub.',
  ),
  'chat-id': ('string', 'Telegram chat ID.'),
  'events': (
    'json-array',
    'taskFailed, taskSucceeded and/or updatesFound (default taskFailed, updatesFound).',
  ),
};

const _hidden = {'downloads step'};

Iterable<String> _options(Set<String> options, bool service) =>
    options.where((o) => !service || !localOnlyOptions.contains(o));

/// Over the service a secret travels beside the arguments, not as an option.
Map<String, dynamic> _secrets(String command, bool service) => {
  if (service && secretCommands[command] != null)
    'secrets': {
      'json': secretCommands[command],
      'how':
          'Send as the `secrets` object next to `args` (MCP: the secrets argument of venera_command).',
    },
};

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
    final options = _options(spec.$3, service).toList()..sort();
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
      ..._secrets(name, service),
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
            'options': _options(e.value.$3, service).toList()..sort(),
            ..._secrets(e.key, service),
          },
    ],
  };
}
