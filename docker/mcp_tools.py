"""Model Context Protocol (MCP) tools for Venera Netmatic Headless.

Shared by the gateway's Streamable HTTP endpoint (``/mcp``) and the stdio
server (``mcp_server.py``). Each tool maps to one Headless command; results
are the command's JSON ``data``.
"""
import json

PROTOCOL_VERSIONS = ('2025-06-18', '2025-03-26', '2024-11-05')
SERVER_INFO = {'name': 'venera-netmatic', 'version': '2.7.1'}
INSTRUCTIONS = (
    'Tools for a comic library app. Search one source with venera_search, or '
    'several tags across sources with venera_multi_search. List results omit '
    'descriptions; ask for them with withDescription. Long work returns a '
    'requestId: call venera_request with it later instead of submitting again. '
    'Do not call several tools against the same source at once; the server '
    'already spaces requests per source. When a result has retryable=true, '
    'wait retryAfterMs before retrying. To look at a comic page, call '
    'venera_comic_image; it returns the picture itself.'
)

_STR = {'type': 'string'}
_INT = {'type': 'integer', 'minimum': 1}
_ARR = {'type': 'array', 'items': {'type': 'string'}}
_BOOL = {'type': 'boolean'}
_SCAN = {
    'filter': {**_ARR, 'description': 'Extra tags to keep; prefix - to exclude.'},
    'scanPages': {**_INT, 'maximum': 100,
                  'description': 'With filter: read up to N source pages.'},
    'limit': {**_INT, 'maximum': 1000},
    'start': {'type': 'string', 'enum': ['auto', 'input', 'current'],
              'description': 'With filter: which tag to search online first.'},
    'scanBudget': {**_INT, 'maximum': 3600,
                   'description': 'With filter: seconds before returning partial results.'},
    'withDescription': {**_BOOL, 'description': 'Include descriptions.'},
}


def _tool(name, description, properties, required=(), read_only=True):
    return {
        'name': name,
        'description': description,
        'inputSchema': {'type': 'object', 'properties': properties,
                        'required': list(required), 'additionalProperties': False},
        'annotations': {'readOnlyHint': read_only, 'openWorldHint': True},
    }


