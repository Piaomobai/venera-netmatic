"""MCP server over stdio for Venera Netmatic Headless.

Connects to the HTTP gateway (api_server.py), so the gateway's token and
profile rules apply. Example client configuration:

    {"command": "python3",
     "args": ["/path/to/mcp_server.py", "--token-file", "/private/api-token"]}

Standard library only; Python 3.9 or later.
"""
import argparse
import http.client
import json
import os
from pathlib import Path
import sys
import urllib.error
import urllib.parse
import urllib.request

from ai_filter import READ_COMMANDS
import mcp_tools

WAIT_SECONDS = 25


class Gateway:
    def __init__(self, url, token):
        self.url = url.rstrip('/')
        self.token = token
        self.read_only = False
        self.submitted = set()  # request IDs this process asked for
        # A system HTTP proxy cannot reach this machine's loopback, and would
        # be handed the token.
        local = urllib.parse.urlsplit(self.url).hostname in ('127.0.0.1', 'localhost', '::1')
        self.open = (urllib.request.build_opener(urllib.request.ProxyHandler({})).open
                     if local else urllib.request.urlopen)

    def call(self, path, body=None, timeout=WAIT_SECONDS + 10):
        request = urllib.request.Request(
            self.url + path,
            data=None if body is None else json.dumps(body).encode(),
            headers={'Authorization': 'Bearer ' + self.token,
                     'Content-Type': 'application/json'},
            method='GET' if body is None else 'POST')
        try:
            with self.open(request, timeout=timeout) as response:
                return json.load(response)
        except urllib.error.HTTPError as error:
            try:
                return json.load(error)
            except ValueError:
                return {'ok': False, 'code': f'http_{error.code}'}

    def login(self, args):
        """Start or check a login link. Returns the gateway's reply as it is."""
        try:
            if 'loginId' in args:
                login_id = urllib.parse.quote(args['loginId'], safe='')
                return self.call(f'/v1/login-links/{login_id}?wait=20')
            return self.call('/v1/login-links', args)
        except (OSError, ValueError, http.client.HTTPException):
            return {'ok': False, 'code': 'gateway_unavailable', 'retryable': True,
                    'message': 'Could not reach the Venera gateway.'}

    def run(self, name, args, secrets=None):
        if name == '__login__':
            return self.login(args)
        try:
            if name == '__request__':
                request_id, cancel = args
                if cancel and self.read_only and request_id not in self.submitted:
                    result = {'ok': False, 'code': 'read_only',
                              'message': 'A read-only server may only cancel its own requests.'}
                elif cancel and self.read_only:
                    result = self.call(f'/v1/requests/{request_id}')
                    if result.get('ok') and result['data'].get('command') not in READ_COMMANDS:
                        result = {'ok': False, 'code': 'read_only',
                                  'message': 'This server is read-only.'}
                    elif result.get('ok'):
                        result = self.call(f'/v1/requests/{request_id}/cancel', {})
                elif cancel:
                    result = self.call(f'/v1/requests/{request_id}/cancel', {})
                else:
                    result = self.call(f'/v1/requests/{request_id}?wait=20')
            else:
                body = {'args': args}
                if secrets is not None:
                    body['secrets'] = secrets
                result = self.call(f'/v1/commands?wait={WAIT_SECONDS}', body)
                if result.get('ok'):
                    self.submitted.add(result['data'].get('id'))
        except (OSError, ValueError, http.client.HTTPException):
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
    url_elicitation = False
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
            if mcp_tools.wants_url_elicitation(message):
                url_elicitation = True
            responses = [r for r in (mcp_tools.handle(m, gateway.run, gateway.read_only,
                                                      url_elicitation)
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
    # MCP messages are UTF-8 whatever the system code page (cp936 on a Chinese
    # Windows) says.
    for stream in (sys.stdin, sys.stdout):
        stream.reconfigure(encoding='utf-8', errors='replace')
    gateway = Gateway(options.url,
                      Path(options.token_file).read_text(encoding='utf-8-sig').strip())
    gateway.read_only = options.read_only
    serve(gateway)


if __name__ == '__main__':
    main()
