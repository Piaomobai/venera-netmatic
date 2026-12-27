#!/usr/bin/env python3
"""Run the local library commands of a built app.

    xvfb-run -a python3 tool/headless_library_smoke.py --profile-root /tmp/lib \\
        --executable build/linux/x64/release/bundle/venera_netmatic

Covers import, export, disk usage, delete and restore with the one-shot CLI,
then pausing and reordering downloads, image favorites and the MCP tools
through the worker and the HTTP gateway. Everything is made up and local.
"""
import argparse
import contextlib
import http.server
import json
from pathlib import Path
import secrets
import signal
import sqlite3
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
import zipfile
import zlib

from headless_smoke_test import Dav, SOURCE

ROOT = Path(__file__).resolve().parent.parent


def check(condition, *context):
    if not condition:
        raise AssertionError(' '.join(str(c) for c in context))


def png(width, height, shade):
    def chunk(kind, data):
        return (struct.pack('>I', len(data)) + kind + data
                + struct.pack('>I', zlib.crc32(kind + data)))
    rows = (b'\x00' + bytes([shade, 255 - shade, 128]) * width) * height
    return (b'\x89PNG\r\n\x1a\n'
            + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b''))


def pages(folder, count):
    folder.mkdir(parents=True, exist_ok=True)
    for i in range(1, count + 1):
        (folder / f'{i}.png').write_bytes(png(20, 30, i * 40))


class Cli:
    def __init__(self, binary, profile):
        self.base = [binary, '--headless', '--json', '--data-dir', str(profile)]

    def __call__(self, *args, code=None, status=None):
        done = subprocess.run(self.base + list(args), text=True,
                              capture_output=True, timeout=180)
        lines = [l for l in done.stdout.splitlines() if l.startswith('{')]
        check(lines, args, 'no output', done.returncode, done.stderr[-2000:])
        result = json.loads(lines[-1])
        check(result.get('code') == code, args, result)
        check((done.returncode == 0) == (code is None), args, done.returncode, result)
        check(status is None or result['status'] == status, args, result)
        return result.get('data')