TOOLS = [
    _tool('venera_sources', 'List installed comic sources, their search options '
          'and login state. Set available to list the configured source list '
          'with installed and update state instead.',
          {'available': {**_BOOL, 'description': 'List installable sources.'},
           'query': _STR}),
    _tool('venera_source_manage', 'Install a source from the configured '
          'source list, update one installed source, or remove one.',
          {'action': {'type': 'string', 'enum': ['install', 'update', 'remove']},
           'sourceKey': _STR},
          ['action', 'sourceKey'], read_only=False),
    _tool('venera_explore', 'Explore (home) pages of a source. Without title, '
          'list the pages.',
          {'sourceKey': _STR, 'title': _STR, 'page': _INT, 'cursor': _STR,
           'withDescription': _BOOL},
          ['sourceKey']),
    _tool('venera_search', 'Search one comic source. Use page or cursor from the '
          'previous result to continue.',
          {'sourceKey': _STR, 'query': _STR, 'page': _INT, 'cursor': _STR,
           'options': {**_ARR, 'description': 'Source option values in order.'},
           **_SCAN},
          ['sourceKey', 'query']),
    _tool('venera_multi_search', 'Search several tags across sources with '
          'synonyms; results are checked locally. Page a finished search with '
          'searchId, or continue one with resume.',
          {'tags': {**_ARR, 'description': 'Tags; prefix - to exclude.'},
           'sources': _ARR, 'maxQueries': {**_INT, 'maximum': 8},
           'pages': {**_INT, 'maximum': 3},
           'start': {'type': 'string', 'enum': ['auto', 'input']},
           'partial': _BOOL, 'offset': {'type': 'integer', 'minimum': 0},
           'limit': {**_INT, 'maximum': 1000}, 'searchId': _STR, 'resume': _STR,
           'scanBudget': {**_INT, 'maximum': 3600}, 'withDescription': _BOOL}),
    _tool('venera_ranking', 'Ranking of a source. Without option, list the '
          'ranking periods.',
          {'sourceKey': _STR, 'option': _STR, 'page': _INT, 'cursor': _STR,
           'withDescription': _BOOL},
          ['sourceKey']),
    _tool('venera_categories', 'Category and tag catalog of a source.',
          {'sourceKey': _STR, 'query': _STR,
           'offset': {'type': 'integer', 'minimum': 0}, 'limit': _INT},
          ['sourceKey']),
    _tool('venera_category_comics', 'Comics in one category.',
          {'sourceKey': _STR, 'category': _STR, 'param': _STR, 'options': _ARR,
           'page': _INT, **_SCAN},
          ['sourceKey', 'category']),
    _tool('venera_tag_search', 'Comics for a tag of a comic detail, following '
          'the source rule for that tag group.',
          {'sourceKey': _STR, 'namespace': _STR, 'tag': _STR, 'page': _INT,
           'cursor': _STR, 'options': _ARR, **_SCAN},
          ['sourceKey', 'namespace', 'tag']),
    _tool('venera_comic', 'Comic details; set chapters to get the chapter list '
          'instead.',
          {'sourceKey': _STR, 'comicId': _STR, 'chapters': _BOOL,
           'withDescription': _BOOL},
          ['sourceKey', 'comicId']),
    _tool('venera_comic_pages', 'Page list of one chapter. Downloaded chapters '
          'are read locally. Omit chapter for the first chapter.',
          {'sourceKey': _STR, 'comicId': _STR,
           'chapter': {**_STR, 'description': 'Chapter ID from venera_comic chapters.'}},
          ['sourceKey', 'comicId']),
    _tool('venera_comic_image', 'Return one comic page as an image so you can '
          'look at it. Large pages are resized; set maxWidth for smaller images.',
          {'sourceKey': _STR, 'comicId': _STR, 'chapter': _STR,
           'page': {**_INT, 'description': 'Page number from 1.'},
           'maxWidth': {**_INT, 'minimum': 64, 'maximum': 8192}},
          ['sourceKey', 'comicId']),
    _tool('venera_library', 'Local library, favorites or reading history.',
          {'kind': {'type': 'string', 'enum': ['library', 'favorites', 'history']},
           'folder': {**_STR, 'description': 'Favorite folder.'},
           'query': _STR, 'offset': {'type': 'integer', 'minimum': 0},
           'limit': _INT},
          ['kind']),
    _tool('venera_updates', 'Follow-update overview of the subscription '
          'folder: comics with new chapters, never checked, due, or whose source '
          'is missing.',
          {'folder': _STR, 'onlyNew': _BOOL, 'query': _STR,
           'offset': {'type': 'integer', 'minimum': 0}, 'limit': _INT}),
    _tool('venera_favorite', 'Add a comic to a local favorite folder, remove '
          'it (from folder, or from every folder), or move it from folder to to.',
          {'action': {'type': 'string', 'enum': ['add', 'remove', 'move']},
           'sourceKey': _STR, 'comicId': _STR, 'folder': _STR, 'to': _STR,
           'createFolder': {**_BOOL, 'description': 'With add: create the folder.'}},
          ['action', 'sourceKey', 'comicId'], read_only=False),
    _tool('venera_favorite_folder', 'Create, delete or rename a local '
          'favorite folder. Deleting removes the entries in it.',
          {'action': {'type': 'string', 'enum': ['create', 'delete', 'rename']},
           'name': _STR, 'newName': _STR},
          ['action', 'name'], read_only=False),
    _tool('venera_download', 'Add a comic to the download queue. Start the '
          'queue with venera_downloads action=start.',
          {'sourceKey': _STR, 'comicId': _STR, 'chapters': _ARR},
          ['sourceKey', 'comicId'], read_only=False),
    _tool('venera_downloads', 'Download queue and managed download session.',
          {'action': {'type': 'string',
                      'enum': ['list', 'status', 'start', 'stop', 'resume']}},
          ['action'], read_only=False),
    _tool('venera_request', 'Read a submitted request by requestId, or cancel it.',
          {'requestId': _STR, 'cancel': _BOOL}, ['requestId']),
    _tool('venera_command', 'Run any Headless command as an argument array, '
          'for example ["scheduler","list"]. Use help to list commands.',
          {'args': _ARR}, ['args'], read_only=False),
]

