#!/usr/bin/env python3
"""建两个 Docker 映像，跑映像里的三项自我测试，再用 compose 启动一遍。

清单对得上不代表映像能用，真的建出来跑过才算。步骤与 headless-docker.yml 相同。
要经过代理才能上网、而代理有自己的证书时，用 --ca 指定证书档；只在编译阶段使用，不会留在映像里。
"""
import argparse
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
BUNDLE = '/etc/ssl/certs/ca-certificates.crt'


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--ca', type=pathlib.Path, help='代理的完整证书档（包含一般网站的根证书）')
    options = parser.parse_args()
    failed = []

    def step(name, *command):
        print(f'[开始] {name}', flush=True)
        began = time.monotonic()
        code = subprocess.run(command, cwd=ROOT).returncode
        print(f'[{"失败" if code else "通过"}] {name}（{time.monotonic() - began:.0f} 秒）', flush=True)
        if code:
            failed.append(name)
        return not code

    with tempfile.TemporaryDirectory(prefix='venera-docker-') as scratch:
        scratch = pathlib.Path(scratch)
        network = []
        for name in ('HTTP_PROXY', 'HTTPS_PROXY', 'http_proxy', 'https_proxy'):
            if os.environ.get(name):
                network += ['--build-arg', name]  # 值从环境变量读
        if network:
            network += ['--network', 'host']  # 代理常在本机
        worker = ROOT / 'docker/Dockerfile.worker'
        if options.ca:
            (scratch / 'ca').mkdir()
            shutil.copy(options.ca, scratch / 'ca/ca.crt')
            # 编译阶段装好系统证书后换成指定的；最后的映像从另一个阶段开始，不含这个档
            text, count = re.subn(r'(?m)^(# Install from the pinned release tag)',
                                  rf'COPY --from=ca ca.crt {BUNDLE}\n\1', worker.read_text(encoding='utf-8'))
            if count != 1:
                sys.exit('Dockerfile.worker 改过了，找不到放证书的位置')
            worker = scratch / 'Dockerfile.worker'
            worker.write_text(text, encoding='utf-8')
            network += ['--build-context', f'ca={scratch / "ca"}']
        built = step('建 worker 映像', 'docker', 'build', '--progress', 'plain', *network, '-f', str(worker),
                     '-t', 'venera-headless-worker:local', '.')
        api = step('建 api 映像', 'docker', 'build', '--progress', 'plain', *(network if not options.ca else network[:-2]),
                   '-f', 'docker/Dockerfile.api', '-t', 'venera-headless-api:local', '.')
    if built:
        for name in ('--self-test', '--service-self-test', '--auth-self-test'):
            step(f'映像 {name}', 'docker', 'run', '--rm', 'venera-headless-worker:local', name)
    if built and api:
        step('compose 启动', sys.executable, '-B', 'tool/headless_compose_smoke.py')
    if failed:
        sys.exit('失败：' + '、'.join(failed))
    print('全部通过')


if __name__ == '__main__':
    main()
