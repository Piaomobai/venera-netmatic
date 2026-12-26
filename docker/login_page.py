"""One-time web pages where the user types a comic source password.

An AI client asks for a link (MCP ``venera_source_login`` or
``POST /v1/login-links``). The user opens it in a browser and submits the form
to the gateway, which hands the credentials to the worker's source-auth
operation. The password is never part of the AI conversation.

Links live in memory only. Each one is bound to one source and to the token
that created it, expires, and stops working after a successful login.
"""
import html
import ipaddress
import secrets
import threading
import time
from urllib.parse import urlsplit

DEFAULT_TTL = 600
MAX_ATTEMPTS = 5
MAX_LINKS = 64
# How long a finished or expired link can still be asked about.
REMEMBER_SECONDS = 600
# How long a client's retry waits for the user after it was asked to open a link.
OFFER_WAIT_SECONDS = 20
MAX_FORM = 40 * 1024
MAX_FIELDS = 80
TERMINAL = {'completed', 'failed', 'cancelled', 'interrupted'}


class LoginError(Exception):
    def __init__(self, code, message, retryable=False):
        super().__init__(message)
        self.code = code
        self.message = message
        self.retryable = retryable


def is_loopback(host):
    if host == 'localhost':
        return True
    try:
        return ipaddress.ip_address(host or '').is_loopback
    except ValueError:
        return False


def check_base_url(value):
    """The address browsers use to reach the gateway, without a trailing /."""
    parts = urlsplit(value)
    if parts.scheme not in ('http', 'https') or not parts.hostname \
            or parts.username is not None or parts.password is not None \
            or parts.query or parts.fragment or any(c.isspace() for c in value):
        raise ValueError('The login URL must look like http(s)://host[:port][/prefix]')
    parts.port  # raises ValueError for a port that is not a number
    return value.rstrip('/')


class _Link:
    def __init__(self, owner, account, source_key, replace, ttl):
        self.id = secrets.token_urlsafe(12)
        self.token = secrets.token_urlsafe(32)
        self.owner = owner
        self.source_key = source_key
        self.name = account.get('name') or source_key
        self.methods = [m for m in account.get('methods', ())
                        if m == 'password' or (m == 'cookies' and account.get('cookieFields'))]
        self.cookie_fields = [str(f) for f in account.get('cookieFields') or ()]
        self.logged_in_before = bool(account.get('loggedIn'))
        self.replace = replace
        self.deadline = time.monotonic() + ttl
        self.state = 'waiting'  # submitting, logging_in, logged_in, failed
        self.request_id = None
        self.attempts = 0
        self.error = None
        self.account = None
        self.reported = False
        self.offered = False  # the client was asked to open it

    def expired(self):
        return self.state == 'waiting' and time.monotonic() >= self.deadline