_WRITE_TOOLS = {t['name'] for t in TOOLS if not t['annotations']['readOnlyHint']}


def visible_tools(read_only):
    return [t for t in TOOLS if not (read_only and t['name'] in _WRITE_TOOLS)]


class ToolError(Exception):
    pass


def _opt(args, name, value):
    if value is None or value is False:
        return
    if value is True:
        args.append('--' + name)
    elif isinstance(value, list):
        args += ['--' + name, json.dumps(value, ensure_ascii=False)]
    else:
        args += ['--' + name, str(value)]


def _scan_options(args, p):
    for key, name in (('filter', 'filter'), ('scanPages', 'scan-pages'),
                      ('limit', 'limit'), ('start', 'start'),
                      ('scanBudget', 'scan-budget'),
                      ('withDescription', 'with-description')):
        _opt(args, name, p.get(key))


def build_args(name, p):
    """Translate a tool call into Headless command arguments."""
    if not isinstance(p, dict):
        raise ToolError('Arguments must be an object')
    known = {t['name']: t for t in TOOLS}.get(name)
    if known is None:
        raise ToolError(f'Unknown tool: {name}')
    schema = known['inputSchema']
    missing = [k for k in schema['required'] if p.get(k) in (None, '', [])]
    extra = set(p) - set(schema['properties'])
    if missing or extra:
        raise ToolError('Missing: ' + ', '.join(missing) if missing
                        else 'Unknown arguments: ' + ', '.join(sorted(extra)))
    if name == 'venera_sources':
        if p.get('available'):
            args = ['sources', 'available']
            _opt(args, 'query', p.get('query'))
            return args
        if p.get('query'):
            raise ToolError('query applies with available')
        return ['sources', 'list']
    if name == 'venera_source_manage':
        if p['action'] not in ('install', 'update', 'remove'):
            raise ToolError('action must be install, update or remove')
        return ['sources', p['action'], '--', p['sourceKey']]
    if name == 'venera_explore':
        if not p.get('title'):
            if any(p.get(k) for k in ('page', 'cursor', 'withDescription')):
                raise ToolError('page, cursor and withDescription need title')
            return ['explore', 'list', p['sourceKey']]
        args = ['explore', 'get']
        _opt(args, 'page', p.get('page'))
        _opt(args, 'cursor', p.get('cursor'))
        _opt(args, 'with-description', p.get('withDescription'))
        return args + [p['sourceKey'], '--', p['title']]
    if name == 'venera_comic_pages':
        args = ['comic', 'pages']
        _opt(args, 'chapter', p.get('chapter'))
        return args + [p['sourceKey'], '--', p['comicId']]
    if name == 'venera_comic_image':
        args = ['comic', 'image']
        _opt(args, 'chapter', p.get('chapter'))
        _opt(args, 'page', p.get('page'))
        _opt(args, 'max-width', p.get('maxWidth'))
        return args + [p['sourceKey'], '--', p['comicId']]
    if name == 'venera_updates':
        args = ['updates', 'status']
        for key, flag in (('folder', 'folder'), ('onlyNew', 'only-new'),
                          ('query', 'query'), ('offset', 'offset'),
                          ('limit', 'limit')):
            _opt(args, flag, p.get(key))
        return args
    if name == 'venera_favorite':
        action = p['action']
        if action == 'add':
            if p.get('to'):
                raise ToolError('to applies with move')
            args = ['favorites', 'add']
            _opt(args, 'folder', p.get('folder'))
            _opt(args, 'create-folder', p.get('createFolder'))
        elif action == 'remove':
            if p.get('to') or p.get('createFolder'):
                raise ToolError('remove takes only folder')
            args = ['favorites', 'remove']
            _opt(args, 'folder', p.get('folder'))
        elif action == 'move':
            if not p.get('folder') or not p.get('to'):
                raise ToolError('move needs folder and to')
            if p.get('createFolder'):
                raise ToolError('createFolder applies with add')
            args = ['favorites', 'move', '--folder', p['folder'], '--to', p['to']]
        else:
            raise ToolError('action must be add, remove or move')
        return args + [p['sourceKey'], '--', p['comicId']]
    if name == 'venera_favorite_folder':
        action = p['action']
        if action == 'rename':
            if not p.get('newName'):
                raise ToolError('rename needs newName')
            return ['favorites', 'rename-folder', '--', p['name'], p['newName']]
        if p.get('newName'):
            raise ToolError('newName applies with rename')
        if action == 'create':
            return ['favorites', 'create-folder', '--', p['name']]
        if action == 'delete':
            return ['favorites', 'delete-folder', '--', p['name']]
        raise ToolError('action must be create, delete or rename')
    if name == 'venera_search':
        args = ['search']
        _opt(args, 'page', p.get('page'))
        _opt(args, 'cursor', p.get('cursor'))
        _opt(args, 'options', p.get('options'))
        _scan_options(args, p)
        return args + [p['sourceKey'], '--', p['query']]
    if name == 'venera_multi_search':
        args = ['multi-search']
        for key, flag in (('sources', 'sources'), ('maxQueries', 'max-queries'),
                          ('pages', 'pages'), ('start', 'start'),
                          ('partial', 'partial'), ('offset', 'offset'),
                          ('limit', 'limit'), ('searchId', 'search-id'),
                          ('resume', 'resume'), ('scanBudget', 'scan-budget'),
                          ('withDescription', 'with-description')):
            _opt(args, flag, p.get(key))
        tags = p.get('tags') or []
        if not tags and not (p.get('searchId') or p.get('resume')):
            raise ToolError('Provide tags, searchId or resume')
        return args + (['--', *tags] if tags else [])
    if name == 'venera_ranking':
        if not p.get('option'):
            return ['ranking', 'options', p['sourceKey']]
        args = ['ranking', 'get']
        _opt(args, 'page', p.get('page'))
        _opt(args, 'cursor', p.get('cursor'))
        _opt(args, 'with-description', p.get('withDescription'))
        return args + [p['sourceKey'], '--', p['option']]
    if name == 'venera_categories':
        args = ['categories', 'list']
        for key in ('query', 'offset', 'limit'):
            _opt(args, key, p.get(key))
        return args + [p['sourceKey']]
    if name == 'venera_category_comics':
        args = ['categories', 'get']
        _opt(args, 'param', p.get('param'))
        _opt(args, 'options', p.get('options'))
        _opt(args, 'page', p.get('page'))
        _scan_options(args, p)
        return args + [p['sourceKey'], '--', p['category']]
    if name == 'venera_tag_search':
        args = ['tags', 'search']
        for key in ('page', 'cursor', 'options'):
            _opt(args, key, p.get(key))
        _scan_options(args, p)
        return args + [p['sourceKey'], '--', p['namespace'], p['tag']]
    if name == 'venera_comic':
        if p.get('chapters'):
            return ['comic', 'chapters', p['sourceKey'], '--', p['comicId']]
        args = ['comic', 'get']
        _opt(args, 'with-description', p.get('withDescription'))
        return args + [p['sourceKey'], '--', p['comicId']]
    if name == 'venera_library':
        command = {'library': ['library', 'list'], 'favorites': ['favorites', 'list'],
                   'history': ['history', 'list']}.get(p['kind'])
        if command is None:
            raise ToolError('kind must be library, favorites or history')
        args = list(command)
        if p['kind'] == 'favorites':
            _opt(args, 'folder', p.get('folder'))
        for key in ('query', 'offset', 'limit'):
            _opt(args, key, p.get(key))
        return args
    if name == 'venera_download':
        args = ['downloads', 'add', '--enqueue-only']
        _opt(args, 'chapters', p.get('chapters'))
        return args + [p['sourceKey'], '--', p['comicId']]
    if name == 'venera_downloads':
        if p['action'] not in ('list', 'status', 'start', 'stop', 'resume'):
            raise ToolError('Unknown downloads action')
        return ['downloads', p['action']]
    if name == 'venera_command':
        args = p['args']
        if not all(isinstance(a, str) for a in args):
            raise ToolError('args must be strings')
        return list(args)
    raise ToolError(f'Unknown tool: {name}')


