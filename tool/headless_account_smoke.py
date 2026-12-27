#!/usr/bin/env python3
"""Run the account commands of a built app against a local mock source.

    xvfb-run -a python3 tool/headless_account_smoke.py \\
        --executable build/linux/x64/release/bundle/venera_netmatic

(The Linux build needs a display even when headless.)

Covers the one-shot CLI, then the worker with the HTTP gateway and MCP. The
source is test/fixtures/headless_account_source.js, so no account and no
website are involved.
"""
import argparse
import json
import os
from pathlib import Path
import secrets
import signal
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
SOURCE = 'account_fixture'


def check(condition, *context):
    if not condition:
        raise AssertionError(' '.join(str(c) for c in context))


def environment(home):
    # Without a session bus GTK starts one, and the desktop portal then mounts
    # a file system in this temporary home, which cannot be deleted.
    return dict(os.environ, HOME=str(home), DBUS_SESSION_BUS_ADDRESS='unix:path=/nonexistent/bus')


class Cli:
    def __init__(self, binary, profile, env):
        self.base = [binary, '--headless', '--json', '--data-dir', str(profile)]
        self.env = env

    def __call__(self, *args, code=None):
        done = subprocess.run(self.base + list(args), env=self.env, text=True,
                              capture_output=True, timeout=180)
        lines = [l for l in done.stdout.splitlines() if l.startswith('{')]
        check(lines, args, 'no output', done.returncode, done.stderr[-2000:])
        result = json.loads(lines[-1])
        check(result.get('code') == code, args, result)
        check((done.returncode == 0) == (code is None), args, done.returncode, result)
        if code == 'outcome_unknown':
            check(result['retryable'] is False, args, result)
        return result.get('data')


def run_cli(cli, credentials):
    listed = cli('sources', 'list')
    source = next(s for s in listed['sources'] if s['key'] == SOURCE)
    capabilities = source['capabilities']
    check(capabilities['networkFavorites']['multiFolder'] is True, capabilities)
    for name in ('comments', 'sendComment', 'chapterComments', 'sendChapterComment',
                 'likeComment', 'voteComment', 'likeComic', 'rating'):
        check(capabilities[name] is True, name, capabilities)

    cli('network-favorites', 'folders', SOURCE, code='authentication_required')
    cli('comments', 'send', SOURCE, 'c1', 'early', code='authentication_required')
    cli('sources', 'login', SOURCE, '--credentials-file', str(credentials))

    add = ('network-favorites', 'add', SOURCE, 'c1', '--folder', 'f1')
    check(cli(*add)['changed'] is True)
    # The fixture toggles, so a second add would remove it if it were sent.
    check(cli(*add)['changed'] is False)
    items = cli('network-favorites', 'list', SOURCE, '--folder', 'f1')['items']
    check([i['id'] for i in items] == ['c1'], items)
    folders = cli('network-favorites', 'folders', SOURCE, '--comic', 'c1')
    check(folders['favorited'] == ['f1'], folders)
    check(cli('network-favorites', 'remove', SOURCE, 'c1', '--folder', 'f1')['changed'] is True)
    cli('network-favorites', 'create-folder', SOURCE, 'Mine')
    names = [f['name'] for f in cli('network-favorites', 'folders', SOURCE)['folders']]
    check('Mine' in names, names)
    cli('network-favorites', 'delete-folder', SOURCE, 'f3', code='confirmation_required')
    check(cli('network-favorites', 'delete-folder', SOURCE, 'f3', '--yes')['deleted'] is True)

    cli('comments', 'send', SOURCE, 'c1', '--', '--hello 世界')
    comments = cli('comments', 'list', SOURCE, 'c1')
    check(comments['subId'] == 'sub-c1', comments)
    check(comments['items'][-1]['content'] == '--hello 世界', comments)
    cli('comments', 'send', SOURCE, 'c1', 'agreed', '--reply-to', 'm1')
    replies = cli('comments', 'list', SOURCE, 'c1', '--reply-to', 'm1')
    check(replies['items'][-1]['content'] == 'agreed', replies)
    cli('comments', 'send', SOURCE, 'c1', 'in chapter', '--chapter', 'e1')
    chapter = cli('comments', 'list', SOURCE, 'c1', '--chapter', 'e1')
    check(chapter['items'][-1]['content'] == 'in chapter', chapter)
    check(cli('comments', 'like', SOURCE, 'c1', 'm1')['likes'] == 3)
    check(cli('comments', 'unlike', SOURCE, 'c1', 'm1')['likes'] == 2)
    check(cli('comments', 'vote', SOURCE, 'c1', 'k1', 'down', '--chapter', 'e1')['score'] == 1)

    cli('comments', 'send', SOURCE, 'c1', 'drop', code='outcome_unknown')
    contents = [c['content'] for c in cli('comments', 'list', SOURCE, 'c1')['items']]
    check(contents.count('drop') == 1, 'a failed send was repeated', contents)

    check(cli('comic', 'like', SOURCE, 'c1')['changed'] is True)
    check(cli('comic', 'like', SOURCE, 'c1')['changed'] is False)
    check(cli('comic', 'unlike', SOURCE, 'c1')['changed'] is True)
    check(cli('comic', 'rate', SOURCE, 'c1', '8')['stars'] == 4)
    cli('comic', 'rate', SOURCE, 'c1', '12', code='invalid_arguments')
    check(cli('help', 'comments', 'send')['arguments']['names'] == ['sourceKey', 'comicId', 'text'])


