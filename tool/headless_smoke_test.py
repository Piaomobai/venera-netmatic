#!/usr/bin/env python3
"""Exercise a compiled desktop CLI against an isolated profile and loopback DAV.
No real source, account or NAS is used. Run with --executable and --profile-root.
"""
import argparse
import base64
import datetime
import hashlib
import http.server
import json
import os
import pathlib
import random
import shutil
import signal
import sqlite3
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request
import zlib
from xml.sax.saxutils import escape

PNG = base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jN1sAAAAASUVORK5CYII=')
SOURCE = r'''
class Fixture extends ComicSource {
  name = "CLI Fixture";
  key = "fixture";
  version = "1.0.0";
  minAppVersion = "1.0.0";
  explore = [];
  url = "http://127.0.0.1:PORT/source.js";
  async init() { await new Promise(resolve => setTimeout(resolve, 30)); this.ready = true; }
  search = { load: async (query, options, page) => {
    if (!this.ready) throw "not initialized";
    return {comics: [{id: "book", title: query, cover: "http://127.0.0.1:PORT/image.png", tags: [], description: "fixture"}], maxPage: 3};
  }};
  comic = {
    loadInfo: async (id) => {
      if (!this.ready) throw "not initialized";
      if (id === "missing") throw "not found";
      return {title: "Fixture book", subTitle: "Fixture author", cover: "http://127.0.0.1:PORT/image.png",
        description: "local fixture", tags: {author: ["Fixture author"]}, chapters: {one: "One"}};
    },
    loadEp: async (id, ep) => ({images: ["http://127.0.0.1:PORT/image.png?1", "http://127.0.0.1:PORT/image.png?2"]})
  };
  settings = {
    quality: {title: "Quality", type: "select", default: "high",
      options: [{value: "high"}, {value: "low", text: "Low"}]},
    domain: {title: "Domain", type: "input", default: "a.example", validator: "^[a-z.]+$"}
  }
}
'''
# The other smoke tests replace lines of SOURCE, so what only this one needs is added here.
SMOKE_SOURCE = SOURCE
for _old, _new in (
        ('title: "Fixture book"', 'title: id === "locale" ? APP.locale : "Fixture book"'),
        ('maxPage: 3}', 'maxPage: query === "unknown pages" ? undefined / 10 : 3}'),
        ('({images: [', '({images: id === "large" ? ["http://127.0.0.1:PORT/large.png", "http://127.0.0.1:PORT/page.avif"] : [')):
    assert SMOKE_SOURCE.count(_old) == 1, _old
    SMOKE_SOURCE = SMOKE_SOURCE.replace(_old, _new)

def noise_png(side):
    """A PNG that does not compress: about 3 * side * side bytes."""
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    rows = b''.join(b'\0' + random.Random(row).randbytes(side * 3) for row in range(side))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', side, side, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b''))


LARGE_PAGE = noise_png(620)  # 1.1 MB, just below the size at which pages are shrunk
# Only the header matters: the box size of an AVIF differs between encoders.
AVIF_PAGE = b'\0\0\0\x20ftypavif' + bytes(500)

