#!/usr/bin/env python3
"""Gateway features for AI clients: profiles, waiting, idempotency, MCP and
loopback TCP workers. Uses a fake worker; run with python3 -m unittest."""
from contextlib import contextmanager
import io
import json
import os
import re
from pathlib import Path
import re
import select
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.parse
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'docker'))
import ai_filter  # noqa: E402
import mcp_tools  # noqa: E402

COMICS = [
    {'id': 'a', 'title': 'Plain book', 'tags': ['Adventure'], 'cover': 'http://x/a',
     'sourceKey': 'src'},
    {'id': 'b', 'title': 'Other book', 'tags': ['HiddenTag', 'Adventure'],
     'cover': 'http://x/b', 'sourceKey': 'src'},
    {'id': 'c', 'title': 'Title with SecretWord', 'tags': [], 'cover': 'http://x/c',
     'sourceKey': 'src'},
]


class State:
    def __init__(self):
        self.requests = {}
        self.keys = {}
        self.submitted = []
        self.secrets = []
        self.token = None
        self.logins = []
        self.logged_in = set()

    def source_auth(self, message):
        """One account request record: (state, result). The password and
        cookie value 'right' are the ones the fake source accepts."""
        key = message['sourceKey']
        methods = {'src': ['password'], 'cookie': ['cookies'], 'web': ['webview'],
                   'none': []}.get(key)
        if methods is None:
            return 'failed', {'status': 'error', 'code': 'not_found',
                              'message': 'Comic source not found.'}
        if message['action'] == 'login':
            credentials = message['credentials']
            self.logins.append((key, credentials, message.get('replace', False)))
            values = credentials.get('cookies') or [credentials.get('password')]
            if set(values) != {'right'}:
                self.logged_in.discard(key)
                return 'failed', {'status': 'error', 'code': 'authentication_failed',
                                  'message': 'Authentication failed.'}
            self.logged_in.add(key)
        return 'completed', {'status': 'success', 'data': {
            'sourceKey': key, 'name': '<Source> ' + key, 'methods': methods,
            'loggedIn': key in self.logged_in,
            'state': 'authenticated' if key in self.logged_in else 'logged_out',
            'cookieFields': ['ipb_member_id', 'igneous'] if key == 'cookie' else []}}

    def result_for(self, args):
        command = ' '.join(a for a in args[:2] if not a.startswith('--'))
        if args[-1] == 'surrogate':
            command, data = 'search', {'title': 'cut \ud83d'}
        elif args[0] == 'search':
            command = 'search'
            data = {'items': json.loads(json.dumps(COMICS)), 'page': 1,
                    'filter': {'terms': ['HiddenTag'], 'partial': []}}
        elif args[:2] == ['comic', 'get']:
            data = {'comicId': 'b', 'sourceKey': 'src', 'title': 'Other book',
                    'description': 'About SecretWord', 'tags': {'Tags': ['HiddenTag']}}
        elif args == ['help']:
            command = 'help'
            data = {'commands': [{'command': 'nas list'}, {'command': 'libraries add'}]}
        elif args == ['help', 'libraries', 'add']:
            command = 'help'
            data = {'command': 'libraries add', 'secrets': {'json': '{}'}}
        elif args[:2] == ['categories', 'list']:
            data = {'items': [{'name': 'HiddenTag'}, {'name': 'Visible'}]}
        else:
            data = {'ok': True}
        return command, {'status': 'success', 'message': 'Completed.', 'data': data}


STATE = State()


class Worker(socketserver.StreamRequestHandler):
    def handle(self):
        message = json.loads(self.rfile.readline())
        if STATE.token is not None and message.pop('auth', None) != STATE.token:
            response = {'ok': False, 'code': 'unauthorized'}
        elif message['op'] == 'health':
            response = {'ok': True}
        elif message['op'] == 'submit':
            args = message['args']
            key = message.get('idempotencyKey')
            if 'secrets' in message:
                STATE.secrets.append(message['secrets'])
            if key and key in STATE.keys:
                request_id = STATE.keys[key]
            else:
                STATE.submitted.append(args)
                request_id = f'r{len(STATE.requests) + 1}'
                command, result = STATE.result_for(args)
                slow = args[-1] == 'slow'
                STATE.requests[request_id] = {
                    'id': request_id, 'command': command,
                    'ready_at': time.monotonic() + (0.6 if slow else 0.1),
                    'result': result}
                if key:
                    STATE.keys[key] = request_id
            response = {'ok': True, 'data': {'id': request_id, 'state': 'queued'}}
        elif message['op'] == 'source_auth':
            request_id = f'r{len(STATE.requests) + 1}'
            state, result = STATE.source_auth(message)
            STATE.requests[request_id] = {
                'id': request_id, 'command': 'sources ' + message['action'],
                'ready_at': time.monotonic() + 0.1, 'state': state, 'result': result}
            response = {'ok': True, 'data': {'id': request_id, 'state': 'queued'}}
        elif message['op'] in ('get', 'cancel'):
            record = STATE.requests.get(message['id'])
            if record is None:
                response = {'ok': False, 'code': 'not_found'}
            elif time.monotonic() < record['ready_at']:
                response = {'ok': True, 'data': {'id': record['id'], 'state': 'running',
                                                 'command': record['command']}}
            else:
                response = {'ok': True, 'data': {
                    'id': record['id'], 'state': record.get('state', 'completed'),
                    'command': record['command'],
                    'result': json.loads(json.dumps(record['result'])), 'exitCode': 0}}
        else:
            response = {'ok': True, 'data': {}}
        self.wfile.write(json.dumps(response).encode() + b'\n')


