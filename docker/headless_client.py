"""Submit once and poll the same request; reconnect using its saved ID."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import stat
import sys
import time
import urllib.error
import urllib.request

TERMINAL = {'completed', 'failed', 'cancelled', 'interrupted'}


O_NOFOLLOW = getattr(os, 'O_NOFOLLOW', 0)


def _open_nofollow(path, flags, mode=0o600):
    descriptor = os.open(path, flags | O_NOFOLLOW, mode)
    try:
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode):
            raise OSError('Refusing non-regular file')
        if flags & (os.O_WRONLY | os.O_RDWR | os.O_CREAT):
            os.fchmod(descriptor, mode)
    except Exception:
        os.close(descriptor)
        raise
    return descriptor


def _read_regular_text(path):
    descriptor = _open_nofollow(path, os.O_RDONLY)
    with os.fdopen(descriptor, 'r', encoding='utf-8') as handle:
        return handle.read()


def call(base, token, path, body=None):
    request = urllib.request.Request(
        base + path, data=None if body is None else json.dumps(body).encode(),
        headers={'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json'})
    with urllib.request.urlopen(request, timeout=10) as response:
        result = json.load(response)
    if not result.get('ok'):
        raise ValueError('API rejected the request')
    return result['data']


def follow(base, token, request_id, wait_seconds):
    started = time.monotonic()
    while True:
        try:
            item = call(base, token, '/v1/requests/' + request_id)
        except (OSError, ValueError):
            print(json.dumps({'requestId': request_id, 'terminal': False,
                              'code': 'poll_unavailable'}), flush=True)
            return 75
        if item['state'] in TERMINAL:
            print(json.dumps({'requestId': request_id, 'terminal': True, **item},
                             ensure_ascii=False), flush=True)
            return item.get('exitCode', 1)
        if wait_seconds and time.monotonic() - started >= wait_seconds:
            print(json.dumps({'requestId': request_id, 'terminal': False,
                              'state': item['state'], 'code': 'still_pending'}), flush=True)
            return 75
        time.sleep(0.5)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--url', default='http://127.0.0.1:8080')
    parser.add_argument('--token-file', required=True)
    parser.add_argument('--request-id')
    parser.add_argument('--request-file', help='Reuse this request instead of submitting again')
    parser.add_argument('--wait-seconds', type=float, default=0,
                        help='Local polling limit; 0 waits until the request is terminal')
    parser.add_argument('args', nargs=argparse.REMAINDER)
    options = parser.parse_args(argv)
    if options.wait_seconds < 0:
        parser.error('--wait-seconds cannot be negative')
    base = options.url.rstrip('/')
    token = Path(options.token_file).read_text().strip()
    command = options.args[1:] if options.args[:1] == ['--'] else options.args
    if options.request_id and command:
        parser.error('Use --request-id without a new command')
    record = Path(options.request_file) if options.request_file else None
    lock = None
    request_id = options.request_id
    temporary = None
    try:
        if record:
            if record.is_symlink():
                raise OSError('Refusing symlinked request file')
            lock_fd = _open_nofollow(
                str(record) + '.lock', os.O_RDWR | os.O_CREAT, 0o600
            )
            lock = os.fdopen(lock_fd, 'r+')
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                print(json.dumps({'terminal': False, 'code': 'client_already_running'}))
                return 75
            try:
                raw_saved = _read_regular_text(record)
            except FileNotFoundError:
                raw_saved = None
            if raw_saved is not None:
                saved = json.loads(raw_saved)
                if saved['url'] != base or (command and saved['args'] != command):
                    parser.error('The request file belongs to a different endpoint or command')
                if request_id and request_id != saved['requestId']:
                    parser.error('The request file belongs to a different request')
                request_id = saved['requestId']
        if not request_id:
            if not command:
                parser.error('Provide a command, --request-id or existing --request-file')
            # A failed POST is never automatically retried: acceptance may be ambiguous.
            request_id = call(base, token, '/v1/commands', {'args': command})['id']
            print(json.dumps({'requestId': request_id, 'terminal': False}), file=sys.stderr, flush=True)
            if record:
                if record.is_symlink():
                    raise OSError('Refusing symlinked request file')
                temporary = record.with_name(f'{record.name}.{os.getpid()}.tmp')
                descriptor = _open_nofollow(
                    temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600
                )
                with os.fdopen(descriptor, 'w', encoding='utf-8') as output:
                    json.dump({'requestId': request_id, 'url': base, 'args': command}, output)
                    output.flush()
                    os.fsync(output.fileno())
                if record.is_symlink():
                    raise OSError('Refusing symlinked request file')
                os.replace(temporary, record)
                temporary = None
        return follow(base, token, request_id, options.wait_seconds)
    except (OSError, ValueError):
        if temporary is not None:
            try:
                temporary.unlink(missing_ok=True)
            except OSError:
                pass
        print(json.dumps({'requestId': request_id, 'terminal': False,
                          'code': 'client_error'}), flush=True)
        return 75
    finally:
        if lock:
            lock.close()


if __name__ == '__main__':
    sys.exit(main())