def run_gateway(binary, profile, env, temp):
    sock = temp / 'w.sock'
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
             'service', 'serve', '--socket', str(sock)],
            env=env, stdout=log, stderr=log)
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
                 '--config-file', str(config), '--host', '127.0.0.1', '--port', str(port)],
                stdout=log, stderr=log)

            def mcp(name, arguments, who=token):
                body = json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call',
                                   'params': {'name': name, 'arguments': arguments}}).encode()
                request = urllib.request.Request(
                    f'http://127.0.0.1:{port}/mcp', body,
                    {'Authorization': 'Bearer ' + who, 'Content-Type': 'application/json',
                     'Accept': 'application/json, text/event-stream'})
                for attempt in range(100):
                    try:
                        with urllib.request.urlopen(request, timeout=90) as response:
                            result = json.load(response)['result']
                            break
                    except urllib.error.URLError:
                        if attempt == 99:
                            raise
                        time.sleep(0.1)
                return result['isError'], json.loads(result['content'][0]['text'])

            error, data = mcp('venera_network_favorites', {'sourceKey': SOURCE}, reader)
            check(not error and data['folders'], data)
            error, data = mcp('venera_comments', {'sourceKey': SOURCE, 'comicId': 'c1'}, reader)
            check(not error and data['items'], data)
            send = {'action': 'send', 'sourceKey': SOURCE, 'comicId': 'c1', 'text': '--yes'}
            error, data = mcp('venera_comment', send, reader)
            check(error and data['code'] == 'read_only', data)
            error, data = mcp('venera_command',
                              {'args': ['comic', 'rate', SOURCE, 'c1', '1']}, reader)
            check(error and data['code'] == 'read_only', data)
            error, data = mcp('venera_comment', send)
            check(not error and data['sent'], data)
            error, data = mcp('venera_comment', {**send, 'text': 'drop'})
            check(error and data['code'] == 'outcome_unknown'
                  and data['retryable'] is False, data)
            error, data = mcp('venera_network_favorite',
                              {'action': 'add', 'sourceKey': SOURCE, 'comicId': 'c9',
                               'folder': 'f2'})
            check(not error and data['changed'], data)
            error, data = mcp('venera_comic_reaction',
                              {'action': 'rate', 'sourceKey': SOURCE, 'comicId': 'c1',
                               'rating': 10})
            check(not error and data['rating'] == 10, data)
        finally:
            for process in (gateway, worker):
                if process and process.poll() is None:
                    process.send_signal(signal.SIGTERM)
                    process.wait(timeout=60)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--executable', required=True)
    parser.add_argument('--profile-root', help='where to keep the temporary profile')
    options = parser.parse_args()
    binary = str(Path(options.executable).resolve())
    if options.profile_root:
        Path(options.profile_root).mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='venera-account-', dir=options.profile_root,
                                     ignore_cleanup_errors=True) as directory:
        temp = Path(directory)
        profile = temp / 'profile'
        sources = profile / 'comic_source'
        sources.mkdir(parents=True)
        fixture = ROOT / 'test' / 'fixtures' / 'headless_account_source.js'
        (sources / (SOURCE + '.js')).write_text(fixture.read_text(encoding='utf-8'),
                                                encoding='utf-8')
        credentials = temp / 'login.json'
        credentials.write_text(json.dumps(
            {'username': 'fixture', 'password': 'fixture-password'}))
        credentials.chmod(0o600)
        env = environment(temp)
        run_cli(Cli(binary, profile, env), credentials)
        print('account CLI: ok')
        run_gateway(binary, profile, env, temp)
        print('account HTTP gateway and MCP: ok')


if __name__ == '__main__':
    main()