class LoginLinks:
    """``worker(message, timeout)`` sends one operation to the Headless worker."""

    def __init__(self, worker, base_url, allow_http=False, ttl=DEFAULT_TTL):
        self.worker = worker
        self.base_url = check_base_url(base_url)
        parts = urlsplit(self.base_url)
        # A password sent here crosses the network unencrypted.
        self.plain_network = parts.scheme == 'http' and not is_loopback(parts.hostname)
        self.allow_http = allow_http
        self.ttl = ttl
        self.offer_wait = OFFER_WAIT_SECONDS
        self.lock = threading.Lock()
        self.links = {}  # token -> _Link, oldest first

    # --- worker ---------------------------------------------------------------
    def _call(self, message, timeout=30):
        try:
            return self.worker(message, timeout)
        except (OSError, ValueError):
            raise LoginError('worker_unavailable', 'The worker is unavailable.', True)

    def _account(self, source_key):
        accepted = self._call({'op': 'source_auth', 'action': 'status',
                               'sourceKey': source_key})
        if not accepted.get('ok'):
            raise LoginError(accepted.get('code', 'request_failed'),
                             accepted.get('message', 'Request failed.'))
        deadline = time.monotonic() + 20
        while True:
            record = self._call({'op': 'get', 'id': accepted['data']['id']})
            if not record.get('ok'):
                raise LoginError(record.get('code', 'request_failed'),
                                 record.get('message', 'Request failed.'))
            record = record['data']
            if record.get('state') in TERMINAL:
                break
            if time.monotonic() >= deadline:
                raise LoginError('busy', 'The worker is busy. Try again.', True)
            time.sleep(0.1)
        result = record.get('result') or {}
        if record.get('state') != 'completed' or not isinstance(result.get('data'), dict):
            raise LoginError(result.get('code', 'request_failed'),
                             result.get('message', 'Could not read the account state.'))
        return result['data']

    def _refresh(self, link):
        """Read the outcome of a submitted login from the worker."""
        request_id = link.request_id
        if link.state != 'logging_in':
            return
        item = self._call({'op': 'get', 'id': request_id}, timeout=5)
        if item.get('ok'):
            data = item['data']
            if data.get('state') not in TERMINAL:
                return
            result = data.get('result') or {}
            succeeded = data.get('state') == 'completed' and result.get('status') != 'error'
        elif item.get('code') == 'not_found':
            result = {'code': 'interrupted', 'message': 'The login was interrupted.'}
            succeeded = False
        else:
            return
        with self.lock:
            if link.state != 'logging_in' or link.request_id != request_id:
                return
            if succeeded:
                link.state = 'logged_in'
                link.error = None
                link.account = result.get('data')
            else:
                self._failed(link, result.get('code') or 'request_failed',
                             result.get('message') or 'Login failed.')

    def _failed(self, link, code, message):
        link.attempts += 1
        link.error = {'code': code, 'message': message}
        link.state = 'failed' if link.attempts >= MAX_ATTEMPTS else 'waiting'

    # --- for the AI client ------------------------------------------------------
    def _prune(self):
        now = time.monotonic()
        for token, link in list(self.links.items()):
            if now >= link.deadline + REMEMBER_SECONDS:
                del self.links[token]
        for token, link in list(self.links.items()):
            if len(self.links) < MAX_LINKS:
                break
            if link.state in ('logged_in', 'failed') or link.expired():
                del self.links[token]

    def _view(self, link):
        status = 'expired' if link.expired() else link.state
        if status == 'submitting':
            status = 'logging_in'
        view = {'status': status, 'loginId': link.id, 'sourceKey': link.source_key,
                'sourceName': link.name}
        if status == 'waiting':
            view['loginUrl'] = f'{self.base_url}/login/{link.token}'
            view['expiresInSeconds'] = max(0, int(link.deadline - time.monotonic()))
        if link.error is not None:
            view['lastError'] = dict(link.error)
        if status == 'logged_in':
            view['account'] = link.account
            link.reported = True
        return view

    def start(self, owner, source_key, replace=False, offer=False):
        """A link for this source, reusing the one still open for this token.

        ``offer``: the client will be asked to open it. That happens once for
        each link; a later call waits for the user and returns ``offered``, so
        a client that retries straight away is not asked again and again."""
        view = self._start(owner, source_key, replace)
        if not offer or view['status'] != 'waiting':
            return view
        with self.lock:
            link = next((link for link in self.links.values()
                         if link.id == view['loginId']), None)
            if link is None or not link.offered:
                if link is not None:
                    link.offered = True
                return view
        view = self.status(owner, link.id, self.offer_wait)
        view['offered'] = True
        return view

    def _start(self, owner, source_key, replace):
        if self.plain_network and not self.allow_http:
            raise LoginError(
                'insecure_login_url',
                'The login page address is plain HTTP on a network, so the password '
                'would be sent unencrypted. Use an https:// or loopback address '
                '(--login-url / VENERA_LOGIN_URL), or allow it with '
                '--login-allow-http / VENERA_LOGIN_ALLOW_HTTP=true.')
        with self.lock:
            self._prune()
            previous = next((link for link in reversed(self.links.values())
                             if link.owner == owner and link.source_key == source_key),
                            None)
        if previous is not None:
            self._refresh(previous)
            # A client that retries its call after the user logged in.
            if previous.state == 'logged_in' and not previous.reported \
                    and time.monotonic() < previous.deadline:
                return self._view(previous)
            if previous.state in ('submitting', 'logging_in') or (
                    previous.state == 'waiting' and not previous.expired()
                    and (previous.replace or not replace)):
                return self._view(previous)
        account = self._account(source_key)
        state = account.get('state')
        if account.get('loggedIn') and not replace and state != 'expired':
            return {'status': 'logged_in', 'alreadyLoggedIn': True,
                    'sourceKey': source_key, 'account': account}
        link = _Link(owner, account, source_key,
                     replace or bool(account.get('loggedIn')), self.ttl)
        if not link.methods:
            if 'webview' in account.get('methods', ()):
                raise LoginError('interaction_required',
                                 'This source can only be logged in from the app window.')
            raise LoginError('unsupported', 'This source has no account login.')
        with self.lock:
            self._prune()
            # One open link for each source and token.
            for token, other in list(self.links.items()):
                if other.owner == owner and other.source_key == source_key \
                        and other.state == 'waiting':
                    del self.links[token]
            if len(self.links) >= MAX_LINKS:
                raise LoginError('queue_full', 'Too many open login links.', True)
            self.links[link.token] = link
        return self._view(link)

    def status(self, owner, login_id, wait=0):
        with self.lock:
            link = next((link for link in self.links.values()
                         if link.id == login_id and link.owner == owner), None)
        if link is None:
            raise LoginError('not_found', 'Unknown or forgotten login. Start a new one.')
        deadline = time.monotonic() + wait
        attempts = link.attempts
        while True:
            self._refresh(link)
            if link.state in ('logged_in', 'failed') or link.expired() \
                    or link.attempts != attempts or time.monotonic() >= deadline:
                return self._view(link)
            time.sleep(0.25)

    # --- for the browser ---------------------------------------------------------
    def find(self, token):
        with self.lock:
            self._prune()
            return self.links.get(token)

    def submit(self, link, fields):
        """Start the login with the posted form fields."""
        method = fields.get('method')
        if method == 'password' and 'password' in link.methods:
            username, password = fields.get('username', ''), fields.get('password', '')
            complete = bool(username.strip() and password)
            credentials = {'username': username, 'password': password}
        elif method == 'cookies' and 'cookies' in link.methods:
            cookies = [fields.get(f'cookie{i}', '').strip()
                       for i in range(len(link.cookie_fields))]
            complete = all(cookies)
            credentials = {'cookies': cookies}
        else:
            complete, credentials = False, None
        with self.lock:
            if link.state != 'waiting' or link.expired():
                return
            if not complete:
                link.error = {'code': 'incomplete', 'message': 'Fill in every field.'}
                return
            link.state = 'submitting'  # a second submit does nothing
        message = {'op': 'source_auth', 'action': 'login',
                   'sourceKey': link.source_key, 'credentials': credentials}
        if link.replace:
            message['replace'] = True
        try:
            accepted = self._call(message)
        except LoginError as error:
            accepted = {'ok': False, 'code': error.code, 'message': error.message}
        with self.lock:
            if accepted.get('ok'):
                link.request_id = accepted['data']['id']
                link.state = 'logging_in'
                link.error = None
            elif accepted.get('code') == 'invalid_credentials':
                self._failed(link, 'invalid_credentials', accepted.get('message', ''))
            else:  # the worker did not take it, so nothing was tried
                link.state = 'waiting'
                link.error = {'code': accepted.get('code', 'request_failed'),
                              'message': accepted.get('message', 'Request failed.')}

    def page(self, link, language):
        """Returns (HTTP status, HTML) for a link, or for an unknown one."""
        text = _TEXT[_language(language)]
        if link is not None:
            try:
                self._refresh(link)
            except LoginError:
                pass  # show the progress page; it reloads
        if link is None or link.expired():
            return 404, _html(text, f'<p>{text["gone"]}</p>')
        title = f'<p class="source">{html.escape(link.name)} ' \
                f'<small>({html.escape(link.source_key)})</small></p>'
        if link.state == 'logged_in':
            return 200, _html(text, title + f'<p class="ok">{text["done"]}</p>')
        if link.state == 'failed':
            return 200, _html(text, title + f'<p class="error">{self._reason(text, link)}</p>'
                                            f'<p>{text["gone"]}</p>')
        if link.state in ('submitting', 'logging_in'):
            return 200, _html(text, title + f'<p>{text["working"]}</p>', refresh=2)
        body = [title, f'<p>{text["asked"]}</p>']
        if link.error is not None:
            body.append(f'<p class="error">{self._reason(text, link)}</p>')
        if link.logged_in_before:
            body.append(f'<p class="note">{text["replace"]}</p>')
        if self.plain_network:
            body.append(f'<p class="error">{text["plain"]}</p>')
        forms = []
        if 'password' in link.methods:
            forms.append((text['password_login'], _form('password', [
                (text['username'], 'username', 'text', 'username'),
                (text['password'], 'password', 'password', 'current-password'),
            ], text['submit'])))
        if 'cookies' in link.methods:
            forms.append((text['cookie_login'], _form('cookies', [
                (name, f'cookie{i}', 'password', 'off')
                for i, name in enumerate(link.cookie_fields)
            ], text['submit'])))
        body.append(forms[0][1])
        body.extend(f'<details><summary>{label}</summary>{form}</details>'
                    for label, form in forms[1:])
        minutes = max(1, round((link.deadline - time.monotonic()) / 60))
        body.append(f'<p class="note">{text["stored"]}</p>'
                    f'<p class="note">{text["expires"].format(minutes)}</p>')
        return 200, _html(text, ''.join(body))

    @staticmethod
    def _reason(text, link):
        code = link.error['code']
        return text['errors'].get(code) or html.escape(f'{code}: {link.error["message"]}')