def run_cli(binary, temp, server):
    cli = Cli(binary, temp / 'profile')
    incoming = temp / 'incoming'
    pages(incoming / 'One', 3)
    pages(incoming / 'many' / '中文 Two' / 'ch1', 2)
    pages(incoming / 'many' / '中文 Two' / 'ch2', 3)
    pages(incoming / 'many' / 'Three', 1)
    archive = incoming / 'Archive Book.cbz'
    with zipfile.ZipFile(archive, 'w') as out:
        out.writestr('1.png', png(20, 30, 10))
        out.writestr('2.png', png(20, 30, 20))
    broken = incoming / 'broken' / 'bad.cbz'
    broken.parent.mkdir()
    broken.write_bytes(b'not a zip at all, only some text to fail on')

    one = cli('library', 'import', str(incoming / 'One'))['imported'][0]
    cli('library', 'import', str(incoming / 'One'), status='skipped')
    cli('library', 'import', str(incoming / 'many'), code='invalid_arguments')
    many = cli('library', 'import', str(incoming / 'many'), '--type', 'folders')
    check(len(many['imported']) == 2, many)
    two = next(c for c in many['imported'] if c['title'] == '中文 Two')
    check(two['chapters'] == 2, two)
    book = cli('library', 'import', str(archive))['imported'][0]
    check(book['title'] == 'Archive Book', book)
    cli('library', 'import', str(broken.parent), code='import_failed')
    cli('library', 'import', str(temp / 'nothing'), code='not_found')

    size = cli('library', 'size')
    check(size['comics'] == 4 and size['libraryBytes'] > 0, size)
    check([i['bytes'] for i in size['items']]
          == sorted((i['bytes'] for i in size['items']), reverse=True), size)
    detail = cli('library', 'size', 'local', two['id'])
    check([c['id'] for c in detail['chapters']] == ['ch1', 'ch2'], detail)

    exported = {}
    for comic in (one, two):
        for fmt in ('cbz', 'pdf', 'epub'):
            result = cli('library', 'export', 'local', comic['id'], '--format', fmt)
            path = Path(result['path'])
            check(path.parent == temp / 'profile' / 'exports', result)
            check(path.stat().st_size == result['bytes'] > 0, result)
            check(not Path(str(path) + '.part').exists(), result)
            exported[comic['id'], fmt] = path
    for comic, count in ((one, 3), (two, 5)):
        with zipfile.ZipFile(exported[comic['id'], 'cbz']) as out:
            images = [n for n in out.namelist()
                      if n.endswith('.png') and not n.startswith('cover')]
            check(len(images) == count, comic, out.namelist())
        with zipfile.ZipFile(exported[comic['id'], 'epub']) as out:
            images = [n for n in out.namelist()
                      if n.endswith('.png') and 'cover' not in n.lower()]
            check(len(images) == count, comic, out.namelist())
        data = exported[comic['id'], 'pdf'].read_bytes()
        check(data.startswith(b'%PDF') and data.count(b'/Subtype /Image') >= count,
              comic, data.count(b'/Subtype /Image'))
    again = cli('library', 'export', 'local', one['id'])
    check(again['path'].endswith('One (2).cbz'), again)
    check(cli('library', 'export', 'local', one['id'], '--replace')['path']
          .endswith('One.cbz'))
    target = temp / 'out' / 'my.cbz'
    cli('library', 'export', 'local', one['id'], '--output', str(target))
    cli('library', 'export', 'local', one['id'], '--output', str(target),
        code='already_exists')

    # What was exported can be imported on another device.
    other = Cli(binary, temp / 'other')
    moved = other('library', 'import', str(exported[two['id'], 'cbz']))
    check(moved['imported'][0]['title'] == '中文 Two'
          and moved['imported'][0]['chapters'] == 2, moved)

    # -- only one comic goes to the NAS
    nas = cli('nas', 'add', 'webdav', 'Dav',
              f'http://127.0.0.1:{server.server_port}', '--test')
    sent = cli('nas', 'upload', nas['id'], 'local', one['id'])['result']
    check(sent['uploadedFiles'] >= 3, sent)
    pages_sent = [name for name in Dav.files if name.endswith('.png')]
    check(pages_sent and all('/One/' in name for name in pages_sent), pages_sent)
    again = cli('nas', 'upload', nas['id'], 'local', one['id'])['result']
    check(again['uploadedFiles'] == 0 and again['skippedFiles'] >= 3, again)
    cli('nas', 'upload', nas['id'], 'local', 'missing', code='not_found')

    # -- an EhViewer download folder with its database
    pages(temp / 'eh' / 'download' / '1-gallery', 2)
    database = temp / 'eh' / 'export.db'
    with contextlib.closing(sqlite3.connect(database)) as db, db:
        db.execute('CREATE TABLE DOWNLOAD_LABELS (LABEL TEXT, TIME INTEGER)')
        db.execute('CREATE TABLE DOWNLOAD_DIRNAME (GID INTEGER, DIRNAME TEXT)')
        db.execute('CREATE TABLE DOWNLOADS (GID INTEGER, TITLE TEXT, TITLE_JPN TEXT,'
                   ' TIME INTEGER, CATEGORY INTEGER, LABEL TEXT, STATE INTEGER)')
        db.execute("INSERT INTO DOWNLOAD_LABELS VALUES ('read later', 1)")
        db.execute("INSERT INTO DOWNLOAD_DIRNAME VALUES (1, '1-gallery')")
        db.execute("INSERT INTO DOWNLOADS VALUES"
                   " (1, 'Eh Gallery', '', 0, 4, 'read later', 3)")
    eh = cli('library', 'import', str(temp / 'eh' / 'download'),
             '--ehviewer-db', str(database))
    check([c['title'] for c in eh['imported']] == ['Eh Gallery'], eh)
    cli('library', 'delete', 'local', eh['imported'][0]['id'], '--yes')

    directory = Path(two['directory'])
    cli('library', 'delete', 'local', two['id'], code='confirmation_required')
    cli('library', 'delete', 'local', two['id'], '--chapters', '["ch1"]', '--yes')
    check(not (directory / 'ch1').exists() and (directory / 'ch2').exists())
    cli('library', 'delete', 'local', two['id'], '--yes')
    check(not directory.exists(), directory)
    kept = Path(one['directory'])
    cli('library', 'delete', 'local', one['id'], '--keep-files', '--yes')
    check(kept.exists())
    restored = cli('library', 'restore')['imported']
    check([c['title'] for c in restored] == ['One'], restored)
    check(cli('history', 'clear', '--yes')['remaining'] == 0)
    cli('image-favorites', 'remove', 'local', '1', '--yes', code='not_found')

    # When the damaged library record is rebuilt from the folders, favorites
    # must still lead to the same comics.
    cli = Cli(binary, temp / 'rebuilt')
    for name in ('First', 'Second', 'Third'):
        pages(incoming / 'rebuild' / name, 1)
    ids = {c['title']: c['id'] for c in
           cli('library', 'import', str(incoming / 'rebuild'), '--type', 'folders')['imported']}
    first, *others = sorted(ids, key=lambda title: int(ids[title]))
    for title in others:
        cli('favorites', 'add', '--folder', 'F', '--create-folder', 'local', ids[title])
    cli('library', 'delete', 'local', ids[first], '--yes')
    (temp / 'rebuilt' / 'local.db').write_bytes(b'not a database' * 1000)
    cli('library', 'restore')
    listed = {c['id']: c['title'] for c in cli('library', 'list')['items']}
    check(sorted(listed.values()) == sorted(others), listed)
    saved = {c['id']: c['title'] for c in cli('favorites', 'list', '--folder', 'F')['items']}
    check(saved == listed, 'favorites lead to other comics', saved, listed)


