"""Submit once and poll the same request; reconnect using its saved ID.

With --request-file, a random Idempotency-Key is saved before submitting, so a
run interrupted while submitting can safely submit again: the worker returns
the request it already accepted for that key.
"""
import argparse
import http.client
import json
import os
from pathlib import Path
import stat
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

try:
    import fcntl
except ImportError:  # Windows
    fcntl = None
    import msvcrt

TERMINAL = {'completed', 'failed', 'cancelled', 'interrupted'}


O_NOFOLLOW = getattr(os, 'O_NOFOLLOW', 0)


def _open_nofollow(path, flags, mode=0o600):
    descriptor = os.open(path, flags | O_NOFOLLOW, mode)
    try:
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode):
            raise OSError('Refusing non-regular file')
        # Windows has no os.fchmod before Python 3.13.
        if flags & (os.O_WRONLY | os.O_RDWR | os.O_CREAT) and hasattr(os, 'fchmod'):
            os.fchmod(descriptor, mode)
    except Exception:
        os.close(descriptor)
        raise
    return descriptor


def _read_regular_text(path):
    descriptor = _open_nofollow(path, os.O_RDONLY)
    with os.fdopen(descriptor, 'r', encoding='utf-8') as handle:
        return handle.read()


def _lock(handle):
    if fcntl is not None:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    else:
        try:
            msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
        except OSError:
            raise BlockingIOError()


def _save_record(record, data):
    if record.is_symlink():
        raise OSError('Refusing symlinked request file')
    temporary = record.with_name(f'{record.name}.{os.getpid()}.tmp')
    descriptor = _open_nofollow(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(descriptor, 'w', encoding='utf-8') as output:
            json.dump(data, output)
            output.flush()
            os.fsync(output.fileno())
        if record.is_symlink():
            raise OSError('Refusing symlinked request file')
        os.replace(temporary, record)
    except Exception:
        try:
            temporary.unlink()
        except OSError:
            pass
        raise


# HTTP statuses worth waiting for; every other error status is permanent.
_TRANSIENT_STATUS = {408, 429, 502, 503, 504}


class GatewayRejected(Exception):
    """The gateway refused the request for good (401, 403, 400, 404, 409)."""

    def __init__(self, status, code):
        super().__init__(code)
        self.status = status
        self.code = code


def _open(request):
    # A system HTTP proxy cannot reach this machine's loopback, and would be
    # handed the token.
    if urllib.parse.urlsplit(request.full_url).hostname in ('127.0.0.1', 'localhost', '::1'):
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        return opener.open(request, timeout=10)
    return urllib.request.urlopen(request, timeout=10)


def call(base, token, path, body=None, idempotency_key=None):
    headers = {'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json'}
    if idempotency_key:
        headers['Idempotency-Key'] = idempotency_key
    request = urllib.request.Request(
        base + path, data=None if body is None else json.dumps(body).encode(),
        headers=headers)
    try:
        with _open(request) as response:
            result = json.load(response)
    except urllib.error.HTTPError as error:
        if error.code in _TRANSIENT_STATUS:
            raise
        try:
            code = json.load(error).get('code')
        except (ValueError, AttributeError):
            code = None
        raise GatewayRejected(error.code, code or f'http_{error.code}') from None
    if not result.get('ok'):
        raise ValueError('API rejected the request')
    return result['data']


def follow(base, token, request_id, wait_seconds):
    started = time.monotonic()
    while True:
        try:
            item = call(base, token, '/v1/requests/' + request_id)
        except GatewayRejected:
            raise
        except (OSError, ValueError, http.client.HTTPException):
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
    # A redirected Windows console uses the system code page, which cannot
    # print every title; results are UTF-8 JSON.
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding='utf-8', errors='replace')
    token = Path(options.token_file).read_text(encoding='utf-8-sig').strip()
    command = options.args[1:] if options.args[:1] == ['--'] else options.args
    if options.request_id and command:
        parser.error('Use --request-id without a new command')
    record = Path(options.request_file) if options.request_file else None
    lock = None
    request_id = options.request_id
    idempotency_key = None
    try:
        if record:
            if record.is_symlink():
                raise OSError('Refusing symlinked request file')
            lock_fd = _open_nofollow(
                str(record) + '.lock', os.O_RDWR | os.O_CREAT, 0o600
            )
            lock = os.fdopen(lock_fd, 'r+')
            try:
                _lock(lock)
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
                if request_id and saved.get('requestId') and request_id != saved['requestId']:
                    parser.error('The request file belongs to a different request')
                request_id = saved.get('requestId') or request_id
                idempotency_key = saved.get('idempotencyKey')
                if not command:
                    command = saved['args']
        if not request_id:
            if not command:
                parser.error('Provide a command, --request-id or existing --request-file')
            # Without a request file a failed POST is never retried, because
            # acceptance may be ambiguous. With one, the saved Idempotency-Key
            # makes a second submission return the request already accepted.
            if record:
                idempotency_key = idempotency_key or uuid.uuid4().hex
                _save_record(record, {'url': base, 'args': command,
                                      'idempotencyKey': idempotency_key})
            request_id = call(base, token, '/v1/commands', {'args': command},
                              idempotency_key)['id']
            print(json.dumps({'requestId': request_id, 'terminal': False}), file=sys.stderr, flush=True)
            if record:
                _save_record(record, {'requestId': request_id, 'url': base, 'args': command,
                                      'idempotencyKey': idempotency_key})
        return follow(base, token, request_id, options.wait_seconds)
    except GatewayRejected as error:
        # Retrying cannot help (bad token, read-only, invalid arguments, a
        # request id that expired), so do not report a temporary failure.
        print(json.dumps({'requestId': request_id, 'terminal': True,
                          'code': error.code, 'httpStatus': error.status}), flush=True)
        return 2
    except (OSError, ValueError, http.client.HTTPException):
        print(json.dumps({'requestId': request_id, 'terminal': False,
                          'code': 'client_error'}), flush=True)
        return 75
    finally:
        if lock:
            lock.close()


if __name__ == '__main__':
    sys.exit(main())