def _text(value):
    return json.dumps(value, ensure_ascii=False, separators=(',', ':'))


def tool_result(item):
    """Convert a request record into an MCP tool result."""
    state = item.get('state')
    if state in ('queued', 'running'):
        return {'content': [{'type': 'text', 'text': _text({
            'requestId': item.get('id'), 'state': state,
            'progress': item.get('progress'),
            'next': 'Call venera_request with this requestId later.'})}],
            'isError': False}
    result = item.get('result') or {}
    if item.get('resultExpired'):
        return {'content': [{'type': 'text', 'text': _text({
            'requestId': item.get('id'), 'state': state,
            'resultExpired': True})}], 'isError': state != 'completed'}
    if result.get('status') == 'error' or state not in ('completed',):
        payload = {k: result.get(k) for k in ('code', 'message', 'retryable',
                                              'retryAfterMs') if k in result}
        payload['state'] = state
        payload['requestId'] = item.get('id')
        return {'content': [{'type': 'text', 'text': _text(payload)}], 'isError': True}
    data = result.get('data')
    image = data.get('image') if isinstance(data, dict) else None
    if (isinstance(image, dict) and isinstance(image.get('base64'), str)
            and isinstance(image.get('mimeType'), str)):
        # Return the page as MCP image content so the model can see it.
        info = {k: v for k, v in data.items() if k != 'image'}
        return {'content': [
            {'type': 'image', 'data': image['base64'], 'mimeType': image['mimeType']},
            {'type': 'text', 'text': _text(info)},
        ], 'isError': False}
    return {'content': [{'type': 'text', 'text': _text(data)}],
            'isError': False}