class Dav(http.server.BaseHTTPRequestHandler):
    files = {}
    dirs = {'/'}
    fail_backup = False
    image_delay = 0
    lock = threading.RLock()

    def log_message(self, *_):
        pass

    def path_key(self, raw=None):
        return urllib.parse.unquote(urllib.parse.urlsplit(raw or self.path).path).rstrip('/') or '/'

    def reply(self, status, data=b'', headers=None):
        self.send_response(status)
        self.send_header('Content-Length', str(len(data)))
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if self.command != 'HEAD':
            self.wfile.write(data)

    def do_GET(self):
        key = self.path_key()
        if key == '/image.png':
            time.sleep(self.image_delay)
            return self.reply(200, PNG, {'Content-Type': 'image/png'})
        if key in ('/large.png', '/page.avif'):
            return self.reply(200, LARGE_PAGE if key == '/large.png' else AVIF_PAGE)
        with self.lock:
            data = self.files.get(key)
        self.reply(404 if data is None else 200, data or b'')

    def do_HEAD(self):
        self.do_GET()

    def do_OPTIONS(self):
        self.reply(200, headers={'DAV': '1, 2',
            'Allow': 'OPTIONS, GET, HEAD, PUT, DELETE, MKCOL, PROPFIND, MOVE'})

    def do_MKCOL(self):
        with self.lock:
            key = self.path_key()
            existing = key in self.dirs
            self.dirs.add(key)
        self.reply(405 if existing else 201)

    def do_PUT(self):
        data = self.rfile.read(int(self.headers.get('Content-Length', '0')))
        key = self.path_key()
        if self.fail_backup and key.endswith(('.venera', '.venera.uploading')):
            return self.reply(503)
        with self.lock:
            self.files[key] = data
        self.reply(201)

    def do_DELETE(self):
        key = self.path_key()
        with self.lock:
            for item in list(self.files):
                if item == key or item.startswith(key + '/'):
                    del self.files[item]
            self.dirs.discard(key)
        self.reply(204)

    def do_MOVE(self):
        key, target = self.path_key(), self.path_key(self.headers['Destination'])
        with self.lock:
            if key not in self.files:
                return self.reply(404)
            # Like Apache mod_dav: no overwrite unless asked.
            if target in self.files and self.headers.get('Overwrite', 'T').upper() == 'F':
                return self.reply(412)
            self.files[target] = self.files.pop(key)
        self.reply(201)

    def do_PROPFIND(self):
        self.rfile.read(int(self.headers.get('Content-Length', '0')))
        key = self.path_key()
        with self.lock:
            if key not in self.dirs and key not in self.files:
                return self.reply(404)
            # Like Apache mod_dav, a file addressed as a folder does not exist.
            if key in self.files and urllib.parse.urlsplit(self.path).path.endswith('/'):
                return self.reply(404)
            paths = [key]
            if self.headers.get('Depth') != '0':
                prefix = '' if key == '/' else key
                paths += sorted(p for p in self.dirs | self.files.keys()
                                if p != key and p.startswith(prefix + '/')
                                and '/' not in p[len(prefix) + 1:])
            responses = []
            for item in paths:
                directory = item in self.dirs
                href = urllib.parse.quote(item + ('/' if directory and item != '/' else ''))
                data = self.files.get(item, b'')
                resource = '<d:collection/>' if directory else ''
                responses.append(f'''<d:response><d:href>{escape(href)}</d:href><d:propstat><d:prop>
<d:resourcetype>{resource}</d:resourcetype><d:getcontentlength>{len(data)}</d:getcontentlength>
<d:getlastmodified>Mon, 02 Nov 2026 00:00:00 GMT</d:getlastmodified>
<d:getetag>"{hashlib.md5(data).hexdigest()}"</d:getetag>
</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>''')
        body = ('<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">' + ''.join(responses) + '</d:multistatus>').encode()
        self.reply(207, body, {'Content-Type': 'application/xml; charset=utf-8'})