def run_service(binary, temp, server):
    profile = temp / 'service'
    (profile / 'comic_source').mkdir(parents=True)
    source = SOURCE.replace(
        'loadEp: async (id, ep) => ({images: ["http://127.0.0.1:PORT/image.png?1", "http://127.0.0.1:PORT/image.png?2"]})',
        'loadEp: async (id, ep) => ({images: Array.from({length: 12}, (_, i) => "http://127.0.0.1:PORT/image.png?" + id + i)})')
    source = source.replace('title: "Fixture book"', 'title: "Book " + id')
    check('title: "Book " + id' in source and 'length: 12' in source, 'fixture changed')
    (profile / 'comic_source' / 'fixture.js').write_text(
        source.replace('PORT', str(server.server_port)))
    pages(temp / 'api-import' / 'Api Comic', 2)

    sock = temp / 's'
    token, reader = secrets.token_hex(32), secrets.token_hex(32)
    token_file = temp / 'token'
    token_file.write_text(token)
    token_file.chmod(0o600)
    reader_file = temp / 'reader'
    reader_file.write_text(reader)
    reader_file.chmod(0o600)
    config = temp / 'profiles.json'
    config.write_text(json.dumps({
        'profiles': {'reader': {'readOnly': True}},
        'tokens': [{'tokenFile': str(reader_file), 'profile': 'reader'}],
    }))

    with open(temp / 'worker.log', 'w') as log:
        worker = subprocess.Popen(
            [binary, '--headless', '--json', '--data-dir', str(profile),
             'service', 'serve', '--socket', str(sock)], stdout=log, stderr=log)
        gateway = None
        try:
            for _ in range(600):
                if sock.exists():
                    break
                check(worker.poll() is None, 'worker exited')
                time.sleep(0.1)
            port = 20000 + secrets.randbelow(20000)
            gateway = subprocess.Popen(
                [sys.executable, str(ROOT / 'docker' / 'api_server.py'),
                 '--socket', str(sock), '--token-file', str(token_file),
                 '--config-file', str(config), '--host', '127.0.0.1',
                 '--port', str(port)], stdout=log, stderr=log)
            base = f'http://127.0.0.1:{port}'

            def http_json(path, body=None, who=token):
                request = urllib.request.Request(
                    base + path, None if body is None else json.dumps(body).encode(),
                    {'Authorization': 'Bearer ' + who,
                     'Content-Type': 'application/json',
                     'Accept': 'application/json, text/event-stream'})
                for attempt in range(100):
                    try:
                        with urllib.request.urlopen(request, timeout=90) as response:
                            return response.status, json.load(response)
                    except urllib.error.HTTPError as error:
                        return error.code, json.load(error)
                    except urllib.error.URLError:
                        if attempt == 99:
                            raise
                        time.sleep(0.1)

            def submit(*args):
                code, response = http_json('/v1/commands', {'args': list(args)})
                check(code == 202, args, response)
                return response['data']['id']

            def wait(request_id, code=None):
                for _ in range(1200):
                    item = http_json('/v1/requests/' + request_id)[1]['data']
                    if item['state'] not in ('queued', 'running'):
                        result = item['result']
                        check(result.get('code') == code, item)
                        return result.get('data')
                    time.sleep(0.05)
                raise AssertionError('Request did not finish')

            def run(*args, code=None):
                return wait(submit(*args), code)

            def mcp(name, arguments, who=token):
                status, response = http_json('/mcp', {
                    'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call',
                    'params': {'name': name, 'arguments': arguments}}, who)
                result = response['result']
                return result['isError'], json.loads(result['content'][0]['text'])

            def queue():
                return run('downloads', 'list')['tasks']

            # -- pause and reorder while downloading
            for comic in ('a', 'b', 'c'):
                run('downloads', 'add', 'fixture', comic, '--enqueue-only')
            run('downloads', 'move', 'fixture', 'c', 'top')
            check([t['comicId'] for t in queue()] == ['c', 'a', 'b'], queue())
            run('downloads', 'move', 'fixture', 'c', 'bottom')
            # Long enough that a cannot finish before the commands below on a busy
            # machine; pausing cancels the waiting requests.
            Dav.image_delay = 4
            running = submit('downloads', 'run')
            for _ in range(100):
                if queue()[0]['state'] == 'running':
                    break
                time.sleep(0.05)
            check(queue()[0]['state'] == 'running', queue())
            # c goes before b while the queue is running. Before the pause: b starts as
            # soon as a stops, and a running download is not overtaken.
            run('downloads', 'move', 'fixture', 'c', 'up')
            started = time.monotonic()
            paused = run('downloads', 'pause', 'fixture', 'a')
            check(time.monotonic() - started < 3, 'pause waited for the download')
            check(paused['task']['pausedByUser'], paused)
            Dav.image_delay = 0
            done = wait(running)
            states = [(j['comicId'], j['state']) for j in done['jobs']]
            check(states == [('a', 'paused'), ('c', 'completed'), ('b', 'completed')],
                  states)
            left = queue()
            check([(t['comicId'], t['state']) for t in left] == [('a', 'paused')], left)
            check(run('downloads', 'run')['paused'] == 1)
            run('downloads', 'unpause', 'fixture', 'a')
            check(run('downloads', 'run')['completed'] == 1)
            check(queue() == [], queue())
            check(run('library', 'list')['total'] == 3)
            run('library', 'delete', 'fixture', 'b', code='confirmation_required')

            # -- the managed session waits for a paused comic
            run('downloads', 'add', 'fixture', 'd', '--enqueue-only')
            run('downloads', 'pause', 'fixture', 'd')
            run('downloads', 'start')

            def session(state):
                for _ in range(400):
                    status = run('downloads', 'status')
                    if status['state'] == state:
                        return status
                    time.sleep(0.1)
                raise AssertionError(('session never became ' + state, status))

            check(session('waiting_unpause')['paused'] == 1)
            error, data = mcp('venera_queue_item',
                              {'action': 'unpause', 'sourceKey': 'fixture', 'comicId': 'd'})
            check(not error, data)
            session('completed')
            check(run('library', 'list')['total'] == 4)

            # -- files on this machine through the API and MCP
            imported = run('library', 'import', str(temp / 'api-import' / 'Api Comic'))
            check(imported['imported'][0]['title'] == 'Api Comic', imported)
            code, response = http_json('/v1/commands', {'args': [
                'library', 'export', 'fixture', 'a', '--output', str(temp / 'x.cbz')]})
            check(code == 400, code, response)
            error, data = mcp('venera_library_manage',
                              {'action': 'export', 'sourceKey': 'fixture',
                               'comicId': 'a', 'format': 'epub'})
            check(not error and Path(data['path']).parent == profile / 'exports', data)
            remove = {'action': 'delete', 'sourceKey': 'fixture', 'comicId': 'a'}
            error, data = mcp('venera_library_manage', remove, reader)
            check(error and data['code'] == 'read_only', data)
            error, data = mcp('venera_command', {'args': [
                'library', 'delete', 'fixture', 'a', '--yes']}, reader)
            check(error and data['code'] == 'read_only', data)
            error, data = mcp('venera_library_manage', {'action': 'size'}, reader)
            check(not error and data['comics'] == 5, data)
            error, data = mcp('venera_library_manage', remove)
            check(error and data['code'] == 'confirmation_required', data)
            error, data = mcp('venera_library_manage', {**remove, 'confirm': True})
            check(not error and data['removed'], data)

            # -- image favorites of an online comic
            add = {'action': 'add', 'sourceKey': 'fixture', 'comicId': 'z', 'page': 3}
            error, data = mcp('venera_image_favorites', add)
            check(not error, data)
            check([(i['page'], i['cover']) for i in data['images']]
                  == [(1, True), (3, False)], data)
            check(data['images'][1]['chapterId'] == 'one', data)
            run('image-favorites', 'add', 'fixture', 'z', '99', code='invalid_arguments')
            error, data = mcp('venera_image_favorites', {'action': 'list'}, reader)
            check(not error and data['total'] == 1, data)
            run('image-favorites', 'remove', 'fixture', 'z', code='confirmation_required')
            check(run('image-favorites', 'remove', 'fixture', 'z', '--page', '3')
                  == {'removed': 1, 'remaining': 1})
            run('image-favorites', 'remove', 'fixture', 'z', '--yes')
            check(run('image-favorites', 'list')['total'] == 0)
        finally:
            Dav.image_delay = 0
            for process in (gateway, worker):
                if process and process.poll() is None:
                    process.send_signal(signal.SIGTERM)
                    process.wait(timeout=60)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--executable', required=True)
    parser.add_argument('--profile-root', required=True)
    options = parser.parse_args()
    binary = str(Path(options.executable).resolve())
    Path(options.profile_root).mkdir(parents=True, exist_ok=True)
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Dav)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        with tempfile.TemporaryDirectory(prefix='venera-library-',
                                         dir=options.profile_root,
                                         ignore_cleanup_errors=True) as directory:
            temp = Path(directory).resolve()
            run_cli(binary, temp, server)
            print('library CLI: ok')
            run_service(binary, temp, server)
            print('library HTTP gateway and MCP: ok')
    finally:
        server.shutdown()


if __name__ == '__main__':
    main()
