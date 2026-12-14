"""MCP server over stdio for Venera Netmatic Headless.

Connects to the HTTP gateway (api_server.py), so the gateway's token and
profile rules apply. Example client configuration:

    {"command": "python3",
     "args": ["/path/to/mcp_server.py", "--token-file", "/private/api-token"]}

Standard library only; Python 3.9 or later.
"""
import argparse
import json
import os
from pathlib import Path
import sys
import urllib.error
import urllib.request

import mcp_tools

WAIT_SECONDS = 25


class Gateway:
    def __init__(self, url, token):
        self.url = url.rstrip('/')
        self.token = token
        self.read_only = False

    def call(self, path, body=None, timeout=WAIT_SECONDS + 10):
        request = urllib.request.Request(
            self.url + path,
            data=None if body is None else json.dumps(body).encode(),
            headers={'Authorization': 'Bearer ' + self.token,
                     'Content-Type': 'application/json'},
            method='GET' if body is None else 'POST')
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                return json.load(response)
        except urllib.error.HTTPError as error:
            try:
                return json.load(error)
            except ValueError:
                return {'ok': False, 'code': f'http_{error.code}'}

    def run(self, name, args):
        try:
            if name == '__request__':
                request_id, cancel = args
                if cancel:
                    result = self.call(f'/v1/requests/{request_id}/cancel', {})
                else:
                    result = self.call(f'/v1/requests/{request_id}?wait=20')
            else:
                result = self.call(f'/v1/commands?wait={WAIT_SECONDS}', {'args': args})
        except (OSError, ValueError):
            return {'state': 'failed', 'result': {
                'status': 'error', 'code': 'gateway_unavailable', 'retryable': True,
                'message': 'Could not reach the Venera gateway.'}}
        if not result.get('ok'):
            code = result.get('code', 'request_failed')
            return {'state': 'failed', 'result': {
                'status': 'error', 'code': code,
                'message': result.get('message', 'The gateway rejected the request.'),
                'retryable': code in ('queue_full', 'worker_unavailable', 'overloaded',
                                      'busy', 'stopping')}}
        return result['data']


def serve(gateway, stdin=sys.stdin, stdout=sys.stdout):
    for line in stdin:
        line = line.strip()
        if not line:
            continue
        try:
            message = json.loads(line)
        except ValueError:
            response = {'jsonrpc': '2.0', 'id': None,
                        'error': {'code': -32700, 'message': 'Parse error'}}
        else:
            batch = message if isinstance(message, list) else [message]
            responses = [r for r in (mcp_tools.handle(m, gateway.run, gateway.read_only)
                                     for m in batch) if r is not None]
            if not responses:
                continue
            response = responses if isinstance(message, list) else responses[0]
        stdout.write(json.dumps(response, ensure_ascii=False) + '\n')
        stdout.flush()


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--url', default=os.environ.get('VENERA_API_URL', 'http://127.0.0.1:8080'))
    parser.add_argument('--token-file', default=os.environ.get('VENERA_API_TOKEN_FILE'),
                        required='VENERA_API_TOKEN_FILE' not in os.environ)
    parser.add_argument('--read-only', action='store_true',
                        help='Only offer read-only tools (the gateway still enforces its own rules)')
    options = parser.parse_args(argv)
    gateway = Gateway(options.url, Path(options.token_file).read_text().strip())
    gateway.read_only = options.read_only
    serve(gateway)


if __name__ == '__main__':
    main()
