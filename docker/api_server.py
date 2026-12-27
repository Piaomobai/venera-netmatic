"""Authenticated HTTP gateway. The Flutter/scheduler process owns all data.
This process has only the worker endpoint and API credentials, never the app
volume. It also serves MCP (Streamable HTTP) on /mcp, and the one-time login
pages of login_page.py on /login/<token>, which need no API token.
"""
import argparse
import hashlib
import hmac
import http.server
import json
import os
from pathlib import Path
import secrets as random_secrets
import signal
import socket
import threading
import time
from urllib.parse import parse_qs, parse_qsl, urlsplit

from ai_filter import (READ_COMMANDS, Profile, filter_comic_tags,  # noqa: F401
                       load_config, normalize_tag)
from ipc_client import call_worker, read_token
import login_page
import mcp_tools

MAX_BODY = 256 * 1024
MAX_TRACKED_OWNERS = 10000
MAX_CONCURRENT_REQUESTS = 32
MAX_KEEPALIVE_REQUESTS = 16
MAX_WAIT_SECONDS = 60
TERMINAL = {'completed', 'failed', 'cancelled', 'interrupted'}
RETRY_AFTER = {'queue_full': 5, 'worker_unavailable': 5, 'busy': 2, 'overloaded': 1,
               'stopping': 5}


class Settings:
    """Tokens and profiles. The optional config file and token files are
    re-read when they change, or on SIGHUP, without restarting."""

    def __init__(self, token_file, default_profile, config_file=None):
        self.token_file = token_file
        self.default_profile = default_profile
        self.config_file = config_file
        self.lock = threading.Lock()
        self.stamp = None
        self.checked = 0.0
        self.tokens = {}
        self.reload(force=True)

    def _stamp(self):
        paths = [self.token_file] + ([self.config_file] if self.config_file else [])
        paths += [p for p, _ in getattr(self, 'extra_tokens', [])]
        stamps = []
        for path in paths:
            try:
                info = os.stat(path)
                stamps.append((path, info.st_mtime_ns, info.st_size))
            except OSError:
                stamps.append((path, None, None))
        return tuple(stamps)

    def reload(self, force=False):
        with self.lock:
            now = time.monotonic()
            if not force and now - self.checked < 1:
                return
            self.checked = now
            stamp = self._stamp()
            if not force and stamp == self.stamp:
                return
            profiles = {'default': self.default_profile}
            extra = []
            if self.config_file:
                loaded, extra = load_config(self.config_file)
                if 'default' in loaded:
                    profiles['default'] = loaded['default']
                profiles.update({k: v for k, v in loaded.items() if k != 'default'})
            tokens = {}

            def read(path):
                # A deleted token file revokes its token; other read or
                # format errors keep the last valid configuration.
                try:
                    value = Path(path).read_text(encoding='utf-8-sig').strip()
                except FileNotFoundError:
                    if self.stamp is None:
                        raise  # the gateway cannot start without its tokens
                    return None
                _check_token(value)
                return value

            main = read(self.token_file)
            if main is not None:
                tokens[main] = profiles['default']
            for path, name in extra:
                value = read(path)
                if value is not None:
                    tokens[value] = profiles[name]
            self.extra_tokens = extra
            self.tokens = tokens
            self.stamp = self._stamp()

    def profile_for(self, header):
        try:
            self.reload()
        except (OSError, ValueError):
            pass  # Keep serving with the last valid configuration.
        if not header.startswith('Bearer '):
            return None
        supplied = header[7:].encode()
        match = None
        for token, profile in self.tokens.items():
            if hmac.compare_digest(supplied, token.encode()):
                match = profile
        return match


def _check_token(token):
    if len(token) < 32 or any(c.isspace() for c in token):
        raise ValueError('API token must contain at least 32 non-whitespace characters')