def check_settings(executable, root, profile, run, port, api_script):
    """Configure a profile that starts with no NAS and no WebDAV."""
    path = profile(root.name)
    (path / 'appdata.json').write_text(json.dumps({'settings': {}, 'searchHistory': []}))
    account = path.parent / 'account.json'
    account.write_text(json.dumps({'username': 'fixture', 'password': 'cli-secret'}))
    account.chmod(0o600)
    url = f'http://127.0.0.1:{port}'
    credentials = ('--credentials-file', str(account))

    added = run(path, 'nas', 'add', 'webdav', 'Added', url, '--test', *credentials)['data']
    assert added['isDefault'] and added['hasPassword'] and 'cli-secret' not in json.dumps(added)
    assert run(path, 'nas', 'update', added['id'], '--path', 'Comics')['data']['remotePath'] == 'Comics'
    run(path, 'nas', 'test', added['id'])
    run(path, 'nas', 'add', 'ftp', 'Closed', '127.0.0.1', '--port', '1', '--test', code=1)
    assert len(run(path, 'nas', 'list')['data']['connections']) == 1

    run(path, 'webdav', 'set', url + '/settings-sync', '--test', code=1)
    assert not run(path, 'webdav', 'get')['data']['configured']
    Dav.dirs.add('/settings-sync')
    run(path, 'webdav', 'set', url + '/settings-sync', '--test', *credentials)
    assert run(path, 'webdav', 'test')['data']['backups'] == 0
    run(path, 'webdav', 'up')
    assert run(path, 'webdav', 'test')['data']['backups'] == 1

    assert run(path, 'settings', 'set', 'downloadThreads', '2')['data']['value'] == 2
    assert run(path, 'settings', 'get', 'downloadThreads')['data']['value'] == 2
    names = [s['key'] for s in run(path, 'settings', 'list', '--source', 'fixture')['data']['settings']]
    assert names == ['quality', 'domain'], names
    run(path, 'settings', 'set', 'quality', 'low', '--source', 'fixture')
    run(path, 'settings', 'set', 'domain', 'B!', '--source', 'fixture', code=2)
    assert run(path, 'settings', 'get', 'quality', '--source', 'fixture')['data']['value'] == 'low'
    run(path, 'settings', 'reset', 'quality', '--source', 'fixture')
    assert run(path, 'settings', 'get', 'quality', '--source', 'fixture')['data']['value'] == 'high'

    tokens = {'write': 'w' * 40, 'read': 'r' * 40}
    for name, token in tokens.items():
        (path.parent / f'{name}-token').write_text(token)
    config = path.parent / 'profiles.json'
    config.write_text(json.dumps({'profiles': {'reader': {'readOnly': True}},
        'tokens': [{'tokenFile': str(path.parent / 'read-token'), 'profile': 'reader'}]}))
    socket_path = str(path.parent / 'ipc' / 'w.sock')
    worker = subprocess.Popen([executable, '--headless', '--json', '--data-dir', str(path),
        'service', 'serve', '--socket', socket_path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    gateway = None
    try:
        assert json.loads(worker.stdout.readline())['data']['state'] == 'ready'
        gateway = subprocess.Popen([sys.executable, api_script, '--socket', socket_path,
            '--token-file', str(path.parent / 'write-token'), '--config-file', str(config),
            '--port', '0'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        base = f"http://127.0.0.1:{json.loads(gateway.stdout.readline())['port']}"

        def post(route, body, token='write', status=200):
            request = urllib.request.Request(base + route, json.dumps(body).encode(),
                {'Authorization': f'Bearer {tokens[token]}', 'Content-Type': 'application/json'})
            try:
                with urllib.request.urlopen(request, timeout=60) as response:
                    got, data = response.status, json.load(response)
            except urllib.error.HTTPError as error:
                got, data = error.code, json.load(error)
            assert got == status, (body.get('args') or body.get('method'), got, data)
            return data

        def command(*args, secrets=None, **kwargs):
            body = {'args': list(args)}
            if secrets is not None:
                body['secrets'] = secrets
            return post('/v1/commands?wait=30', body, **kwargs)

        secrets = {'username': 'fixture', 'password': 'api-secret'}
        result = command('nas', 'add', 'webdav', 'API', url, '--test', secrets=secrets)
        nas = result['data']['result']['data']
        assert nas['hasPassword'] and 'api-secret' not in json.dumps(result)
        result = command('webdav', 'set', url + '/api-sync', secrets=secrets)
        assert result['data']['result']['data']['hasPassword']
        call = post('/mcp', {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {
            'name': 'venera_command', 'arguments': {'args': ['nas', 'update', nas['id'], '--name', 'MCP'],
                'secrets': {'password': 'mcp-secret'}}}})
        assert not call['result']['isError'] and 'mcp-secret' not in json.dumps(call), call
        listed = command('settings', 'list', token='read')['data']['result']['data']['settings']
        assert any(item['key'] == 'proxy' for item in listed)
        assert command('nas', 'get', nas['id'], token='read')['data']['result']['data']['name'] == 'MCP'
        assert command('search', 'fixture', 'unknown pages')['data']['state'] == 'completed'
        # A page of about 1 MB fits one HTTP and one MCP answer.
        for number, page in ((1, LARGE_PAGE), (2, AVIF_PAGE)):
            args = ['comic', 'image', 'fixture', 'large', '--chapter', 'one', '--page', str(number)]
            shown = command(*args)['data']['result']
            assert base64.b64decode(shown['data']['image']['base64']) == page, (number, shown.get('code'))
            call = post('/mcp', {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {
                'name': 'venera_command', 'arguments': {'args': args}}})
            content = call['result']['content']
            if number == 1:
                assert base64.b64decode(content[0]['data']) == page, content[0].get('text')
            else:  # AI clients cannot show AVIF: say so instead of sending it
                assert [item['type'] for item in content] == ['text'] and 'image/avif' in content[0]['text'], content
        for args in (['settings', 'set', 'sni', 'false'], ['nas', 'remove', nas['id'], '--yes'],
                     ['webdav', 'clear', '--yes']):
            command(*args, token='read', status=403)
        result = command('nas', 'remove', nas['id'], '--yes')
        assert result['data']['state'] == 'completed'
        stored = (path / 'appdata.json').read_text()
        assert 'api-secret' in stored  # the new WebDAV account
        for name in ('service_requests.json', 'jobs.json'):
            journal = path / name
            text = journal.read_text() if journal.exists() else ''
            assert 'api-secret' not in text and 'mcp-secret' not in text, name
    finally:
        for process in (gateway, worker):
            if process is not None:
                process.terminate()
                process.wait(timeout=15)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--executable', required=True)
    parser.add_argument('--profile-root', required=True)
    parser.add_argument('--api-script', default=str(
        pathlib.Path(__file__).resolve().parent.parent / 'docker' / 'api_server.py'))
    options = parser.parse_args()
    executable = str(pathlib.Path(options.executable).resolve())
    root = pathlib.Path(options.profile_root)
    root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='venera-cli-smoke-', dir=root) as scratch:
        scratch = pathlib.Path(scratch)
        server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Dav)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        port = server.server_port
        passed = []

        def profile(name):
            path = scratch / name
            (path / 'comic_source').mkdir(parents=True)
            (path / 'comic_source' / 'fixture.js').write_text(SMOKE_SOURCE.replace('PORT', str(port)))
            settings = {'webdav': [f'http://127.0.0.1:{port}', 'fixture', 'fixture-password'],
                'nasConnections': [{'id': 'nas', 'name': 'Fixture NAS', 'protocol': 'webdav',
                    'host': f'http://127.0.0.1:{port}', 'username': 'fixture', 'password': 'fixture-password',
                    'remotePath': 'Venera'}]}
            (path / 'appdata.json').write_text(json.dumps({'settings': settings, 'searchHistory': []}))
            return path

        first, second = profile('first'), profile('second')

        def argv(path, *args):
            return [executable, '--headless', '--json', '--data-dir', str(path), *args]

        def decode(stdout):
            # Every stdout line must be JSON, including in debug mode.
            values = []
            for line in stdout.splitlines():
                if not line:
                    continue
                try:
                    values.append(json.loads(line))
                except json.JSONDecodeError as error:
                    raise AssertionError(f'Non-JSON CLI output: {line!r}') from error
            assert values, 'No CLI result'
            return values

        def run(path, *args, code=0, timeout=45, env=None):
            result = subprocess.run(argv(path, *args), capture_output=True, text=True, timeout=timeout, env=env)
            values = decode(result.stdout)
            assert result.returncode == code, (args, result.returncode, values[-1], result.stderr[-1500:])
            return values[-1]

        try:
            assert run(first, 'help')['status'] == 'success'
            assert run(first, 'library', 'list', '--queue-timeout', '1', code=2)['code'] == 'invalid_arguments'
            sources = run(first, 'sources', 'list')['data']
            assert sources['sources'], sources
            searched = run(first, 'search', 'fixture', '中文', '--page', '2')['data']
            assert searched['maxPage'] == 3
            assert 'description' not in searched['items'][0]
            assert run(first, 'search', 'fixture', '中文', '--page', '2',
                       '--with-description')['data']['items'][0]['description'] == 'fixture'
            assert run(first, 'comic', 'chapters', 'fixture', 'book')['data']['chapters'] == {'one': 'One'}
            assert run(first, 'comic', 'get', 'fixture', 'missing', code=1)['code'] == 'source_error'
            detail = run(first, 'comic', 'get', 'fixture', 'book')['data']
            assert 'description' not in detail and 'comments' not in detail
            assert run(first, 'comic', 'get', 'fixture', 'book',
                       '--with-description')['data']['description'] == 'local fixture'
            passed.append('JSON protocol, source initialization, search, details and errors')
            # Containers and servers often set no language; sources pick titles by it.
            plain = {k: v for k, v in os.environ.items() if k not in ('LANG', 'LANGUAGE') and not k.startswith('LC_')}
            for language, expected in (({}, 'en_US'), ({'LANG': 'C.UTF-8'}, 'en_US'), ({'LC_ALL': 'POSIX'}, 'en_US'),
                                       ({'LANG': 'zh_TW.UTF-8'}, 'zh_TW')):
                shown = run(first, 'comic', 'get', 'fixture', 'locale', env=plain | language)['data']['title']
                assert shown == expected, (language, shown)
            passed.append('System language passed to sources, English when none is set')
            listing = run(first, 'nas', 'list')
            assert 'fixture-password' not in json.dumps(listing)
            passed.append('NAS connection redaction')
            queued = run(first, 'downloads', 'add', 'fixture', 'book', '--enqueue-only')
            job = queued['data']['jobId']
            assert queued['status'] == 'queued'
            assert run(first, 'jobs', 'get', job)['data']['state'] == 'queued'
            assert len(run(first, 'downloads', 'list')['data']['tasks']) == 1
            assert run(first, 'downloads', 'run')['data']['completed'] == 1
            assert run(first, 'jobs', 'get', job)['data']['state'] == 'completed'
            assert run(first, 'library', 'list')['data']['total'] == 1
            assert run(second, 'library', 'list')['data']['total'] == 0
            assert not run(first, 'downloads', 'list')['data']['tasks']
            passed.append('Durable queue, resumed download, final completion and profile isolation')
            run(first, 'nas', 'test', 'nas')
            run(first, 'nas', 'upload', 'nas')
            assert run(second, 'nas', 'library', 'nas')['data']['total'] == 1
            # A changed remote page is replaced in place, keeping a backup.
            page = next(path for path in Dav.files if '/library/' in path and path.endswith('/0.png'))
            original = Dav.files[page]
            Dav.files[page] = b'damaged'
            assert run(first, 'nas', 'upload', 'nas')['data']['result']['uploadedFiles'] >= 1
            assert Dav.files[page] == original
            lock = '/Venera/_venera/write.lock'
            assert lock not in Dav.dirs
            Dav.dirs.add(lock)
            previous = dict(Dav.files)
            busy = run(first, 'nas', 'upload', 'nas', code=1)
            assert busy['code'] == 'nas_unlock_required' and not busy['retryable'], busy
            assert Dav.files == previous and lock in Dav.dirs
            # A live writer's lock is worth retrying after the suggested wait.
            Dav.files[lock + '.json'] = json.dumps({'lockId': 'live', 'device': 'busy',
                'heartbeatAt': datetime.datetime.now(datetime.timezone.utc).isoformat()}).encode()
            busy = run(first, 'nas', 'upload', 'nas', code=1)
            assert busy['code'] == 'nas_locked' and busy['retryable'], busy
            assert busy['retryAfterMs'] == 60000, busy
            del Dav.files[lock + '.json']
            # A lock without holder details never expires and needs confirmation.
            info = run(first, 'nas', 'lock', 'nas')['data']
            assert info['locked'] and not info['autoExpires'], info
            assert run(first, 'nas', 'unlock', 'nas', code=2)['code'] == 'confirmation_required'
            assert run(first, 'nas', 'unlock', 'nas', '--yes')['data']['removed']
            assert lock not in Dav.dirs
            assert not run(first, 'nas', 'lock', 'nas')['data']['locked']
            # A writer that stopped refreshing for over ten minutes is taken over.
            Dav.dirs.add(lock)
            Dav.files[lock + '.json'] = json.dumps({'lockId': 'stale', 'device': 'gone',
                'startedAt': '2026-01-01T00:00:00Z', 'heartbeatAt': '2026-01-01T00:00:00Z'}).encode()
            info = run(first, 'nas', 'lock', 'nas')['data']
            assert info['stale'] and info['holder']['device'] == 'gone', info
            # Takeover first re-reads the holder after one heartbeat (75 s).
            run(first, 'nas', 'upload', 'nas', timeout=150)
            assert lock not in Dav.dirs and lock + '.json' not in Dav.files
            passed.append('NAS lock status, confirmed unlock and stale lock takeover')
            page = next(path for path in Dav.files if '/library/' in path and path.endswith('/0.png'))
            original = Dav.files.pop(page)
            assert run(second, 'nas', 'download', 'nas', 'fixture', 'book', code=1)['status'] == 'error'
            assert run(second, 'library', 'list')['data']['total'] == 0
            Dav.files[page] = original
            assert run(second, 'nas', 'download', 'nas', 'fixture', 'book')['data']['result']['verified']
            passed.append('NAS exclusive writer, missing page rejection and successful retry')
            assert run(second, 'library', 'list')['data']['total'] == 1
            passed.append('NAS upload, index query, checksum validation and download')
            source_path = first / 'comic_source' / 'fixture.js'
            source_path.write_text(source_path.read_text().replace(
                'chapters: {one: "One"}', 'chapters: {one: "One", two: "Two"}'))
            incremental = run(first, 'scheduler', 'create', 'incrementalDownload',
                '--schedule', '{"type":"interval","intervalSeconds":3600}',
                '--config', '{"scope":"library","nasConnectionId":"nas"}')['data']['id']
            result = run(first, 'scheduler', 'run', incremental)
            assert result['data']['failed'] == 0
            assert set(run(first, 'library', 'list')['data']['items'][0]['downloadedChapters']) == {'one', 'two'}
            assert set(run(second, 'nas', 'library', 'nas')['data']['items'][0]['downloadedChapters']) == {'one', 'two'}
            run(first, 'scheduler', 'delete', incremental)
            passed.append('Scheduled incremental download waits for local commit and NAS upload')
            def appdata(path):
                return json.loads((path / 'appdata.json').read_text())

            initial = appdata(first)
            initial['searchHistory'] = ['sync-fixture']
            (first / 'appdata.json').write_text(json.dumps(initial))
            configuration = profile('configuration')
            assert run(first, 'webdav', 'up')['data']['result']['synchronized']
            assert appdata(first)['settings']['dataVersion'] == 1
            assert run(configuration, 'webdav', 'down')['data']['result']['synchronized']
            assert appdata(configuration)['searchHistory'] == ['sync-fixture']
            assert appdata(configuration)['settings']['dataVersion'] == 1
            assert not run(configuration, 'webdav', 'down')['data']['result']['synchronized']
            assert run(configuration, 'sources', 'list')['data']['sources']
            Dav.fail_backup = True
            assert run(first, 'webdav', 'up', code=1)['status'] == 'error'
            assert appdata(first)['settings']['dataVersion'] == 1
            Dav.fail_backup = False
            run(first, 'webdav', 'up')
            assert appdata(first)['settings']['dataVersion'] == 2
            assert run(configuration, 'webdav', 'down')['data']['result']['synchronized']
            assert appdata(configuration)['settings']['dataVersion'] == 2
            passed.append('WebDAV 0→1, repeated pull, failed upload, restart and 1→2')
            ids = []
            for name in ['one', 'two']:
                result = run(first, 'scheduler', 'create', 'nasSync', '--name', name,
                    '--schedule', '{"type":"interval","intervalSeconds":3600}', '--config', '{"nasConnectionId":"nas"}')
                ids.append(result['data']['id'])
            with sqlite3.connect(first / 'scheduler.db') as database:
                database.execute('UPDATE scheduled_tasks SET next_run_at = 1')
            result = run(first, 'scheduler', 'rundue')
            assert result['data']['executed'] == 2
            assert result['data']['failed'] == 0
            assert len(run(first, 'scheduler', 'history', ids[0])['data']['runs']) == 1
            run(first, 'scheduler', 'disable', ids[0])
            run(first, 'scheduler', 'enable', ids[0])
            run(first, 'scheduler', 'update', ids[0], '--name', 'renamed')
            passed.append('Scheduler CRUD, due batch and persisted history')
            # Installing, updating and removing a source from the configured list.
            managed = profile('managed')
            state = appdata(managed)
            state['settings']['comicSourceListUrl'] = f'http://127.0.0.1:{port}/index.json'
            (managed / 'appdata.json').write_text(json.dumps(state))
            script = SOURCE.replace('PORT', str(port)).replace('"fixture"', '"listed"', 1) \
                .replace('source.js', 'listed.js').replace('class Fixture', 'class Listed')
            def offer(version, content):
                Dav.files['/index.json'] = json.dumps([
                    {'name': 'Listed', 'fileName': 'listed.js', 'key': 'listed', 'version': version}]).encode()
                Dav.files['/listed.js'] = content.encode()
            offer('1.0.0', script)
            assert run(managed, 'sources', 'available')['data']['items'][0]['installed'] is False
            assert run(managed, 'sources', 'install', 'listed')['data']['version'] == '1.0.0'
            assert run(managed, 'sources', 'install', 'listed')['status'] == 'skipped'
            assert run(managed, 'sources', 'install', 'absent', code=1)['code'] == 'not_found'
            # A broken download must leave the installed version in place.
            offer('1.1.0', 'not a source')
            assert run(managed, 'sources', 'available')['data']['updateCount'] == 1
            run(managed, 'sources', 'update', 'listed', code=1)
            assert run(managed, 'search', 'listed', 'x')['data']['items']
            offer('1.1.0', script.replace('version = "1.0.0"', 'version = "1.1.0"'))
            assert run(managed, 'sources', 'update', 'listed')['data']['version'] == '1.1.0'
            assert run(managed, 'sources', 'available')['data']['updateCount'] == 0
            pages = run(managed, 'comic', 'pages', 'listed', 'book')['data']
            assert pages['totalPages'] == 2 and not pages['local'], pages
            image = run(managed, 'comic', 'image', 'listed', 'book', '--page', '2')['data']
            assert base64.b64decode(image['image']['base64']) == PNG, image
            assert run(first, 'comic', 'pages', 'fixture', 'book')['data']['local']
            run(managed, 'favorites', 'add', 'listed', 'book', '--folder', 'A', '--create-folder')
            assert run(managed, 'favorites', 'create-folder', 'a', code=1)['code'] == 'already_exists'
            run(managed, 'favorites', 'create-folder', 'B')
            run(managed, 'favorites', 'move', 'listed', 'book', '--folder', 'A', '--to', 'B')
            assert run(managed, 'favorites', 'find', 'listed', 'book')['data']['folders'] == ['B']
            assert run(managed, 'updates', 'status', '--folder', 'B')['data']['summary']['neverChecked'] == 1
            run(managed, 'sources', 'remove', 'listed')
            assert [s['key'] for s in run(managed, 'sources', 'list')['data']['sources']] == ['fixture']
            assert run(managed, 'favorites', 'find', 'listed', 'book')['data']['favorited']
            passed.append('Source install, failed and good update, removal, page images and favorites')
            # A source from the app itself. Only a script that is really newer
            # may replace it, taken from where the list points.
            shipped = {s['key']: s for s in run(managed, 'sources', 'available', '--builtin',
                                                '--limit', '200')['data']['items']}
            version = shipped['yymanhua']['version']
            assert run(managed, 'sources', 'install', '--builtin', 'yymanhua')['data']['version'] == version
            installed = managed / 'comic_source' / 'yymanhua.js'
            original = installed.read_text(encoding='utf-8')
            def list_newer(content):
                Dav.files['/index.json'] = json.dumps([
                    {'name': 'YY', 'fileName': 'listed.js', 'key': 'yymanhua', 'version': '99.0.0'}]).encode()
                Dav.files['/listed.js'] = content.encode()
            other = original.split('\n', 1)[1]
            assert f'version = "{version}"' in other
            list_newer(other.replace(f'version = "{version}"', 'version = "0.9.0"'))
            assert run(managed, 'sources', 'update', 'yymanhua')['data']['version'] == version
            assert installed.read_text(encoding='utf-8') == original
            list_newer(other.replace(f'version = "{version}"', 'version = "99.0.0"'))
            assert run(managed, 'sources', 'update', 'yymanhua')['data']['version'] == '99.0.0'
            if sys.platform == 'linux':
                # Every shipped script must load in the program that ships it.
                everything = profile('everything')
                for script_file in (pathlib.Path(executable).parent / 'data/flutter_assets/comic_sources').glob('*.js'):
                    shutil.copy(script_file, everything / 'comic_source')
                loaded = run(everything, 'sources', 'list')['data']
                assert loaded['loadErrors'] == {}, loaded['loadErrors']
                missing = {k for k, s in shipped.items() if s['shipped']} - {s['key'] for s in loaded['sources']}
                assert not missing, missing
            passed.append('Built-in sources: all load, install, and update only to something newer')
            check_settings(executable, scratch / 'settings', profile, run, port,
                           options.api_script)
            passed.append('NAS, WebDAV, app and source settings from the CLI, HTTP API and MCP')
            passed.append('A 1 MB page, an AVIF page and an unknown page count over HTTP and MCP')
            # Keep stdout unbuffered when mixing readline() and communicate().
            # TextIOWrapper may prefetch subsequent JSON lines, which
            # communicate() then bypasses while reading the pipe directly.
            daemon = subprocess.Popen(argv(first, 'scheduler', 'serve'), stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL, bufsize=0)
            try:
                ready = json.loads(daemon.stdout.readline())
                assert ready['data']['state'] == 'ready'
                assert run(first, 'library', 'list', code=3)['code'] == 'app_busy'
                daemon.send_signal(signal.SIGTERM)
                stdout, _ = daemon.communicate(timeout=15)
                assert decode(stdout.decode())[-1]['code'] == 'cancelled'
                assert daemon.returncode == 130
            finally:
                if daemon.poll() is None:
                    daemon.kill()
                    daemon.wait()
            assert run(first, 'library', 'list')['status'] == 'success'
            passed.append('Concurrent process exclusion, daemon cancellation and lock release')
            # Cancel during a real delayed image request, then resume the saved queue.
            third = profile('cancel-download')
            run(third, 'downloads', 'add', 'fixture', 'book', '--enqueue-only')
            Dav.image_delay = 1.5
            transfer = subprocess.Popen(argv(third, 'downloads', 'run'), stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL, bufsize=0)
            try:
                progress = json.loads(transfer.stdout.readline())
                assert progress['status'] == 'running'
                transfer.send_signal(signal.SIGTERM)
                stdout, _ = transfer.communicate(timeout=15)
                assert decode(stdout.decode())[-1]['code'] == 'cancelled'
                assert transfer.returncode == 130
            finally:
                Dav.image_delay = 0
                if transfer.poll() is None:
                    transfer.kill()
                    transfer.wait()
            assert run(third, 'downloads', 'list')['data']['tasks']
            assert run(third, 'downloads', 'run')['data']['completed'] == 1
            passed.append('Real in-flight download cancellation, settled writes and resumed completion')
            print(json.dumps({'passed': len(passed), 'checks': passed}, ensure_ascii=False, indent=2))
        finally:
            server.shutdown()
            server.server_close()


if __name__ == '__main__':
    main()