class TcpWorker(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


class UnixWorker(socketserver.ThreadingUnixStreamServer):
    daemon_threads = True


class GatewayAiTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix='venera-ai-', dir='/tmp')
        cls.root = Path(cls.temp.name)
        cls.socket = cls.root / 'w.sock'
        cls.token = 'main-token-' + 'x' * 32
        cls.strict = 'strict-token-' + 'y' * 32
        cls.token_file = cls.root / 'token'
        cls.token_file.write_text(cls.token)
        (cls.root / 'strict').write_text(cls.strict)
        cls.worker = UnixWorker(str(cls.socket), Worker)
        threading.Thread(target=cls.worker.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.worker.shutdown()
        cls.worker.server_close()
        cls.temp.cleanup()

    def setUp(self):
        STATE.__init__()

    @contextmanager
    def gateway(self, *flags, socket=None, **environment):
        env = {k: v for k, v in os.environ.items() if not k.startswith('VENERA_')}
        env.update(environment)
        command = [sys.executable, '-B', str(ROOT / 'docker/api_server.py'),
                   '--socket', socket or str(self.socket), '--token-file',
                   str(self.token_file), '--host', '127.0.0.1', '--port', '0', *flags]
        with subprocess.Popen(command, env=env, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, text=True) as process:
            try:
                self.assertTrue(select.select([process.stdout], [], [], 5)[0])
                line = process.stdout.readline()
                if not line:
                    self.fail(process.stderr.read())
                yield 'http://127.0.0.1:' + str(json.loads(line)['port'])
            finally:
                process.terminate()
                process.wait(timeout=5)

    def call(self, base, path, body=None, token=None, headers=None):
        all_headers = {'Content-Type': 'application/json',
                       'Authorization': 'Bearer ' + (token or self.token),
                       **(headers or {})}
        request = urllib.request.Request(
            base + path, None if body is None else json.dumps(body).encode(), all_headers)
        try:
            with urllib.request.urlopen(request, timeout=10) as response:
                raw = response.read()
                return response.status, json.loads(raw) if raw else None, response.headers
        except urllib.error.HTTPError as error:
            return error.code, json.load(error), error.headers

    def wait_result(self, base, args, token=None):
        status, body, _ = self.call(base, '/v1/commands?wait=5', {'args': args}, token)
        self.assertEqual(status, 200, body)
        return body['data']['result']['data']

    def write_config(self, config):
        path = self.root / 'ai.json'
        path.write_text(json.dumps(config))
        return path

    def test_default_returns_results_unchanged_and_waits(self):
        with self.gateway() as base:
            data = self.wait_result(base, ['search', 'src', 'q'])
            self.assertEqual(data['items'], COMICS)
            status, body, _ = self.call(base, '/v1/commands', {'args': ['search', 'src', 'slow']})
            self.assertEqual(status, 202)
            request_id = body['data']['id']
            status, body, _ = self.call(base, f'/v1/requests/{request_id}?wait=5')
            self.assertEqual(body['data']['state'], 'completed')
            status, body, _ = self.call(base, '/v1/commands?wait=99', {'args': ['help']})
            self.assertEqual(status, 400)

    def test_idempotency_key_is_forwarded(self):
        with self.gateway() as base:
            first = self.call(base, '/v1/commands', {'args': ['downloads', 'run']},
                              headers={'Idempotency-Key': 'k-1'})[1]
            second = self.call(base, '/v1/commands', {'args': ['downloads', 'run']},
                               headers={'Idempotency-Key': 'k-1'})[1]
            self.assertEqual(first['data']['id'], second['data']['id'])
            self.assertEqual(len(STATE.submitted), 1)
            status, _, _ = self.call(base, '/v1/commands', {'args': ['help']},
                                     headers={'Idempotency-Key': 'bad key'})
            self.assertEqual(status, 400)

    def test_profiles_apply_per_token_and_reload(self):
        config = self.write_config({
            'profiles': {'strict': {
                'hideTags': True, 'hiddenTags': ['HiddenTag'],
                'hiddenTagFragments': ['secretword'], 'filterAllFields': True,
                'excludeMatchingComics': True, 'blockMatchingQueries': True,
                'comicFields': ['title', 'tags'], 'readOnly': True}},
            'tokens': [{'tokenFile': str(self.root / 'strict'), 'profile': 'strict'}],
        })
        with self.gateway('--config-file', str(config)) as base:
            # The main token keeps the default profile: unchanged output.
            self.assertEqual(self.wait_result(base, ['search', 'src', 'q'])['items'], COMICS)
            strict = self.wait_result(base, ['search', 'src', 'q'], self.strict)
            self.assertEqual(strict['items'], [
                {'id': 'a', 'title': 'Plain book', 'tags': ['Adventure'], 'sourceKey': 'src'}])
            self.assertEqual(strict['hiddenCount'], 2)
            self.assertEqual(strict['filter']['terms'], [])
            detail = self.wait_result(base, ['comic', 'get', 'src', 'b'], self.strict)
            self.assertEqual(detail, {'comicId': 'b', 'sourceKey': 'src', 'hidden': True})
            catalog = self.wait_result(base, ['categories', 'list', 'src'], self.strict)
            self.assertEqual(catalog['items'], [{'name': 'Visible'}])
            status, body, _ = self.call(base, '/v1/commands',
                                        {'args': ['search', 'src', 'hiddentag']}, self.strict)
            self.assertEqual((status, body['code']), (400, 'blocked_term'))
            status, body, _ = self.call(
                base, '/v1/commands',
                {'args': ['search', 'src', 'x', '--filter', '["HiddenTag"]']}, self.strict)
            self.assertEqual(body['code'], 'blocked_term')
            status, body, _ = self.call(base, '/v1/commands',
                                        {'args': ['downloads', 'run']}, self.strict)
            self.assertEqual((status, body['code']), (403, 'read_only'))
            # The gateway must parse options like the worker does: this
            # option takes two words, which here hide a write command.
            status, body, _ = self.call(
                base, '/v1/commands',
                {'args': ['--update-comic-by-id-type', 'updatesubscribe', 'search', 'x']},
                self.strict)
            self.assertEqual((status, body['code']), (403, 'read_only'))
            # Hot reload: relax the profile without restarting the gateway.
            time.sleep(1.1)
            self.write_config({
                'profiles': {'strict': {'readOnly': True}},
                'tokens': [{'tokenFile': str(self.root / 'strict'), 'profile': 'strict'}],
            })
            time.sleep(0.1)
            relaxed = self.wait_result(base, ['search', 'src', 'q'], self.strict)
            self.assertEqual(relaxed['items'], COMICS)

    def test_filter_all_fields_redacts_text_and_keeps_ids(self):
        with self.gateway(VENERA_AI_HIDE_TAGS='true',
                          VENERA_AI_HIDDEN_TAG_FRAGMENTS='["secretword"]',
                          VENERA_AI_FILTER_ALL_FIELDS='true') as base:
            data = self.wait_result(base, ['search', 'src', 'q'])
            self.assertEqual(data['items'][2]['title'], 'Title with [hidden]')
            self.assertEqual(len(data['items']), 3, 'Exclusion stays off unless enabled')
            detail = self.wait_result(base, ['comic', 'get', 'src', 'b'])
            self.assertEqual(detail['description'], 'About [hidden]')
            self.assertEqual(detail['comicId'], 'b')

    def test_read_only_token_cancels_only_its_own_requests(self):
        config = self.write_config({
            'profiles': {'ro': {'readOnly': True}},
            'tokens': [{'tokenFile': str(self.root / 'strict'), 'profile': 'ro'}],
        })
        with self.gateway('--config-file', str(config)) as base:
            def submit(key, token=None):
                extra = {'token': token} if token else {}
                status, body, _ = self.call(
                    base, '/v1/commands', {'args': ['search', 'src', 'slow']},
                    headers={'Idempotency-Key': key}, **extra)
                return body['data']['id']

            def cancel(request_id, token=None):
                status, body, _ = self.call(
                    base, f'/v1/requests/{request_id}/cancel', {},
                    *([token] if token else []))
                return status

            someone_else = submit('a')
            self.assertEqual(cancel(someone_else, self.strict), 403)
            own = submit('b', self.strict)
            self.assertEqual(cancel(own, self.strict), 200)
            shared = submit('c', self.strict)
            self.assertEqual(submit('c'), shared)
            self.assertEqual(cancel(shared, self.strict), 403)
            self.assertEqual(cancel(shared), 200)

    def test_mcp_endpoint_lists_and_calls_tools(self):
        config = self.write_config({
            'profiles': {'ro': {'readOnly': True}},
            'tokens': [{'tokenFile': str(self.root / 'strict'), 'profile': 'ro'}],
        })
        with self.gateway('--config-file', str(config)) as base:
            status, body, _ = self.call(base, '/mcp', {
                'jsonrpc': '2.0', 'id': 1, 'method': 'initialize',
                'params': {'protocolVersion': '2025-06-18', 'capabilities': {},
                           'clientInfo': {'name': 'test', 'version': '1'}}})
            self.assertEqual(body['result']['protocolVersion'], '2025-06-18')
            status, body, _ = self.call(base, '/mcp', {
                'jsonrpc': '2.0', 'method': 'notifications/initialized'})
            self.assertEqual(status, 202)
            _, body, _ = self.call(base, '/mcp', {'jsonrpc': '2.0', 'id': 2,
                                                  'method': 'tools/list'})
            names = {t['name'] for t in body['result']['tools']}
            self.assertIn('venera_download', names)
            _, body, _ = self.call(base, '/mcp', {'jsonrpc': '2.0', 'id': 2,
                                                  'method': 'tools/list'}, self.strict)
            names = {t['name'] for t in body['result']['tools']}
            self.assertNotIn('venera_download', names)
            _, body, _ = self.call(base, '/mcp', {
                'jsonrpc': '2.0', 'id': 3, 'method': 'tools/call',
                'params': {'name': 'venera_search',
                           'arguments': {'sourceKey': 'src', 'query': '-q', 'page': 2}}})
            self.assertFalse(body['result']['isError'])
            self.assertEqual(json.loads(body['result']['content'][0]['text'])['items'], COMICS)
            self.assertEqual(STATE.submitted[-1], ['search', '--page', '2', 'src', '--', '-q'])
            _, body, _ = self.call(base, '/mcp', {
                'jsonrpc': '2.0', 'id': 4, 'method': 'tools/call',
                'params': {'name': 'venera_search', 'arguments': {'sourceKey': 'src'}}})
            self.assertEqual(body['error']['code'], -32602)
            _, body, _ = self.call(base, '/mcp', {
                'jsonrpc': '2.0', 'id': 5, 'method': 'tools/call',
                'params': {'name': 'venera_command', 'arguments': {'args': ['downloads', 'run']}}},
                self.strict)
            self.assertTrue(body['result']['isError'])
            self.assertIn('read_only', body['result']['content'][0]['text'])

    def test_lone_surrogate_from_a_source_does_not_drop_the_reply(self):
        # A source script that cuts a title in the middle of an emoji returns
        # half a surrogate pair; the worker escapes it as \ud83d.
        with self.gateway() as base:
            status, body, _ = self.call(base, '/v1/commands?wait=5',
                                        {'args': ['search', 'src', 'surrogate']})
            self.assertEqual(status, 200)
            self.assertEqual(body['data']['result']['data']['title'], 'cut ?')

    def test_malformed_config_edit_keeps_the_last_valid_one(self):
        config = self.write_config({})
        with self.gateway('--config-file', str(config)) as base:
            for bad in ({'profiles': ['strict']}, {'tokens': 5},
                        {'tokens': [{'tokenFile': 'x', 'profile': []}]}):
                time.sleep(1.1)
                self.write_config(bad)
                status, body, _ = self.call(base, '/v1/commands', {'args': ['help']})
                self.assertEqual(status, 202, (bad, body))

    def test_stdio_server_speaks_utf8_whatever_the_locale(self):
        message = json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {
            'name': 'venera_search', 'arguments': {'sourceKey': 'src', 'query': '全彩'}}},
            ensure_ascii=False) + '\n'
        with self.gateway() as base:
            env = dict(os.environ, PYTHONIOENCODING='cp1252', PYTHONUTF8='0',
                       http_proxy='http://127.0.0.1:1', no_proxy='', NO_PROXY='')
            result = subprocess.run(
                [sys.executable, '-B', str(ROOT / 'docker/mcp_server.py'), '--url', base,
                 '--token-file', str(self.token_file)],
                input=message.encode(), capture_output=True, timeout=10, env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        response = json.loads(result.stdout.decode('utf-8'))
        self.assertFalse(response['result']['isError'], response)
        self.assertEqual(STATE.submitted[-1], ['search', 'src', '--', '全彩'])

    def test_tcp_worker_requires_the_ipc_token(self):
        STATE.token = 'ipc-' + 'z' * 40
        token_file = self.root / 'ipc'
        token_file.write_text(STATE.token)
        server = TcpWorker(('127.0.0.1', 0), Worker)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        endpoint = f'tcp://127.0.0.1:{server.server_address[1]}'
        try:
            with self.gateway('--ipc-token-file', str(token_file), socket=endpoint) as base:
                self.assertEqual(self.wait_result(base, ['search', 'src', 'q'])['items'], COMICS)
            process = subprocess.run(
                [sys.executable, '-B', str(ROOT / 'docker/api_server.py'), '--socket', endpoint,
                 '--token-file', str(self.token_file), '--port', '0'],
                capture_output=True, text=True, timeout=5,
                env={k: v for k, v in os.environ.items() if not k.startswith('VENERA_')})
            self.assertEqual(process.returncode, 2)
        finally:
            server.shutdown()
            server.server_close()


    def mcp(self, base, name, arguments, token=None):
        _, body, _ = self.call(base, '/mcp', {
            'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call',
            'params': {'name': name, 'arguments': arguments}}, token)
        return body['result']['isError'], json.loads(body['result']['content'][0]['text'])

    def read_only_config(self):
        return self.write_config({
            'profiles': {'ro': {'readOnly': True}},
            'tokens': [{'tokenFile': str(self.root / 'strict'), 'profile': 'ro'}]})

    def test_secrets_travel_beside_the_args(self):
        account = {'username': 'u', 'password': 'p'}
        login = ['sources', 'login', 'src']
        with self.gateway('--config-file', str(self.read_only_config())) as base:
            error, _ = self.mcp(base, 'venera_command', {'args': login, 'secrets': account})
            self.assertFalse(error)
            # Models sometimes send the object as text.
            self.mcp(base, 'venera_command', {'args': login, 'secrets': json.dumps(account)})
            status, _, _ = self.call(base, '/v1/commands?wait=5',
                                     {'args': login, 'secrets': account})
            self.assertEqual(status, 200)
            self.assertEqual(STATE.secrets, [account] * 3)
            self.assertEqual(STATE.submitted, [login] * 3)
            status, _, _ = self.call(base, '/v1/commands', {'args': login, 'secrets': 'p'})
            self.assertEqual(status, 400)
            status, body, _ = self.call(base, '/v1/commands',
                                        {'args': login, 'secrets': account}, self.strict)
            self.assertEqual((status, body['code']), (403, 'read_only'))
            error, body = self.mcp(base, 'venera_command',
                                   {'args': login, 'secrets': account}, self.strict)
            self.assertEqual((error, body['code']), (True, 'read_only'))
            self.assertEqual(len(STATE.submitted), 3)

    def test_read_only_token_is_offered_what_it_may_call(self):
        with self.gateway('--config-file', str(self.read_only_config())) as base:
            _, body, _ = self.call(base, '/mcp', {'jsonrpc': '2.0', 'id': 1,
                                                  'method': 'tools/list'}, self.strict)
            tools = {t['name']: t for t in body['result']['tools']}
            self.assertNotIn('venera_download', tools)
            actions = tools['venera_downloads']['inputSchema']['properties']['action']
            self.assertEqual(actions['enum'], ['list', 'status'])
            command = tools['venera_command']
            self.assertNotIn('secrets', command['inputSchema']['properties'])
            self.assertTrue(command['annotations']['readOnlyHint'])
            self.assertIn('nas list', command['description'])
            self.assertNotIn('nas upload', command['description'])
            error, _ = self.mcp(base, 'venera_downloads', {'action': 'list'}, self.strict)
            self.assertFalse(error)
            error, data = self.mcp(base, 'venera_downloads', {'action': 'start'}, self.strict)
            self.assertEqual((error, data['code']), (True, 'read_only'))
            self.assertEqual(STATE.submitted, [['downloads', 'list']])
            # The main token keeps the full tools.
            _, body, _ = self.call(base, '/mcp', {'jsonrpc': '2.0', 'id': 1,
                                                  'method': 'tools/list'})
            tools = {t['name']: t for t in body['result']['tools']}
            actions = tools['venera_downloads']['inputSchema']['properties']['action']
            self.assertIn('start', actions['enum'])
            self.assertIn('secrets', tools['venera_command']['inputSchema']['properties'])

    def test_read_only_help_lists_only_read_commands(self):
        with self.gateway('--config-file', str(self.read_only_config())) as base:
            _, data = self.mcp(base, 'venera_command', {'args': ['help']}, self.strict)
            self.assertEqual(data['commands'], [{'command': 'nas list'}])
            _, data = self.mcp(base, 'venera_command',
                               {'args': ['help', 'libraries', 'add']}, self.strict)
            self.assertEqual((data['allowed'], 'secrets' in data), (False, False))
            _, body, _ = self.call(base, '/v1/commands?wait=5', {'args': ['help']}, self.strict)
            self.assertEqual(body['data']['result']['data']['commands'], [{'command': 'nas list'}])
            _, data = self.mcp(base, 'venera_command', {'args': ['help']})
            self.assertEqual(len(data['commands']), 2)


class LoginPageTest(unittest.TestCase):
    """The web page where the user types a source password for an AI client."""
    setUpClass = GatewayAiTest.__dict__['setUpClass']
    tearDownClass = GatewayAiTest.__dict__['tearDownClass']
    setUp = GatewayAiTest.setUp
    gateway = GatewayAiTest.gateway
    call = GatewayAiTest.call
    mcp = GatewayAiTest.mcp
    write_config = GatewayAiTest.write_config
    read_only_config = GatewayAiTest.read_only_config

    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args):
            return None

    def browse(self, url, form=None, language='en'):
        """What a browser does: no token, and an Origin header on a form post."""
        headers = {'Accept-Language': language}
        data = None
        if form is not None:
            data = urllib.parse.urlencode(form).encode()
            headers['Content-Type'] = 'application/x-www-form-urlencoded'
            headers['Origin'] = 'null'
        opener = urllib.request.build_opener(self.NoRedirect)
        try:
            with opener.open(urllib.request.Request(url, data, headers), timeout=10) as reply:
                return reply.status, reply.read().decode(), reply.headers
        except urllib.error.HTTPError as error:
            return error.code, error.read().decode(), error.headers

    def post(self, url, password, **extra):
        status, _, headers = self.browse(
            url, {'method': 'password', 'username': 'me', 'password': password, **extra})
        self.assertEqual(status, 303)
        self.assertEqual(headers['Location'], url.rsplit('/', 1)[1])
        deadline = time.monotonic() + 5
        while True:
            status, page, _ = self.browse(url)
            if 'http-equiv="refresh"' not in page or time.monotonic() > deadline:
                return page
            time.sleep(0.05)

    def start(self, base, source='src', **arguments):
        return self.mcp(base, 'venera_source_login', {'sourceKey': source, **arguments})

    def test_user_logs_in_on_the_page(self):
        with self.gateway() as base:
            error, link = self.start(base)
            self.assertEqual((error, link['status']), (False, 'waiting'))
            url = link['loginUrl']
            self.assertTrue(url.startswith(base + '/login/'), url)
            self.assertNotIn(link['loginId'], url)
            status, page, headers = self.browse(url)
            self.assertEqual(status, 200)
            self.assertIn('&lt;Source&gt; src', page)
            self.assertNotIn('<Source>', page)
            self.assertIn('type="password" name="password"', page)
            self.assertIn("default-src 'none'", headers['Content-Security-Policy'])
            self.assertEqual(headers['Cache-Control'], 'no-store')
            self.assertEqual(headers['Referrer-Policy'], 'no-referrer')
            # A second call while the page is open returns the same link.
            self.assertEqual(self.start(base)[1]['loginUrl'], url)

            self.assertIn('Check the username', self.post(url, 'wrong'))
            self.post(url, '')  # incomplete: nothing is sent to the source
            self.assertEqual(len(STATE.logins), 1)
            self.assertIn('Logged in.', self.post(url, 'right'))
            self.assertEqual(STATE.logins[-1],
                             ('src', {'username': 'me', 'password': 'right'}, False))
            # The link worked once; posting to it again does nothing.
            self.post(url, 'right')
            self.assertEqual(len(STATE.logins), 2)
            error, done = self.mcp(base, 'venera_source_login', {'loginId': link['loginId']})
            self.assertEqual((error, done['status']), (False, 'logged_in'))
            self.assertNotIn('loginUrl', done)
            self.assertNotIn('right', json.dumps(done))
            self.assertEqual(STATE.submitted, [])  # nothing carried it as an argument

            error, again = self.start(base)
            self.assertEqual((error, again.get('alreadyLoggedIn')), (False, True))
            error, switch = self.start(base, replace=True)
            self.assertEqual(switch['status'], 'waiting')
            self.assertNotEqual(switch['loginUrl'], url)
            self.assertIn('logs out that account', self.browse(switch['loginUrl'])[1])
            self.post(switch['loginUrl'], 'right')
            self.assertTrue(STATE.logins[-1][2])

    def test_page_language_cookies_and_unusable_sources(self):
        with self.gateway() as base:
            url = self.start(base)[1]['loginUrl']
            self.assertIn('漫画源登录', self.browse(url, language='zh-CN,en;q=0.8')[1])
            self.assertIn('漫畫源登入', self.browse(url, language='zh-TW')[1])
            url = self.start(base, 'cookie')[1]['loginUrl']
            page = self.browse(url)[1]
            self.assertIn('ipb_member_id', page)
            self.assertNotIn('name="username"', page)
            status, _, _ = self.browse(url, {'method': 'cookies', 'cookie0': 'right',
                                             'cookie1': 'right'})
            self.assertEqual(status, 303)
            self.assertEqual(STATE.logins[-1][1], {'cookies': ['right', 'right']})
            for source, code in (('web', 'interaction_required'), ('none', 'unsupported'),
                                 ('missing', 'not_found')):
                error, data = self.start(base, source)
                self.assertEqual((error, data['code']), (True, code), source)

    def test_link_stops_after_five_failures(self):
        with self.gateway() as base:
            link = self.start(base)[1]
            for _ in range(5):
                self.post(link['loginUrl'], 'wrong')
            self.post(link['loginUrl'], 'right')
            self.assertEqual(len(STATE.logins), 5)
            error, data = self.mcp(base, 'venera_source_login', {'loginId': link['loginId']})
            self.assertEqual((error, data['status']), (True, 'failed'))

    def test_link_expires(self):
        with self.gateway('--login-ttl', '1') as base:
            link = self.start(base)[1]
            time.sleep(1.1)
            self.assertEqual(self.browse(link['loginUrl'])[0], 404)
            status, _, _ = self.browse(link['loginUrl'], {
                'method': 'password', 'username': 'me', 'password': 'right'})
            self.assertEqual(STATE.logins, [])
            error, data = self.mcp(base, 'venera_source_login', {'loginId': link['loginId']})
            self.assertEqual((error, data['status']), (True, 'expired'))

    def test_read_only_and_revoked_tokens(self):
        other = 'other-token-' + 'z' * 32
        (self.root / 'other').write_text(other)
        config = self.write_config({
            'profiles': {'ro': {'readOnly': True}, 'rw': {}},
            'tokens': [{'tokenFile': str(self.root / 'strict'), 'profile': 'ro'},
                       {'tokenFile': str(self.root / 'other'), 'profile': 'rw'}]})
        with self.gateway('--config-file', str(config)) as base:
            _, body, _ = self.call(base, '/mcp', {'jsonrpc': '2.0', 'id': 1,
                                                  'method': 'tools/list'}, self.strict)
            self.assertNotIn('venera_source_login',
                             [t['name'] for t in body['result']['tools']])
            error, data = self.mcp(base, 'venera_source_login', {'sourceKey': 'src'},
                                   self.strict)
            self.assertEqual((error, data['code']), (True, 'read_only'))
            status, body, _ = self.call(base, '/v1/login-links', {'sourceKey': 'src'},
                                        self.strict)
            self.assertEqual((status, body['code']), (403, 'read_only'))

            status, body, _ = self.call(base, '/v1/login-links', {'sourceKey': 'src'}, other)
            self.assertEqual(status, 200, body)
            link = body['data']
            # Another token cannot follow it, and needs a link of its own.
            status, body, _ = self.call(base, f'/v1/login-links/{link["loginId"]}')
            self.assertEqual((status, body['code']), (404, 'not_found'))
            status, body, _ = self.call(base, f'/v1/login-links/{link["loginId"]}',
                                        token=other)
            self.assertEqual((status, body['data']['status']), (200, 'waiting'))
            self.assertEqual(self.browse(link['loginUrl'])[0], 200)
            (self.root / 'other').unlink()
            time.sleep(1.1)  # token files are re-checked once a second
            self.assertEqual(self.browse(link['loginUrl'])[0], 404)

    def test_plain_http_on_a_network_needs_consent(self):
        address = 'http://nas.local:8080'
        with self.gateway(VENERA_LOGIN_URL=address) as base:
            error, data = self.start(base)
            self.assertEqual((error, data['code']), (True, 'insecure_login_url'))
        with self.gateway(VENERA_LOGIN_URL=address, VENERA_LOGIN_ALLOW_HTTP='true') as base:
            url = self.start(base)[1]['loginUrl']
            self.assertTrue(url.startswith(address + '/login/'))
            self.assertIn('unencrypted', self.browse(base + url[len(address):])[1])
        with self.gateway('--login-url', 'https://nas.example/venera/') as base:
            url = self.start(base)[1]['loginUrl']
            self.assertTrue(url.startswith('https://nas.example/venera/login/'), url)
            page = self.browse(base + '/login/' + url.rsplit('/', 1)[1])[1]
            self.assertNotIn('unencrypted', page)

    def test_requests_without_a_link_get_nothing(self):
        with self.gateway() as base:
            url = self.start(base)[1]['loginUrl']
            self.assertEqual(self.browse(base + '/login/' + 'x' * 43)[0], 404)
            status, _, _ = self.browse(base + '/login/x', {'method': 'password'})
            self.assertEqual(status, 404)
            self.assertEqual(self.browse(url, {'password': 'p' * 50000})[0], 400)
            status, _, _ = self.browse(url, {f'f{i}': 1 for i in range(200)})
            self.assertEqual(status, 400)
            self.assertEqual(self.browse(base + '/v1/login-links/x')[0], 401)
            self.assertEqual(STATE.logins, [])

    def initialize(self, base, version, capabilities):
        status, body, headers = self.call(base, '/mcp', {
            'jsonrpc': '2.0', 'id': 1, 'method': 'initialize',
            'params': {'protocolVersion': version, 'capabilities': capabilities}})
        return headers.get('Mcp-Session-Id')

    def test_client_that_opens_urls_is_asked_to(self):
        with self.gateway() as base:
            self.assertIsNone(self.initialize(base, '2025-11-25', {'elicitation': {}}))
            self.assertIsNone(self.initialize(base, '2025-06-18',
                                              {'elicitation': {'url': {}}}))
            session = self.initialize(base, '2025-11-25',
                                      {'elicitation': {'form': {}, 'url': {}}})
            self.assertTrue(session)

            def call(arguments):
                _, body, _ = self.call(base, '/mcp', {
                    'jsonrpc': '2.0', 'id': 7, 'method': 'tools/call',
                    'params': {'name': 'venera_source_login', 'arguments': arguments}},
                    headers={'Mcp-Session-Id': session})
                return body

            error = call({'sourceKey': 'src'})['error']
            self.assertEqual(error['code'], -32042)
            elicitation, = error['data']['elicitations']
            self.assertEqual(elicitation['mode'], 'url')
            self.assertTrue(elicitation['url'].startswith(base + '/login/'))
            login_id = elicitation['elicitationId']
            # Checking, or asking for the address, never reopens the page.
            text = call({'sourceKey': 'src', 'link': True})['result']['content'][0]['text']
            self.assertEqual(json.loads(text)['loginUrl'], elicitation['url'])
            # The client retries the refused call, here before the user is
            # done: it waits for them instead of asking a second time.
            user = threading.Timer(0.5, self.post, (elicitation['url'], 'right'))
            user.start()
            result = call({'sourceKey': 'src'})['result']
            user.join()
            self.assertEqual(json.loads(result['content'][0]['text'])['status'], 'logged_in')
            result = call({'loginId': login_id})['result']
            self.assertFalse(result['isError'])

    def test_each_link_is_offered_to_the_client_once(self):
        import login_page

        def worker(message, timeout):
            if message['op'] == 'source_auth':
                return {'ok': True, 'data': {'id': 'r1'}}
            return {'ok': True, 'data': {'state': 'completed', 'result': {
                'status': 'success', 'data': {'loggedIn': False, 'methods': ['password']}}}}

        links = login_page.LoginLinks(worker, 'http://127.0.0.1:1')
        links.offer_wait = 0
        first = links.start('me', 'src', offer=True)
        second = links.start('me', 'src', offer=True)
        self.assertNotIn('offered', first)
        self.assertEqual((second['status'], second['offered']), ('waiting', True))
        self.assertEqual(second['loginUrl'], first['loginUrl'])
        for address in ('ftp://host', 'http://user:pw@host', 'http://host/?q=1', 'host:80'):
            with self.assertRaises(ValueError, msg=address):
                login_page.check_base_url(address)

    def test_stdio_server_offers_the_same_login(self):
        import mcp_server
        with self.gateway() as base:
            lines = [
                {'jsonrpc': '2.0', 'id': 1, 'method': 'initialize',
                 'params': {'protocolVersion': '2025-11-25',
                            'capabilities': {'elicitation': {'url': {}}}}},
                {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/call',
                 'params': {'name': 'venera_source_login',
                            'arguments': {'sourceKey': 'src'}}},
                {'jsonrpc': '2.0', 'id': 3, 'method': 'tools/call',
                 'params': {'name': 'venera_source_login',
                            'arguments': {'loginId': 'no-such-login'}}},
            ]
            output = io.StringIO()
            mcp_server.serve(mcp_server.Gateway(base, self.token),
                             io.StringIO(''.join(json.dumps(x) + '\n' for x in lines)),
                             output)
            replies = [json.loads(x) for x in output.getvalue().splitlines()]
            self.assertEqual(replies[1]['error']['code'], -32042)
            self.assertIn('not_found', replies[2]['result']['content'][0]['text'])