def _form(method, fields, submit):
    rows = ''.join(
        f'<label>{html.escape(label)}<input type="{kind}" name="{name}" '
        f'autocomplete="{complete}" autocapitalize="off" spellcheck="false" '
        f'required></label>'
        for label, name, kind, complete in fields)
    # No action: the form posts to the page's own address, so a reverse proxy
    # may serve the gateway under any path.
    return (f'<form method="post" autocomplete="on">'
            f'<input type="hidden" name="method" value="{method}">{rows}'
            f'<button type="submit">{submit}</button></form>')


def _html(text, body, refresh=None):
    meta = f'<meta http-equiv="refresh" content="{refresh}">' if refresh else ''
    return (f'<!doctype html><html lang="{text["lang"]}"><head><meta charset="utf-8">'
            f'<meta name="viewport" content="width=device-width, initial-scale=1">{meta}'
            f'<title>{text["title"]}</title><style>{_STYLE}</style></head>'
            f'<body><main><h1>{text["title"]}</h1>{body}</main></body></html>')


_STYLE = (
    ':root{color-scheme:light dark}'
    'body{font:16px/1.5 system-ui,sans-serif;margin:0;padding:24px 16px}'
    'main{max-width:22rem;margin:0 auto}h1{font-size:1.3rem}'
    '.source{font-size:1.1rem;font-weight:600}small{font-weight:400;opacity:.7}'
    'label{display:block;margin:12px 0}'
    'input,button{display:block;box-sizing:border-box;width:100%;font:inherit;'
    'padding:10px;margin-top:4px;border-radius:8px;border:1px solid #8888}'
    'button{background:#2563eb;color:#fff;border:0;margin-top:16px}'
    'details{margin-top:16px}.note{font-size:.85rem;opacity:.75}'
    '.error{color:#d33}.ok{color:#178a3a;font-weight:600}'
)


