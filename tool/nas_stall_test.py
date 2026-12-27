#!/usr/bin/env python3
"""SMB 上传途中服务器不再回应（手机带着连接离开家里网络时就是这样），
编译好的程序必须回报错误，不能崩溃；之后重新上传要能完成。

需要 Samba（apt install samba）和图形环境（DISPLAY 或 xvfb-run），约 3 分钟。
用法：python3 tool/nas_stall_test.py --executable build/linux/x64/release/bundle/venera_netmatic
"""
import argparse
import json
import os
import pathlib
import pwd
import shutil
import socket
import struct
import subprocess
import tempfile
import threading
import time
import zlib

PASSWORD = 'stall-test-only'


def check(condition, *context):
    if not condition:
        raise AssertionError(' '.join(str(c) for c in context))


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


def png(side):
    def chunk(kind, data):
        return (struct.pack('>I', len(data)) + kind + data
                + struct.pack('>I', zlib.crc32(kind + data)))
    rows = b''.join(b'\0' + os.urandom(side * 3) for _ in range(side))
    return (b'\x89PNG\r\n\x1a\n'
            + chunk(b'IHDR', struct.pack('>IIBBBBB', side, side, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(rows, 1)) + chunk(b'IEND', b''))


def opens(data):
    """Whether these bytes hold an SMB2 CREATE request."""
    at = data.find(b'\xfeSMB')
    while at >= 0:
        if data[at + 12:at + 14] == b'\x05\x00':
            return True
        at = data.find(b'\xfeSMB', at + 4)
    return False


class Proxy:
    """Forwards to smbd. While frozen it keeps the sockets open and silent.

    With `freeze_on_open` set it freezes at the next request that opens a file
    or folder, which the client then waits for. That needs unencrypted SMB.
    """

    def __init__(self, target):
        self.frozen = threading.Event()
        self.freeze_on_open = threading.Event()
        self.slow = threading.Event()
        self.server = socket.socket()
        self.server.bind(('127.0.0.1', 0))
        self.server.listen()
        self.port = self.server.getsockname()[1]
        self.target = target
        self.sockets = []
        threading.Thread(target=self._accept, daemon=True).start()

    def _accept(self):
        while True:
            try:
                client, _ = self.server.accept()
            except OSError:
                return
            upstream = socket.create_connection(('127.0.0.1', self.target))
            self.sockets += [client, upstream]
            for pair in ((client, upstream, True), (upstream, client, False)):
                threading.Thread(target=self._pump, args=pair,
                                 daemon=True).start()

    def _pump(self, a, b, from_client):
        try:
            while data := a.recv(65536):
                if from_client and self.freeze_on_open.is_set() and opens(data):
                    self.frozen.set()
                if self.slow.is_set():
                    time.sleep(len(data) / (2 * 1024 * 1024))
                if self.frozen.is_set():
                    return  # the data is lost and nothing is closed
                b.sendall(data)
        except OSError:
            pass
        if not self.frozen.is_set():
            for s in (a, b):
                try:
                    s.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

    def close(self):
        for s in [self.server, *self.sockets]:
            s.close()


def start_smbd(temp, share):
    state = temp / 'smb'
    for name in ('lock', 'state', 'cache', 'private', 'ncalrpc'):
        (state / name).mkdir(parents=True)
    user = pwd.getpwuid(os.getuid()).pw_name
    port = free_port()
    config = temp / 'smb.conf'
    config.write_text(f'''[global]
  server role = standalone server
  lock directory = {state}/lock
  state directory = {state}/state
  cache directory = {state}/cache
  private dir = {state}/private
  ncalrpc dir = {state}/ncalrpc
  pid directory = {state}
  interfaces = lo
  bind interfaces only = yes
  smb ports = {port}
  log level = 0
[nas]
  path = {share}
  read only = no
  force user = {user}
''')
    subprocess.run(['smbpasswd', '-c', str(config), '-a', '-s', user],
                   input=f'{PASSWORD}\n{PASSWORD}\n', text=True, check=True,
                   capture_output=True)
    process = subprocess.Popen(
        ['smbd', '-F', '--no-process-group', '-s', str(config), '-l', str(state)],
        # smbd signals its whole process group when it stops, so it needs its
        # own one, or it would take this script down with it.
        start_new_session=True,
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL)
    for _ in range(100):
        try:
            socket.create_connection(('127.0.0.1', port), timeout=1).close()
            return process, port, user
        except OSError:
            time.sleep(0.1)
    process.kill()
    raise AssertionError('smbd did not start')


def result_of(stdout):
    lines = [l for l in stdout.splitlines() if l.startswith('{')]
    return json.loads(lines[-1]) if lines else {}


def run(executable, temp):
    share = temp / 'share'
    share.mkdir()
    smbd, smb_port, user = start_smbd(temp, share)
    proxy = Proxy(smb_port)
    try:
        base = [executable, '--headless', '--json', '--data-dir',
                str(temp / 'profile')]

        def cli(*args, stdin=None):
            done = subprocess.run(base + list(args), text=True, input=stdin,
                                  capture_output=True, timeout=400)
            result = result_of(done.stdout)
            check(done.returncode == 0, args, done.returncode, result,
                  done.stderr[-2000:])
            return result['data']

        comic = temp / 'incoming' / 'Stall'
        comic.mkdir(parents=True)
        for page in range(1, 9):
            (comic / f'{page}.png').write_bytes(png(700))
        cli('library', 'import', str(comic))
        nas = cli('nas', 'add', 'smb', 'home', '127.0.0.1', '--share', 'nas',
                  '--port', str(proxy.port), '--smb-encryption', 'false',
                  '--credentials-stdin',
                  stdin=json.dumps({'username': user, 'password': PASSWORD}))

        proxy.slow.set()
        upload = subprocess.Popen(base + ['nas', 'upload', nas['id']],
                                  text=True, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL)
        output = []
        reader = threading.Thread(
            target=lambda: output.extend(upload.stdout), daemon=True)
        reader.start()
        library = share / 'Venera' / 'library'
        deadline = time.time() + 120
        while len(list(library.glob('*/*.png'))) < 3:
            check(upload.poll() is None and time.time() < deadline,
                  'the upload did not get going', output[-3:])
            time.sleep(0.05)
        proxy.freeze_on_open.set()
        check(proxy.frozen.wait(timeout=60), 'no more files were opened')
        started = time.time()
        upload.wait(timeout=600)
        reader.join(timeout=10)
        result = result_of(''.join(output))
        check(upload.returncode > 0, 'exit code', upload.returncode,
              '(a negative number is a crash)')
        check(result.get('status') == 'error', result)
        print(f'通过：上传在服务器不回应 {time.time() - started:.0f} 秒后回报错误')

        proxy.freeze_on_open.clear()
        proxy.frozen.clear()
        proxy.slow.clear()
        cli('nas', 'upload', nas['id'])
        check(len(list(library.glob('*/*.png'))) >= 8, 'pages are missing')
        check(not list((share / 'Venera').rglob('*.venera-uploading-*')),
              'temporary files were left')
        check(not (share / 'Venera' / '_venera' / 'write.lock').exists(),
              'the write lock was left')
        print('通过：连接恢复后重新上传完成，没有留下暂存档和写锁')
    finally:
        proxy.close()
        smbd.terminate()
        smbd.wait(timeout=10)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--executable', required=True)
    args = parser.parse_args()
    temp = pathlib.Path(tempfile.mkdtemp(prefix='venera-nas-stall-'))
    try:
        run(str(pathlib.Path(args.executable).resolve()), temp)
    finally:
        shutil.rmtree(temp, ignore_errors=True)


if __name__ == '__main__':
    main()
