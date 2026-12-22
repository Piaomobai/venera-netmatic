"""Regression tests for submit-once polling and reconnection."""
import fcntl
import http.server
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parent.parent


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, data):
        body = json.dumps({'ok': True, 'data': data}).encode()
        self.send_response(200)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        self.rfile.read(int(self.headers['Content-Length']))
        self.server.submissions += 1
        if self.server.reject:
            body = json.dumps({'ok': False, 'code': 'read_only'}).encode()
            self.send_response(403)
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.reply({'id': 'request-one'})

    def do_GET(self):
        if self.server.finish_after:
            self.server.finish_after -= 1
            if not self.server.finish_after:
                self.server.finished = True
        self.reply({'state': 'completed' if self.server.finished else 'running',
                    'exitCode': 0, 'result': {'data': self.server.data}})


class ClientTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.token = self.root / 'token'
        self.token.write_text('fixture-token')
        self.server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.server.submissions = 0
        self.server.finish_after = 0
        self.server.finished = False
        self.server.reject = False
        self.server.data = {}
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()
        self.temp.cleanup()

    def run_client(self, *args, **environment):
        return subprocess.run([
            sys.executable, '-B', str(ROOT / 'docker/headless_client.py'),
            '--url', f'http://127.0.0.1:{self.server.server_port}',
            '--token-file', str(self.token), *args,
        ], capture_output=True, encoding='utf-8', timeout=5,
            env=dict(os.environ, **environment))

    def test_non_ascii_result_is_printed_on_a_legacy_console(self):
        self.server.finished = True
        self.server.data = {'title': '全彩漫画'}
        result = self.run_client('search', 'src', '全彩',
                                 PYTHONIOENCODING='cp1252', PYTHONUTF8='0')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(json.loads(result.stdout)['result']['data']['title'], '全彩漫画')

    def test_token_file_saved_with_a_bom(self):
        self.server.finished = True
        self.token.write_bytes(b'\xef\xbb\xbffixture-token\r\n')
        result = self.run_client('downloads', 'run')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_request_file_works_without_fchmod(self):
        # Windows has os.fchmod only from Python 3.13.
        self.server.finished = True
        script = ROOT / 'docker/headless_client.py'
        result = subprocess.run([
            sys.executable, '-B', '-c',
            'import os, runpy, sys; del os.fchmod; sys.argv = sys.argv[1:]; '
            'runpy.run_path(sys.argv[0], run_name="__main__")',
            str(script), '--url', f'http://127.0.0.1:{self.server.server_port}',
            '--token-file', str(self.token),
            '--request-file', str(self.root / 'request.json'), 'downloads', 'run',
        ], capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_loopback_gateway_is_not_sent_through_a_proxy(self):
        self.server.finished = True
        result = self.run_client('downloads', 'run', http_proxy='http://127.0.0.1:1',
                                 no_proxy='', NO_PROXY='')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_default_wait_submits_only_once(self):
        self.server.finish_after = 2
        result = self.run_client('downloads', 'run')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(json.loads(result.stdout)['terminal'])
        self.assertEqual(self.server.submissions, 1)
        self.assertNotIn('fixture-token', result.stdout + result.stderr)

    def test_polling_limit_preserves_id_and_request_file_reconnects(self):
        record = str(self.root / 'request.json')
        result = self.run_client('--request-file', record, '--wait-seconds', '0.001',
                                 'downloads', 'run')
        self.assertEqual(result.returncode, 75, result.stderr)
        self.assertFalse(json.loads(result.stdout)['terminal'])
        self.assertEqual(json.loads(Path(record).read_text())['requestId'], 'request-one')
        self.server.finished = True
        result = self.run_client('--request-file', record, 'downloads', 'run')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(json.loads(result.stdout)['terminal'])
        self.assertEqual(self.server.submissions, 1)

    def test_permanent_rejection_is_terminal_exit_2(self):
        self.server.reject = True
        result = self.run_client('downloads', 'run')
        self.assertEqual(result.returncode, 2, result.stderr)
        output = json.loads(result.stdout)
        self.assertTrue(output['terminal'])
        self.assertEqual(output['code'], 'read_only')
        self.assertEqual(output['httpStatus'], 403)
        self.assertEqual(self.server.submissions, 1)

    def test_request_id_never_submits_again(self):
        self.server.finished = True
        result = self.run_client('--request-id', 'request-one')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.server.submissions, 0)

    def test_request_file_cannot_be_reused_for_another_command(self):
        record = str(self.root / 'request.json')
        self.server.finished = True
        self.assertEqual(self.run_client('--request-file', record, 'downloads', 'start').returncode, 0)
        self.assertEqual(self.run_client('--request-file', record, 'downloads', 'run').returncode, 2)
        self.assertEqual(self.server.submissions, 1)

    def test_concurrent_client_cannot_submit_using_the_same_request_file(self):
        record = str(self.root / 'request.json')
        with open(record + '.lock', 'w') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            result = self.run_client('--request-file', record, 'downloads', 'run')
        self.assertEqual(result.returncode, 75)
        self.assertEqual(self.server.submissions, 0)

    def test_symlinked_request_file_is_rejected(self):
        target = self.root / 'real.json'
        target.write_text('{}')
        link = self.root / 'link.json'
        os.symlink(target, link)
        result = self.run_client('--request-file', str(link), 'downloads', 'run')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.server.submissions, 0)


if __name__ == '__main__':
    unittest.main()