def _language(header):
    for part in (header or '').split(','):
        tag = part.split(';')[0].strip().casefold()
        if tag.startswith('zh'):
            traditional = any(x in tag for x in ('hant', '-tw', '-hk', '-mo'))
            return 'zh-Hant' if traditional else 'zh-Hans'
        if tag.startswith('en'):
            return 'en'
    return 'en'


_TEXT = {
    'en': {
        'lang': 'en',
        'title': 'Comic source login',
        'asked': 'Your AI client asked you to log in to this source on your Venera '
                 'Netmatic server. If you did not just ask it to, close this page.',
        'replace': 'This source is logged in now. Submitting logs out that account first.',
        'plain': 'This page uses plain HTTP: the password crosses the network '
                 'unencrypted. Continue only on a network you trust.',
        'password_login': 'Log in with a password',
        'cookie_login': 'Log in with cookies',
        'username': 'Username or email',
        'password': 'Password',
        'submit': 'Log in',
        'stored': 'What you type goes to the server, not into the AI conversation. '
                  'The server keeps it in its data folder to renew the session.',
        'expires': 'This link works once and expires in about {} min.',
        'working': 'Logging in…',
        'done': 'Logged in. You can close this page and go back to the conversation.',
        'gone': 'This link is no longer valid. Ask the AI for a new one.',
        'errors': {
            'authentication_failed': 'Login failed. Check the username and password.',
            'network_error': 'The account service could not be reached. Try again.',
            'auth_rate_limited': 'Too many attempts. Wait a while before retrying.',
            'interaction_required': 'This source asks for a step that only the app '
                                    'window can do.',
            'incomplete': 'Fill in every field.',
        },
    },
    'zh-Hans': {
        'lang': 'zh-Hans',
        'title': '漫画源登录',
        'asked': '你的 AI 客户端请你在 Venera Netmatic 服务器上登录这个漫画源。'
                 '如果不是你刚刚让它登录的，请关闭本页。',
        'replace': '这个漫画源目前已登录。提交后会先退出原账号。',
        'plain': '本页使用 HTTP，密码会在网络上以明文传输。只在你信任的网络上继续。',
        'password_login': '使用密码登录',
        'cookie_login': '使用 Cookie 登录',
        'username': '账号或邮箱',
        'password': '密码',
        'submit': '登录',
        'stored': '你输入的内容直接交给服务器，不会进入 AI 对话。'
                  '服务器会把它保存在数据目录中，用于续期。',
        'expires': '链接只能用一次，约 {} 分钟后过期。',
        'working': '正在登录…',
        'done': '登录成功。可以关闭本页，回到对话。',
        'gone': '这个链接已经失效。请让 AI 重新生成一个。',
        'errors': {
            'authentication_failed': '登录失败。请检查账号和密码。',
            'network_error': '连不上账号服务器，请重试。',
            'auth_rate_limited': '尝试次数过多，请过一会儿再试。',
            'interaction_required': '这个漫画源需要的步骤只能在 App 窗口中完成。',
            'incomplete': '请填写所有字段。',
        },
    },
    'zh-Hant': {
        'lang': 'zh-Hant',
        'title': '漫畫源登入',
        'asked': '你的 AI 用戶端請你在 Venera Netmatic 伺服器上登入這個漫畫源。'
                 '如果不是你剛剛要它登入的，請關閉本頁。',
        'replace': '這個漫畫源目前已登入。送出後會先登出原帳號。',
        'plain': '本頁使用 HTTP，密碼會在網路上以明文傳輸。只在你信任的網路上繼續。',
        'password_login': '使用密碼登入',
        'cookie_login': '使用 Cookie 登入',
        'username': '帳號或電子郵件',
        'password': '密碼',
        'submit': '登入',
        'stored': '你輸入的內容直接交給伺服器，不會進入 AI 對話。'
                  '伺服器會把它保存在資料目錄中，用於續期。',
        'expires': '連結只能用一次，約 {} 分鐘後過期。',
        'working': '正在登入…',
        'done': '登入成功。可以關閉本頁，回到對話。',
        'gone': '這個連結已經失效。請讓 AI 重新產生一個。',
        'errors': {
            'authentication_failed': '登入失敗。請檢查帳號和密碼。',
            'network_error': '連不上帳號伺服器，請重試。',
            'auth_rate_limited': '嘗試次數過多，請過一會兒再試。',
            'interaction_required': '這個漫畫源需要的步驟只能在 App 視窗中完成。',
            'incomplete': '請填寫所有欄位。',
        },
    },
}
