#!/usr/bin/env python3
"""Run a compiled headless build on damaged, locked and unwritable profiles.

Only a temporary profile is used. Run with --executable and --profile-root.
"""
import argparse
import json
from pathlib import Path
import shutil
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time

from headless_service_smoke import ready

ROOT = Path(__file__).resolve().parent.parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--executable', required=True)
    parser.add_argument('--profile-root', required=True)
    options = parser.parse_args()
    executable = str(Path(options.executable).resolve())
    root = Path(options.profile_root).resolve()
    root.mkdir(parents=True, exist_ok=True)

    def run(profile, *command, code=0):
        process = subprocess.run(
            [executable, '--headless', '--json', '--data-dir', str(profile), *command],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=90)
        lines = [line for line in process.stdout.splitlines() if line.startswith('{')]
        assert lines, (command, process.returncode, process.stdout)
        result = json.loads(lines[-1])
        assert process.returncode == code, (command, process.returncode, result)
        return result

    def problems(profile):
        return {item['file']: item for item in run(profile, 'data', 'status')['data']['problems']}

    def locked(path):
        holder = sqlite3.connect(path, isolation_level=None)
        holder.execute('PRAGMA locking_mode=EXCLUSIVE')
        holder.execute('BEGIN EXCLUSIVE')
        return holder

    with tempfile.TemporaryDirectory(dir=root) as temp:
        temp = Path(temp)
        base = temp / 'base'
        run(base, 'history', 'list')
        run(base, 'scheduler', 'list')

        def fresh(name):
            profile = temp / name
            shutil.copytree(base, profile)
            return profile

        # A database another program holds: say so, and change nothing.
        for name, command in (('cookie.db', ('history', 'list')),
                              ('history.db', ('history', 'list')),
                              ('scheduler.db', ('scheduler', 'list'))):
            profile = fresh('locked-' + name)
            holder = locked(profile / name)
            result = run(profile, *command, code=3)
            assert result['code'] == 'data_unavailable' and name in result['message'], result
            holder.close()
            run(profile, *command)

        # A download queue that can't be read must not stop every command.
        for label, content in (('empty', b''), ('half', b'[{"type":'), ('bytes', b'\xff\x00')):
            profile = fresh('queue-' + label)
            (profile / 'downloading_tasks.json').write_bytes(content)
            run(profile, 'history', 'list')
            problem = problems(profile)['downloading_tasks.json']
            assert (profile / problem['original']).read_bytes() == content, problem
            run(profile, 'data', 'dismiss', 'downloading_tasks.json')
            assert not problems(profile)

        # Settings with no usable copy: defaults, and the originals are kept.
        profile = fresh('settings')
        (profile / 'appdata.json').write_bytes(b'\xff not settings')
        (profile / 'appdata.json.bak').write_bytes(b'{"half":')
        run(profile, 'history', 'list')
        problem = problems(profile)['appdata.json']
        assert (profile / problem['original']).read_bytes() == b'\xff not settings', problem
        assert any(path.read_bytes() == b'{"half":'
                   for path in profile.glob('appdata.json.bak.unreadable-*'))
        json.loads((profile / 'appdata.json').read_text())

        # Settings that can't be read are not damaged: leave them alone.
        profile = fresh('settings-unreadable')
        (profile / 'appdata.json.bak').unlink(missing_ok=True)
        (profile / 'appdata.json').unlink()
        (profile / 'appdata.json').symlink_to('/proc/self/mem')  # opens, but reading fails
        result = run(profile, 'history', 'list', code=3)
        assert result['code'] == 'data_unavailable', result
        assert (profile / 'appdata.json').is_symlink()

        service(executable, fresh('service'), temp)


def service(executable, profile, temp):
    (profile / 'downloading_tasks.json').write_bytes(b'')
    path = temp / 'w.sock'
    token = 'data-smoke-token-' + '0' * 32
    (temp / 'token').write_text(token)
    children = []
    try:
        worker = subprocess.Popen(
            [executable, '--headless', '--json', '--data-dir', str(profile),
             'service', 'serve', '--socket', str(path)],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        children.append(worker)
        ready(worker)
        gateway = subprocess.Popen(
            [sys.executable, '-B', str(ROOT / 'docker/api_server.py'), '--socket', str(path),
             '--port', '0', '--token-file', str(temp / 'token')],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        children.append(gateway)
        port = ready(gateway)['port']

        def post(args):
            import http.client
            connection = http.client.HTTPConnection('127.0.0.1', port, timeout=20)
            connection.request('POST', '/v1/commands?wait=20', json.dumps({'args': args}),
                               {'Authorization': 'Bearer ' + token})
            response = connection.getresponse()
            body = json.loads(response.read())
            connection.close()
            return response.status, body

        status, body = post(['data', 'status'])
        assert status == 200, (status, body)
        files = [item['file'] for item in body['data']['result']['data']['problems']]
        assert files == ['downloading_tasks.json'], body

        # The journal can't be written: a storage failure, not a bad request.
        blocker = profile / 'service_requests.json.tmp'
        blocker.mkdir()
        status, body = post(['history', 'list'])
        assert status == 503 and body['code'] == 'persistence_failed', (status, body)
        blocker.rmdir()
        status, body = post(['history', 'list'])
        assert status == 200 and body['data']['state'] == 'completed', (status, body)
    finally:
        for child in reversed(children):
            child.terminate()
            try:
                child.wait(30)
            except subprocess.TimeoutExpired:
                child.kill()


if __name__ == '__main__':
    main()
    print('Headless data smoke passed.')