class CommandListTest(unittest.TestCase):
    """The gateway parses commands itself to stop read-only tokens, so its lists
    must follow the Dart parser."""

    source = (ROOT / 'lib/headless/cli.dart').read_text('utf-8')

    def block(self, start, end):
        return self.source.split(start, 1)[1].split(end, 1)[0]

    def test_every_command_is_classified(self):
        specs = set(re.findall(r"^    '([a-z -]+)': \(", self.block(
            'static const specs', 'factory CliRequest.parse'), re.M))
        self.assertGreater(len(specs), 40)
        self.assertEqual(ai_filter.READ_COMMANDS & ai_filter.WRITE_COMMANDS, frozenset())
        self.assertEqual(specs, ai_filter.READ_COMMANDS | ai_filter.WRITE_COMMANDS)

    def test_flags_and_one_word_commands_match_the_parser(self):
        flags = set(re.findall(r"'([a-z-]+)'", self.block('static const _flags = {', '};')))
        self.assertEqual(flags, mcp_tools._FLAGS)
        specs = self.block('static const specs', 'factory CliRequest.parse')
        single = {n for n in re.findall(r"^    '([a-z-]+)': \(", specs, re.M)}
        self.assertEqual(single, mcp_tools._SINGLE_COMMANDS)


class McpUnusualInputTest(unittest.TestCase):
    class Recorder:
        def __init__(self, read_only=False):
            self.read_only = read_only
            self.calls = []

        def __call__(self, name, args):
            self.calls.append((name, args))
            return {'state': 'completed', 'result': {'status': 'success', 'data': {}}}

    def call(self, name, arguments, read_only=False):
        recorder = self.Recorder()
        response = mcp_tools.handle(
            {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call',
             'params': {'name': name, 'arguments': arguments}},
            recorder, read_only=read_only)
        return response, recorder.calls

    def test_mcp_server_version_follows_the_app_version(self):
        import mcp_tools
        pubspec = (Path(__file__).resolve().parent.parent / 'pubspec.yaml').read_text('utf-8')
        version = next(line for line in pubspec.splitlines() if line.startswith('version:'))
        self.assertEqual(mcp_tools.SERVER_INFO['version'],
                         version.split(':', 1)[1].strip().split('+')[0])

    def test_read_only_server_refuses_write_commands(self):
        for args in (['downloads', 'remove', 'src', '1'],
                     ['--update-comic-by-id-type', 'updatesubscribe', 'search', 'x']):
            response, calls = self.call('venera_command', {'args': args}, read_only=True)
            self.assertEqual(calls, [], args)
            self.assertIn('read_only', response['result']['content'][0]['text'])
        _, calls = self.call('venera_command', {'args': ['downloads', 'list']}, read_only=True)
        self.assertEqual(len(calls), 1)
        # A --help after `--` is data, so it must not turn a write into "help".
        response, calls = self.call(
            'venera_command', {'args': ['downloads', 'remove', '--', 'src', '--help']},
            read_only=True)
        self.assertEqual(calls, [])
        self.assertIn('read_only', response['result']['content'][0]['text'])

    def test_read_only_server_does_not_cancel_writes(self):
        import mcp_server
        paths = []

        class Gateway(mcp_server.Gateway):
            def call(self, path, body=None, timeout=0):
                paths.append(path)
                return {'ok': True, 'data': {'id': 'r1', 'command': 'nas upload',
                                             'state': 'running'}}

        gateway = Gateway('http://127.0.0.1:1', 'token')
        gateway.read_only = True
        # Not one of its own requests: refused without asking the gateway.
        item = gateway.run('__request__', ['r2', True])
        self.assertEqual(item['result']['code'], 'read_only')
        self.assertEqual(paths, [])
        gateway.submitted.add('r1')
        item = gateway.run('__request__', ['r1', True])
        self.assertEqual(item['result']['code'], 'read_only')
        self.assertEqual(paths, ['/v1/requests/r1'])

    def test_loosely_typed_arguments(self):
        _, calls = self.call('venera_download', {'sourceKey': 'src', 'comicId': 12345})
        self.assertEqual(calls[0][1], ['downloads', 'add', '--enqueue-only', 'src', '--', '12345'])
        _, calls = self.call('venera_comic', {'sourceKey': 's', 'comicId': 'c',
                                              'chapters': 'false', 'withDescription': 'true'})
        self.assertEqual(calls[0][1], ['comic', 'get', '--with-description', 's', '--', 'c'])
        _, calls = self.call('venera_request', {'requestId': 'r1', 'cancel': 'false'})
        self.assertEqual(calls[0][1], ['r1', False])
        # A bare string must not be split into one tag per character.
        response, calls = self.call('venera_multi_search', {'tags': '全彩'})
        self.assertEqual((calls, response['error']['code']), ([], -32602))

    def test_malformed_calls_are_answered(self):
        for name, arguments in (
            ('venera_request', {'requestId': 'a b'}),
            ('venera_request', {'requestId': '../../healthz'}),
            ('venera_library', {'kind': ['library']}),
            ('venera_command', {'args': 'sources list'}),
            (['venera_search'], {}),
        ):
            response, calls = self.call(name, arguments)
            self.assertEqual(calls, [], (name, arguments))
            self.assertEqual(response['error']['code'], -32602, (name, arguments))
        response = mcp_tools.handle(
            {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': ['x']},
            self.Recorder())
        self.assertEqual(response['error']['code'], -32602)


class McpArgsTest(unittest.TestCase):
    def test_filtered_scan_continuation(self):
        for tool, positional in (
            ('venera_search', {'query': 'q'}),
            ('venera_category_comics', {'category': 'c'}),
            ('venera_tag_search', {'namespace': 'n', 'tag': 't'}),
        ):
            args = mcp_tools.build_args(tool, {
                'sourceKey': 's', 'filter': ['a'], 'page': 2,
                'offset': 3, 'limit': 1, **positional,
            })
            self.assertEqual(args[args.index('--page') + 1], '2')
            self.assertEqual(args[args.index('--offset') + 1], '3')
            self.assertEqual(args[args.index('--limit') + 1], '1')

    def test_tool_arguments_become_safe_cli_arguments(self):
        self.assertEqual(
            mcp_tools.build_args('venera_multi_search',
                                 {'tags': ['全彩', '-ntr'], 'limit': 5, 'partial': True}),
            ['multi-search', '--partial', '--limit', '5', '--', '全彩', '-ntr'])
        self.assertEqual(
            mcp_tools.build_args('venera_category_comics',
                                 {'sourceKey': 's', 'category': '--x', 'filter': ['a'],
                                  'scanPages': 3}),
            ['categories', 'get', '--filter', '["a"]', '--scan-pages', '3', 's', '--', '--x'])
        self.assertEqual(
            mcp_tools.build_args('venera_search',
                                 {'sourceKey': 's', 'query': 'q', 'filter': ['a'],
                                  'scanBudget': 60}),
            ['search', '--filter', '["a"]', '--scan-budget', '60', 's', '--', 'q'])
        self.assertEqual(
            mcp_tools.build_args('venera_multi_search', {'resume': 'abc', 'scanBudget': 30}),
            ['multi-search', '--resume', 'abc', '--scan-budget', '30'])
        self.assertEqual(mcp_tools.build_args('venera_ranking', {'sourceKey': 's'}),
                         ['ranking', 'options', 's'])
        with self.assertRaises(mcp_tools.ToolError):
            mcp_tools.build_args('venera_search', {'sourceKey': 's', 'query': 'q', 'x': 1})

    def test_management_tools_build_cli_arguments(self):
        build = mcp_tools.build_args
        self.assertEqual(build('venera_sources', {'available': True, 'query': 'x'}),
                         ['sources', 'available', '--query', 'x'])
        self.assertEqual(build('venera_source_manage', {'action': 'install', 'sourceKey': '-s'}),
                         ['sources', 'install', '--', '-s'])
        self.assertEqual(build('venera_sources', {'available': True, 'builtin': True}),
                         ['sources', 'available', '--builtin'])
        self.assertEqual(
            build('venera_source_manage', {'action': 'install', 'sourceKey': '-s', 'builtin': True}),
            ['sources', 'install', '--builtin', '--', '-s'])
        with self.assertRaises(mcp_tools.ToolError):
            build('venera_sources', {'builtin': True})
        with self.assertRaises(mcp_tools.ToolError):
            build('venera_source_manage', {'action': 'update', 'sourceKey': 's', 'builtin': True})
        self.assertEqual(build('venera_explore', {'sourceKey': 's'}), ['explore', 'list', 's'])
        self.assertEqual(build('venera_explore', {'sourceKey': 's', 'title': '--首页', 'page': 2}),
                         ['explore', 'get', '--page', '2', 's', '--', '--首页'])
        self.assertEqual(build('venera_comic_pages', {'sourceKey': 's', 'comicId': '1',
                                                      'chapter': 'c'}),
                         ['comic', 'pages', '--chapter', 'c', 's', '--', '1'])
        self.assertEqual(build('venera_comic_image', {'sourceKey': 's', 'comicId': '1',
                                                      'page': 3, 'maxWidth': 800}),
                         ['comic', 'image', '--page', '3', '--max-width', '800', 's', '--', '1'])
        self.assertEqual(build('venera_updates', {'onlyNew': True, 'limit': 5}),
                         ['updates', 'status', '--only-new', '--limit', '5'])
        self.assertEqual(build('venera_favorite', {'action': 'add', 'sourceKey': 's',
                                                   'comicId': '1', 'folder': 'F',
                                                   'createFolder': True}),
                         ['favorites', 'add', '--folder', 'F', '--create-folder', 's', '--', '1'])
        self.assertEqual(build('venera_favorite', {'action': 'remove', 'sourceKey': 's',
                                                   'comicId': '1'}),
                         ['favorites', 'remove', 's', '--', '1'])
        self.assertEqual(build('venera_favorite', {'action': 'move', 'sourceKey': 's',
                                                   'comicId': '1', 'folder': 'A', 'to': 'B'}),
                         ['favorites', 'move', '--folder', 'A', '--to', 'B', 's', '--', '1'])
        self.assertEqual(build('venera_favorite_folder', {'action': 'rename', 'name': 'A',
                                                          'newName': '-B'}),
                         ['favorites', 'rename-folder', '--', 'A', '-B'])
        self.assertEqual(build('venera_favorite_folder', {'action': 'delete', 'name': 'A',
                                                          'confirm': True}),
                         ['favorites', 'delete-folder', '--yes', '--', 'A'])
        for name, args in (
            ('venera_favorite', {'action': 'move', 'sourceKey': 's', 'comicId': '1',
                                 'folder': 'A'}),
            ('venera_favorite_folder', {'action': 'rename', 'name': 'A'}),
            ('venera_source_manage', {'action': 'delete', 'sourceKey': 's'}),
            ('venera_explore', {'sourceKey': 's', 'page': 2}),
        ):
            with self.assertRaises(mcp_tools.ToolError):
                build(name, args)

    def test_library_tools(self):
        build = mcp_tools.build_args
        base = {'sourceKey': 's', 'comicId': '-c'}
        cases = [
            ('venera_library_manage', {'action': 'size'}, ['library', 'size']),
            ('venera_library_manage',
             {'action': 'delete', **base, 'chapters': ['1'], 'confirm': True},
             ['library', 'delete', '--chapters', '["1"]', '--yes', '--', 's', '-c']),
            ('venera_library_manage',
             {'action': 'import', 'path': '/data/a.cbz', 'noCopy': True},
             ['library', 'import', '--no-copy', '--', '/data/a.cbz']),
            ('venera_library_manage', {'action': 'export', **base, 'format': 'pdf'},
             ['library', 'export', '--format', 'pdf', '--', 's', '-c']),
            ('venera_library_manage', {'action': 'clearHistory', 'confirm': True},
             ['history', 'clear', '--yes']),
            ('venera_queue_item', {'action': 'move', **base, 'position': 'top'},
             ['downloads', 'move', '--', 's', '-c', 'top']),
            ('venera_image_favorites',
             {'action': 'add', **base, 'page': 2, 'chapter': 'e'},
             ['image-favorites', 'add', '--chapter', 'e', '--', 's', '-c', '2']),
            ('venera_image_favorites', {'action': 'remove', **base, 'page': 2},
             ['image-favorites', 'remove', '--page', '2', '--', 's', '-c']),
        ]
        for name, params, expected in cases:
            with self.subTest(name=name, params=params):
                self.assertEqual(build(name, params), expected)
        for name, params in (
            # An argument of another action is refused, not dropped.
            ('venera_library_manage', {'action': 'size', 'confirm': True}),
            ('venera_library_manage', {'action': 'export', **base, 'output': '/x'}),
            ('venera_queue_item', {'action': 'move', **base}),
        ):
            with self.subTest(name=name, params=params):
                with self.assertRaises(mcp_tools.ToolError):
                    build(name, params)

    def test_account_tools(self):
        build = mcp_tools.build_args
        base = {'sourceKey': 's', 'comicId': 'c'}
        cases = [
            ('venera_network_favorites', {'sourceKey': 's'},
             ['network-favorites', 'folders', '--', 's']),
            ('venera_network_favorites', {'sourceKey': 's', 'folder': 'f', 'page': 2},
             ['network-favorites', 'list', '--folder', 'f', '--page', '2', '--', 's']),
            ('venera_network_favorite', {**base, 'action': 'remove', 'favoriteId': 'v'},
             ['network-favorites', 'remove', '--favorite-id', 'v', '--', 's', 'c']),
            ('venera_network_favorite',
             {'action': 'deleteFolder', 'sourceKey': 's', 'folder': 'f'},
             ['network-favorites', 'delete-folder', '--', 's', 'f']),
            ('venera_comments', {**base, 'chapter': 'e'},
             ['comments', 'list', '--chapter', 'e', '--', 's', 'c']),
            ('venera_comment', {**base, 'action': 'send', 'text': '--yes'},
             ['comments', 'send', '--', 's', 'c', '--yes']),
            ('venera_comment', {**base, 'action': 'vote', 'commentId': 'm', 'vote': 'up'},
             ['comments', 'vote', '--', 's', 'c', 'm', 'up']),
            ('venera_comic_reaction', {**base, 'action': 'rate', 'rating': 0},
             ['comic', 'rate', '--', 's', 'c', '0']),
        ]
        for name, args, expected in cases:
            self.assertEqual(build(name, args), expected, (name, args))
        for name, args in (
            ('venera_comment', {**base, 'action': 'send'}),
            ('venera_comment', {**base, 'action': 'like', 'text': 'x', 'commentId': 'm'}),
            ('venera_comic_reaction', {**base, 'action': 'like', 'rating': 3}),
            ('venera_network_favorite', {'action': 'add', 'sourceKey': 's'}),
        ):
            with self.assertRaises(mcp_tools.ToolError, msg=(name, args)):
                build(name, args)
        readable = {t['name'] for t in mcp_tools.visible_tools(read_only=True)}
        self.assertTrue({'venera_network_favorites', 'venera_comments'} <= readable)
        self.assertFalse({'venera_network_favorite', 'venera_comment',
                          'venera_comic_reaction'} & readable)

    def test_command_tables_match_the_worker(self):
        # Read-only tokens are checked with these tables. A flag missing here
        # shifts the parsed command, and a write command listed here gets through.
        lib = Path(__file__).resolve().parent.parent / 'lib' / 'headless'
        cli = (lib / 'cli.dart').read_text(encoding='utf-8')
        queue = (lib / 'service_queue.dart').read_text(encoding='utf-8')

        def table(text, name):
            body = re.search(r'static const ' + name + r' = \{(.*?)\n  \};', text, re.S).group(1)
            return set(re.findall(r"'([^']+)'", body))

        self.assertEqual(mcp_tools._FLAGS, table(cli, '_flags'))
        specs = set(re.findall(r"^    '([a-z -]+)': \(", cli, re.M))
        self.assertGreater(len(specs), 60)
        self.assertEqual(mcp_tools._SINGLE_COMMANDS, {c for c in specs if ' ' not in c})
        self.assertLessEqual(mcp_tools.READ_COMMANDS, table(queue, '_reads') & specs)

    def test_image_results_become_image_content(self):
        result = mcp_tools.tool_result({'state': 'completed', 'result': {
            'status': 'success', 'data': {'page': 1, 'image': {
                'mimeType': 'image/png', 'base64': 'iVBORw0KGgo='}}}})
        self.assertFalse(result['isError'])
        self.assertEqual(result['content'][0],
                         {'type': 'image', 'data': 'iVBORw0KGgo=', 'mimeType': 'image/png'})
        self.assertEqual(json.loads(result['content'][1]['text']), {'page': 1})

    def test_unviewable_images_are_reported_instead_of_sent(self):
        result = mcp_tools.tool_result({'state': 'completed', 'result': {
            'status': 'success', 'data': {'page': 1, 'image': {
                'mimeType': 'image/avif', 'base64': 'AAAA'}}}})
        self.assertTrue(result['isError'])
        self.assertEqual([c['type'] for c in result['content']], ['text'])
        self.assertIn('image/avif', result['content'][0]['text'])

    def test_read_only_tokens_keep_image_tools(self):
        names = {t['name'] for t in mcp_tools.visible_tools(read_only=True)}
        self.assertTrue({'venera_comic_image', 'venera_comic_pages', 'venera_explore',
                         'venera_updates'} <= names)
        self.assertFalse({'venera_favorite', 'venera_favorite_folder',
                          'venera_source_manage'} & names)

    def test_stdio_server_round_trip(self):
        import io
        import mcp_server

        class FakeGateway:
            read_only = False

            def run(self, name, args):
                return {'state': 'completed', 'result': {'status': 'success',
                                                        'data': {'args': args}}}

        stdin = io.StringIO('\n'.join([
            json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {}}),
            json.dumps({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
            json.dumps({'jsonrpc': '2.0', 'id': 2, 'method': 'tools/call', 'params': {
                'name': 'venera_comic', 'arguments': {'sourceKey': 's', 'comicId': '1'}}}),
        ]) + '\n')
        stdout = io.StringIO()
        mcp_server.serve(FakeGateway(), stdin, stdout)
        lines = [json.loads(line) for line in stdout.getvalue().splitlines()]
        self.assertEqual(len(lines), 2)
        self.assertEqual(lines[0]['result']['serverInfo']['name'], 'venera-netmatic')
        self.assertEqual(json.loads(lines[1]['result']['content'][0]['text']),
                         {'args': ['comic', 'get', 's', '--', '1']})


if __name__ == '__main__':
    unittest.main()