def handle(message, run_tool, read_only=False):
    """Handle one JSON-RPC message. Returns a response dict, or None for
    notifications. ``run_tool(name, args_list) -> request record``."""
    if not isinstance(message, dict) or message.get('jsonrpc') != '2.0':
        return _error(None, -32600, 'Invalid request')
    method = message.get('method')
    msg_id = message.get('id')
    if msg_id is None:
        return None  # notification, e.g. notifications/initialized
    params = message.get('params') or {}
    if method == 'initialize':
        requested = params.get('protocolVersion')
        version = requested if requested in PROTOCOL_VERSIONS else PROTOCOL_VERSIONS[0]
        return _ok(msg_id, {'protocolVersion': version,
                            'capabilities': {'tools': {'listChanged': False}},
                            'serverInfo': SERVER_INFO,
                            'instructions': INSTRUCTIONS})
    if method == 'ping':
        return _ok(msg_id, {})
    if method == 'tools/list':
        return _ok(msg_id, {'tools': visible_tools(read_only)})
    if method == 'tools/call':
        name = params.get('name')
        arguments = params.get('arguments') or {}
        if read_only and name in _WRITE_TOOLS and name != 'venera_command':
            return _ok(msg_id, {'content': [{'type': 'text', 'text': _text({
                'code': 'read_only', 'message': 'This token is read-only.'})}],
                'isError': True})
        try:
            if name == 'venera_request':
                if not isinstance(arguments, dict) or not arguments.get('requestId'):
                    raise ToolError('Missing: requestId')
                item = run_tool('__request__', [arguments['requestId'],
                                                bool(arguments.get('cancel'))])
            else:
                item = run_tool(name, build_args(name, arguments))
        except ToolError as error:
            return _error(msg_id, -32602, str(error))
        return _ok(msg_id, tool_result(item))
    return _error(msg_id, -32601, f'Method not found: {method}')


def _ok(msg_id, result):
    return {'jsonrpc': '2.0', 'id': msg_id, 'result': result}


def _error(msg_id, code, message):
    return {'jsonrpc': '2.0', 'id': msg_id, 'error': {'code': code, 'message': message}}
