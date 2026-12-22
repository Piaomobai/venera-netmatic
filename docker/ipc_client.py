"""Private worker socket protocol. No app data or credentials are read here.

The worker listens on a Unix socket (Linux/macOS) or, on Windows, on a
loopback TCP port given as ``tcp://127.0.0.1:PORT``. TCP messages carry the
shared IPC token because any local process could otherwise connect.
"""
import json
import os
import socket
import sys
from urllib.parse import urlsplit

MAX_MESSAGE = 2 * 1024 * 1024


def _connect(path, timeout):
    if path.startswith('tcp://'):
        parts = urlsplit(path)
        if parts.hostname not in ('127.0.0.1', 'localhost', '::1') or not parts.port:
            raise ValueError('TCP worker endpoints must be loopback addresses')
        return socket.create_connection((parts.hostname, parts.port), timeout=timeout)
    connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        connection.settimeout(timeout)
        connection.connect(path)
    except Exception:
        connection.close()
        raise
    return connection


def call_worker(path, message, timeout=5, token=None):
    if path.startswith('tcp://'):
        if not token:
            raise ValueError('TCP worker endpoints require the IPC token')
        message = {**message, 'auth': token}
    payload = json.dumps(message, separators=(',', ':')).encode() + b'\n'
    with _connect(path, timeout) as connection:
        connection.settimeout(timeout)
        connection.sendall(payload)
        with connection.makefile('rb') as stream:
            data = stream.readline(MAX_MESSAGE + 1)
    if not data or len(data) > MAX_MESSAGE:
        raise ValueError('Invalid worker response')
    return json.loads(data)


def read_token(path):
    if not path:
        return None
    # utf-8-sig: Windows editors may add a BOM, which the worker ignores.
    with open(path, encoding='utf-8-sig') as handle:
        return handle.read().strip()


if __name__ == '__main__':
    token = read_token(os.environ.get('VENERA_IPC_TOKEN_FILE'))
    response = call_worker(
        sys.argv[1], {'op': sys.argv[2] if len(sys.argv) > 2 else 'health'}, token=token
    )
    print(json.dumps(response))
    sys.exit(0 if response.get('ok') else 1)