class Gateway(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, format, *args):
        # Do not log request paths, tokens, searches or command arguments.
        pass

    def reply(self, status, body, headers=None):
        # A source may return half a surrogate pair (a title cut inside an
        # emoji); replace it instead of dropping the whole reply.
        data = (b'' if body is None
                else json.dumps(body, ensure_ascii=False).encode('utf-8', 'replace'))
        self.send_response(status)
        if body is not None:
            self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        if getattr(self, 'close_connection', False):
            self.send_header('Connection', 'close')
        self.end_headers()
        self.wfile.write(data)

    def worker(self, message, timeout=5):
        return call_worker(self.server.worker_socket, message, timeout=timeout,
                           token=self.server.ipc_token)

    def failure(self, result):
        code = result.get('code')
        status = (404 if code == 'not_found' else 429 if code == 'queue_full'
                  else 409 if code == 'idempotency_conflict'
                  # The worker is shutting down or has no free IPC slot.
                  # Storage trouble is the server's fault, not the request's.
                  else 503 if code in ('stopping', 'busy', 'persistence_failed')
                  else 400)
        headers = {}
        if code in RETRY_AFTER:
            headers['Retry-After'] = str(RETRY_AFTER[code])
        return status, headers

    def rpc(self, message, success=200, timeout=5):
        try:
            result = self.worker(message, timeout=timeout)
        except (OSError, ValueError):
            return self.reply(503, {'ok': False, 'code': 'worker_unavailable'},
                              {'Retry-After': '5'})
        if result.get('ok'):
            return self.reply(success, self.filtered(result))
        status, headers = self.failure(result)
        self.reply(status, result, headers)

    def filtered(self, result):
        data = result.get('data')
        if isinstance(data, dict) and 'result' in data:
            self.profile.apply_request(data)
        elif isinstance(data, dict) and isinstance(data.get('requests'), list):
            pass  # Summaries carry no command arguments or results.
        return result

    # --- Login pages ---------------------------------------------------------
    # The unguessable path is the permission; browsers cannot send the token.
    def login_link(self, path):
        link = self.server.logins.find(path[len('/login/'):])
        if link is None:
            return None
        # Revoking the token that asked for a link also closes the link.
        self.server.settings.profile_for('')  # reloads changed token files
        for token, profile in self.server.settings.tokens.items():
            if caller_id('Bearer ' + token) == link.owner and not profile.read_only:
                return link
        return None

    def send_page(self, status, page, headers=None):
        data = page.encode('utf-8', 'replace')
        self.send_response(status)
        if page:
            self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Referrer-Policy', 'no-referrer')
        self.send_header('Content-Security-Policy',
                         "default-src 'none'; style-src 'unsafe-inline'; "
                         "form-action 'self'; base-uri 'none'; frame-ancestors 'none'")
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        if self.close_connection:
            self.send_header('Connection', 'close')
        self.end_headers()
        self.wfile.write(data)

    def show_login(self, path):
        link = self.login_link(path)
        self.send_page(*self.server.logins.page(link, self.headers.get('Accept-Language')))

    def submit_login(self, path):
        values = self.headers.get_all('Content-Length')
        length = values[0] if values and len(values) == 1 else ''
        if 'transfer-encoding' in self.headers or not (length.isascii() and length.isdigit()) \
                or int(length) > login_page.MAX_FORM:
            self.close_connection = True
            return self.send_page(400, '')
        try:
            raw = self.rfile.read(int(length))
            fields = dict(parse_qsl(raw.decode('ascii'), keep_blank_values=True,
                                    errors='strict', max_num_fields=login_page.MAX_FIELDS))
        except (OSError, ValueError):
            self.close_connection = True
            return self.send_page(400, '')
        link = self.login_link(path)
        if link is None:
            return self.send_page(*self.server.logins.page(
                None, self.headers.get('Accept-Language')))
        self.server.logins.submit(link, fields)
        # Reloading the result page must not send the password again. The
        # address is relative so a proxy path prefix survives.
        self.send_page(303, '', {'Location': link.token})

    def login_request(self, source_key=None, replace=False, login_id=None, wait=0,
                      offer=False):
        """Start or follow a login link. Returns a worker-style reply."""
        try:
            if login_id is not None:
                data = self.server.logins.status(self.caller, login_id, wait)
            else:
                data = self.server.logins.start(self.caller, source_key, replace, offer)
        except login_page.LoginError as error:
            return {'ok': False, 'code': error.code, 'message': error.message,
                    'retryable': error.retryable}
        return {'ok': True, 'data': data}

    def reply_login(self, result):
        if result['ok']:
            return self.reply(200, result)
        result.pop('retryable')
        status, headers = self.failure(result)
        if result['code'] == 'worker_unavailable':
            status = 503
            headers = {'Retry-After': '5'}
        self.reply(status, result, headers)

    def authorized(self):
        profile = self.server.settings.profile_for(self.headers.get('Authorization', ''))
        if profile is None:
            self.close_connection = True
            self.reply(401, {'ok': False, 'code': 'unauthorized'})
            return False
        # Reject browser origins; this endpoint is for authenticated tool clients.
        if self.headers.get('Origin'):
            self.close_connection = True
            self.reply(403, {'ok': False, 'code': 'origin_not_allowed'})
            return False
        self.profile = profile
        self.caller = caller_id(self.headers.get('Authorization', ''))
        return True

    def may_cancel(self, request_id):
        """Refusal for a read-only token, or None when it may cancel.

        It may only stop a read-only request that no other token is waiting
        for: identical queries share one request, and the list shows everyone's
        IDs. Ownership is forgotten when the gateway restarts.
        """
        item = self.worker({'op': 'get', 'id': request_id})
        if not item.get('ok'):
            return None  # the cancel itself reports why
        if item['data'].get('command') not in READ_COMMANDS:
            return 'This token is read-only.'
        if self.server.owners.get(request_id) != {self.caller}:
            return 'A read-only token may only cancel requests that it alone submitted.'
        return None

    def handle(self):
        self._request_count = 0
        super().handle()

    def handle_one_request(self):
        self._request_count = getattr(self, '_request_count', 0) + 1
        super().handle_one_request()
        if self._request_count >= MAX_KEEPALIVE_REQUESTS:
            self.close_connection = True

    def wait_seconds(self, query):
        values = parse_qs(query).get('wait')
        if not values:
            return 0
        try:
            value = float(values[0])
        except ValueError:
            raise ValueError('wait must be a number of seconds')
        if not 0 <= value <= MAX_WAIT_SECONDS:
            raise ValueError(f'wait must be between 0 and {MAX_WAIT_SECONDS}')
        return value

    def follow(self, request_id, wait):
        """Poll the worker until the request is terminal or `wait` elapses."""
        deadline = time.monotonic() + wait
        delay = 0.05
        while True:
            result = self.worker({'op': 'get', 'id': request_id})
            if not result.get('ok'):
                return result
            if result['data'].get('state') in TERMINAL or time.monotonic() >= deadline:
                return result
            time.sleep(min(delay, max(0.0, deadline - time.monotonic())))
            delay = min(delay * 2, 0.5)

    def submit(self, args, wait, idempotency_key=None, secrets=None):
        """Submit a command and optionally wait. Returns (status, body, headers)."""
        if self.profile.read_only:
            command = mcp_tools.command_name(args)
            if command not in READ_COMMANDS:
                return 403, {'ok': False, 'code': 'read_only',
                             'message': 'This token may only run read-only commands.'}, {}
        blocked = self.profile.blocked_argument(args)
        if blocked is not None:
            return 400, {'ok': False, 'code': 'blocked_term',
                         'message': 'The request contains a term blocked for this client.'}, {}
        message = {'op': 'submit', 'args': args}
        if idempotency_key is not None:
            message['idempotencyKey'] = idempotency_key
        if secrets is not None:
            message['secrets'] = secrets  # the worker checks what they hold
        try:
            result = self.worker(message, timeout=30)
        except (OSError, ValueError):
            return 503, {'ok': False, 'code': 'worker_unavailable'}, {'Retry-After': '5'}
        if result.get('ok'):
            self.server.remember_owner(result['data'].get('id'), self.caller)
        if result.get('ok') and wait:
            # The worker accepted the command. A failure while waiting must not
            # turn into a retryable 503, or a client would submit it twice;
            # answer 202 with the request id so it can be polled instead.
            try:
                followed = self.follow(result['data']['id'], wait)
                if followed.get('ok'):
                    result = followed
            except (OSError, ValueError):
                pass
        if not result.get('ok'):
            status, headers = self.failure(result)
            return status, result, headers
        terminal = result['data'].get('state') in TERMINAL
        return (200 if terminal else 202), self.filtered(result), {}

    def do_GET(self):
        if 'transfer-encoding' in self.headers:
            self.close_connection = True
            return self.reply(400, {'ok': False, 'code': 'invalid_body'})
        cl_values = self.headers.get_all('Content-Length')
        if cl_values and cl_values != ['0']:
            self.close_connection = True
            return self.reply(400, {'ok': False, 'code': 'invalid_body'})
        parts = urlsplit(self.path)
        path = parts.path
        if path == '/healthz':
            try:
                ready = self.worker({'op': 'health'}, timeout=2).get('ok', False)
            except (OSError, ValueError):
                ready = False
            return self.reply(200 if ready else 503, {'ok': ready})
        if path.startswith('/login/'):
            return self.show_login(path)
        if not self.authorized():
            return
        if path == '/mcp':
            return self.reply(405, {'ok': False, 'code': 'method_not_allowed'},
                              {'Allow': 'POST'})
        if path == '/v1/status':
            return self.rpc({'op': 'status'})
        if path == '/v1/requests':
            return self.rpc({'op': 'list'})
        if path.startswith('/v1/login-links/') and path.count('/') == 3:
            if self.profile.read_only:
                return self.reply(403, {'ok': False, 'code': 'read_only'})
            try:
                wait = self.wait_seconds(parts.query)
            except ValueError as error:
                return self.reply(400, {'ok': False, 'code': 'invalid_arguments',
                                        'message': str(error)})
            return self.reply_login(self.login_request(
                login_id=path.rsplit('/', 1)[1], wait=wait))
        if path.startswith('/v1/requests/') and path.count('/') == 3:
            try:
                wait = self.wait_seconds(parts.query)
            except ValueError as error:
                return self.reply(400, {'ok': False, 'code': 'invalid_arguments',
                                        'message': str(error)})
            request_id = path.rsplit('/', 1)[1]
            if not wait:
                return self.rpc({'op': 'get', 'id': request_id})
            try:
                result = self.follow(request_id, wait)
            except (OSError, ValueError):
                return self.reply(503, {'ok': False, 'code': 'worker_unavailable'},
                                  {'Retry-After': '5'})
            if result.get('ok'):
                return self.reply(200, self.filtered(result))
            status, headers = self.failure(result)
            return self.reply(status, result, headers)
        self.reply(404, {'ok': False, 'code': 'not_found'})

    def read_body(self):
        # Refuse ambiguous/chunked bodies and cap allocations before parsing.
        if 'transfer-encoding' in self.headers:
            raise _BodyError(400, 'invalid_body')
        cl_values = self.headers.get_all('Content-Length')
        if not cl_values:
            raise _BodyError(411, 'length_required')
        if len(cl_values) != 1 or not (cl_values[0].isascii() and cl_values[0].isdigit()):
            raise _BodyError(400, 'invalid_body')
        length = int(cl_values[0])
        if length > MAX_BODY:
            raise _BodyError(413, 'body_too_large')
        try:
            raw = self.rfile.read(length)
            if len(raw) != length:
                raise ValueError('truncated body')
            return json.loads(raw)
        except (ValueError, OSError, RecursionError):
            raise _BodyError(400, 'invalid_json')

    def do_DELETE(self):
        # MCP clients end a session with DELETE; there is nothing to end.
        self.close_connection = True
        if self.authorized():
            self.reply(405, {'ok': False, 'code': 'method_not_allowed'},
                       {'Allow': 'POST'})

    def do_POST(self):
        path = urlsplit(self.path).path
        if path.startswith('/login/'):
            return self.submit_login(path)
        if not self.authorized():
            return
        try:
            body = self.read_body()
        except _BodyError as error:
            self.close_connection = True
            return self.reply(error.status, {'ok': False, 'code': error.code})
        parts = urlsplit(self.path)
        path = parts.path
        if path == '/mcp':
            return self.mcp(body)
        if not isinstance(body, dict):
            self.close_connection = True
            return self.reply(400, {'ok': False, 'code': 'invalid_json'})
        if path == '/v1/commands':
            if set(body) - {'args', 'secrets'} or not isinstance(body.get('args'), list) \
                    or not isinstance(body.get('secrets', {}), dict):
                return self.reply(400, {'ok': False, 'code': 'invalid_arguments'})
            try:
                wait = self.wait_seconds(parts.query)
            except ValueError as error:
                return self.reply(400, {'ok': False, 'code': 'invalid_arguments',
                                        'message': str(error)})
            key = self.headers.get('Idempotency-Key')
            if key is not None and (not key or len(key) > 128 or not key.isascii()
                                    or any(c.isspace() for c in key)):
                return self.reply(400, {'ok': False, 'code': 'invalid_arguments',
                                        'message': 'Invalid Idempotency-Key'})
            status, result, headers = self.submit(body['args'], wait, key,
                                                  body.get('secrets'))
            return self.reply(status, result, headers)
        if path == '/v1/login-links':
            if self.profile.read_only:
                return self.reply(403, {'ok': False, 'code': 'read_only'})
            source_key = body.get('sourceKey')
            replace = body.get('replace', False)
            offer = body.get('offer', False)
            if set(body) - {'sourceKey', 'replace', 'offer'} or not isinstance(source_key, str) \
                    or not isinstance(replace, bool) or not isinstance(offer, bool):
                return self.reply(400, {'ok': False, 'code': 'invalid_arguments'})
            return self.reply_login(self.login_request(source_key, replace, offer=offer))
        if path == '/v1/source-auth':
            if self.profile.read_only:
                return self.reply(403, {'ok': False, 'code': 'read_only'})
            if set(body) - {'sourceKey', 'action', 'credentials', 'replace', 'timeout', 'queueTimeout'}:
                return self.reply(400, {'ok': False, 'code': 'invalid_arguments'})
            return self.rpc({'op': 'source_auth', **body}, success=202, timeout=30)
        if path.startswith('/v1/requests/') and path.endswith('/cancel') and path.count('/') == 4:
            request_id = path.split('/')[3]
            if self.profile.read_only:
                try:
                    refusal = self.may_cancel(request_id)
                except (OSError, ValueError):
                    return self.reply(503, {'ok': False, 'code': 'worker_unavailable'})
                if refusal:
                    return self.reply(403, {'ok': False, 'code': 'read_only',
                                            'message': refusal})
            return self.rpc({'op': 'cancel', 'id': request_id})
        self.reply(404, {'ok': False, 'code': 'not_found'})

    # --- MCP (Streamable HTTP, JSON responses) -------------------------------
    def mcp_run(self, name, args, secrets=None):
        if name == '__login__':
            return self.login_request(args.get('sourceKey'), args.get('replace', False),
                                      args.get('loginId'), wait=20,
                                      offer=args.get('offer', False))
        if name == '__request__':
            request_id, cancel = args
            op = {'op': 'cancel' if cancel else 'get', 'id': request_id}
            if cancel and self.profile.read_only:
                refusal = self.may_cancel(request_id)
                if refusal:
                    return _error_record('read_only', refusal)
            result = self.worker(op)
            if not cancel and result.get('ok') and result['data'].get('state') not in TERMINAL:
                try:
                    result = self.follow(request_id, 20)
                except (OSError, ValueError):
                    pass  # report the record read above; it can be polled again
        else:
            status, result, _ = self.submit(args, 25, secrets=secrets)
            if status == 503:
                return _error_record('worker_unavailable', 'The worker is unavailable.', True)
        if not result.get('ok'):
            return _error_record(result.get('code', 'request_failed'),
                                 result.get('message', 'Request failed.'),
                                 result.get('code') in RETRY_AFTER)
        return self.filtered(result)['data']

    def mcp(self, body):
        def run(name, args, secrets=None):
            try:
                return self.mcp_run(name, args, secrets)
            except (OSError, ValueError):
                return _error_record('worker_unavailable', 'The worker is unavailable.', True)

        messages = body if isinstance(body, list) else [body]
        # Client capabilities arrive only with initialize. Rather than keep
        # sessions, remember URL elicitation in the session ID it sends back.
        url_elicitation = self.headers.get('Mcp-Session-Id', '').startswith('url-')
        headers = {}
        if not isinstance(body, list) and mcp_tools.wants_url_elicitation(body):
            headers['Mcp-Session-Id'] = 'url-' + random_secrets.token_urlsafe(18)
        responses = []
        for message in messages:
            response = mcp_tools.handle(message, run, read_only=self.profile.read_only,
                                        url_elicitation=url_elicitation)
            if response is not None:
                responses.append(response)
        if not responses:
            return self.reply(202, None)
        return self.reply(200, responses if isinstance(body, list) else responses[0],
                          headers)


def caller_id(authorization):
    return hashlib.sha256(authorization.encode()).hexdigest()


def _error_record(code, message, retryable=False):
    return {'state': 'failed', 'result': {'status': 'error', 'code': code,
                                          'message': message, 'retryable': retryable}}


class _BodyError(Exception):
    def __init__(self, status, code):
        super().__init__(code)
        self.status = status
        self.code = code


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 32
    _concurrency = threading.BoundedSemaphore(MAX_CONCURRENT_REQUESTS)

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.owners = {}  # request ID -> callers that submitted it
        self._owners_lock = threading.Lock()

    def remember_owner(self, request_id, caller):
        if not isinstance(request_id, str):
            return
        with self._owners_lock:
            # Sets are replaced, not mutated, so readers never see a change.
            self.owners[request_id] = self.owners.pop(request_id, set()) | {caller}
            while len(self.owners) > MAX_TRACKED_OWNERS:
                del self.owners[next(iter(self.owners))]

    def get_request(self):
        connection, address = super().get_request()
        connection.settimeout(10)
        return connection, address

    def process_request(self, request, client_address):
        if not self._concurrency.acquire(blocking=False):
            # Tell the client to back off instead of dropping the connection.
            try:
                body = b'{"ok":false,"code":"overloaded"}'
                request.sendall(
                    b'HTTP/1.1 503 Service Unavailable\r\n'
                    b'Content-Type: application/json\r\nRetry-After: 1\r\n'
                    b'Connection: close\r\nContent-Length: '
                    + str(len(body)).encode() + b'\r\n\r\n' + body)
            except OSError:
                pass
            self.shutdown_request(request)
            return
        super().process_request(request, client_address)

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._concurrency.release()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--socket', default=os.environ.get('VENERA_WORKER_SOCKET', '/run/venera/worker.sock'),
                        help='Worker Unix socket path, or tcp://127.0.0.1:PORT')
    parser.add_argument('--ipc-token-file', default=os.environ.get('VENERA_IPC_TOKEN_FILE'),
                        help='IPC token file for a TCP worker endpoint')
    parser.add_argument('--host', default=os.environ.get('VENERA_API_HOST', '127.0.0.1'))
    parser.add_argument('--port', type=int, default=int(os.environ.get('VENERA_API_PORT', '8080')))
    parser.add_argument('--token-file', default=os.environ.get('VENERA_API_TOKEN_FILE', '/run/secrets/api_token'))
    parser.add_argument('--config-file', default=os.environ.get('VENERA_AI_CONFIG_FILE') or None,
                        help='Optional JSON file with client profiles and extra tokens')
    parser.add_argument('--login-url', default=os.environ.get('VENERA_LOGIN_URL') or None,
                        help='Address browsers use to reach this gateway, for login pages '
                             '(default: http://127.0.0.1:PORT)')
    parser.add_argument('--login-allow-http', action=argparse.BooleanOptionalAction, default=None,
                        help='Offer login pages over plain HTTP on a network')
    parser.add_argument('--login-ttl', type=int,
                        default=int(os.environ.get('VENERA_LOGIN_TTL') or login_page.DEFAULT_TTL),
                        help='Seconds a login link stays valid')
    parser.add_argument('--hide-tags', action=argparse.BooleanOptionalAction, default=None,
                        help='Enable tag filtering in HTTP comic results (default: disabled)')
    parser.add_argument('--hidden-tags', default=os.environ.get('VENERA_AI_HIDDEN_TAGS', '[]'),
                        help='JSON array of tags to omit from HTTP comic results')
    parser.add_argument('--hidden-tag-fragments',
                        default=os.environ.get('VENERA_AI_HIDDEN_TAG_FRAGMENTS', '[]'),
                        help='JSON array of substrings to match in HTTP comic tags')
    options = parser.parse_args()

    def switch(flag, name):
        if flag is not None:
            return flag
        value = os.environ.get(name, 'false').strip().casefold()
        if value not in ('true', 'false', '1', '0'):
            parser.error(f'{name} must be true, false, 1 or 0')
        return value in ('true', '1')

    hide_tags = switch(options.hide_tags, 'VENERA_AI_HIDE_TAGS')

    def parse_tags(option, value):
        try:
            tags = json.loads(value)
            if not isinstance(tags, list) or any(
                not isinstance(tag, str) or not normalize_tag(tag) for tag in tags
            ):
                raise ValueError()
            return tags
        except ValueError:
            parser.error(f'{option} must be a JSON array of nonempty strings')

    fields = os.environ.get('VENERA_AI_COMIC_FIELDS', '').strip()
    default = Profile(
        'default',
        hideTags=hide_tags,
        hiddenTags=parse_tags('--hidden-tags', options.hidden_tags),
        hiddenTagFragments=parse_tags('--hidden-tag-fragments', options.hidden_tag_fragments),
        filterAllFields=switch(None, 'VENERA_AI_FILTER_ALL_FIELDS'),
        excludeMatchingComics=switch(None, 'VENERA_AI_EXCLUDE_MATCHING'),
        blockMatchingQueries=switch(None, 'VENERA_AI_BLOCK_QUERIES'),
        comicFields=parse_tags('VENERA_AI_COMIC_FIELDS', fields) if fields else None,
        readOnly=switch(None, 'VENERA_AI_READ_ONLY'),
    )
    try:
        settings = Settings(options.token_file, default, options.config_file)
    except ValueError as error:
        parser.error(str(error))
    ipc_token = read_token(options.ipc_token_file) if options.ipc_token_file else None
    if options.socket.startswith('tcp://') and not ipc_token:
        parser.error('A tcp:// worker endpoint requires --ipc-token-file')
    if not 1 <= options.login_ttl <= 86400:
        parser.error('--login-ttl must be between 1 and 86400 seconds')
    allow_http = switch(options.login_allow_http, 'VENERA_LOGIN_ALLOW_HTTP')
    family = socket.AF_INET6 if ':' in options.host else socket.AF_INET
    Server.address_family = family
    server = Server((options.host, options.port), Gateway)
    server.worker_socket = options.socket
    server.ipc_token = ipc_token
    server.settings = settings
    login_url = options.login_url
    if login_url is None:
        host = options.host
        if host in ('0.0.0.0', '::'):
            host = '127.0.0.1'
        host = f'[{host}]' if ':' in host else host
        login_url = f'http://{host}:{server.server_port}'
    try:
        server.logins = login_page.LoginLinks(
            lambda message, timeout: call_worker(
                server.worker_socket, message, timeout=timeout, token=server.ipc_token),
            login_url, allow_http=allow_http, ttl=options.login_ttl)
    except ValueError as error:
        server.server_close()
        parser.error(f'--login-url: {error}')

    def stop(*_):
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    if hasattr(signal, 'SIGHUP'):
        signal.signal(signal.SIGHUP, lambda *_: _safe_reload(settings))
    print(json.dumps({'ready': True, 'port': server.server_port, 'pid': os.getpid()}), flush=True)
    try:
        server.serve_forever(poll_interval=0.2)
    finally:
        server.server_close()


def _safe_reload(settings):
    try:
        settings.reload(force=True)
    except (OSError, ValueError):
        pass


if __name__ == '__main__':
    main()
